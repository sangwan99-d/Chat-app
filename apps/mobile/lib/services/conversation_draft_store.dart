import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SecureKeyValueStore {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String value});
  Future<void> delete({required String key});
}

class _PlatformSecureKeyValueStore implements SecureKeyValueStore {
  _PlatformSecureKeyValueStore(this.storage);
  final FlutterSecureStorage storage;

  @override
  Future<String?> read({required String key}) => storage.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      storage.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => storage.delete(key: key);
}

abstract interface class ConversationDraftStore {
  Future<String?> read(String conversationId);
  Future<void> save(String conversationId, String text);
  Future<void> clear(String conversationId);
}

/// Stores unsent draft text only in the platform secure-storage facility.
/// Drafts are local to one app installation and are never uploaded to the API.
class SecureConversationDraftStore implements ConversationDraftStore {
  SecureConversationDraftStore({SecureKeyValueStore? storage})
      : _storage = storage ??
            _PlatformSecureKeyValueStore(const FlutterSecureStorage());

  final SecureKeyValueStore _storage;
  static const int maximumDraftLength = 4000;

  String _key(String conversationId) {
    if (conversationId.trim().isEmpty) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    return 'chat.draft.$conversationId';
  }

  @override
  Future<String?> read(String conversationId) =>
      _storage.read(key: _key(conversationId));

  @override
  Future<void> save(String conversationId, String text) async {
    if (text.length > maximumDraftLength) {
      throw ArgumentError.value(text.length, 'text', 'Draft is too long.');
    }
    final key = _key(conversationId);
    if (text.trim().isEmpty) {
      await _storage.delete(key: key);
      return;
    }
    await _storage.write(key: key, value: text);
  }

  @override
  Future<void> clear(String conversationId) =>
      _storage.delete(key: _key(conversationId));
}


/// A securely persisted text message awaiting server acknowledgement.
class PendingTextMessageRecord {
  const PendingTextMessageRecord({
    required this.id,
    required this.content,
    this.replyToMessageId,
  });
  final String id;
  final String content;
  final String? replyToMessageId;

  Map<String, dynamic> toJson() => {
    'id': id,
    'content': base64UrlEncode(utf8.encode(content)),
    'fingerprint': _recordFingerprint(content, replyToMessageId),
    'replyToMessageId': replyToMessageId,
  };

  static String _recordFingerprint(String content, String? replyToMessageId) =>
      sha256.convert(utf8.encode(jsonEncode({
        'content': content,
        'replyToMessageId': replyToMessageId,
      }))).toString();
}

/// Secure, ordered, multi-message outbox. Version 3 stores a bounded queue;
/// version 2 and the original single-record format are migrated on read.
class SecurePendingMessageStore {
  SecurePendingMessageStore({SecureKeyValueStore? storage})
      : _storage = storage ??
            _PlatformSecureKeyValueStore(const FlutterSecureStorage());

  final SecureKeyValueStore _storage;
  static final Map<String, Future<void>> _operations = {};
  static const int maximumQueuedMessages = 100;

  Future<T> _serialized<T>(String key, Future<T> Function() operation) async {
    final previous = _operations[key] ?? Future<void>.value();
    final release = Completer<void>();
    _operations[key] = release.future;
    await previous;
    try {
      return await operation();
    } finally {
      release.complete();
      if (identical(_operations[key], release.future)) {
        _operations.remove(key);
      }
    }
  }

  String _key(String conversationId) {
    if (conversationId.trim().isEmpty) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    return 'chat.pending-message.$conversationId';
  }

  String _fingerprint(String content, String? replyToMessageId) =>
      PendingTextMessageRecord._recordFingerprint(content, replyToMessageId);

  String _newId() => base64UrlEncode(
    List<int>.generate(24, (_) => Random.secure().nextInt(256)),
  ).replaceAll('=', '');

  Future<List<PendingTextMessageRecord>> _readQueue(String key) async {
    final raw = await _storage.read(key: key);
    if (raw == null) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['version'] == 3 &&
          decoded['messages'] is List) {
        final records = <PendingTextMessageRecord>[];
        for (final item in decoded['messages'] as List) {
          final record = _decodeRecord(item);
          if (record == null) throw const FormatException('Invalid queued message.');
          records.add(record);
        }
        if (records.length > maximumQueuedMessages) {
          throw const FormatException('Pending queue limit exceeded.');
        }
        return records;
      }
      // Migrate v2 and legacy single-message records without changing IDs.
      if (decoded is Map<String, dynamic>) {
        final record = _decodeLegacyRecord(decoded);
        if (record != null) {
          await _writeQueue(key, [record]);
          return [record];
        }
      }
    } catch (_) {
      await _storage.delete(key: key);
    }
    return [];
  }

  PendingTextMessageRecord? _decodeRecord(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final id = value['id'];
    final encoded = value['content'];
    final replyTo = value['replyToMessageId'];
    final fingerprint = value['fingerprint'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id) ||
        encoded is! String ||
        (replyTo != null && (replyTo is! String || replyTo.length > 128)) ||
        fingerprint is! String) return null;
    try {
      final content = utf8.decode(base64Url.decode(encoded));
      if (content.isEmpty || content.length > 4000 ||
          _fingerprint(content, replyTo as String?) != fingerprint) return null;
      return PendingTextMessageRecord(
        id: id, content: content, replyToMessageId: replyTo as String?,
      );
    } catch (_) {
      return null;
    }
  }

  PendingTextMessageRecord? _decodeLegacyRecord(Map<String, dynamic> record) {
    final id = record['id'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id)) {
      return null;
    }
    try {
      if (record['version'] == 2) return _decodeRecord(record);
      if (record['version'] == null && record['payload'] is String) {
        final content = utf8.decode(base64Url.decode(record['payload'] as String));
        if (content.isEmpty || content.length > 4000) return null;
        return PendingTextMessageRecord(id: id, content: content);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _writeQueue(
    String key, List<PendingTextMessageRecord> records,
  ) => _storage.write(key: key, value: jsonEncode({
    'version': 3,
    'messages': records.map((record) => record.toJson()).toList(),
  }));

  /// Adds a new logical send with its own idempotency identity.
  Future<String> enqueue(
    String conversationId,
    String payload, {
    String? replyToMessageId,
  }) async {
    if (payload.isEmpty || payload.length > 4000) {
      throw ArgumentError.value(payload.length, 'payload');
    }
    if (replyToMessageId != null && replyToMessageId.length > 128) {
      throw ArgumentError.value(replyToMessageId, 'replyToMessageId');
    }
    final key = _key(conversationId);
    return _serialized(key, () async {
      final records = await _readQueue(key);
      if (records.length >= maximumQueuedMessages) {
        throw StateError('Your offline message queue is full. Send or remove pending messages first.');
      }
      final id = _newId();
      records.add(PendingTextMessageRecord(
        id: id, content: payload, replyToMessageId: replyToMessageId,
      ));
      await _writeQueue(key, records);
      return id;
    });
  }

  /// Compatibility helper: reuses an existing identity for an identical retry.
  Future<String> getOrCreate(
    String conversationId,
    String payload, {
    String? replyToMessageId,
  }) async {
    if (payload.isEmpty || payload.length > 4000) {
      throw ArgumentError.value(payload.length, 'payload');
    }
    final key = _key(conversationId);
    return _serialized(key, () async {
      final records = await _readQueue(key);
      final fingerprint = _fingerprint(payload, replyToMessageId);
      for (final record in records) {
        if (_fingerprint(record.content, record.replyToMessageId) == fingerprint) {
          return record.id;
        }
      }
      if (records.isNotEmpty) {
        throw StateError('A previous message is still awaiting server confirmation. Retry queued messages before reusing this send identity.');
      }
      final id = _newId();
      records.add(PendingTextMessageRecord(
        id: id, content: payload, replyToMessageId: replyToMessageId,
      ));
      await _writeQueue(key, records);
      return id;
    });
  }

  Future<List<PendingTextMessageRecord>> readPendingMessages(
    String conversationId,
  ) {
    final key = _key(conversationId);
    return _serialized(key, () async => List.unmodifiable(await _readQueue(key)));
  }

  Future<PendingTextMessageRecord?> readPending(String conversationId) async {
    final records = await readPendingMessages(conversationId);
    return records.isEmpty ? null : records.first;
  }

  /// Removes only the acknowledged record; all later queue entries are retained.
  Future<void> clear(String conversationId, {String? expectedId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedId == null) {
        await _storage.delete(key: key);
        return;
      }
      final records = await _readQueue(key);
      final remaining = records.where((record) => record.id != expectedId).toList();
      if (remaining.length == records.length) return;
      if (remaining.isEmpty) {
        await _storage.delete(key: key);
      } else {
        await _writeQueue(key, remaining);
      }
    });
  }
}

class PendingAttachmentRecord {
  const PendingAttachmentRecord({required this.clientMessageId, required this.fileName,
    required this.sizeBytes, required this.sha256, required this.caption,
    required this.submissionStarted, required this.uploaded, this.attachmentId,
    this.completedParts = const []});
  final String clientMessageId, fileName, sha256, caption;
  final int sizeBytes;
  final bool submissionStarted, uploaded;
  final String? attachmentId;
  final List<int> completedParts;

  Map<String, dynamic> toJson() => {
    'version': 2, 'clientMessageId': clientMessageId, 'fileName': fileName,
    'sizeBytes': sizeBytes, 'sha256': sha256, 'caption': caption,
    'submissionStarted': submissionStarted, 'uploaded': uploaded,
    'attachmentId': attachmentId, 'completedParts': completedParts,
  };

  static PendingAttachmentRecord? fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        (value['version'] != 1 && value['version'] != 2)) return null;
    final id = value['clientMessageId'], name = value['fileName'];
    final size = value['sizeBytes'], hash = value['sha256'];
    final caption = value['caption'], started = value['submissionStarted'];
    final uploaded = value['uploaded'], attachmentId = value['attachmentId'];
    final rawParts = value['completedParts'] ?? const <dynamic>[];
    final validParts = rawParts is List &&
        rawParts.every((part) => part is int && part >= 1 && part <= 10000);
    final validAttachmentId = attachmentId == null ||
        (attachmentId is String &&
            RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$')
                .hasMatch(attachmentId));
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id) ||
        name is! String || name.isEmpty || name.length > 255 ||
        size is! int || size < 1 || size > 500 * 1024 * 1024 ||
        hash is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        caption is! String || caption.length > 3500 ||
        started is! bool || uploaded is! bool || !validParts ||
        !validAttachmentId || (uploaded && attachmentId is! String)) {
      return null;
    }
    return PendingAttachmentRecord(
      clientMessageId: id,
      fileName: name,
      sizeBytes: size,
      sha256: hash,
      caption: caption,
      submissionStarted: started,
      uploaded: uploaded,
      attachmentId: attachmentId as String?,
      completedParts: List<int>.unmodifiable(rawParts.cast<int>()),
    );
  }
}

/// Persists metadata only; never file bytes, local paths, signed URLs, or keys.
class SecurePendingAttachmentStore {
  SecurePendingAttachmentStore({SecureKeyValueStore? storage})
      : _storage = storage ?? _PlatformSecureKeyValueStore(const FlutterSecureStorage());
  final SecureKeyValueStore _storage;
  static final Map<String, Future<void>> _operations = {};

  String _key(String id) {
    if (id.trim().isEmpty) throw ArgumentError.value(id, 'conversationId');
    return 'chat.pending-attachment.$id';
  }

  Future<T> _serialized<T>(String key, Future<T> Function() action) async {
    final previous = _operations[key] ?? Future<void>.value();
    final release = Completer<void>();
    _operations[key] = release.future;
    await previous;
    try { return await action(); }
    finally {
      release.complete();
      if (identical(_operations[key], release.future)) _operations.remove(key);
    }
  }

  Future<PendingAttachmentRecord?> read(String conversationId) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      final raw = await _storage.read(key: key);
      if (raw == null) return null;
      try {
        final record = PendingAttachmentRecord.fromJson(jsonDecode(raw));
        if (record != null) return record;
      } catch (_) {}
      await _storage.delete(key: key);
      return null;
    });
  }

  Future<void> save(String conversationId, PendingAttachmentRecord record) {
    final key = _key(conversationId);
    return _serialized(key, () => _storage.write(key: key, value: jsonEncode(record.toJson())));
  }

  Future<void> clear(String conversationId, {String? expectedClientMessageId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedClientMessageId != null) {
        final raw = await _storage.read(key: key);
        if (raw == null) return;
        try {
          final current = PendingAttachmentRecord.fromJson(jsonDecode(raw));
          if (current?.clientMessageId != expectedClientMessageId) return;
        } catch (_) {}
      }
      await _storage.delete(key: key);
    });
  }
}
