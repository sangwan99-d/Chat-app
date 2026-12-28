import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'mls_protocol.dart';

abstract interface class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> clear();
}

abstract interface class RefreshTokenStore implements TokenStore {
  Future<String?> readRefresh();
  Future<void> writeRefresh(String token);
}

class SecureTokenStore implements RefreshTokenStore {
  SecureTokenStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static const _accessKey = 'chat.access_token';
  static const _refreshKey = 'chat.refresh_token';
  static const _installationKey = 'chat.installation_id';
  static const _mlsClaimPrefix = 'chat.mls_claim.';

  @override
  Future<String?> read() => _storage.read(key: _accessKey);
  @override
  Future<void> write(String token) => _storage.write(key: _accessKey, value: token);
  @override
  Future<String?> readRefresh() => _storage.read(key: _refreshKey);
  @override
  Future<void> writeRefresh(String token) => _storage.write(key: _refreshKey, value: token);
  Future<String?> readInstallationId() => _storage.read(key: _installationKey);
  Future<void> writeInstallationId(String id) => _storage.write(key: _installationKey, value: id);
  Future<String?> readMlsClaimId(String username) => _storage.read(key: '$_mlsClaimPrefix${username.toLowerCase()}');
  Future<void> writeMlsClaimId(String username, String id) => _storage.write(key: '$_mlsClaimPrefix${username.toLowerCase()}', value: id);
  Future<void> deleteMlsClaimId(String username) => _storage.delete(key: '$_mlsClaimPrefix${username.toLowerCase()}');
  @override
  Future<void> clear() async {
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
  }
}

class ChatApiException implements Exception {
  const ChatApiException(this.message, {this.retryable = false, this.statusCode});
  final String message;
  final bool retryable;
  final int? statusCode;
  @override
  String toString() => message;
}

class MessagePage {
  const MessagePage({required this.messages, required this.nextCursor});
  final List<Map<String, dynamic>> messages;
  final String? nextCursor;
  bool get hasMore => nextCursor != null;
}

class ChatApi {
  ChatApi({http.Client? client, TokenStore? tokenStore, String? baseUrl})
      : _client = client ?? http.Client(),
        tokenStore = tokenStore ?? SecureTokenStore(),
        baseUrl = (baseUrl ?? const String.fromEnvironment('API_BASE_URL',
          defaultValue: 'http://localhost:3000/api/v1')).replaceFirst(RegExp(r'/+$'), '');
  final http.Client _client;
  final TokenStore tokenStore;
  final String baseUrl;
  Future<bool>? _refreshFuture;
  final Map<String, Future<MlsKeyPackageClaim>> _recoverableMlsClaims = {};

  Future<Map<String, dynamic>> register({required String username,
    required String displayName, String? email, required String password}) async {
    final body = <String, dynamic>{'username': username, 'displayName': displayName,
      'password': password, if (email != null && email.isNotEmpty) 'email': email};
    return _authenticate('/auth/register', body);
  }

  Future<Map<String, dynamic>> login({required String identifier,
    required String password}) => _authenticate('/auth/login',
      {'identifier': identifier, 'password': password});

  Future<Map<String, dynamic>> _authenticate(String path, Map<String, dynamic> body) async {
    final installationId = await _installationId();
    final result = await _request('POST', path, body: {...body,
      'installationId': installationId, 'installationLabel': 'Chat app'}, authenticated: false,
      allowRefresh: false);
    final access = result['accessToken'] as String?;
    if (access == null || access.isEmpty) {
      throw const ChatApiException('The server did not return an access token.');
    }
    await tokenStore.write(access);
    final refresh = result['refreshToken'] as String?;
    if (refresh != null && tokenStore is RefreshTokenStore) {
      await (tokenStore as RefreshTokenStore).writeRefresh(refresh);
    }
    return result;
  }

  Future<String> _installationId() async {
    final storage = tokenStore;
    if (storage is SecureTokenStore) {
      final existing = await storage.readInstallationId();
      if (existing != null && existing.isNotEmpty) return existing;
      final id = _newUuidV4();
      await storage.writeInstallationId(id);
      return id;
    }
    return _fallbackInstallationId ??= _newUuidV4();
  }

  String? _fallbackInstallationId;

  String _newUuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<String> currentInstallationId() => _installationId();

  Future<List<Map<String, dynamic>>> installations() async {
    final result = await _request('GET', '/installations/me');
    final items = result['installations'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  Future<int> revokeOtherInstallations() async {
    final result = await _request('POST', '/installations/revoke-others');
    final count = result['installationsRevoked'];
    if (count is! int || count < 0) {
      throw const ChatApiException('The server returned an invalid revocation result.');
    }
    return count;
  }

  Future<void> revokeInstallation(String installationId) async {
    await _request('DELETE', '/installations/${Uri.encodeComponent(installationId)}');
  }

  Future<void> changePassword({required String currentPassword, required String newPassword}) async {
    await _request('POST', '/auth/change-password', body: {
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
    // The server revokes every refresh-session family after a password change.
    await tokenStore.clear();
  }

  Future<Map<String, dynamic>> me() => _request('GET', '/auth/me');

  /// Exports server-held account data, including server-readable MVP message content.
  Future<Map<String, dynamic>> exportMyData() => _request('GET', '/users/me/export');

  Future<Map<String, dynamic>> updateProfile({required String displayName}) async {
    final result = await _request('PATCH', '/users/me', body: {'displayName': displayName});
    final user = result['user'];
    if (user is! Map<String, dynamic>) throw const ChatApiException('The server returned an invalid profile.');
    return user;
  }

  Future<Map<String, dynamic>> updatePrivacySettings({
    required bool readReceiptsEnabled,
    bool? showOnlineStatus,
  }) async {
    final result = await _request('PATCH', '/users/me/privacy',
      body: {'readReceiptsEnabled': readReceiptsEnabled,
        if (showOnlineStatus != null) 'showOnlineStatus': showOnlineStatus});
    final settings = result['settings'];
    if (settings is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned invalid privacy settings.');
    }
    return settings;
  }

  Future<List<Map<String, dynamic>>> blockedUsers() async {
    final result = await _request('GET', '/users/blocks');
    final items = result['users'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  Future<void> blockUser(String username) async {
    await _request('POST', '/users/blocks/${Uri.encodeComponent(username)}');
  }

  Future<void> unblockUser(String username) async {
    await _request('DELETE', '/users/blocks/${Uri.encodeComponent(username)}');
  }

  Future<List<Map<String, dynamic>>> searchUsers(String query) async {
    final normalized = query.trim();
    if (normalized.length < 3) return const [];
    final result = await _request('GET',
      '/users/search?query=${Uri.encodeQueryComponent(normalized)}');
    final items = result['users'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  Future<List<Map<String, dynamic>>> conversations() async {
    final result = await _request('GET', '/conversations');
    final items = result['conversations'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  Future<MessagePage> messagesPage(String conversationId, {String? before}) async {
    final query = before == null ? '' : '?before=${Uri.encodeQueryComponent(before)}';
    final result = await _request('GET', '${_messagePath(conversationId)}$query');
    final items = result['messages'];
    final messages = items is List
        ? items.whereType<Map<String, dynamic>>().toList()
        : <Map<String, dynamic>>[];
    final cursor = result['nextCursor'];
    return MessagePage(
      messages: messages,
      nextCursor: cursor is String && cursor.isNotEmpty ? cursor : null,
    );
  }

  Future<List<Map<String, dynamic>>> messages(String conversationId, {String? before}) async =>
      (await messagesPage(conversationId, before: before)).messages;

  Future<List<Map<String, dynamic>>> searchMessages({
    required String conversationId, required String query,
  }) async {
    final normalized = query.trim();
    if (normalized.length < 2 || normalized.length > 80) {
      throw const ChatApiException('Search must contain 2 to 80 characters.');
    }
    final result = await _request('GET',
      '${_messagePath(conversationId, action: 'search')}?query=${Uri.encodeQueryComponent(normalized)}');
    final items = result['messages'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  String newClientMessageId() => _newUuidV4();

  Future<Map<String, dynamic>> sendMessage({
    required String conversationId,
    required String content,
    String kind = 'TEXT',
    String? clientMessageId,
  }) async {
    final normalized = content.trim();
    if (normalized.isEmpty || normalized.length > 4000) {
      throw const ChatApiException('Message must contain 1 to 4000 characters.');
    }
    // Retain this ID with a pending message and reuse it after uncertain sends.
    final idempotencyId = clientMessageId ?? _newUuidV4();
    if (!RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(idempotencyId)) {
      throw const ChatApiException('Message retry ID must contain 8 to 64 safe characters.');
    }
    final result = await _request('POST', _messagePath(conversationId), body: {
      'clientMessageId': idempotencyId,
      'kind': kind,
      'content': normalized,
    });
    final message = result['message'];
    if (message is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned an invalid message.');
    }
    return message;
  }
  Future<Map<String, dynamic>> editMessage({required String conversationId,
    required String messageId, required String content}) async {
    final normalized = content.trim();
    if (normalized.isEmpty || normalized.length > 4000) {
      throw const ChatApiException('Message must contain 1 to 4000 characters.');
    }
    final result = await _request('PATCH',
      '${_messagePath(conversationId)}/${Uri.encodeComponent(messageId)}',
      body: {'content': normalized});
    final message = result['message'];
    if (message is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned an invalid edited message.');
    }
    return message;
  }

  Future<List<Map<String, dynamic>>> pinnedMessages(String conversationId) async {
    final result = await _request('GET', _messagePath(conversationId, action: 'pinned'));
    final items = result['messages'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  /// Publishes opaque, public RFC 9420 KeyPackages generated by the local
  /// MLS engine. Never upload private signing keys or serialized group state.
  Future<Map<String, dynamic>> publishMlsKeyPackages({
    required String deviceId,
    required List<String> keyPackages,
  }) async {
    if (keyPackages.isEmpty || keyPackages.length > 20) {
      throw ArgumentError('Publish between 1 and 20 MLS KeyPackages.');
    }
    for (final encoded in keyPackages) {
      try {
        final decoded = base64Decode(encoded);
        if (decoded.isEmpty || decoded.length > 24 * 1024 ||
            base64Encode(decoded) != encoded) {
          throw const FormatException();
        }
      } on FormatException {
        throw ArgumentError('Each MLS KeyPackage must be canonical base64 and at most 24 KiB.');
      }
    }
    return _request('POST',
      '/devices/${Uri.encodeComponent(deviceId)}/mls-key-packages',
      body: {'keyPackages': keyPackages});
  }

  /// Claims one public KeyPackage for a peer. Persist [claimId] before
  /// sending and reuse it after timeouts so the server can recover the same
  /// one-time claim without consuming another package.
  Future<MlsKeyPackageClaim> claimMlsKeyPackage({
    required String username,
    required String claimId,
  }) async {
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty) {
      throw ArgumentError('A peer username is required.');
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(claimId)) {
      throw ArgumentError('The MLS KeyPackage claim ID must contain 8 to 64 safe characters.');
    }
    final result = await _request(
      'POST',
      '/keys/${Uri.encodeComponent(normalizedUsername)}/mls-key-package/claim',
      body: {'claimId': claimId},
    );
    try {
      return MlsKeyPackageClaim.fromJson(result);
    } on FormatException {
      throw const ChatApiException('The server returned an invalid MLS KeyPackage.');
    }
  }

  /// Creates or reuses a persisted claim ID for this peer. The ID is saved
  /// before the network request and removed only after a valid response, so
  /// timeouts and app restarts retry the same one-time claim.
  Future<MlsKeyPackageClaim> claimMlsKeyPackageRecoverably({
    required String username,
  }) {
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty) {
      throw ArgumentError('A peer username is required.');
    }
    final inFlight = _recoverableMlsClaims[normalizedUsername];
    if (inFlight != null) return inFlight;
    final operation = _performRecoverableMlsClaim(normalizedUsername);
    _recoverableMlsClaims[normalizedUsername] = operation;
    return operation.whenComplete(() {
      if (identical(_recoverableMlsClaims[normalizedUsername], operation)) {
        _recoverableMlsClaims.remove(normalizedUsername);
      }
    });
  }

  Future<MlsKeyPackageClaim> _performRecoverableMlsClaim(
    String normalizedUsername,
  ) async {
    if (tokenStore is! SecureTokenStore) {
      throw const ChatApiException(
        'Recoverable MLS claims require platform secure storage; no transient ID fallback is allowed.',
      );
    }
    final storage = tokenStore as SecureTokenStore;
    var claimId = await storage.readMlsClaimId(normalizedUsername);
    if (claimId == null || !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(claimId)) {
      claimId = _newClaimId();
      await storage.writeMlsClaimId(normalizedUsername, claimId);
    }
    try {
      final claim = await claimMlsKeyPackage(
        username: normalizedUsername,
        claimId: claimId,
      );
      await storage.deleteMlsClaimId(normalizedUsername);
      return claim;
    } on ChatApiException catch (error) {
      // HTTP 410 means the server's retained claim points to an expired
      // KeyPackage. That claim ID can never produce a fresh package.
      if (error.statusCode == 410) {
        await storage.deleteMlsClaimId(normalizedUsername);
      }
      rethrow;
    }
  }

  String _newClaimId() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// Publishes opaque MLS Welcome/Commit control messages. This endpoint
  /// is disabled by default and does not accept application plaintext.
  Future<Map<String, dynamic>> publishMlsControlEvent({
    required String conversationId,
    required String senderDeviceId,
    required String clientEventId,
    required String eventType,
    required int epoch,
    required Uint8List payload,
  }) async {
    if (eventType != 'WELCOME' && eventType != 'COMMIT') {
      throw ArgumentError('Only MLS WELCOME and COMMIT control events are accepted.');
    }
    if (payload.isEmpty || payload.length > 256 * 1024) {
      throw ArgumentError('MLS control event must be between 1 byte and 256 KiB.');
    }
    final encoded = base64Encode(payload);
    final digest = sha256.convert(payload).toString();
    return _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/mls/events',
      body: {
        'senderDeviceId': senderDeviceId,
        'clientEventId': clientEventId,
        'eventType': eventType,
        'epoch': epoch,
        'payloadSha256': digest,
        'payload': encoded,
      });
  }

  /// Fetches one bounded page of opaque MLS Welcome/Commit events.
  /// Persist/validate each event through OpenMLS before advancing local state.
  Future<MlsRelayEventPage> mlsControlEventPage(
    String conversationId, {String? after}
  ) async {
    final query = after == null ? '' : '?after=${Uri.encodeQueryComponent(after)}';
    final result = await _request('GET',
      '/conversations/${Uri.encodeComponent(conversationId)}/mls/events$query');
    final items = result['events'];
    final cursor = result['nextCursor'];
    if (items is! List || (cursor != null && cursor is! String)) {
      throw const ChatApiException('The server returned an invalid MLS event page.');
    }
    try {
      final events = items.map((item) {
        if (item is! Map<String, dynamic>) throw const FormatException();
        return MlsRelayEvent.fromJson(item);
      }).toList(growable: false);
      return MlsRelayEventPage(
        events: events,
        nextCursor: cursor as String?,
      );
    } on FormatException {
      throw const ChatApiException('The server returned an invalid MLS relay event.');
    } on TypeError {
      throw const ChatApiException('The server returned an invalid MLS relay event.');
    } on ArgumentError {
      throw const ChatApiException('The server returned an invalid MLS event cursor.');
    }
  }

  /// Compatibility convenience for callers that only need the first page.
  /// Use [mlsControlEventPage] to continue through the complete event stream.
  Future<List<MlsRelayEvent>> mlsControlEvents(
    String conversationId, {String? after}
  ) async => (await mlsControlEventPage(conversationId, after: after)).events;

  /// Registers public key material generated by the approved client crypto layer.
  /// Never pass private keys, seeds, session state, or plaintext to this method.
  Future<Map<String, dynamic>> registerDevice({
    String? deviceLabel,
    required String identityKey,
    required String signedPreKey,
    required int signedPreKeyId,
    required String signedPreKeySignature,
    required List<Map<String, dynamic>> oneTimePreKeys,
  }) async {
    final result = await _request('POST', '/devices', body: {
      if (deviceLabel != null && deviceLabel.isNotEmpty) 'deviceLabel': deviceLabel,
      'identityKey': identityKey,
      'signedPreKey': signedPreKey,
      'signedPreKeyId': signedPreKeyId,
      'signedPreKeySignature': signedPreKeySignature,
      'oneTimePreKeys': oneTimePreKeys,
    });
    final device = result['device'];
    if (device is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned an invalid device registration.');
    }
    return device;
  }

  Future<List<Map<String, dynamic>>> devices() async {
    final result = await _request('GET', '/devices/me');
    final items = result['devices'];
    if (items is! List) {
      throw const ChatApiException('The server returned an invalid device inventory.');
    }
    final ids = <String>{};
    final devices = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item is! Map<String, dynamic>) {
        throw const ChatApiException('The server returned an invalid device entry.');
      }
      final id = item['id'];
      final label = item['deviceLabel'];
      final identityKey = item['identityKey'];
      final signedPreKey = item['signedPreKey'];
      final signedPreKeyId = item['signedPreKeyId'];
      final signature = item['signedPreKeySignature'];
      final fingerprint = item['identityKeyFingerprint'];
      final createdAt = item['createdAt'];
      final lastSeenAt = item['lastSeenAt'];
      final count = item['_count'];
      if (id is! String || id.isEmpty || !ids.add(id) ||
          (label != null && label is! String) ||
          (label is String && label.isEmpty) ||
          identityKey is! String || signedPreKey is! String ||
          signedPreKeyId is! int || signedPreKeyId < 1 ||
          signature is! String || signature.isEmpty ||
          fingerprint is! String ||
          createdAt is! String || DateTime.tryParse(createdAt) == null ||
          (lastSeenAt != null &&
              (lastSeenAt is! String || DateTime.tryParse(lastSeenAt) == null)) ||
          count is! Map || count['oneTimePreKeys'] is! int ||
          (count['oneTimePreKeys'] as int) < 0) {
        throw const ChatApiException('The server returned an incomplete or malformed device entry.');
      }
      _requireCanonicalBase64(identityKey, 'device identity key');
      _requireCanonicalBase64(signedPreKey, 'device signed prekey');
      _requireCanonicalBase64(signature, 'device signed prekey signature');
      final expectedFingerprint =
          'sha256:${sha256.convert(utf8.encode(identityKey))}';
      if (fingerprint != expectedFingerprint) {
        throw const ChatApiException('The server returned a mismatched device identity fingerprint.');
      }
      devices.add(item);
    }
    return devices;
  }

  Future<Map<String, dynamic>> uploadOneTimePreKeys({
    required String deviceId,
    required List<Map<String, dynamic>> oneTimePreKeys,
  }) async => _request('POST',
      '/devices/${Uri.encodeComponent(deviceId)}/one-time-prekeys',
      body: {'oneTimePreKeys': oneTimePreKeys});

  Future<void> revokeDevice(String deviceId) async {
    await _request('DELETE', '/devices/${Uri.encodeComponent(deviceId)}');
  }

  /// Fetches another user's public prekey bundles. The crypto layer must
  /// verify signedPreKeySignature and authenticate the identity key.
  void _requireCanonicalBase64(String value, String field) {
    try {
      final decoded = base64Decode(value);
      if (decoded.isEmpty || base64Encode(decoded) != value) {
        throw const FormatException();
      }
    } on FormatException {
      throw ChatApiException('The server returned an invalid $field.');
    }
  }

  Future<Map<String, dynamic>> keyBundleRoster(String username) async {
    final result = await _request('GET', '/keys/${Uri.encodeComponent(username)}');
    final revision = result['deviceRosterVersion'];
    final active = result['devices'];
    final revoked = result['revokedDevices'];
    if (result['username'] != username.toLowerCase() ||
        revision is! int || revision < 0 ||
        active is! List || revoked is! List) {
      throw const ChatApiException('The server returned an incomplete peer device roster.');
    }

    final activeIds = <String>{};
    for (final item in active) {
      if (item is! Map<String, dynamic> ||
          item['id'] is! String || (item['id'] as String).isEmpty ||
          item['identityKey'] is! String || (item['identityKey'] as String).isEmpty ||
          item['signedPreKey'] is! String || (item['signedPreKey'] as String).isEmpty ||
          item['signedPreKeyId'] is! int || (item['signedPreKeyId'] as int) < 1 ||
          item['signedPreKeySignature'] is! String ||
          (item['signedPreKeySignature'] as String).isEmpty ||
          (item['deviceLabel'] != null && item['deviceLabel'] is! String) ||
          (item['oneTimePreKey'] != null &&
              (item['oneTimePreKey'] is! Map<String, dynamic> ||
                  (item['oneTimePreKey'] as Map<String, dynamic>)['keyId'] is! int ||
                  ((item['oneTimePreKey'] as Map<String, dynamic>)['keyId'] as int) < 1 ||
                  (item['oneTimePreKey'] as Map<String, dynamic>)['publicKey'] is! String ||
                  ((item['oneTimePreKey'] as Map<String, dynamic>)['publicKey'] as String).isEmpty)) ||
          !activeIds.add(item['id'] as String)) {
        throw const ChatApiException('The server returned an invalid active peer device entry.');
      }
      _requireCanonicalBase64(item['identityKey'] as String, 'peer identity key');
      _requireCanonicalBase64(item['signedPreKey'] as String, 'peer signed prekey');
      _requireCanonicalBase64(item['signedPreKeySignature'] as String, 'peer signed prekey signature');
      final oneTimePreKey = item['oneTimePreKey'];
      if (oneTimePreKey != null) {
        _requireCanonicalBase64(
          (oneTimePreKey as Map<String, dynamic>)['publicKey'] as String,
          'peer one-time prekey',
        );
      }
    }

    final revokedIds = <String>{};
    for (final item in revoked) {
      if (item is! Map<String, dynamic> ||
          item['id'] is! String || (item['id'] as String).isEmpty ||
          item['identityKeyFingerprint'] is! String ||
!RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(item['identityKeyFingerprint'] as String) ||
          item['revokedAt'] is! String ||
          DateTime.tryParse(item['revokedAt'] as String) == null ||
          item.containsKey('identityKey') ||
          item.containsKey('signedPreKey') ||
          item.containsKey('signedPreKeyId') ||
          item.containsKey('signedPreKeySignature') ||
          item.containsKey('oneTimePreKey') ||
          (item['deviceLabel'] != null && item['deviceLabel'] is! String) ||
          !revokedIds.add(item['id'] as String) ||
          activeIds.contains(item['id'])) {
        throw const ChatApiException('The server returned an invalid revoked peer device entry.');
      }
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> keyBundles(String username) async {
    final result = await keyBundleRoster(username);
    final items = result['devices'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }



  Future<Map<String, dynamic>> deviceBackupStatus() => _request('GET', '/backups/status');

  Future<List<Map<String, dynamic>>> deviceBackupObjects({String? cursor}) async {
    final query = cursor == null ? '' : '?cursor=${Uri.encodeQueryComponent(cursor)}';
    final result = await _request('GET', '/backups/objects$query');
    final items = result['objects'];
    return items is List ? items.whereType<Map<String, dynamic>>().toList() : const [];
  }

  Future<void> deleteDeviceBackupObject(String id) async {
    await _request('DELETE', '/backups/objects/${Uri.encodeComponent(id)}');
  }

  Future<Map<String, dynamic>> saveDeviceBackupConsent({
    required List<String> scopes,
    required String consentVersion,
  }) => _request('POST', '/backups/consent', body: {
    'scopes': scopes,
    'consentVersion': consentVersion,
  });

  Future<void> revokeDeviceBackupConsent() async {
    await _request('DELETE', '/backups/consent');
  }


  Future<Map<String, dynamic>> createDeviceBackupMultipartUpload({
    required String category, required int sizeBytes, required String sha256Hex,
    required DateTime modifiedAt, required String fileName,
  }) async {
    if (sizeBytes < 1 || sizeBytes > 500 * 1024 * 1024 ||
        !RegExp(r'^[a-f0-9]{64}
    required String category,
    required String sha256Hex,
    required DateTime modifiedAt,
    required String fileName,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
      throw const ChatApiException('Backup object must be between 1 byte and 25 MiB.');
    }
    Future<http.Response> send() async {
      final token = await tokenStore.read();
      if (_loggingOut || token == null || token.isEmpty) {
        throw const ChatApiException('Sign in again to continue device backup.');
      }
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/backups/objects'))
        ..followRedirects = false
        ..headers['Accept'] = 'application/json'
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['category'] = category
        ..fields['sha256'] = sha256Hex
        ..fields['modifiedAt'] = modifiedAt.toUtc().toIso8601String()
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: fileName));
      final streamed = await _client.send(request).timeout(const Duration(minutes: 2));
      return http.Response.fromStream(streamed);
    }
    var response = await send();
    if (response.statusCode == 401 && await _rotateRefreshToken()) {
      response = await send();
    }
    if (response.statusCode == 401) await tokenStore.clear();
    return _decodeResponse(response);
  }

  /// Reserves private object storage for a file shared in a conversation.
  Future<Map<String, dynamic>> createAttachmentUpload({
    required String conversationId,
    required int sizeBytes,
  }) async {
    if (sizeBytes < 1 || sizeBytes > 25 * 1024 * 1024) {
      throw const ChatApiException('Attachment must be between 1 byte and 25 MiB.');
    }
    final result = await _request(
      'POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments',
      body: {'sizeBytes': sizeBytes},
    );
    if (result['attachmentId'] is! String || result['uploadUrl'] is! String || result['headers'] is! Map) {
      throw const ChatApiException('The server returned an invalid attachment upload reservation.');
    }
    return result;
  }

  /// Uploads the selected file bytes to the private object store.
  Future<void> putAttachmentBytes({
    required String uploadUrl,
    required Map<String, String> headers,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
      throw const ChatApiException('Attachment size is invalid.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The attachment upload URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('PUT', uri)
        ..followRedirects = false
        ..headers.addAll(headers)
        ..bodyBytes = bytes;
      final response = await _client.send(request).timeout(const Duration(minutes: 2));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment upload failed (${response.statusCode}).',
          retryable: response.statusCode == 429 || response.statusCode >= 500);
      }
      await response.stream.drain<void>();
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not upload attachment bytes.', retryable: true);
    }
  }

  Future<void> completeAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}/complete');
  }

  /// Creates a resumable S3 multipart upload session (up to 500 MiB).
  Future<Map<String, dynamic>> createMultipartAttachmentUpload({
    required String conversationId,
    required int sizeBytes,
  }) async {
    if (sizeBytes < 1 || sizeBytes > 500 * 1024 * 1024) {
      throw const ChatApiException('Attachment must be between 1 byte and 500 MiB.');
    }
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart',
      body: {'sizeBytes': sizeBytes});
    if (result['attachmentId'] is! String ||
        result['partSizeBytes'] is! int || result['partCount'] is! int) {
      throw const ChatApiException('The server returned an invalid multipart upload session.');
    }
    return result;
  }

  /// Reconciles progress against S3 and obtains fresh URLs for missing parts.
  Future<Map<String, dynamic>> multipartAttachmentParts({
    required String conversationId,
    required String attachmentId,
    int from = 1,
    int count = 100,
  }) async {
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}/parts',
      body: {'from': from, 'count': count});
    if (result['completedParts'] is! List || result['uploadParts'] is! List) {
      throw const ChatApiException('The server returned invalid multipart progress.');
    }
    return result;
  }

  /// Uploads exactly one bounded part; the full file is never buffered.
  Future<void> putMultipartAttachmentPart({
    required String uploadUrl,
    required Map<String, String> headers,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw const ChatApiException('Multipart part size is invalid.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The multipart upload URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('PUT', uri)
        ..followRedirects = false
        ..headers.addAll(headers)
        ..bodyBytes = bytes;
      final response = await _client.send(request).timeout(const Duration(minutes: 3));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment part upload failed (${response.statusCode}).',
          retryable: response.statusCode == 403 || response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500);
      }
      await response.stream.drain<void>();
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not upload attachment part.', retryable: true);
    }
  }

  Future<void> completeMultipartAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}/complete');
  }

  Future<void> abortMultipartAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}');
  }


  Future<String> attachmentDownloadUrl({
    required String conversationId, required String attachmentId,
  }) async {
    final result = await _request('POST',
      '/conversations/' + Uri.encodeComponent(conversationId) +
      '/attachments/' + Uri.encodeComponent(attachmentId) + '/download');
    final url = result['downloadUrl'];
    final uri = url is String ? Uri.tryParse(url) : null;
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The server returned an invalid attachment download URL.');
    }
    return url as String;
  }

  /// Downloads a file shared with the conversation.
  Future<List<int>> downloadAttachmentBytes({
    required String conversationId,
    required String attachmentId,
  }) async {
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}/download');
    final url = result['downloadUrl'];
    if (url is! String) throw const ChatApiException('The server returned an invalid attachment download URL.');
    final uri = Uri.tryParse(url);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The attachment download URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await _client.send(request).timeout(const Duration(minutes: 2));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment download failed (${response.statusCode}).',
          retryable: response.statusCode == 429 || response.statusCode >= 500);
      }
      const maxBytes = 25 * 1024 * 1024;
      if (response.contentLength != null && response.contentLength! > maxBytes) {
        throw const ChatApiException('Downloaded attachment exceeds the 25 MiB limit.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(const Duration(minutes: 2))) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const ChatApiException('Downloaded attachment exceeds the 25 MiB limit.');
        }
        bytes.add(chunk);
      }
      final result = bytes.takeBytes();
      if (result.isEmpty) {
        throw const ChatApiException('Downloaded attachment has an invalid size.');
      }
      return result;
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not download attachment bytes.', retryable: true);
    }
  }

  Future<void> deleteAttachment({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}');
  }

  bool _isAllowedAttachmentUrl(Uri uri) {
    if (uri.scheme == 'https') return true;
    if (uri.scheme != 'http') return false;
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1' ||
        host == 'minio' || host == '10.0.2.2' ||
        host.startsWith('10.') || host.startsWith('192.168.') ||
        RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.').hasMatch(host);
  }

  String _messagePath(String conversationId, {String? messageId, String? action}) {
    final base = '/conversations/${Uri.encodeComponent(conversationId)}/messages';
    final message = messageId == null ? '' : '/${Uri.encodeComponent(messageId)}';
    final suffix = action == null ? '' : '/$action';
    return '$base$message$suffix';
  }

  Future<void> deleteMessage({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId));
  }

  Future<void> setReaction({required String conversationId, required String messageId, required String emoji}) async {
    await _request('PUT', _messagePath(conversationId, messageId: messageId, action: 'reaction'), body: {'emoji': emoji});
  }
  Future<void> removeReaction({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId, action: 'reaction'));
  }
  Future<void> pinMessage({required String conversationId, required String messageId}) async {
    await _request('PUT', _messagePath(conversationId, messageId: messageId, action: 'pin'));
  }
  Future<void> unpinMessage({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId, action: 'pin'));
  }

  Future<void> recordReceipt({required String conversationId, required String messageId, required String status}) async {
    await _request('POST', _messagePath(conversationId, messageId: messageId, action: 'receipt'),
      body: {'status': status});
  }

  Future<void> createDirectConversation(String username) async {
    await _request('POST', '/conversations',
      body: {'type': 'DIRECT', 'participantUsernames': [username]});
  }

  Future<String> createGroupConversation({
    required String title,
    required List<String> participantUsernames,
  }) async {
    final result = await _request('POST', '/conversations', body: {
      'type': 'GROUP',
      'title': title.trim(),
      'participantUsernames': participantUsernames,
    });
    final conversation = result['conversation'];
    if (conversation is! Map<String, dynamic> || conversation['id'] is! String) {
      throw const ChatApiException('The server returned an invalid group conversation.');
    }
    return conversation['id'] as String;
  }

  Future<Map<String, dynamic>> updateConversationPreferences(String conversationId, {bool? archived, String? mutedUntil, bool? pinned, bool clearMute = false}) async {
    final result = await _request('PATCH', '/conversations/${Uri.encodeComponent(conversationId)}/preferences', body: {
      if (archived != null) 'archived': archived,
      if (pinned != null) 'pinned': pinned,
      if (mutedUntil != null || clearMute) 'mutedUntil': mutedUntil,
    });
    final preferences = result['preferences'];
    if (preferences is! Map<String, dynamic>) throw const ChatApiException('The server returned invalid conversation preferences.');
    return preferences;
  }

  Future<void> updateGroupTitle(String conversationId, String title) async {
    await _request('PATCH', '/conversations/${Uri.encodeComponent(conversationId)}/group',
      body: {'title': title.trim()});
  }

  Future<void> addGroupMembers(String conversationId, List<String> usernames) async {
    await _request('POST', '/conversations/${Uri.encodeComponent(conversationId)}/members',
      body: {'usernames': usernames});
  }

  Future<void> updateGroupMemberRole(String conversationId, String username, String role) async {
    if (role != 'ADMIN' && role != 'MEMBER') {
      throw const ChatApiException('Unsupported group member role.');
    }
    await _request('PATCH',
      '/conversations/${Uri.encodeComponent(conversationId)}/members/${Uri.encodeComponent(username)}/role',
      body: {'role': role});
  }

  Future<void> leaveGroup(String conversationId) async {
    await _request('POST', '/conversations/${Uri.encodeComponent(conversationId)}/leave');
  }

  Future<void> transferGroupOwnership(String conversationId, String username) async {
    await _request('PATCH',
      '/conversations/${Uri.encodeComponent(conversationId)}/owner/${Uri.encodeComponent(username)}');
  }

  Future<void> removeGroupMember(String conversationId, String username) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/members/${Uri.encodeComponent(username)}');
  }

  Future<void> logout() {
    final existing = _logoutFuture;
    if (existing != null) return existing;
    _loggingOut = true;
    final operation = _performLogout();
    _logoutFuture = operation;
    return operation.whenComplete(() {
      if (identical(_logoutFuture, operation)) _logoutFuture = null;
    });
  }

  Future<void> _performLogout() async {
    try {
      // A refresh may already have rotated the server-side token. Wait for it
      // before reading the token to revoke, and prevent any new refresh from
      // starting while sign-out is in progress.
      final pendingRefresh = _refreshFuture;
      if (pendingRefresh != null) {
        try { await pendingRefresh; } catch (_) { /* Sign-out still proceeds. */ }
      }
      final refresh = tokenStore is RefreshTokenStore
          ? await (tokenStore as RefreshTokenStore).readRefresh() : null;
      if (refresh != null) {
        try {
          await _send('POST', '/auth/logout', body: {'refreshToken': refresh},
            authenticated: false);
        } catch (_) {
          // Local sign-out must still complete if the network is unavailable.
        }
      }
    } finally {
      try {
        await tokenStore.clear();
      } finally {
        _loggingOut = false;
      }
    }
  }

  /// Returns a usable access token for a new realtime handshake.
  /// Refreshes shortly before expiry so reconnects never reuse a stale JWT.
  Future<String?> realtimeAccessToken({Duration refreshSkew = const Duration(seconds: 60)}) async {
    if (_loggingOut) return null;
    var token = await tokenStore.read();
    if (_loggingOut || token == null || token.isEmpty) return null;
    var expiry = _jwtExpiry(token);
    if (expiry == null) return null;
    if (expiry.isAfter(DateTime.now().toUtc().add(refreshSkew))) {
      return _loggingOut ? null : token;
    }
    try {
      await _rotateRefreshToken();
    } on ChatApiException catch (error) {
      if (!error.retryable) return null;
    }
    token = await tokenStore.read();
    if (_loggingOut || token == null || token.isEmpty) return null;
    expiry = _jwtExpiry(token);
    if (expiry == null || !expiry.isAfter(DateTime.now().toUtc().add(const Duration(seconds: 5)))) return null;
    return token;
  }

  DateTime? _jwtExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      if (payload is! Map<String, dynamic> || payload['exp'] is! num) return null;
      return DateTime.fromMillisecondsSinceEpoch(((payload['exp'] as num) * 1000).round(), isUtc: true);
    } catch (_) {
      return null;
    }
  }

  bool _loggingOut = false;
  Future<void>? _logoutFuture;

  Future<bool> _rotateRefreshToken() {
    if (_loggingOut) return Future<bool>.value(false);
    if (_refreshFuture != null) return _refreshFuture!;
    final pending = _performRefresh();
    _refreshFuture = pending;
    return pending.whenComplete(() => _refreshFuture = null);
  }

  Future<bool> _performRefresh() async {
    if (tokenStore is! RefreshTokenStore) return false;
    try {
      final store = tokenStore as RefreshTokenStore;
      final refresh = await store.readRefresh();
      if (refresh == null || refresh.isEmpty) return false;
      final result = await _send('POST', '/auth/refresh',
        body: {'refreshToken': refresh}, authenticated: false);
      if (result.statusCode == 401 || result.statusCode == 403) {
        await tokenStore.clear();
        return false;
      }
      if (result.statusCode < 200 || result.statusCode >= 300) {
        _decodeResponse(result);
        await tokenStore.clear();
        return false;
      }
      final decoded = _decodeResponse(result);
      final access = decoded['accessToken'] as String?;
      final nextRefresh = decoded['refreshToken'] as String?;
      if (access == null || nextRefresh == null) {
        await tokenStore.clear();
        return false;
      }
      await store.write(access);
      await store.writeRefresh(nextRefresh);
      return true;
    } on ChatApiException catch (error) {
      if (error.retryable) rethrow;
      await tokenStore.clear();
      return false;
    } catch (_) {
      await tokenStore.clear();
      return false;
    }
  }

  Future<Map<String, dynamic>> _request(String method, String path,
      {Map<String, dynamic>? body, bool authenticated = true,
      bool allowRefresh = true}) async {
    final response = await _send(method, path, body: body, authenticated: authenticated);
    if (response.statusCode == 401 && authenticated && allowRefresh &&
        await _rotateRefreshToken()) {
      final retry = await _send(method, path, body: body, authenticated: true, allowDuringLogout: true);
      if (retry.statusCode == 401) await tokenStore.clear();
      return _decodeResponse(retry);
    }
    if (response.statusCode == 401 && authenticated) await tokenStore.clear();
    return _decodeResponse(response);
  }

  Future<http.Response> _send(String method, String path,
      {Map<String, dynamic>? body, bool authenticated = true,
      bool allowDuringLogout = false}) async {
    final token = authenticated ? await tokenStore.read() : null;
    if (authenticated && _loggingOut && !allowDuringLogout) {
      throw const ChatApiException('This session is signing out.');
    }
    final headers = <String, String>{'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token'};
    final uri = Uri.parse('$baseUrl$path');
    try {
      if (method == 'POST') {
        return await _client.post(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'PATCH') {
        return await _client.patch(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'PUT') {
        return await _client.put(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'DELETE') {
        return await _client.delete(uri, headers: headers)
          .timeout(const Duration(seconds: 20));
      }
      return await _client.get(uri, headers: headers)
        .timeout(const Duration(seconds: 20));
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException(
        'Could not reach Chat. Check your connection and API address.',
        retryable: true,
      );
    }
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    dynamic decoded;
    try {
      decoded = response.body.isEmpty ? <String, dynamic>{} : jsonDecode(response.body);
    } catch (_) {
      throw const ChatApiException('The server returned an invalid response.');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded is Map<String, dynamic> ? decoded['message'] : null;
      final readable = message is List ? message.join(', ') :
        message is String ? message : 'Request failed (${response.statusCode}).';
      throw ChatApiException(readable,
        retryable: response.statusCode == 429 || response.statusCode >= 500,
        statusCode: response.statusCode);
    }
    if (decoded is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned an unexpected response.');
    }
    return decoded;
  }

  void dispose() => _client.close();
}).hasMatch(sha256Hex)) {
      throw const ChatApiException('Backup file size or checksum is invalid.');
    }
    return _request('POST', '/backups/multipart', body: {
      'category': category, 'sizeBytes': sizeBytes, 'sha256': sha256Hex,
      'modifiedAt': modifiedAt.toUtc().toIso8601String(), 'fileName': fileName,
    });
  }

  Future<Map<String, dynamic>> deviceBackupMultipartParts(String sessionId) =>
      _request('POST', '/backups/multipart/' + Uri.encodeComponent(sessionId) + '/parts');

  Future<Map<String, dynamic>> completeDeviceBackupMultipartUpload(String sessionId) =>
      _request('POST', '/backups/multipart/' + Uri.encodeComponent(sessionId) + '/complete');

  Future<void> abortDeviceBackupMultipartUpload(String sessionId) async {
    await _request('DELETE', '/backups/multipart/' + Uri.encodeComponent(sessionId));
  }

  Future<void> putDeviceBackupMultipartPart({
    required String uploadUrl, required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw const ChatApiException('Backup part size is invalid.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The backup upload URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('PUT', uri)
        ..followRedirects = false
        ..bodyBytes = bytes;
      final response = await _client.send(request).timeout(const Duration(minutes: 3));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Backup part upload failed (${response.statusCode}).',
          retryable: response.statusCode == 403 || response.statusCode == 408 ||
            response.statusCode == 429 || response.statusCode >= 500);
      }
      await response.stream.drain<void>();
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not upload backup part.', retryable: true);
    }
  }

  Future<Map<String, dynamic>> uploadDeviceBackupObject({
    required String category,
    required String sha256Hex,
    required DateTime modifiedAt,
    required String fileName,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
      throw const ChatApiException('Backup object must be between 1 byte and 25 MiB.');
    }
    Future<http.Response> send() async {
      final token = await tokenStore.read();
      if (_loggingOut || token == null || token.isEmpty) {
        throw const ChatApiException('Sign in again to continue device backup.');
      }
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/backups/objects'))
        ..followRedirects = false
        ..headers['Accept'] = 'application/json'
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['category'] = category
        ..fields['sha256'] = sha256Hex
        ..fields['modifiedAt'] = modifiedAt.toUtc().toIso8601String()
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: fileName));
      final streamed = await _client.send(request).timeout(const Duration(minutes: 2));
      return http.Response.fromStream(streamed);
    }
    var response = await send();
    if (response.statusCode == 401 && await _rotateRefreshToken()) {
      response = await send();
    }
    if (response.statusCode == 401) await tokenStore.clear();
    return _decodeResponse(response);
  }

  /// Reserves private object storage for a file shared in a conversation.
  Future<Map<String, dynamic>> createAttachmentUpload({
    required String conversationId,
    required int sizeBytes,
  }) async {
    if (sizeBytes < 1 || sizeBytes > 25 * 1024 * 1024) {
      throw const ChatApiException('Attachment must be between 1 byte and 25 MiB.');
    }
    final result = await _request(
      'POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments',
      body: {'sizeBytes': sizeBytes},
    );
    if (result['attachmentId'] is! String || result['uploadUrl'] is! String || result['headers'] is! Map) {
      throw const ChatApiException('The server returned an invalid attachment upload reservation.');
    }
    return result;
  }

  /// Uploads the selected file bytes to the private object store.
  Future<void> putAttachmentBytes({
    required String uploadUrl,
    required Map<String, String> headers,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
      throw const ChatApiException('Attachment size is invalid.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The attachment upload URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('PUT', uri)
        ..followRedirects = false
        ..headers.addAll(headers)
        ..bodyBytes = bytes;
      final response = await _client.send(request).timeout(const Duration(minutes: 2));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment upload failed (${response.statusCode}).',
          retryable: response.statusCode == 429 || response.statusCode >= 500);
      }
      await response.stream.drain<void>();
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not upload attachment bytes.', retryable: true);
    }
  }

  Future<void> completeAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}/complete');
  }

  /// Creates a resumable S3 multipart upload session (up to 500 MiB).
  Future<Map<String, dynamic>> createMultipartAttachmentUpload({
    required String conversationId,
    required int sizeBytes,
  }) async {
    if (sizeBytes < 1 || sizeBytes > 500 * 1024 * 1024) {
      throw const ChatApiException('Attachment must be between 1 byte and 500 MiB.');
    }
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart',
      body: {'sizeBytes': sizeBytes});
    if (result['attachmentId'] is! String ||
        result['partSizeBytes'] is! int || result['partCount'] is! int) {
      throw const ChatApiException('The server returned an invalid multipart upload session.');
    }
    return result;
  }

  /// Reconciles progress against S3 and obtains fresh URLs for missing parts.
  Future<Map<String, dynamic>> multipartAttachmentParts({
    required String conversationId,
    required String attachmentId,
    int from = 1,
    int count = 100,
  }) async {
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}/parts',
      body: {'from': from, 'count': count});
    if (result['completedParts'] is! List || result['uploadParts'] is! List) {
      throw const ChatApiException('The server returned invalid multipart progress.');
    }
    return result;
  }

  /// Uploads exactly one bounded part; the full file is never buffered.
  Future<void> putMultipartAttachmentPart({
    required String uploadUrl,
    required Map<String, String> headers,
    required List<int> bytes,
  }) async {
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      throw const ChatApiException('Multipart part size is invalid.');
    }
    final uri = Uri.tryParse(uploadUrl);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The multipart upload URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('PUT', uri)
        ..followRedirects = false
        ..headers.addAll(headers)
        ..bodyBytes = bytes;
      final response = await _client.send(request).timeout(const Duration(minutes: 3));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment part upload failed (${response.statusCode}).',
          retryable: response.statusCode == 403 || response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500);
      }
      await response.stream.drain<void>();
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not upload attachment part.', retryable: true);
    }
  }

  Future<void> completeMultipartAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}/complete');
  }

  Future<void> abortMultipartAttachmentUpload({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/multipart/${Uri.encodeComponent(attachmentId)}');
  }

  /// Downloads a file shared with the conversation.
  Future<List<int>> downloadAttachmentBytes({
    required String conversationId,
    required String attachmentId,
  }) async {
    final result = await _request('POST',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}/download');
    final url = result['downloadUrl'];
    if (url is! String) throw const ChatApiException('The server returned an invalid attachment download URL.');
    final uri = Uri.tryParse(url);
    if (uri == null || !_isAllowedAttachmentUrl(uri)) {
      throw const ChatApiException('The attachment download URL is not HTTPS or a local development URL.');
    }
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await _client.send(request).timeout(const Duration(minutes: 2));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatApiException('Attachment download failed (${response.statusCode}).',
          retryable: response.statusCode == 429 || response.statusCode >= 500);
      }
      const maxBytes = 25 * 1024 * 1024;
      if (response.contentLength != null && response.contentLength! > maxBytes) {
        throw const ChatApiException('Downloaded attachment exceeds the 25 MiB limit.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(const Duration(minutes: 2))) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const ChatApiException('Downloaded attachment exceeds the 25 MiB limit.');
        }
        bytes.add(chunk);
      }
      final result = bytes.takeBytes();
      if (result.isEmpty) {
        throw const ChatApiException('Downloaded attachment has an invalid size.');
      }
      return result;
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException('Could not download attachment bytes.', retryable: true);
    }
  }

  Future<void> deleteAttachment({
    required String conversationId,
    required String attachmentId,
  }) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/attachments/${Uri.encodeComponent(attachmentId)}');
  }

  bool _isAllowedAttachmentUrl(Uri uri) {
    if (uri.scheme == 'https') return true;
    if (uri.scheme != 'http') return false;
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1' ||
        host == 'minio' || host == '10.0.2.2' ||
        host.startsWith('10.') || host.startsWith('192.168.') ||
        RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.').hasMatch(host);
  }

  String _messagePath(String conversationId, {String? messageId, String? action}) {
    final base = '/conversations/${Uri.encodeComponent(conversationId)}/messages';
    final message = messageId == null ? '' : '/${Uri.encodeComponent(messageId)}';
    final suffix = action == null ? '' : '/$action';
    return '$base$message$suffix';
  }

  Future<void> deleteMessage({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId));
  }

  Future<void> setReaction({required String conversationId, required String messageId, required String emoji}) async {
    await _request('PUT', _messagePath(conversationId, messageId: messageId, action: 'reaction'), body: {'emoji': emoji});
  }
  Future<void> removeReaction({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId, action: 'reaction'));
  }
  Future<void> pinMessage({required String conversationId, required String messageId}) async {
    await _request('PUT', _messagePath(conversationId, messageId: messageId, action: 'pin'));
  }
  Future<void> unpinMessage({required String conversationId, required String messageId}) async {
    await _request('DELETE', _messagePath(conversationId, messageId: messageId, action: 'pin'));
  }

  Future<void> recordReceipt({required String conversationId, required String messageId, required String status}) async {
    await _request('POST', _messagePath(conversationId, messageId: messageId, action: 'receipt'),
      body: {'status': status});
  }

  Future<void> createDirectConversation(String username) async {
    await _request('POST', '/conversations',
      body: {'type': 'DIRECT', 'participantUsernames': [username]});
  }

  Future<String> createGroupConversation({
    required String title,
    required List<String> participantUsernames,
  }) async {
    final result = await _request('POST', '/conversations', body: {
      'type': 'GROUP',
      'title': title.trim(),
      'participantUsernames': participantUsernames,
    });
    final conversation = result['conversation'];
    if (conversation is! Map<String, dynamic> || conversation['id'] is! String) {
      throw const ChatApiException('The server returned an invalid group conversation.');
    }
    return conversation['id'] as String;
  }

  Future<Map<String, dynamic>> updateConversationPreferences(String conversationId, {bool? archived, String? mutedUntil, bool? pinned, bool clearMute = false}) async {
    final result = await _request('PATCH', '/conversations/${Uri.encodeComponent(conversationId)}/preferences', body: {
      if (archived != null) 'archived': archived,
      if (pinned != null) 'pinned': pinned,
      if (mutedUntil != null || clearMute) 'mutedUntil': mutedUntil,
    });
    final preferences = result['preferences'];
    if (preferences is! Map<String, dynamic>) throw const ChatApiException('The server returned invalid conversation preferences.');
    return preferences;
  }

  Future<void> updateGroupTitle(String conversationId, String title) async {
    await _request('PATCH', '/conversations/${Uri.encodeComponent(conversationId)}/group',
      body: {'title': title.trim()});
  }

  Future<void> addGroupMembers(String conversationId, List<String> usernames) async {
    await _request('POST', '/conversations/${Uri.encodeComponent(conversationId)}/members',
      body: {'usernames': usernames});
  }

  Future<void> updateGroupMemberRole(String conversationId, String username, String role) async {
    if (role != 'ADMIN' && role != 'MEMBER') {
      throw const ChatApiException('Unsupported group member role.');
    }
    await _request('PATCH',
      '/conversations/${Uri.encodeComponent(conversationId)}/members/${Uri.encodeComponent(username)}/role',
      body: {'role': role});
  }

  Future<void> leaveGroup(String conversationId) async {
    await _request('POST', '/conversations/${Uri.encodeComponent(conversationId)}/leave');
  }

  Future<void> transferGroupOwnership(String conversationId, String username) async {
    await _request('PATCH',
      '/conversations/${Uri.encodeComponent(conversationId)}/owner/${Uri.encodeComponent(username)}');
  }

  Future<void> removeGroupMember(String conversationId, String username) async {
    await _request('DELETE',
      '/conversations/${Uri.encodeComponent(conversationId)}/members/${Uri.encodeComponent(username)}');
  }

  Future<void> logout() {
    final existing = _logoutFuture;
    if (existing != null) return existing;
    _loggingOut = true;
    final operation = _performLogout();
    _logoutFuture = operation;
    return operation.whenComplete(() {
      if (identical(_logoutFuture, operation)) _logoutFuture = null;
    });
  }

  Future<void> _performLogout() async {
    try {
      // A refresh may already have rotated the server-side token. Wait for it
      // before reading the token to revoke, and prevent any new refresh from
      // starting while sign-out is in progress.
      final pendingRefresh = _refreshFuture;
      if (pendingRefresh != null) {
        try { await pendingRefresh; } catch (_) { /* Sign-out still proceeds. */ }
      }
      final refresh = tokenStore is RefreshTokenStore
          ? await (tokenStore as RefreshTokenStore).readRefresh() : null;
      if (refresh != null) {
        try {
          await _send('POST', '/auth/logout', body: {'refreshToken': refresh},
            authenticated: false);
        } catch (_) {
          // Local sign-out must still complete if the network is unavailable.
        }
      }
    } finally {
      try {
        await tokenStore.clear();
      } finally {
        _loggingOut = false;
      }
    }
  }

  /// Returns a usable access token for a new realtime handshake.
  /// Refreshes shortly before expiry so reconnects never reuse a stale JWT.
  Future<String?> realtimeAccessToken({Duration refreshSkew = const Duration(seconds: 60)}) async {
    if (_loggingOut) return null;
    var token = await tokenStore.read();
    if (_loggingOut || token == null || token.isEmpty) return null;
    var expiry = _jwtExpiry(token);
    if (expiry == null) return null;
    if (expiry.isAfter(DateTime.now().toUtc().add(refreshSkew))) {
      return _loggingOut ? null : token;
    }
    try {
      await _rotateRefreshToken();
    } on ChatApiException catch (error) {
      if (!error.retryable) return null;
    }
    token = await tokenStore.read();
    if (_loggingOut || token == null || token.isEmpty) return null;
    expiry = _jwtExpiry(token);
    if (expiry == null || !expiry.isAfter(DateTime.now().toUtc().add(const Duration(seconds: 5)))) return null;
    return token;
  }

  DateTime? _jwtExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      if (payload is! Map<String, dynamic> || payload['exp'] is! num) return null;
      return DateTime.fromMillisecondsSinceEpoch(((payload['exp'] as num) * 1000).round(), isUtc: true);
    } catch (_) {
      return null;
    }
  }

  bool _loggingOut = false;
  Future<void>? _logoutFuture;

  Future<bool> _rotateRefreshToken() {
    if (_loggingOut) return Future<bool>.value(false);
    if (_refreshFuture != null) return _refreshFuture!;
    final pending = _performRefresh();
    _refreshFuture = pending;
    return pending.whenComplete(() => _refreshFuture = null);
  }

  Future<bool> _performRefresh() async {
    if (tokenStore is! RefreshTokenStore) return false;
    try {
      final store = tokenStore as RefreshTokenStore;
      final refresh = await store.readRefresh();
      if (refresh == null || refresh.isEmpty) return false;
      final result = await _send('POST', '/auth/refresh',
        body: {'refreshToken': refresh}, authenticated: false);
      if (result.statusCode == 401 || result.statusCode == 403) {
        await tokenStore.clear();
        return false;
      }
      if (result.statusCode < 200 || result.statusCode >= 300) {
        _decodeResponse(result);
        await tokenStore.clear();
        return false;
      }
      final decoded = _decodeResponse(result);
      final access = decoded['accessToken'] as String?;
      final nextRefresh = decoded['refreshToken'] as String?;
      if (access == null || nextRefresh == null) {
        await tokenStore.clear();
        return false;
      }
      await store.write(access);
      await store.writeRefresh(nextRefresh);
      return true;
    } on ChatApiException catch (error) {
      if (error.retryable) rethrow;
      await tokenStore.clear();
      return false;
    } catch (_) {
      await tokenStore.clear();
      return false;
    }
  }

  Future<Map<String, dynamic>> _request(String method, String path,
      {Map<String, dynamic>? body, bool authenticated = true,
      bool allowRefresh = true}) async {
    final response = await _send(method, path, body: body, authenticated: authenticated);
    if (response.statusCode == 401 && authenticated && allowRefresh &&
        await _rotateRefreshToken()) {
      final retry = await _send(method, path, body: body, authenticated: true, allowDuringLogout: true);
      if (retry.statusCode == 401) await tokenStore.clear();
      return _decodeResponse(retry);
    }
    if (response.statusCode == 401 && authenticated) await tokenStore.clear();
    return _decodeResponse(response);
  }

  Future<http.Response> _send(String method, String path,
      {Map<String, dynamic>? body, bool authenticated = true,
      bool allowDuringLogout = false}) async {
    final token = authenticated ? await tokenStore.read() : null;
    if (authenticated && _loggingOut && !allowDuringLogout) {
      throw const ChatApiException('This session is signing out.');
    }
    final headers = <String, String>{'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token'};
    final uri = Uri.parse('$baseUrl$path');
    try {
      if (method == 'POST') {
        return await _client.post(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'PATCH') {
        return await _client.patch(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'PUT') {
        return await _client.put(uri, headers: headers, body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      }
      if (method == 'DELETE') {
        return await _client.delete(uri, headers: headers)
          .timeout(const Duration(seconds: 20));
      }
      return await _client.get(uri, headers: headers)
        .timeout(const Duration(seconds: 20));
    } on ChatApiException {
      rethrow;
    } catch (_) {
      throw const ChatApiException(
        'Could not reach Chat. Check your connection and API address.',
        retryable: true,
      );
    }
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    dynamic decoded;
    try {
      decoded = response.body.isEmpty ? <String, dynamic>{} : jsonDecode(response.body);
    } catch (_) {
      throw const ChatApiException('The server returned an invalid response.');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded is Map<String, dynamic> ? decoded['message'] : null;
      final readable = message is List ? message.join(', ') :
        message is String ? message : 'Request failed (${response.statusCode}).';
      throw ChatApiException(readable,
        retryable: response.statusCode == 429 || response.statusCode >= 500,
        statusCode: response.statusCode);
    }
    if (decoded is! Map<String, dynamic>) {
      throw const ChatApiException('The server returned an unexpected response.');
    }
    return decoded;
  }

  void dispose() => _client.close();
}