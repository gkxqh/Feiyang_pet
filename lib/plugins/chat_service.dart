import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'plugin_registry.dart';
import 'plugin_spec.dart';

/// 对话能力的默认系统提示词（简洁中文助手人设），可在对话页编辑。
const String defaultChatSystemPrompt =
    '你是飞扬娘，一个简洁、友好的中文桌面助手。回答尽量简短、准确、口语化；不确定时直接说明。';

/// 系统提示词长度上限（字符）。
const int maxChatSystemPromptLength = 2000;

const String _kSystemPromptKey = 'chat.systemPrompt';
const String _kHistoryKey = 'chat.history';

/// 本地持久化的对话条数上限（超出后丢弃最早的记录）。
const int maxPersistedChatEntries = 200;

/// 对话消息角色。宿主每轮把完整历史（含 system）发给插件。
enum ChatRole { system, user, assistant }

/// 发给插件的一条消息。
class ChatMessage {
  const ChatMessage({required this.role, required this.content});

  const ChatMessage.system(this.content) : role = ChatRole.system;
  const ChatMessage.user(this.content) : role = ChatRole.user;
  const ChatMessage.assistant(this.content) : role = ChatRole.assistant;

  final ChatRole role;
  final String content;

  Map<String, Object?> toJson() => {'role': role.name, 'content': content};

  @override
  String toString() => '${role.name}: $content';
}

/// 把发送给 chat 插件的历史规范化为严格 `system? / user / assistant / ... / user` 交替：
/// - 连续同角色消息合并（例如上一轮失败/出错后留下的 user 消息 + 本轮新 user 消息）；
/// - 连续重复的 user 重试内容去重合并为一条；
/// - 空内容消息丢弃，开头孤立的 assistant 丢弃；只保留开头的 system 提示。
/// 插件端（Gemma 等）的聊天模板要求角色严格交替，否则会直接渲染失败。
List<ChatMessage> normalizeAlternatingChatMessages(List<ChatMessage> messages) {
  final leadingSystem = <ChatMessage>[];
  final out = <ChatMessage>[];
  for (final message in messages) {
    final content = message.content;
    final hasContent = content.trim().isNotEmpty;
    if (message.role == ChatRole.system) {
      if (hasContent) {
        if (out.isEmpty) {
          leadingSystem.add(
            leadingSystem.isEmpty
                ? message
                : ChatMessage.system('${leadingSystem.last.content}\n\n${content.trim()}'),
          );
        }
      }
      continue;
    }
    if (!hasContent) continue;
    if (out.isEmpty && message.role == ChatRole.assistant) continue;
    if (out.isNotEmpty && out.last.role == message.role) {
      final previous = out.last;
      final merged =
          previous.content.trim() == content.trim()
          ? previous.content
          : '${previous.content.trim()}\n\n${content.trim()}';
      out[out.length - 1] = ChatMessage(role: message.role, content: merged);
    } else {
      out.add(message);
    }
  }
  return <ChatMessage>[...leadingSystem, ...out];
}

/// `chat_done.usage`（如 `{"promptTokens":12,"completionTokens":34}`）。
class ChatUsage {
  const ChatUsage({this.promptTokens, this.completionTokens});

  final int? promptTokens;
  final int? completionTokens;

  bool get isEmpty => promptTokens == null && completionTokens == null;

  static ChatUsage? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final prompt = raw['promptTokens'] ?? raw['prompt_tokens'];
    final completion = raw['completionTokens'] ?? raw['completion_tokens'];
    final usage = ChatUsage(
      promptTokens: prompt is num ? prompt.toInt() : null,
      completionTokens: completion is num ? completion.toInt() : null,
    );
    return usage.isEmpty ? null : usage;
  }
}

/// 插件 stdout 的对话协议事件（`docs/PLUGIN_PROTOCOL.md` 对话服务契约）。
sealed class ChatEvent {
  const ChatEvent();
}

class ChatReadyEvent extends ChatEvent {
  const ChatReadyEvent({this.model, this.info});

  final String? model;
  final Map<String, Object?>? info;
}

class ChatDeltaEvent extends ChatEvent {
  const ChatDeltaEvent({required this.id, required this.text});

  final String id;
  final String text;
}

class ChatDoneEvent extends ChatEvent {
  const ChatDoneEvent({required this.id, this.cancelled = false, this.usage});

  final String id;
  final bool cancelled;
  final ChatUsage? usage;
}

class ChatErrorEvent extends ChatEvent {
  const ChatErrorEvent({this.id, required this.message});

  /// 为空表示服务级错误。
  final String? id;
  final String message;
}

class ChatFatalEvent extends ChatEvent {
  const ChatFatalEvent({required this.message});

  final String message;
}

/// 解析对话服务 stdout 的单行 NDJSON 事件。
///
/// 非 JSON、非对象、未知事件或缺少关键字段的行返回 null（静默忽略，向前兼容）。
ChatEvent? parseChatEventLine(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final event = decoded['event'];
  if (event is! String) return null;
  String? nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  switch (event) {
    case 'ready':
      final infoRaw = decoded['info'];
      return ChatReadyEvent(
        model: nonEmptyString(decoded['model']),
        info: infoRaw is Map
            ? <String, Object?>{
                for (final entry in infoRaw.entries)
                  '${entry.key}': entry.value,
              }
            : null,
      );
    case 'delta':
      final id = nonEmptyString(decoded['id']);
      final text = decoded['text'];
      if (id == null || text is! String) return null;
      return ChatDeltaEvent(id: id, text: text);
    case 'chat_done':
      final id = nonEmptyString(decoded['id']);
      if (id == null) return null;
      return ChatDoneEvent(
        id: id,
        cancelled: decoded['cancelled'] == true,
        usage: ChatUsage.tryParse(decoded['usage']),
      );
    case 'error':
      return ChatErrorEvent(
        id: nonEmptyString(decoded['id']),
        message: nonEmptyString(decoded['message']) ?? '对话插件返回了错误，请稍后重试。',
      );
    case 'fatal':
      return ChatFatalEvent(
        message: nonEmptyString(decoded['message']) ?? '对话服务无法工作，请检查插件配置后重试。',
      );
    default:
      return null;
  }
}

/// 对话记录里的一条可见消息（用户或助手）。
enum ChatEntryStatus { done, streaming, cancelled, error }

class ChatEntry {
  const ChatEntry({
    required this.role,
    required this.content,
    required this.status,
    this.usage,
    this.elapsed,
    this.errorText,
  });

  /// 只会是 [ChatRole.user] 或 [ChatRole.assistant]。
  final ChatRole role;
  final String content;
  final ChatEntryStatus status;
  final ChatUsage? usage;
  final Duration? elapsed;
  final String? errorText;

  bool get isUser => role == ChatRole.user;
  bool get isAssistant => role == ChatRole.assistant;
  bool get isStreaming => status == ChatEntryStatus.streaming;
  bool get isError => status == ChatEntryStatus.error;

  ChatEntry copyWith({
    String? content,
    ChatEntryStatus? status,
    ChatUsage? usage,
    Duration? elapsed,
    String? errorText,
  }) {
    return ChatEntry(
      role: role,
      content: content ?? this.content,
      status: status ?? this.status,
      usage: usage ?? this.usage,
      elapsed: elapsed ?? this.elapsed,
      errorText: errorText ?? this.errorText,
    );
  }
}

/// 对话服务生命周期状态。
enum ChatServiceStatus {
  /// 没有已启用且可加载的 chat 插件。
  noPlugin,

  /// 用户主动停止了服务（可再次启动）。
  stopped,

  /// 进程已拉起，等待插件发 `ready`（加载模型可能较久）。
  starting,

  /// 就绪，可以发送消息。
  ready,

  /// 一轮回复生成中（含「停止中」）。
  generating,

  /// 启动失败 / 服务级错误 / fatal / 意外退出，等用户重试。
  error,
}

/// 启动对话服务所需的入口信息（便于测试断言与注入假进程）。
class ChatLaunchSpec {
  const ChatLaunchSpec({
    required this.pluginId,
    required this.executable,
    required this.entryArgs,
    required this.workingDirectory,
  });

  final String pluginId;
  final String executable;
  final List<String> entryArgs;
  final String workingDirectory;
}

/// 已启动的对话服务进程抽象；默认实现包一层 [Process]，测试可注入假进程。
abstract class ChatProcessHandle {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;

  /// 写入一行（含换行并 flush）。
  Future<void> writeLine(String line);

  /// 关闭 stdin（EOF 停机信号）。
  Future<void> closeStdin();

  /// 强杀进程（含其子进程树，如 Windows 的 taskkill /T）。
  Future<void> kill();
}

typedef ChatProcessLauncher =
    Future<ChatProcessHandle> Function(ChatLaunchSpec spec);

/// 默认启动器：不追加 `--request`，工作目录为插件目录。
Future<ChatProcessHandle> launchChatProcess(ChatLaunchSpec spec) async {
  final process = await Process.start(
    spec.executable,
    spec.entryArgs,
    workingDirectory: spec.workingDirectory,
  );
  return _IoChatProcessHandle(process);
}

class _IoChatProcessHandle implements ChatProcessHandle {
  _IoChatProcessHandle(this._process);

  final Process _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<void> writeLine(String line) async {
    _process.stdin.add(utf8.encode(line));
    await _process.stdin.flush();
  }

  @override
  Future<void> closeStdin() => _process.stdin.close();

  @override
  Future<void> kill() async {
    if (Platform.isWindows) {
      // Process.kill 只结束入口进程，插件拉起的 llama-server 等子进程会变孤儿；
      // 按 PID 结束整棵进程树（不用进程名，避免误杀同名程序）。
      try {
        await Process.run('taskkill', [
          '/PID',
          '${_process.pid}',
          '/T',
          '/F',
        ], runInShell: false).timeout(const Duration(seconds: 2));
      } catch (_) {
        // taskkill 不可用时退回只杀入口进程。
      }
    }
    try {
      await _process.exitCode.timeout(const Duration(milliseconds: 500));
      return;
    } catch (_) {
      // 仍在运行：直接结束入口进程。
    }
    try {
      _process.kill();
    } catch (_) {}
    try {
      await _process.exitCode.timeout(const Duration(milliseconds: 300));
    } catch (_) {}
  }
}

class _ChatTarget {
  const _ChatTarget(this.plugin, this.rootEntry);

  final FeiyangPlugin plugin;
  final PluginPlatformEntry rootEntry;

  String get signature {
    final entry = plugin.platformEntry!;
    return '${plugin.directory.path}|${entry.entry}|${entry.entryArgs.join('\u0000')}';
  }
}

class _PendingDispatch {
  const _PendingDispatch(this.messages, this.params);

  final List<ChatMessage> messages;
  final Map<String, Object?> params;
}

/// 对话能力宿主服务：挑选已启用且可加载的 chat 插件，启动常驻 stdio NDJSON
/// 服务，管理一轮在途的流式对话与进程生命周期。
///
/// 宿主只做协议桥接与界面状态；不内置模型、不下载运行时、不联网。
class ChatService extends ChangeNotifier {
  ChatService({
    required PluginService plugins,
    ChatProcessLauncher launcher = launchChatProcess,
    this.shutdownGrace = const Duration(seconds: 2),
    this.cancelGrace = const Duration(seconds: 2),
    this.watchdog = const Duration(seconds: 120),
    String? systemPrompt,
  }) : _plugins = plugins,
       _launcher = launcher,
       _systemPrompt = systemPrompt ?? defaultChatSystemPrompt {
    _plugins.addListener(_onPluginsChanged);
  }

  final PluginService _plugins;
  final ChatProcessLauncher _launcher;

  /// 关 stdin 后等待进程自行退出的宽限，超时强杀。
  final Duration shutdownGrace;

  /// 发出 cancel 后等待 `chat_done {cancelled:true}` 的宽限，超时视同已停止。
  final Duration cancelGrace;

  /// 单轮连续无事件超时（协议建议 120 秒）。
  final Duration watchdog;

  ChatProcessHandle? _process;
  int _generation = 0;
  bool _disposed = false;
  bool _paused = false;
  bool _ready = false;
  bool _cancelRequested = false;

  ChatServiceStatus _status = ChatServiceStatus.noPlugin;
  FeiyangPlugin? _activePlugin;
  String? _targetSignature;
  String? _model;
  Map<String, Object?>? _info;
  String? _errorMessage;
  String? _fatalMessage;
  String _stderrTail = '';

  String _systemPrompt;
  bool _prefsLoaded = false;

  final List<ChatEntry> _entries = <ChatEntry>[];
  String? _inFlightId;
  int? _currentAssistantIndex;
  DateTime? _roundStartedAt;
  int _requestSeq = 0;
  final String _idSeed = DateTime.now().microsecondsSinceEpoch.toRadixString(
    36,
  );

  List<ChatMessage>? _lastMessages;
  Map<String, Object?> _lastParams = const <String, Object?>{};
  _PendingDispatch? _pendingDispatch;

  Timer? _watchdogTimer;
  Timer? _cancelTimer;
  Future<void> _lifecycle = Future<void>.value();
  Future<void> _historyWrite = Future<void>.value();

  // ── 对外只读状态 ──

  ChatServiceStatus get status => _status;
  FeiyangPlugin? get activePlugin => _activePlugin;
  String? get activePluginName => _activePlugin?.displayName;
  String? get model => _model;

  /// `ready.info` 透传（可能为空）。
  Map<String, Object?>? get info =>
      _info == null ? null : Map<String, Object?>.unmodifiable(_info!);

  /// 当前面向用户的错误文案（error 状态或服务级错误时有值）。
  String? get errorMessage => _errorMessage;

  /// 插件 stderr 尾部，仅作诊断展示，不参与协议。
  String get stderrTail => _stderrTail.trim();

  List<ChatEntry> get entries => List<ChatEntry>.unmodifiable(_entries);

  String get systemPrompt => _systemPrompt;

  String? get inFlightRequestId => _inFlightId;
  bool get isGenerating => _inFlightId != null;
  bool get isCancelling => _inFlightId != null && _cancelRequested;
  bool get isReady => _status == ChatServiceStatus.ready && _ready;
  bool get canSend =>
      !_disposed && _status == ChatServiceStatus.ready && !isGenerating;

  /// 是否存在至少一个已启用且可加载的 chat 插件（不触发启动）。
  bool get hasChatPlugin => _findTarget() != null;

  // ── 系统提示词 ──

  /// 读取持久化的系统提示词与本地对话记录（在 `start()` 前调用；也可不调用，默认用内置提示词）。
  Future<void> load() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    var changed = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_kSystemPromptKey);
      if (stored != null && stored.trim().isNotEmpty) {
        _systemPrompt = _clampPrompt(stored);
        changed = true;
      }
      final historyRaw = prefs.getString(_kHistoryKey);
      if (historyRaw != null &&
          historyRaw.trim().isNotEmpty &&
          _entries.isEmpty) {
        final restored = _decodePersistedEntries(historyRaw);
        if (restored.isNotEmpty) {
          _entries.addAll(restored);
          changed = true;
        }
      }
    } catch (_) {
      // 读不到配置/历史时继续用默认提示词与空对话。
    }
    if (changed) _notify();
  }

  static List<ChatEntry> _decodePersistedEntries(String raw) {
    final result = <ChatEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <ChatEntry>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final roleRaw = item['role'];
        final content = item['content'];
        if (content is! String) continue;
        final ChatRole role;
        if (roleRaw == 'user') {
          role = ChatRole.user;
        } else if (roleRaw == 'assistant') {
          role = ChatRole.assistant;
        } else {
          continue;
        }
        final ChatEntryStatus status;
        switch (item['status']) {
          case 'cancelled':
            status = ChatEntryStatus.cancelled;
          case 'error':
            status = ChatEntryStatus.error;
          default:
            status = ChatEntryStatus.done;
        }
        final elapsedRaw = item['elapsedMs'];
        final errorText = item['errorText'];
        result.add(
          ChatEntry(
            role: role,
            content: content,
            status: status,
            usage: ChatUsage.tryParse(item['usage']),
            elapsed: elapsedRaw is num
                ? Duration(milliseconds: elapsedRaw.toInt())
                : null,
            errorText: errorText is String ? errorText : null,
          ),
        );
      }
    } catch (_) {
      return const <ChatEntry>[];
    }
    if (result.length > maxPersistedChatEntries) {
      return result.sublist(result.length - maxPersistedChatEntries);
    }
    return result;
  }

  /// 串行化本地历史写盘，避免异步写入乱序（如清空后立刻发送新消息）。
  void _schedulePersistHistory() {
    _historyWrite = _historyWrite.then((_) => _persistHistory());
  }

  Future<void> _persistHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final items = <Map<String, Object?>>[];
      for (final entry in _entries) {
        // 生成中的占位气泡不落盘；用户消息在发送时即可保存。
        if (entry.status == ChatEntryStatus.streaming) continue;
        items.add({
          'role': entry.role.name,
          'content': entry.content,
          'status': entry.status.name,
          if (entry.usage != null)
            'usage': {
              if (entry.usage!.promptTokens != null)
                'promptTokens': entry.usage!.promptTokens,
              if (entry.usage!.completionTokens != null)
                'completionTokens': entry.usage!.completionTokens,
            },
          if (entry.elapsed != null)
            'elapsedMs': entry.elapsed!.inMilliseconds,
          if (entry.errorText != null) 'errorText': entry.errorText,
        });
      }
      if (items.isEmpty) {
        await prefs.remove(_kHistoryKey);
        return;
      }
      final start = items.length > maxPersistedChatEntries
          ? items.length - maxPersistedChatEntries
          : 0;
      await prefs.setString(
        _kHistoryKey,
        jsonEncode(items.sublist(start)),
      );
    } catch (_) {
      // 本地持久化失败不影响当前会话使用。
    }
  }

  static String _clampPrompt(String raw) =>
      raw.length > maxChatSystemPromptLength
      ? raw.substring(0, maxChatSystemPromptLength)
      : raw;

  /// 更新系统提示词（超出 [maxChatSystemPromptLength] 截断）并持久化。
  Future<void> setSystemPrompt(String value) async {
    _systemPrompt = _clampPrompt(value);
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSystemPromptKey, _systemPrompt);
    } catch (_) {
      // 持久化失败不影响当前会话使用。
    }
  }

  Future<void> resetSystemPrompt() => setSystemPrompt(defaultChatSystemPrompt);

  /// 重新扫描插件目录（由对话页的「重新扫描插件」按钮调用）。
  Future<void> rescanPlugins() => _plugins.rescan();

  // ── 进程选择与启动 ──

  _ChatTarget? _findTarget() {
    for (final plugin in _plugins.plugins) {
      final manifest = plugin.manifest;
      if (manifest == null ||
          !plugin.isLoadable ||
          !_plugins.isEnabled(plugin.id) ||
          !manifest.hasCapability('chat') ||
          plugin.platformEntry == null) {
        continue;
      }
      return _ChatTarget(plugin, plugin.platformEntry!);
    }
    return null;
  }

  void _onPluginsChanged() {
    if (_disposed) return;
    final signature = _findTarget()?.signature;
    if (signature == null) {
      if (_targetSignature == null &&
          _process == null &&
          _status == ChatServiceStatus.noPlugin) {
        return;
      }
      unawaited(
        _serialized(() async {
          if (_disposed) return;
          final now = _findTarget();
          if (now != null) {
            if (now.signature == _targetSignature && _process != null) return;
            if (_process != null) await _startInternal(now);
            return;
          }
          await _enterNoPlugin();
        }),
      );
      return;
    }
    if (_paused || signature == _targetSignature) return;
    // 懒启动：没有在运行的对话服务时不因插件增删自动拉起进程，
    // 由用户打开「对话」Tab（ChatTab.initState 调 start()）或点击重试时再启动。
    if (_process == null && _status == ChatServiceStatus.noPlugin) return;
    unawaited(
      _serialized(() async {
        if (_disposed) return;
        final now = _findTarget();
        if (now == null) {
          await _enterNoPlugin();
          return;
        }
        if (now.signature == _targetSignature && _process != null) return;
        if (_process != null || _status != ChatServiceStatus.noPlugin) {
          await _startInternal(now);
        }
      }),
    );
  }

  Future<void> _enterNoPlugin() async {
    await _stopProcess(abortMessage: '聊天插件已停用，本轮回复已中断。');
    _targetSignature = null;
    _activePlugin = null;
    _ready = false;
    _paused = false;
    _errorMessage = null;
    _fatalMessage = null;
    _model = null;
    _info = null;
    _pendingDispatch = null;
    _setStatus(ChatServiceStatus.noPlugin);
  }

  /// 启动（或复用）当前已启用且可加载的 chat 插件服务。可重复调用。
  Future<void> start() async {
    if (_disposed) return;
    _paused = false;
    await _serialized(() async {
      if (_disposed) return;
      final target = _findTarget();
      if (target == null) {
        await _enterNoPlugin();
        return;
      }
      if (target.signature == _targetSignature && _process != null) {
        // 进程仍活着（如仅服务级 error 文案）：清掉错误并恢复就绪。
        if (_status == ChatServiceStatus.error && _ready) {
          _errorMessage = null;
          _fatalMessage = null;
          _setStatus(ChatServiceStatus.ready);
        }
        return;
      }
      await _startInternal(target);
    });
  }

  Future<void> _startInternal(_ChatTarget target) async {
    if (_process != null) {
      await _stopProcess(abortMessage: '对话服务已切换，本轮回复已中断。');
    }
    _targetSignature = target.signature;
    _activePlugin = target.plugin;
    _paused = false;
    _errorMessage = null;
    _fatalMessage = null;
    _ready = false;
    _model = null;
    _info = null;
    _stderrTail = '';
    await _launch(target);
  }

  Future<void> _launch(_ChatTarget target) async {
    final gen = ++_generation;
    _setStatus(ChatServiceStatus.starting);
    final entry = target.rootEntry;
    final spec = ChatLaunchSpec(
      pluginId: target.plugin.id,
      executable: joinPluginPath(target.plugin.directory.path, entry.entry),
      entryArgs: List<String>.unmodifiable(entry.entryArgs),
      workingDirectory: target.plugin.directory.path,
    );
    ChatProcessHandle handle;
    try {
      handle = await _launcher(spec);
    } catch (e) {
      if (gen != _generation || _disposed) return;
      _ready = false;
      _pendingDispatch = null;
      _errorMessage = '无法启动对话服务：$e';
      _setStatus(ChatServiceStatus.error);
      return;
    }
    if (gen != _generation || _disposed) {
      // 启动期间被停止/切换：清理刚拿到的进程。
      unawaited(_terminateHandle(handle));
      return;
    }
    _process = handle;
    _attachProcess(gen, handle);
  }

  void _attachProcess(int gen, ChatProcessHandle handle) {
    final stdoutDone = Completer<void>();
    void finishStdout() {
      if (!stdoutDone.isCompleted) stdoutDone.complete();
    }

    handle.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (gen != _generation || _disposed) return;
            // 防御异常/恶意插件输出超长单行导致宿主内存膨胀。
            if (line.length > 256 * 1024) return;
            final event = parseChatEventLine(line);
            if (event != null) _handleEvent(gen, event);
          },
          onError: (_) => finishStdout(),
          onDone: finishStdout,
          cancelOnError: false,
        );
    handle.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          (chunk) {
            if (gen != _generation) return;
            final next = _stderrTail + chunk;
            _stderrTail = next.length > 4000
                ? next.substring(next.length - 4000)
                : next;
          },
          onError: (_) {},
          cancelOnError: false,
        );
    unawaited(
      handle.exitCode.then(
        (code) => _onExit(gen, handle, code, stdoutDone),
        onError: (Object _) => _onExit(gen, handle, -1, stdoutDone),
      ),
    );
  }

  Future<void> _onExit(
    int gen,
    ChatProcessHandle handle,
    int code,
    Completer<void> stdoutDone,
  ) async {
    try {
      await stdoutDone.future.timeout(const Duration(milliseconds: 300));
    } catch (_) {}
    if (gen != _generation || _disposed) return;
    if (!identical(_process, handle)) return;
    _process = null;
    _ready = false;
    _cancelTimers();
    _cancelRequested = false;
    final hadInFlight = _inFlightId != null;
    _inFlightId = null;
    _pendingDispatch = null;
    if (hadInFlight) {
      _markCurrentAssistant(
        errorText: _fatalMessage ?? '对话服务已退出，本轮回复未完成。',
        status: ChatEntryStatus.error,
      );
    }
    _currentAssistantIndex = null;
    if (_fatalMessage != null) {
      _errorMessage ??= _fatalMessage;
      _setStatus(ChatServiceStatus.error);
      return;
    }
    _errorMessage = '对话服务已退出（退出码 $code），请点击重试。';
    _setStatus(ChatServiceStatus.error);
  }

  Future<void> _terminateHandle(ChatProcessHandle? handle) async {
    if (handle == null) return;
    try {
      await handle.closeStdin();
    } catch (_) {}
    try {
      await handle.exitCode.timeout(shutdownGrace);
      return;
    } on TimeoutException {
      // 宽限内未退出：强杀进程树。
    } catch (_) {
      // 已退出/无法等待：尝试强杀兜底。
    }
    try {
      await handle.kill();
    } catch (_) {}
  }

  /// 停止当前进程（关 stdin → 等待宽限 → 强杀）。会中断在途回复并使其失效。
  Future<void> _stopProcess({String? abortMessage}) async {
    final hadInFlight = _inFlightId != null;
    _cancelTimers();
    if (hadInFlight) {
      _markCurrentAssistant(
        errorText: abortMessage ?? '对话服务已停止，本轮回复已中断。',
        status: ChatEntryStatus.error,
      );
    }
    _inFlightId = null;
    _currentAssistantIndex = null;
    _cancelRequested = false;
    _ready = false;
    _generation++;
    final handle = _process;
    _process = null;
    await _terminateHandle(handle);
    _notify();
  }

  /// 手动停止服务（如启动模型加载太久）。之后可再次 [start]。
  Future<void> shutdown() async {
    _paused = true;
    await _serialized(() async {
      await _stopProcess(abortMessage: '对话服务已停止，本轮回复已中断。');
      _targetSignature = null;
      _pendingDispatch = null;
      _ready = false;
      if (_disposed) return;
      _setStatus(ChatServiceStatus.stopped);
    });
  }

  /// 重启服务（先停旧进程再拉起当前选中的 chat 插件）。
  Future<void> restart() async {
    if (_disposed) return;
    _paused = false;
    await _serialized(() async {
      if (_disposed) return;
      await _stopProcess(abortMessage: '对话服务已重启，本轮回复已中断。');
      _errorMessage = null;
      _fatalMessage = null;
      _pendingDispatch = null;
      _ready = false;
      _model = null;
      _info = null;
      _stderrTail = '';
      final target = _findTarget();
      if (target == null) {
        await _enterNoPlugin();
        return;
      }
      await _startInternal(target);
    });
  }

  // ── 协议事件 ──

  void _handleEvent(int gen, ChatEvent event) {
    if (gen != _generation || _disposed) return;
    switch (event) {
      case ChatReadyEvent():
        _ready = true;
        _errorMessage = null;
        _fatalMessage = null;
        _model = event.model ?? _model;
        _info = event.info ?? _info;
        final pending = _pendingDispatch;
        if (pending != null && _inFlightId == null) {
          _pendingDispatch = null;
          _status = ChatServiceStatus.ready;
          if (!_dispatch(pending.messages, pending.params)) {
            _setStatus(ChatServiceStatus.ready);
          }
        } else {
          _setStatus(
            _inFlightId != null
                ? ChatServiceStatus.generating
                : ChatServiceStatus.ready,
          );
        }
      case ChatDeltaEvent():
        if (event.id != _inFlightId || event.text.isEmpty) return;
        final index = _currentAssistantIndex;
        if (index == null || index >= _entries.length) return;
        _armWatchdog(gen);
        _entries[index] = _entries[index].copyWith(
          content: _entries[index].content + event.text,
        );
        _notify();
      case ChatDoneEvent():
        if (event.id != _inFlightId) return;
        _finishInFlight(cancelled: event.cancelled, usage: event.usage);
      case ChatErrorEvent():
        final id = event.id;
        if (id == null) {
          // 服务级错误：本轮（若有）失败，状态置错但保留进程供重试。
          _errorMessage = event.message;
          if (_inFlightId != null) {
            _finishInFlightWithError(
              event.message,
              statusAfter: ChatServiceStatus.error,
            );
          } else {
            _setStatus(ChatServiceStatus.error);
          }
          return;
        }
        if (id != _inFlightId) return;
        _finishInFlightWithError(event.message);
      case ChatFatalEvent():
        _fatalMessage = event.message;
        _errorMessage = event.message;
        final hadInFlight = _inFlightId != null;
        if (hadInFlight) {
          // 先更新气泡，再同步摘除进程（generation 前进使旧进程事件失效）。
          _cancelTimers();
          _markCurrentAssistant(
            errorText: event.message,
            status: ChatEntryStatus.error,
          );
          _inFlightId = null;
          _currentAssistantIndex = null;
          _cancelRequested = false;
        }
        _ready = false;
        _pendingDispatch = null;
        _status = ChatServiceStatus.error;
        final handle = _detachProcess();
        _notify();
        unawaited(_terminateHandle(handle));
    }
  }

  /// 同步摘除当前进程并让所有旧事件失效；返回待清理的句柄。
  ChatProcessHandle? _detachProcess() {
    _generation++;
    _cancelTimers();
    final handle = _process;
    _process = null;
    _ready = false;
    _cancelRequested = false;
    return handle;
  }

  void _markCurrentAssistant({
    required String errorText,
    required ChatEntryStatus status,
  }) {
    final index = _currentAssistantIndex;
    if (index == null || index >= _entries.length) return;
    final entry = _entries[index];
    final started = _roundStartedAt;
    _entries[index] = entry.copyWith(
      status: status,
      errorText: errorText,
      elapsed: started == null ? null : DateTime.now().difference(started),
    );
    _schedulePersistHistory();
  }

  void _finishInFlightWithError(
    String message, {
    ChatServiceStatus? statusAfter,
  }) {
    _cancelTimers();
    _markCurrentAssistant(errorText: message, status: ChatEntryStatus.error);
    _inFlightId = null;
    _currentAssistantIndex = null;
    _cancelRequested = false;
    final alive = _process != null && _ready;
    _status =
        statusAfter ??
        (alive ? ChatServiceStatus.ready : ChatServiceStatus.error);
    if (_status == ChatServiceStatus.error) _errorMessage = message;
    _schedulePersistHistory();
    _notify();
  }

  void _finishInFlight({required bool cancelled, ChatUsage? usage}) {
    _cancelTimers();
    final index = _currentAssistantIndex;
    final started = _roundStartedAt;
    if (index != null && index < _entries.length) {
      final entry = _entries[index];
      _entries[index] = entry.copyWith(
        status: cancelled ? ChatEntryStatus.cancelled : ChatEntryStatus.done,
        usage: usage ?? entry.usage,
        elapsed: started == null ? null : DateTime.now().difference(started),
      );
    }
    _currentAssistantIndex = null;
    _inFlightId = null;
    _roundStartedAt = null;
    _cancelRequested = false;
    if (_status != ChatServiceStatus.error) {
      _status = _process != null && _ready
          ? ChatServiceStatus.ready
          : ChatServiceStatus.error;
    }
    _schedulePersistHistory();
    _notify();
  }

  // ── 发送 / 取消 / 重试 ──

  String _nextRequestId() => 'chat-$_idSeed-${++_requestSeq}';

  bool _dispatch(List<ChatMessage> messages, Map<String, Object?> params) {
    final handle = _process;
    if (_disposed || _inFlightId != null || handle == null || !_ready) {
      return false;
    }
    final normalized = normalizeAlternatingChatMessages(messages);
    final id = _nextRequestId();
    _lastMessages = List<ChatMessage>.unmodifiable(normalized);
    _lastParams = Map<String, Object?>.unmodifiable(params);
    _inFlightId = id;
    _cancelRequested = false;
    _roundStartedAt = DateTime.now();
    _entries.add(
      const ChatEntry(
        role: ChatRole.assistant,
        content: '',
        status: ChatEntryStatus.streaming,
      ),
    );
    _currentAssistantIndex = _entries.length - 1;
    _errorMessage = null;
    _status = ChatServiceStatus.generating;
    _armWatchdog(_generation);
    _schedulePersistHistory();
    _notify();
    final payload = <String, Object?>{
      'event': 'chat',
      'id': id,
      'messages': [for (final message in normalized) message.toJson()],
      if (params.isNotEmpty) 'params': params,
    };
    final gen = _generation;
    unawaited(
      _writePayload(handle, payload).then((ok) {
        if (!ok && gen == _generation && _inFlightId == id) {
          _finishInFlightWithError(
            '发送消息失败，对话服务可能已退出。',
            statusAfter: _process != null && _ready
                ? ChatServiceStatus.ready
                : ChatServiceStatus.error,
          );
        }
      }),
    );
    return true;
  }

  /// 低层协议 API：发送一轮对话（`messages` 必须是含 system 的完整历史）。
  ///
  /// 仅在服务就绪且无在途轮次时接受；返回是否已发送。
  Future<bool> sendChat(
    List<ChatMessage> messages, {
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    if (messages.isEmpty) return false;
    if (_status != ChatServiceStatus.ready || _inFlightId != null) return false;
    return _dispatch(messages, params);
  }

  /// 高层 API：把 [text] 作为用户消息追加到内存对话记录，并带上完整历史
  /// （系统提示词 + 之前成功的用户/助手消息 + 本条）发送一轮。
  bool sendUserMessage(
    String text, {
    Map<String, Object?> params = const <String, Object?>{},
  }) {
    final content = text.trim();
    if (content.isEmpty ||
        _status != ChatServiceStatus.ready ||
        _inFlightId != null ||
        _process == null ||
        !_ready) {
      return false;
    }
    final messages = <ChatMessage>[
      if (_systemPrompt.trim().isNotEmpty)
        ChatMessage.system(_systemPrompt.trim()),
      for (final entry in _entries)
        if (entry.isUser && entry.content.isNotEmpty)
          ChatMessage.user(entry.content)
        else if (entry.isAssistant &&
            entry.content.isNotEmpty &&
            (entry.status == ChatEntryStatus.done ||
                entry.status == ChatEntryStatus.cancelled))
          ChatMessage.assistant(entry.content),
      ChatMessage.user(content),
    ];
    _entries.add(
      ChatEntry(
        role: ChatRole.user,
        content: content,
        status: ChatEntryStatus.done,
      ),
    );
    final accepted = _dispatch(messages, params);
    if (!accepted) _entries.removeLast();
    return accepted;
  }

  /// 请求停止当前轮。插件 2 秒（[cancelGrace]）内未回 `chat_done` 则视同已停止，
  /// 之后迟到的 `delta` 按 id 忽略；进程继续可用。
  void cancel() {
    final id = _inFlightId;
    if (id == null || _cancelRequested || _disposed) return;
    final handle = _process;
    final gen = _generation;
    _cancelRequested = true;
    _notify();
    if (handle != null) {
      unawaited(_writePayload(handle, {'event': 'cancel', 'id': id}));
    }
    _cancelTimer?.cancel();
    _cancelTimer = Timer(cancelGrace, () {
      if (_disposed || gen != _generation || _inFlightId != id) return;
      if (!_cancelRequested) return;
      _finishInFlight(cancelled: true);
    });
  }

  /// 重试上一轮（去掉末尾失败气泡并按原历史重发）；若进程已退出/致命错误则
  /// 重新拉起服务，就绪后自动发送。
  Future<bool> retryLast() async {
    if (_disposed || _inFlightId != null) return false;
    final messages = _lastMessages;
    final params = _lastParams;
    if (messages == null) {
      await start();
      return false;
    }
    if (_entries.isNotEmpty &&
        _entries.last.isAssistant &&
        _entries.last.isError) {
      _entries.removeLast();
      _currentAssistantIndex = null;
      _schedulePersistHistory();
    }
    _errorMessage = null;
    _fatalMessage = null;
    if (_process != null && _ready) {
      if (_status == ChatServiceStatus.error) {
        _status = ChatServiceStatus.ready;
      }
      return _dispatch(messages, params);
    }
    _pendingDispatch = _PendingDispatch(messages, params);
    if (_process != null && _status == ChatServiceStatus.starting) {
      _notify();
      return true;
    }
    _paused = false;
    await start();
    return true;
  }

  /// 用户点击「重试」：有失败轮次时重发；仅启动失败/停止时重新拉起服务。
  Future<void> retry() async {
    if (_disposed || _inFlightId != null) return;
    final lastIsError =
        _entries.isNotEmpty &&
        _entries.last.isAssistant &&
        _entries.last.isError;
    if (lastIsError && _lastMessages != null) {
      await retryLast();
      return;
    }
    if (_status == ChatServiceStatus.error && _process != null && _ready) {
      _errorMessage = null;
      _fatalMessage = null;
      _setStatus(ChatServiceStatus.ready);
      return;
    }
    await start();
  }

  /// 清空本地对话记录（生成中不允许清空）。
  bool clearConversation() {
    if (_inFlightId != null) return false;
    _entries.clear();
    _currentAssistantIndex = null;
    _lastMessages = null;
    _lastParams = const <String, Object?>{};
    _pendingDispatch = null;
    _schedulePersistHistory();
    _notify();
    return true;
  }

  // ── 看门狗与写入 ──

  void _cancelTimers() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _cancelTimer?.cancel();
    _cancelTimer = null;
  }

  void _armWatchdog(int gen) {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer(watchdog, () {
      if (_disposed || gen != _generation) return;
      final id = _inFlightId;
      if (id == null) return;
      final handle = _process;
      if (handle != null) {
        unawaited(_writePayload(handle, {'event': 'cancel', 'id': id}));
      }
      _cancelTimers();
      _markCurrentAssistant(
        errorText: '回复超时（${watchdog.inSeconds} 秒无响应），已停止本轮，可点击重试。',
        status: ChatEntryStatus.error,
      );
      _inFlightId = null;
      _currentAssistantIndex = null;
      _cancelRequested = false;
      _errorMessage = null;
      _status = _process != null && _ready
          ? ChatServiceStatus.ready
          : ChatServiceStatus.error;
      _notify();
    });
  }

  Future<bool> _writePayload(
    ChatProcessHandle handle,
    Map<String, Object?> payload,
  ) async {
    try {
      await handle.writeLine('${jsonEncode(payload)}\n');
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── 调度与释放 ──

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _lifecycle = _lifecycle.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  void _setStatus(ChatServiceStatus status) {
    _status = status;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _plugins.removeListener(_onPluginsChanged);
    _cancelTimers();
    final handle = _detachProcess();
    _inFlightId = null;
    _currentAssistantIndex = null;
    _pendingDispatch = null;
    if (handle != null) unawaited(_terminateHandle(handle));
    super.dispose();
  }
}
