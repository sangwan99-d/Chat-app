import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'conversation_draft_store.dart';

class _MessageCacheStorage implements SecureKeyValueStore {
  _MessageCacheStorage() : _storage = const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read({required String key}) => _storage.read(key: key);
  @override
  Future<void> write({required String key, required String value}) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}

/// Encrypted-at-rest, device-local cache of the most recent conversation messages.
/// Message bodies remain in platform secure storage and are never uploaded by this cache.
class SecureConversationMessageCache {
  SecureConversationMessageCache({SecureKeyValueStore? storage})
      : _storage = storage ??
            _MessageCacheStorage();

  final SecureKeyValueStore _storage;
  static const int maximumMessages = 120;
  static const int maximumEncodedBytes = 1024 * 1024;

  String _key(String conversationId) {
    if (conversationId.trim().isEmpty) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    return 'chat.message-cache.$conversationId';
  }

  Future<List<Map<String, dynamic>>> read(String conversationId) async {
    final key = _key(conversationId);
    final raw = await _storage.read(key: key);
    if (raw == null) return const [];
    try {
      if (utf8.encode(raw).length > maximumEncodedBytes) {
        await _storage.delete(key: key);
        return const [];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> || decoded['version'] != 1 ||
          decoded['messages'] is! List) {
        throw const FormatException('Invalid message cache.');
      }
      final messages = (decoded['messages'] as List)
          .whereType<Map>()
          .map((message) => Map<String, dynamic>.from(message))
          .where((message) => message['id'] is String &&
              (message['id'] as String).isNotEmpty)
          .toList();
      return messages.length > maximumMessages
          ? messages.sublist(messages.length - maximumMessages)
          : messages;
    } catch (_) {
      await _storage.delete(key: key);
      return const [];
    }
  }

  Future<void> save(
    String conversationId,
    List<Map<String, dynamic>> messages,
  ) async {
    final key = _key(conversationId);
    final byId = <String, Map<String, dynamic>>{};
    for (final message in messages) {
      final id = message['id'];
      if (id is String && id.isNotEmpty) {
        byId[id] = Map<String, dynamic>.from(message);
      }
    }
    var recent = byId.values.toList();
    if (recent.length > maximumMessages) {
      recent = recent.sublist(recent.length - maximumMessages);
    }
    // Secure storage values have platform-specific limits. Trim oldest cached
    // messages until the serialized record fits the conservative 1 MiB cap.
    while (recent.isNotEmpty) {
      final encoded = jsonEncode({'version': 1, 'messages': recent});
      if (utf8.encode(encoded).length <= maximumEncodedBytes) {
        await _storage.write(key: key, value: encoded);
        return;
      }
      recent = recent.sublist(1);
    }
    await _storage.delete(key: key);
  }

  Future<void> clear(String conversationId) =>
      _storage.delete(key: _key(conversationId));
}
