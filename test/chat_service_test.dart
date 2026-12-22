import 'dart:convert';
import 'dart:io';

import 'package:feiyang_pet/plugins/chat_service.dart';
import 'package:feiyang_pet/plugins/plugin_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_chat_process.dart';

class _Harness {
  _Harness({
    required this.root,
    required this.plugins,
    required this.service,
    required this.launches,
    required this.processes,
  });

  final Directory root;
  final PluginService plugins;
  final ChatService service;
  final List<ChatLaunchSpec> launches;
  final List<FakeChatProcess> processes;

  FakeChatProcess get lastProcess => processes.last;

  Future<void> dispose() async {
    await service.shutdown().timeout(const Duration(seconds: 3));
    service.dispose();
    plugins.dispose();
    if (root.existsSync()) await root.delete(recursive: true);
  }
}

Future<_Harness> _createHarness({
  String id = 'demo_chat',
  List<String> entryArgs = const [],
  List<Map<String, Object?>> actions = const [],
  FakeChatProcess Function(int index, ChatLaunchSpec spec)? fakeFactory,
  Duration shutdownGrace = const Duration(milliseconds: 200),
  Duration cancelGrace = const Duration(milliseconds: 200),
  Duration watchdog = const Duration(seconds: 5),
  String? systemPrompt,
  Future<void> Function(Directory root, PluginService plugins)? seedExtra,
}) async {
  final root = await Directory.systemTemp.createTemp('feiyang_chat_service_');
  createChatPluginDir(root, id: id, entryArgs: entryArgs, actions: actions);
  final plugins = PluginService();
  await plugins.rescan(roots: [root]);
  if (seedExtra != null) await seedExtra(root, plugins);
  final launches = <ChatLaunchSpec>[];
  final processes = <FakeChatProcess>[];
  final service = ChatService(
    plugins: plugins,
    launcher: (spec) async {
      launches.add(spec);
      final proc =
          fakeFactory?.call(processes.length, spec) ?? FakeChatProcess();
      processes.add(proc);
      return proc;
    },
    shutdownGrace: shutdownGrace,
    cancelGrace: cancelGrace,
    watchdog: watchdog,
    systemPrompt: systemPrompt,
  );
  await service.load();
  final harness = _Harness(
    root: root,
    plugins: plugins,
    service: service,
    launches: launches,
    processes: processes,
  );
  addTearDown(harness.dispose);
  return harness;
}

Future<void> _startReady(_Harness h, {String model = 'demo-model'}) async {
  await h.service.start();
  await waitUntil(
    () => h.processes.isNotEmpty,
    description: 'process launched',
  );
  h.lastProcess.emit({
    'event': 'ready',
    'model': model,
    'info': {'ctx': 4096},
  });
  await waitUntil(
    () => h.service.status == ChatServiceStatus.ready,
    description: 'service ready',
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('parseChatEventLine', () {
    test('parses ready with optional model and info', () {
      final event = parseChatEventLine(
        jsonEncode({
          'event': 'ready',
          'model': 'gemma-3-1b',
          'info': {'ctx': 4096, 'vision': false},
        }),
      );
      expect(event, isA<ChatReadyEvent>());
      final ready = event! as ChatReadyEvent;
      expect(ready.model, 'gemma-3-1b');
      expect(ready.info, {'ctx': 4096, 'vision': false});

      final bare = parseChatEventLine('{"event":"ready"}')! as ChatReadyEvent;
      expect(bare.model, isNull);
      expect(bare.info, isNull);
    });

    test('parses delta and chat_done with usage/cancelled', () {
      final delta =
          parseChatEventLine('{"event":"delta","id":"a1","text":"你好"}')
              as ChatDeltaEvent;
      expect(delta.id, 'a1');
      expect(delta.text, '你好');

      final done =
          parseChatEventLine(
                jsonEncode({
                  'event': 'chat_done',
                  'id': 'a1',
                  'usage': {'promptTokens': 12, 'completionTokens': 34},
                }),
              )!
              as ChatDoneEvent;
      expect(done.id, 'a1');
      expect(done.cancelled, isFalse);
      expect(done.usage!.promptTokens, 12);
      expect(done.usage!.completionTokens, 34);

      final cancelled =
          parseChatEventLine(
                '{"event":"chat_done","id":"a2","cancelled":true}',
              )!
              as ChatDoneEvent;
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.usage, isNull);
    });

    test('parses error (round-level and service-level) and fatal', () {
      final round =
          parseChatEventLine('{"event":"error","id":"a1","message":"生成失败"}')
              as ChatErrorEvent;
      expect(round.id, 'a1');
      expect(round.message, '生成失败');

      final serviceError =
          parseChatEventLine('{"event":"error","message":"服务级错误"}')
              as ChatErrorEvent;
      expect(serviceError.id, isNull);
      expect(serviceError.message, '服务级错误');

      final fallback =
          parseChatEventLine('{"event":"error"}') as ChatErrorEvent;
      expect(fallback.message, isNotEmpty);

      final fatal =
          parseChatEventLine('{"event":"fatal","message":"缺少模型文件"}')
              as ChatFatalEvent;
      expect(fatal.message, '缺少模型文件');
      expect(
        (parseChatEventLine('{"event":"fatal"}') as ChatFatalEvent).message,
        isNotEmpty,
      );
    });

    test('ignores non-JSON, unknown events and incomplete events', () {
      expect(parseChatEventLine('not json'), isNull);
      expect(parseChatEventLine('   '), isNull);
      expect(parseChatEventLine('[1,2,3]'), isNull);
      expect(parseChatEventLine('{"event":"future_event","x":1}'), isNull);
      expect(parseChatEventLine('{"event":42}'), isNull);
      expect(parseChatEventLine('{"event":"delta","text":"no id"}'), isNull);
      expect(parseChatEventLine('{"event":"delta","id":"x"}'), isNull);
      expect(parseChatEventLine('{"event":"chat_done"}'), isNull);
    });
  });

  group('ChatService 启动与选择', () {
    test('没有 chat 插件时保持 noPlugin 且不启动进程', () async {
      final root = await Directory.systemTemp.createTemp('feiyang_chat_none_');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      createChatPluginDir(root, id: 'skin_only', capabilities: ['skin']);
      createChatPluginDir(root, id: 'action_only', capabilities: []);
      final plugins = PluginService();
      await plugins.rescan(roots: [root]);
      var launched = 0;
      final service = ChatService(
        plugins: plugins,
        launcher: (_) async {
          launched++;
          return FakeChatProcess();
        },
      );
      addTearDown(() {
        service.dispose();
        plugins.dispose();
      });

      await service.start();
      expect(service.status, ChatServiceStatus.noPlugin);
      expect(service.hasChatPlugin, isFalse);
      expect(service.activePlugin, isNull);
      expect(launched, 0);
    });

    test('选择第一个已启用且可加载的 chat 插件，不带 --request 启动', () async {
      final h = await _createHarness(
        id: 'first_chat',
        entryArgs: ['--serve', 'x'],
        seedExtra: (root, plugins) async {
          createChatPluginDir(
            root,
            id: 'second_chat',
            capabilities: ['chat', 'events'],
          );
          await plugins.setEnabled('first_chat', false);
          await plugins.rescan(roots: [root]);
        },
      );

      expect(h.service.hasChatPlugin, isTrue);
      await h.service.start();
      await waitUntil(() => h.launches.isNotEmpty);

      expect(h.launches, hasLength(1));
      final spec = h.launches.single;
      expect(spec.pluginId, 'second_chat');
      expect(spec.entryArgs, isEmpty);
      expect(
        spec.executable,
        endsWith(
          'second_chat${Platform.pathSeparator}bin${Platform.pathSeparator}chat.exe',
        ),
      );
      expect(spec.workingDirectory, endsWith('second_chat'));
      expect(spec.entryArgs, isNot(contains('--request')));
      expect(h.service.status, ChatServiceStatus.starting);
      expect(h.service.activePluginName, '演示对话插件');

      h.lastProcess.emit({
        'event': 'ready',
        'model': 'gemma-3-1b',
        'info': {'ctx': 4096, 'runtime': 'cpu'},
      });
      await waitUntil(() => h.service.status == ChatServiceStatus.ready);
      expect(h.service.model, 'gemma-3-1b');
      expect(h.service.info, {'ctx': 4096, 'runtime': 'cpu'});

      // 再次 start 复用同一进程。
      await h.service.start();
      expect(h.launches, hasLength(1));
    });

    test('禁用插件会关闭 stdin 并转为 noPlugin；重新启用不自动拉起，start() 后才启动', () async {
      final h = await _createHarness();
      await _startReady(h);
      final first = h.lastProcess;

      await h.plugins.setEnabled('demo_chat', false);
      await waitUntil(() => h.service.status == ChatServiceStatus.noPlugin);
      expect(first.stdinCloseCalled, isTrue);
      expect(first.killed, isFalse);
      await waitUntil(() => first.hasExited);
      expect(h.service.hasChatPlugin, isFalse);

      await h.plugins.setEnabled('demo_chat', true);
      await pumpEvents();
      expect(h.service.hasChatPlugin, isTrue);
      expect(h.launches, hasLength(1));
      expect(h.service.status, ChatServiceStatus.noPlugin);

      await h.service.start();
      await waitUntil(() => h.launches.length == 2);
      h.lastProcess.emit({'event': 'ready'});
      await waitUntil(() => h.service.status == ChatServiceStatus.ready);
    });
  });

  group('ChatService 对话流程', () {
    test('完整历史、流式 delta、chat_done 用量与清空', () async {
      final h = await _createHarness();
      await _startReady(h, model: 'demo-model');
      final proc = h.lastProcess;

      expect(h.service.canSend, isTrue);
      expect(h.service.sendUserMessage('  你好  '), isTrue);
      expect(h.service.status, ChatServiceStatus.generating);
      expect(h.service.isGenerating, isTrue);
      expect(h.service.entries, hasLength(2));
      expect(h.service.entries.first.role, ChatRole.user);
      expect(h.service.entries.first.content, '你好');
      expect(h.service.entries.last.isStreaming, isTrue);

      expect(proc.written, hasLength(1));
      final chat1 = proc.written.single;
      expect(chat1['event'], 'chat');
      final id1 = chat1['id']! as String;
      expect(id1, isNotEmpty);
      expect(chat1.containsKey('params'), isFalse);
      final msgs1 = (chat1['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs1.map((m) => m['role']), ['system', 'user']);
      expect(msgs1.first['content'], defaultChatSystemPrompt);
      expect(msgs1.last['content'], '你好');

      // 生成中不允许再发。
      expect(h.service.sendUserMessage('插队'), isFalse);
      expect(await h.service.sendChat([const ChatMessage.user('插队')]), isFalse);

      // 非 JSON / 未知事件 / 错误 id 的 delta 被忽略。
      proc.emitRawLine('plain log line');
      proc.emit({'event': 'future_event', 'foo': 1});
      proc.emit({'event': 'delta', 'id': 'someone-else', 'text': 'NO'});
      proc.emit({'event': 'delta', 'id': id1, 'text': '你'});
      proc.emit({'event': 'delta', 'id': id1, 'text': '好'});
      await waitUntil(() => h.service.entries.last.content == '你好');
      expect(h.service.isGenerating, isTrue);

      proc.emit({
        'event': 'chat_done',
        'id': id1,
        'usage': {'promptTokens': 12, 'completionTokens': 3},
      });
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
      final reply = h.service.entries.last;
      expect(reply.status, ChatEntryStatus.done);
      expect(reply.content, '你好');
      expect(reply.usage!.promptTokens, 12);
      expect(reply.usage!.completionTokens, 3);
      expect(reply.elapsed, isNotNull);

      // 第二轮带完整历史与 params。
      expect(
        h.service.sendUserMessage('第二问', params: {'temperature': 0.2}),
        isTrue,
      );
      expect(proc.written, hasLength(2));
      final chat2 = proc.written.last;
      final id2 = chat2['id']! as String;
      expect(id2, isNot(id1));
      expect(chat2['params'], {'temperature': 0.2});
      final msgs2 = (chat2['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs2.map((m) => m['role']), [
        'system',
        'user',
        'assistant',
        'user',
      ]);
      expect(msgs2.map((m) => m['content']).toList().sublist(1), [
        '你好',
        '你好',
        '第二问',
      ]);
      proc.emit({'event': 'delta', 'id': id2, 'text': '第二答'});
      proc.emit({'event': 'chat_done', 'id': id2});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries, hasLength(4));

      // 清空对话后仅保留 system + 新问题。
      expect(h.service.clearConversation(), isTrue);
      expect(h.service.entries, isEmpty);
      expect(h.service.sendUserMessage('新话题'), isTrue);
      final chat3 = proc.written.last;
      final msgs3 = (chat3['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs3.map((m) => m['role']), ['system', 'user']);
      expect(msgs3.last['content'], '新话题');
      proc.emit({'event': 'chat_done', 'id': chat3['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
    });

    test('对话记录本地持久化：重启后恢复历史并可继续对话，清空后移除', () async {
      final h = await _createHarness();
      await _startReady(h, model: 'demo-model');
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('记住我喜欢咖啡'), isTrue);
      final chat = proc.written.single;
      final id = chat['id']! as String;
      proc.emit({'event': 'delta', 'id': id, 'text': '好的，记住了。'});
      proc.emit({
        'event': 'chat_done',
        'id': id,
        'usage': {'promptTokens': 8, 'completionTokens': 4},
      });
      await waitUntil(() => !h.service.isGenerating);

      final prefs = await SharedPreferences.getInstance();
      await waitUntil(
        () => (prefs.getString('chat.history') ?? '').contains('记住我喜欢咖啡'),
        description: 'history persisted',
      );

      // 模拟应用重启：新的服务实例 load() 恢复历史（不自动拉起插件进程）。
      final plugins2 = PluginService();
      await plugins2.rescan(roots: [h.root]);
      final processes2 = <FakeChatProcess>[];
      final revived = ChatService(
        plugins: plugins2,
        launcher: (spec) async {
          final proc = FakeChatProcess();
          processes2.add(proc);
          return proc;
        },
      );
      addTearDown(() async {
        await revived.shutdown().timeout(const Duration(seconds: 2));
        revived.dispose();
        plugins2.dispose();
      });
      await revived.load();
      expect(revived.entries, hasLength(2));
      expect(revived.entries.first.role, ChatRole.user);
      expect(revived.entries.first.content, '记住我喜欢咖啡');
      expect(revived.entries.last.role, ChatRole.assistant);
      expect(revived.entries.last.content, '好的，记住了。');
      expect(revived.entries.last.status, ChatEntryStatus.done);
      expect(revived.entries.last.usage?.promptTokens, 8);
      expect(processes2, isEmpty);

      // 恢复的历史会带入下一轮请求（system + 历史 user/assistant + 新问题）。
      await revived.start();
      await waitUntil(() => processes2.isNotEmpty);
      processes2.last.emit({'event': 'ready'});
      await waitUntil(() => revived.status == ChatServiceStatus.ready);
      expect(revived.sendUserMessage('继续'), isTrue);
      final nextChat = processes2.last.written.single;
      final nextMsgs = (nextChat['messages']! as List)
          .cast<Map<String, Object?>>();
      expect(nextMsgs.map((m) => m['role']), [
        'system',
        'user',
        'assistant',
        'user',
      ]);
      expect(nextMsgs.map((m) => m['content']).toList().sublist(1), [
        '记住我喜欢咖啡',
        '好的，记住了。',
        '继续',
      ]);
      processes2.last.emit({
        'event': 'chat_done',
        'id': nextChat['id']! as String,
      });
      await waitUntil(() => !revived.isGenerating);

      expect(revived.clearConversation(), isTrue);
      await waitUntil(
        () => prefs.getString('chat.history') == null,
        description: 'history cleared',
      );
      expect(revived.entries, isEmpty);
    });

    test('sendChat 透传完整历史与 params，未就绪时拒绝', () async {
      final h = await _createHarness();
      expect(await h.service.sendChat([const ChatMessage.user('太早')]), isFalse);
      await h.service.start();
      await waitUntil(() => h.processes.isNotEmpty);
      expect(
        await h.service.sendChat([const ChatMessage.user('还没 ready')]),
        isFalse,
      );
      h.lastProcess.emit({'event': 'ready'});
      await waitUntil(() => h.service.status == ChatServiceStatus.ready);

      final ok = await h.service.sendChat(
        const [ChatMessage.system('只回答一个字'), ChatMessage.user('你好')],
        params: const {'max_tokens': 16},
      );
      expect(ok, isTrue);
      final written = h.lastProcess.written.single;
      expect(written['params'], {'max_tokens': 16});
      final msgs = (written['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs, [
        {'role': 'system', 'content': '只回答一个字'},
        {'role': 'user', 'content': '你好'},
      ]);
      h.lastProcess.emit({'event': 'chat_done', 'id': written['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
    });

    test('系统提示词默认简洁中文、截断到 2000 并持久化', () async {
      final h = await _createHarness();
      expect(h.service.systemPrompt, defaultChatSystemPrompt);
      expect(defaultChatSystemPrompt.length, lessThanOrEqualTo(2000));
      expect(defaultChatSystemPrompt, contains('中文'));

      final long = '长' * 2500;
      await h.service.setSystemPrompt(long);
      expect(h.service.systemPrompt.length, 2000);
      expect(h.service.systemPrompt, '长' * 2000);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('chat.systemPrompt'), '长' * 2000);

      // 新实例 load() 读回持久化的人设。
      final plugins2 = PluginService();
      final revived = ChatService(plugins: plugins2);
      addTearDown(() {
        revived.dispose();
        plugins2.dispose();
      });
      await revived.load();
      expect(revived.systemPrompt, '长' * 2000);

      await h.service.resetSystemPrompt();
      expect(h.service.systemPrompt, defaultChatSystemPrompt);

      // 空提示词不发 system 消息。
      await h.service.setSystemPrompt('');
      await _startReady(h);
      expect(h.service.sendUserMessage('hi'), isTrue);
      final chat = h.lastProcess.written.single;
      final msgs = (chat['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs.map((m) => m['role']), ['user']);
      h.lastProcess.emit({'event': 'chat_done', 'id': chat['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
    });
  });

  group('ChatService 错误、取消与重试', () {
    test('带 id 的 error 标记本轮失败并可就地重试', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('会失败'), isTrue);
      final first = proc.written.single;
      proc.emit({'event': 'error', 'id': first['id'], 'message': '生成失败：上下文超限'});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
      expect(h.service.entries, hasLength(2));
      expect(h.service.entries.last.status, ChatEntryStatus.error);
      expect(h.service.entries.last.errorText, contains('上下文超限'));
      expect(h.service.canSend, isTrue);

      expect(await h.service.retryLast(), isTrue);
      expect(proc.written, hasLength(2));
      final second = proc.written.last;
      expect(second['id'], isNot(first['id']));
      expect(second['messages'], first['messages']);
      expect(h.service.entries, hasLength(2));
      expect(h.service.entries.last.isStreaming, isTrue);

      proc.emit({'event': 'delta', 'id': second['id'], 'text': '成功'});
      proc.emit({'event': 'chat_done', 'id': second['id']});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.status, ChatEntryStatus.done);
      expect(h.service.entries.last.content, '成功');
    });

    test('上一轮失败后再发相同问题：连续 user 合并去重，模板历史保持严格交替', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('今天天气怎么样'), isTrue);
      final first = proc.written.single;
      proc.emit({
        'event': 'error',
        'id': first['id'],
        'message': '生成失败：模板渲染失败',
      });
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.isError, isTrue);

      // 失败气泡不会进入历史，直接再发会在原始列表里出现两条连续 user；
      // 规范化后应合并为单条 user，角色保持 system / user。
      expect(h.service.sendUserMessage('今天天气怎么样'), isTrue);
      final second = proc.written.last;
      final messages = (second['messages']! as List).cast<Map<String, Object?>>();
      expect(messages.map((m) => m['role']).toList(), ['system', 'user']);
      expect(messages.last['content'], '今天天气怎么样');

      proc.emit({'event': 'delta', 'id': second['id'], 'text': '今天晴'});
      proc.emit({'event': 'chat_done', 'id': second['id']});
      await waitUntil(() => !h.service.isGenerating);

      // 之后再发不同问题：正常交替历史原样保留 system / user / assistant / user。
      expect(h.service.sendUserMessage('明天呢'), isTrue);
      final third = proc.written.last;
      final msgs3 = (third['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs3.map((m) => m['role']).toList(), [
        'system',
        'user',
        'assistant',
        'user',
      ]);
      expect(msgs3.last['content'], '明天呢');
      proc.emit({'event': 'chat_done', 'id': third['id']});
      await waitUntil(() => !h.service.isGenerating);
    });

    test('cancel 发送 cancel 并等待 chat_done cancelled', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('数到一百'), isTrue);
      final chat = proc.written.single;
      final id = chat['id']! as String;
      proc.emit({'event': 'delta', 'id': id, 'text': '一'});
      await waitUntil(() => h.service.entries.last.content == '一');

      h.service.cancel();
      expect(h.service.isCancelling, isTrue);
      expect(h.service.isGenerating, isTrue);
      expect(proc.written.last, {'event': 'cancel', 'id': id});
      // 重复 cancel 不重复写。
      h.service.cancel();
      expect(proc.written.where((e) => e['event'] == 'cancel').length, 1);

      proc.emit({'event': 'delta', 'id': id, 'text': '二'});
      proc.emit({'event': 'chat_done', 'id': id, 'cancelled': true});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
      expect(h.service.isCancelling, isFalse);
      final entry = h.service.entries.last;
      expect(entry.status, ChatEntryStatus.cancelled);
      expect(entry.content, '一二');

      // 取消后仍可继续下一轮，历史包含已取消的部分回复。
      expect(h.service.sendUserMessage('继续'), isTrue);
      final next = proc.written.last;
      expect(next['event'], 'chat');
      final msgs = (next['messages']! as List).cast<Map<String, Object?>>();
      expect(msgs.map((m) => m['role']), [
        'system',
        'user',
        'assistant',
        'user',
      ]);
      expect(msgs[2]['content'], '一二');
      proc.emit({'event': 'chat_done', 'id': next['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
    });

    test('cancel 宽限期后强制收尾，迟到事件按 id 忽略', () async {
      final h = await _createHarness(
        cancelGrace: const Duration(milliseconds: 60),
      );
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('不会停'), isTrue);
      final id = proc.written.single['id']! as String;
      h.service.cancel();
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.status, ChatEntryStatus.cancelled);
      expect(h.service.status, ChatServiceStatus.ready);

      // 迟到的 delta / chat_done 被忽略，可开始新一轮。
      proc.emit({'event': 'delta', 'id': id, 'text': '迟到'});
      proc.emit({'event': 'chat_done', 'id': id});
      await pumpEvents();
      expect(h.service.entries.last.content, isEmpty);
      expect(h.service.sendUserMessage('下一轮'), isTrue);
      final next = proc.written.last;
      expect(next['id'], isNot(id));
      proc.emit({'event': 'delta', 'id': next['id'], 'text': '正常'});
      proc.emit({'event': 'chat_done', 'id': next['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.content, '正常');
    });

    test('单轮看门狗：无事件超时后标记错误、发 cancel 并可重试', () async {
      final h = await _createHarness(
        watchdog: const Duration(milliseconds: 90),
      );
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('卡住'), isTrue);
      final id = proc.written.single['id']! as String;
      // delta 会重置看门狗。
      proc.emit({'event': 'delta', 'id': id, 'text': '半'});
      await waitUntil(() => h.service.entries.last.content == '半');
      await waitUntil(() => !h.service.isGenerating);
      final entry = h.service.entries.last;
      expect(entry.status, ChatEntryStatus.error);
      expect(entry.errorText, contains('超时'));
      expect(proc.written.last, {'event': 'cancel', 'id': id});
      expect(h.service.status, ChatServiceStatus.ready);

      proc.emit({'event': 'delta', 'id': id, 'text': '迟到'});
      await pumpEvents();
      expect(h.service.entries.last.content, '半');

      expect(await h.service.retryLast(), isTrue);
      final retried = proc.written.last;
      expect(retried['event'], 'chat');
      expect(retried['id'], isNot(id));
      proc.emit({'event': 'delta', 'id': retried['id'], 'text': '恢复'});
      proc.emit({'event': 'chat_done', 'id': retried['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.status, ChatEntryStatus.done);
      expect(h.service.entries.last.content, '恢复');
    });

    test('意外退出：展示退出码与 stderr，重启后不自动重发，retry 自动重发', () async {
      final h = await _createHarness();
      await _startReady(h);
      final first = h.lastProcess;
      expect(h.service.sendUserMessage('中途崩溃'), isTrue);
      final firstChat = first.written.single;
      first.emitStderr('llama-server crashed');
      await first.exit(3);
      await waitUntil(() => h.service.status == ChatServiceStatus.error);
      expect(h.service.errorMessage, contains('退出码 3'));
      expect(h.service.errorMessage, contains('已退出'));
      expect(h.service.stderrTail, contains('llama-server crashed'));
      expect(h.service.isGenerating, isFalse);
      expect(h.service.entries.last.status, ChatEntryStatus.error);
      expect(h.service.entries.last.errorText, contains('已退出'));
      expect(h.launches, hasLength(1));

      // 插件状态变化（同签名）不会无限自动重启。
      await h.plugins.rescan(roots: [h.root]);
      await pumpEvents(8);
      expect(h.launches, hasLength(1));
      expect(h.service.status, ChatServiceStatus.error);

      // 显式重试：重新拉起，并在 ready 后自动重发同一轮。
      final retryFuture = h.service.retry();
      await waitUntil(() => h.launches.length == 2);
      final second = h.lastProcess;
      second.emitStderr('booting');
      second.emit({'event': 'ready'});
      await retryFuture;
      await waitUntil(() => second.written.isNotEmpty);
      final resent = second.written.single;
      expect(resent['event'], 'chat');
      expect(resent['messages'], firstChat['messages']);
      expect(resent['id'], isNot(firstChat['id']));
      await waitUntil(() => h.service.status == ChatServiceStatus.generating);
      second.emit({'event': 'delta', 'id': resent['id'], 'text': '恢复了'});
      second.emit({'event': 'chat_done', 'id': resent['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
      expect(h.service.entries, hasLength(2));
      expect(h.service.entries.last.status, ChatEntryStatus.done);
      expect(h.service.entries.last.content, '恢复了');
    });

    test('启动前崩溃：stderr 作为诊断，重试重新启动', () async {
      final h = await _createHarness();
      await h.service.start();
      await waitUntil(() => h.processes.isNotEmpty);
      h.lastProcess.emitStderr('缺少模型: models/model.gguf');
      await h.lastProcess.exit(1);
      await waitUntil(() => h.service.status == ChatServiceStatus.error);
      expect(h.service.errorMessage, contains('退出码 1'));
      expect(h.service.stderrTail, contains('models/model.gguf'));
      expect(h.service.entries, isEmpty);

      await h.service.restart();
      await waitUntil(() => h.launches.length == 2);
      h.lastProcess.emit({'event': 'ready', 'model': 'recovered'});
      await waitUntil(() => h.service.status == ChatServiceStatus.ready);
      expect(h.service.model, 'recovered');
      expect(h.service.errorMessage, isNull);
    });

    test('fatal：展示文案、停止进程、在途气泡报错；重试重新拉起并重发', () async {
      final h = await _createHarness(
        shutdownGrace: const Duration(milliseconds: 80),
      );
      await _startReady(h);
      final first = h.lastProcess;
      expect(h.service.sendUserMessage('致命错误'), isTrue);
      final firstChat = first.written.single;
      first.emit({'event': 'delta', 'id': firstChat['id'], 'text': '一半'});
      await waitUntil(() => h.service.entries.last.content == '一半');

      first.emit({'event': 'fatal', 'message': '缺少模型文件：models/model.gguf'});
      await waitUntil(() => h.service.status == ChatServiceStatus.error);
      expect(h.service.errorMessage, contains('缺少模型文件'));
      expect(h.service.isGenerating, isFalse);
      expect(h.service.entries.last.status, ChatEntryStatus.error);
      expect(h.service.entries.last.errorText, contains('缺少模型文件'));
      // 已同步摘除并清理旧进程。
      expect(first.stdinCloseCalled, isTrue);
      await waitUntil(() => first.hasExited);

      final retryFuture = h.service.retry();
      await waitUntil(() => h.launches.length == 2);
      final second = h.lastProcess;
      second.emit({'event': 'ready'});
      await retryFuture;
      await waitUntil(() => second.written.isNotEmpty);
      final resent = second.written.single;
      expect(resent['messages'], firstChat['messages']);
      expect(resent['id'], isNot(firstChat['id']));
      second.emit({'event': 'delta', 'id': resent['id'], 'text': '完整'});
      second.emit({'event': 'chat_done', 'id': resent['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
      expect(h.service.entries.last.content, '完整');
    });

    test('服务级 error（无 id）置错但保留进程，retry 清理错误并重发', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      expect(h.service.sendUserMessage('服务级'), isTrue);
      final chat = proc.written.single;
      proc.emit({'event': 'error', 'message': '运行时异常'});
      await waitUntil(() => h.service.status == ChatServiceStatus.error);
      expect(h.service.errorMessage, contains('运行时异常'));
      expect(h.service.entries.last.status, ChatEntryStatus.error);
      expect(h.launches, hasLength(1));

      await h.service.retry();
      expect(proc.written, hasLength(2));
      expect(proc.written.last['messages'], chat['messages']);
      expect(h.service.status, ChatServiceStatus.generating);
      proc.emit({
        'event': 'chat_done',
        'id': proc.written.last['id'] as String,
      });
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.status, ChatServiceStatus.ready);
    });

    test('空闲时收到服务级 error：retry 仅清除错误恢复就绪，不重启进程', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      proc.emit({'event': 'error', 'message': '运行时暂时不可用'});
      await waitUntil(() => h.service.status == ChatServiceStatus.error);
      expect(h.service.errorMessage, '运行时暂时不可用');
      expect(h.service.entries, isEmpty);
      expect(h.launches, hasLength(1));

      await h.service.retry();
      expect(h.service.status, ChatServiceStatus.ready);
      expect(h.service.errorMessage, isNull);
      expect(h.launches, hasLength(1));
      expect(h.service.sendUserMessage('继续'), isTrue);
      final chat = proc.written.last;
      proc.emit({'event': 'delta', 'id': chat['id'], 'text': '可用'});
      proc.emit({'event': 'chat_done', 'id': chat['id'] as String});
      await waitUntil(() => !h.service.isGenerating);
      expect(h.service.entries.last.content, '可用');
    });
  });

  group('ChatService 停机与释放', () {
    test('shutdown 先关 stdin 等进程自行退出，不误杀；可再次 start', () async {
      final h = await _createHarness();
      await _startReady(h);
      final proc = h.lastProcess;
      expect(proc.exitOnStdinClose, isTrue);

      await h.service.shutdown();
      expect(h.service.status, ChatServiceStatus.stopped);
      expect(proc.stdinCloseCalled, isTrue);
      expect(proc.stdinClosed, isTrue);
      expect(proc.killed, isFalse);
      expect(proc.hasExited, isTrue);

      await h.service.start();
      await waitUntil(() => h.launches.length == 2);
      h.lastProcess.emit({'event': 'ready'});
      await waitUntil(() => h.service.status == ChatServiceStatus.ready);
    });

    test('宽限内不退出则强杀；停机时在途气泡标记中断', () async {
      final h = await _createHarness(
        shutdownGrace: const Duration(milliseconds: 50),
      );
      await _startReady(h);
      final proc = h.lastProcess..exitOnStdinClose = false;
      expect(h.service.sendUserMessage('在途'), isTrue);

      await h.service.shutdown();
      expect(proc.stdinCloseCalled, isTrue);
      expect(proc.killed, isTrue);
      expect(h.service.status, ChatServiceStatus.stopped);
      expect(h.service.isGenerating, isFalse);
      expect(h.service.entries.last.status, ChatEntryStatus.error);
      expect(h.service.entries.last.errorText, contains('中断'));
    });

    test('dispose 摘除监听并清理进程', () async {
      final h = await _createHarness(
        shutdownGrace: const Duration(milliseconds: 30),
      );
      await _startReady(h);
      final proc = h.lastProcess..exitOnStdinClose = false;
      h.service.dispose();
      await waitUntil(() => proc.killed);
      expect(proc.stdinCloseCalled, isTrue);
      // 之后插件变化不应再影响已释放的服务。
      await h.plugins.setEnabled('demo_chat', false);
      await pumpEvents();
      expect(h.launches, hasLength(1));
    });
  });
}
