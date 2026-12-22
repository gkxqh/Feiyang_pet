import 'package:feiyang_pet/plugins/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('连续相同 user 重试消息合并去重，并保留开头 system', () {
    final out = normalizeAlternatingChatMessages([
      const ChatMessage.system('系统提示'),
      const ChatMessage.user('今天天气怎么样'),
      const ChatMessage.user('今天天气怎么样'),
    ]);
    expect(out.map((m) => m.role).toList(), [ChatRole.system, ChatRole.user]);
    expect(out.first.content, '系统提示');
    expect(out.last.content, '今天天气怎么样');
  });

  test('连续不同 user 用空行合并，丢弃空 assistant 与开头孤立 assistant', () {
    final out = normalizeAlternatingChatMessages([
      const ChatMessage.assistant('孤立回答'),
      const ChatMessage.user('失败的问题'),
      const ChatMessage.assistant('   '),
      const ChatMessage.user('新问题'),
      const ChatMessage.assistant('正常回答'),
      const ChatMessage.user('最后一问'),
    ]);
    expect(out.map((m) => m.role).toList(), [
      ChatRole.user,
      ChatRole.assistant,
      ChatRole.user,
    ]);
    expect(out.first.content, '失败的问题\n\n新问题');
    expect(out[1].content, '正常回答');
    expect(out.last.content, '最后一问');
  });

  test('正常交替历史保持不变', () {
    final input = [
      const ChatMessage.system('系统提示'),
      const ChatMessage.user('你好'),
      const ChatMessage.assistant('你好呀'),
      const ChatMessage.user('再见'),
    ];
    final out = normalizeAlternatingChatMessages(input);
    expect(out.map((m) => m.role).toList(), [
      ChatRole.system,
      ChatRole.user,
      ChatRole.assistant,
      ChatRole.user,
    ]);
    expect(out.map((m) => m.content).toList(), ['系统提示', '你好', '你好呀', '再见']);
  });
}
