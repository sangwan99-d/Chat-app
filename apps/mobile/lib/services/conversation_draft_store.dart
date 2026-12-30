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
}

/// Persists retry identity and payload in platform secure storage before send.
/// The payload is retained only until the server acknowledges the idempotent send.
class SecurePendingMessageStore {
  SecurePendingMessageStore({SecureKeyValueStore? storage})
      : _storage = storage ??
            _PlatformSecureKeyValueStore(const FlutterSecureStorage());

  final SecureKeyValueStore _storage;
  static final Map<String, Future<void>> _operations = {};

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
      sha256.convert(utf8.encode(jsonEncode({
        'content': content,
        'replyToMessageId': replyToMessageId,
      }))).toString();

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
      final fingerprint = _fingerprint(payload, replyToMessageId);
      final existing = await _storage.read(key: key);
      if (existing != null) {
        String? existingId;
        var samePayload = false;
        try {
          final record = jsonDecode(existing) as Map<String, dynamic>;
          final id = record['id'];
          if (id is String && RegExp(r'^[A-Za-z0-9_-]{8,64}
      final random = Random.secure();
      final id = base64UrlEncode(
        List<int>.generate(24, (_) => random.nextInt(256)),
      ).replaceAll('=', '');
      await _storage.write(key: key, value: jsonEncode({
        'version': 2,
        'id': id,
        'fingerprint': fingerprint,
        'content': base64UrlEncode(utf8.encode(payload)),
        'replyToMessageId': replyToMessageId,
      }));
      return id;
    });
  }

  Future<PendingTextMessageRecord?> readPending(String conversationId) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      final raw = await _storage.read(key: key);
      if (raw == null) return null;
      try {
        final record = jsonDecode(raw) as Map<String, dynamic>;
        final id = record['id'];
        if (id is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{8,64}
    });
  }

  Future<void> clear(String conversationId, {String? expectedId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedId != null) {
        final existing = await _storage.read(key: key);
        if (existing == null) return;
        try {
          final record = jsonDecode(existing) as Map<String, dynamic>;
          if (record['id'] != expectedId) return;
        } catch (_) {
          // A corrupt record can be cleared because it cannot be retried safely.
        }
      }
      await _storage.delete(key: key);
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
).hasMatch(id)) {
          throw const FormatException('Invalid pending message ID.');
        }
        if (record['version'] == null && record['payload'] is String) {
          // Restore records written by the previous app version, then upgrade
          // them without changing the idempotency key.
          final legacyContent = utf8.decode(base64Url.decode(record['payload'] as String));
          if (legacyContent.isEmpty || legacyContent.length > 4000) {
            throw const FormatException('Invalid legacy pending message.');
          }
          await _storage.write(key: key, value: jsonEncode({
            'version': 2,
            'id': id,
            'fingerprint': _fingerprint(legacyContent, null),
            'content': base64UrlEncode(utf8.encode(legacyContent)),
            'replyToMessageId': null,
          }));
          return PendingTextMessageRecord(id: id, content: legacyContent);
        }
        if (record['version'] != 2) {
          throw const FormatException('Unsupported pending message version.');
        }
        final encoded = record['content'];
        final replyTo = record['replyToMessageId'];
        final fingerprint = record['fingerprint'];
        if (encoded is! String ||
            (replyTo != null && (replyTo is! String || replyTo.length > 128)) ||
            fingerprint is! String) {
          throw const FormatException('Invalid pending message metadata.');
        }
        final content = utf8.decode(base64Url.decode(encoded));
        if (content.isEmpty || content.length > 4000 ||
            _fingerprint(content, replyTo as String?) != fingerprint) {
          throw const FormatException('Pending message integrity check failed.');
        }
        return PendingTextMessageRecord(
          id: id,
          content: content,
          replyToMessageId: replyTo as String?,
        );
      } catch (_) {
        // Invalid records are not safe to retry.
        await _storage.delete(key: key);
        return null;
      }
    });
  }

  Future<void> clear(String conversationId, {String? expectedId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedId != null) {
        final existing = await _storage.read(key: key);
        if (existing == null) return;
        try {
          final record = jsonDecode(existing) as Map<String, dynamic>;
          if (record['id'] != expectedId) return;
        } catch (_) {
          // A corrupt record can be cleared because it cannot be retried safely.
        }
      }
      await _storage.delete(key: key);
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
).hasMatch(id)) {
            existingId = id;
            samePayload = record['version'] == 2 &&
                record['fingerprint'] == fingerprint;
            // Migrate the old record format safely. Its payload was base64url
            // encoded text, not a cryptographic digest.
            if (record['version'] == null && record['payload'] is String) {
              final legacy = utf8.decode(base64Url.decode(record['payload'] as String));
              samePayload = legacy == payload && replyToMessageId == null;
            }
          }
        } catch (_) {
          // Replace corrupt retry metadata; it cannot be safely delivered.
        }
        if (existingId != null && !samePayload) {
          throw StateError(
            'A previous message is still awaiting server confirmation. '
            'Reconnect to send it before replacing its text.',
          );
        }
        if (existingId != null && samePayload) {
          await _storage.write(key: key, value: jsonEncode({
            'version': 2,
            'id': existingId,
            'fingerprint': fingerprint,
            'content': base64UrlEncode(utf8.encode(payload)),
            'replyToMessageId': replyToMessageId,
          }));
          return existingId;
        }
      }
      final random = Random.secure();
      final id = base64UrlEncode(
        List<int>.generate(24, (_) => random.nextInt(256)),
      ).replaceAll('=', '');
      await _storage.write(key: key, value: jsonEncode({
        'version': 2,
        'id': id,
        'fingerprint': fingerprint,
        'content': base64UrlEncode(utf8.encode(payload)),
        'replyToMessageId': replyToMessageId,
      }));
      return id;
    });
  }

  Future<PendingTextMessageRecord?> readPending(String conversationId) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      final raw = await _storage.read(key: key);
      if (raw == null) return null;
      try {
        final record = jsonDecode(raw) as Map<String, dynamic>;
        final id = record['id'];
        if (id is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{8,64}
    });
  }

  Future<void> clear(String conversationId, {String? expectedId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedId != null) {
        final existing = await _storage.read(key: key);
        if (existing == null) return;
        try {
          final record = jsonDecode(existing) as Map<String, dynamic>;
          if (record['id'] != expectedId) return;
        } catch (_) {
          // A corrupt record can be cleared because it cannot be retried safely.
        }
      }
      await _storage.delete(key: key);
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
).hasMatch(id)) {
          throw const FormatException('Invalid pending message ID.');
        }
        if (record['version'] == null && record['payload'] is String) {
          // Restore records written by the previous app version, then upgrade
          // them without changing the idempotency key.
          final legacyContent = utf8.decode(base64Url.decode(record['payload'] as String));
          if (legacyContent.isEmpty || legacyContent.length > 4000) {
            throw const FormatException('Invalid legacy pending message.');
          }
          await _storage.write(key: key, value: jsonEncode({
            'version': 2,
            'id': id,
            'fingerprint': _fingerprint(legacyContent, null),
            'content': base64UrlEncode(utf8.encode(legacyContent)),
            'replyToMessageId': null,
          }));
          return PendingTextMessageRecord(id: id, content: legacyContent);
        }
        if (record['version'] != 2) {
          throw const FormatException('Unsupported pending message version.');
        }
        final encoded = record['content'];
        final replyTo = record['replyToMessageId'];
        final fingerprint = record['fingerprint'];
        if (encoded is! String ||
            (replyTo != null && (replyTo is! String || replyTo.length > 128)) ||
            fingerprint is! String) {
          throw const FormatException('Invalid pending message metadata.');
        }
        final content = utf8.decode(base64Url.decode(encoded));
        if (content.isEmpty || content.length > 4000 ||
            _fingerprint(content, replyTo as String?) != fingerprint) {
          throw const FormatException('Pending message integrity check failed.');
        }
        return PendingTextMessageRecord(
          id: id,
          content: content,
          replyToMessageId: replyTo as String?,
        );
      } catch (_) {
        // Invalid records are not safe to retry.
        await _storage.delete(key: key);
        return null;
      }
    });
  }

  Future<void> clear(String conversationId, {String? expectedId}) {
    final key = _key(conversationId);
    return _serialized(key, () async {
      if (expectedId != null) {
        final existing = await _storage.read(key: key);
        if (existing == null) return;
        try {
          final record = jsonDecode(existing) as Map<String, dynamic>;
          if (record['id'] != expectedId) return;
        } catch (_) {
          // A corrupt record can be cleared because it cannot be retried safely.
        }
      }
      await _storage.delete(key: key);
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
