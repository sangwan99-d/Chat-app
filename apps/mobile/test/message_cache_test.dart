import 'package:chat/services/conversation_draft_store.dart';
import 'package:chat/services/message_cache.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryMessageCacheStorage implements SecureKeyValueStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read({required String key}) async => values[key];
  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }
  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

void main() {
  late MemoryMessageCacheStorage storage;
  late SecureConversationMessageCache cache;

  setUp(() {
    storage = MemoryMessageCacheStorage();
    cache = SecureConversationMessageCache(storage: storage);
  });

  test('stores and restores a conversation-scoped recent history', () async {
    final messages = [
      {'id': 'm1', 'content': 'hello'},
      {'id': 'm2', 'content': 'world'},
    ];
    await cache.save('conversation-a', messages);

    expect(await cache.read('conversation-a'), messages);
    expect(await cache.read('conversation-b'), isEmpty);
    expect(storage.values.keys, contains('chat.message-cache.conversation-a'));
  });

  test('deduplicates IDs and keeps only the newest bounded history', () async {
    final messages = List.generate(
      SecureConversationMessageCache.maximumMessages + 5,
      (index) => {'id': 'm$index', 'content': 'message $index'},
    );
    messages.add({'id': 'm125', 'content': 'updated'});
    await cache.save('conversation-a', messages);

    final restored = await cache.read('conversation-a');
    expect(restored, hasLength(SecureConversationMessageCache.maximumMessages));
    expect(restored.last['content'], 'updated');
    expect(restored.any((message) => message['id'] == 'm0'), isFalse);
  });

  test('drops malformed cache records instead of crashing message startup', () async {
    storage.values['chat.message-cache.conversation-a'] = 'not-json';
    expect(await cache.read('conversation-a'), isEmpty);
    expect(storage.values, isEmpty);
  });

  test('clears only the requested conversation cache', () async {
    await cache.save('conversation-a', [{'id': 'a'}]);
    await cache.save('conversation-b', [{'id': 'b'}]);
    await cache.clear('conversation-a');

    expect(await cache.read('conversation-a'), isEmpty);
    expect((await cache.read('conversation-b')).single['id'], 'b');
  });

  test('rejects empty conversation identifiers', () async {
    await expectLater(cache.read('  '), throwsArgumentError);
  });
}
