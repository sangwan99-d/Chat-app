import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const int maxMlsApplicationMessageBytes = 256 * 1024;
const int maxMlsRelayEventBytes = 256 * 1024;
const int maxMlsRelayEventBase64Characters =
    ((maxMlsRelayEventBytes + 2) ~/ 3) * 4;

/// MLS application envelope. Bytes are opaque RFC 9420 protocol data; callers
/// must not parse, mutate, log or display them as plaintext.
class MlsApplicationEnvelope {
  MlsApplicationEnvelope({
    required this.envelopeId,
    required this.protocolVersion,
    required Uint8List serializedMessage,
  }) : _serializedMessage = Uint8List.fromList(serializedMessage) {
    _requireId(envelopeId, 'envelopeId');
    if (protocolVersion != 1) {
      throw ArgumentError.value(
        protocolVersion,
        'protocolVersion',
        'Unsupported MLS version.',
      );
    }
    if (_serializedMessage.isEmpty ||
        _serializedMessage.length > maxMlsApplicationMessageBytes) {
      throw ArgumentError(
        'MLS application message must contain 1 byte to 256 KiB.',
      );
    }
  }

  final String envelopeId;
  final int protocolVersion;
  final Uint8List _serializedMessage;
  Uint8List get serializedMessage => Uint8List.fromList(_serializedMessage);
}

/// Account/device binding material supplied by the authenticated account
/// service. The crypto adapter must verify the attestation before use.
/// This object does not itself prove identity or establish trust.
class MlsDeviceCredential {
  MlsDeviceCredential({
    required this.accountId,
    required this.deviceId,
    required this.credentialVersion,
    required Uint8List mlsCredential,
    required Uint8List serverAttestation,
    required this.expiresAtEpochSeconds,
  })  : _mlsCredential = Uint8List.fromList(mlsCredential),
        _serverAttestation = Uint8List.fromList(serverAttestation) {
    _requireId(accountId, 'accountId');
    _requireId(deviceId, 'deviceId');
    if (credentialVersion != 1) {
      throw ArgumentError.value(credentialVersion, 'credentialVersion');
    }
    if (_mlsCredential.isEmpty ||
        _mlsCredential.length > 4096 ||
        _serverAttestation.isEmpty ||
        _serverAttestation.length > 4096) {
      throw ArgumentError('Credential and attestation must be 1–4096 bytes.');
    }
    if (expiresAtEpochSeconds <= 0 ||
        expiresAtEpochSeconds > 253402300799) {
      throw ArgumentError.value(
        expiresAtEpochSeconds,
        'expiresAtEpochSeconds',
      );
    }
  }

  final String accountId;
  final String deviceId;
  final int credentialVersion;
  final Uint8List _mlsCredential;
  final Uint8List _serverAttestation;
  final int expiresAtEpochSeconds;

  Uint8List get mlsCredential => Uint8List.fromList(_mlsCredential);
  Uint8List get serverAttestation => Uint8List.fromList(_serverAttestation);
}

/// Opaque serialized OpenMLS group state. It must be encrypted at rest and
/// may only be restored by the matching pinned OpenMLS version.
class MlsGroupSnapshot {
  MlsGroupSnapshot({
    required Uint8List groupId,
    required this.revision,
    required Uint8List serializedState,
  })  : _groupId = Uint8List.fromList(groupId),
        _serializedState = Uint8List.fromList(serializedState) {
    if (_groupId.isEmpty || _groupId.length > 255) {
      throw ArgumentError('MLS group ID must be 1–255 bytes.');
    }
    if (revision < 0) throw ArgumentError.value(revision, 'revision');
    if (_serializedState.isEmpty || _serializedState.length > 16 * 1024 * 1024) {
      throw ArgumentError('Serialized MLS state must be 1 byte to 16 MiB.');
    }
  }

  final Uint8List _groupId;
  final int revision;
  final Uint8List _serializedState;
  Uint8List get groupId => Uint8List.fromList(_groupId);
  Uint8List get serializedState => Uint8List.fromList(_serializedState);
}

enum MlsStoreCommitResult { committed, revisionConflict, alreadyProcessed }

/// Required durable persistence contract. State, revision and replay marker
/// must commit atomically. Implementations must encrypt at rest, detect
/// rollback, serialize concurrent updates per group and fail closed.
abstract interface class MlsStateStore {
  Future<MlsGroupSnapshot?> readGroup(Uint8List groupId);

  Future<MlsStoreCommitResult> commitGroup({
    required Uint8List groupId,
    required int expectedRevision,
    required Uint8List nextSerializedState,
    required String processedEnvelopeId,
  });

  Future<bool> hasProcessedEnvelope({
    required Uint8List groupId,
    required String envelopeId,
  });

  Future<void> deleteGroup(Uint8List groupId);
}

/// Platform-neutral OpenMLS adapter contract. No production implementation
/// is registered; this contract intentionally cannot be mistaken for the
/// previous Signal/Double-Ratchet interface.
abstract interface class MlsEngine {
  Future<MlsDeviceCredential> createOrLoadDeviceCredential({
    required String accountId,
    required String deviceId,
  });

  Future<Uint8List> createKeyPackage({
    required MlsDeviceCredential credential,
  });

  Future<Uint8List> createGroup({
    required MlsDeviceCredential credential,
    required MlsStateStore store,
  });

  Future<void> joinGroup({
    required Uint8List welcomeMessage,
    required MlsDeviceCredential credential,
    required MlsStateStore store,
  });

  /// Authenticated MLS application message. Implementations must persist the
  /// advanced group state before returning the envelope.
  Future<MlsApplicationEnvelope> encrypt({
    required Uint8List groupId,
    required Uint8List plaintext,
    required MlsStateStore store,
  });

  /// Reject duplicates, stale epochs and invalid authentication. The updated
  /// state and replay marker must commit before plaintext is returned.
  Future<Uint8List> decrypt({
    required Uint8List groupId,
    required MlsApplicationEnvelope envelope,
    required MlsStateStore store,
  });

  Future<String> identityFingerprint({
    required String accountId,
    required String deviceId,
  });
}

/// A one-time public MLS KeyPackage claimed from the server relay.
/// It is not a verified identity: the OpenMLS engine must validate it.
class MlsKeyPackageClaim {
  MlsKeyPackageClaim({
    required this.deviceId,
    required this.packageId,
    required this.packageHash,
    required Uint8List serializedPackage,
  }) : _serializedPackage = Uint8List.fromList(serializedPackage) {
    _requireId(deviceId, 'deviceId');
    _requireId(packageId, 'packageId');
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(packageHash)) {
      throw ArgumentError.value(
        packageHash,
        'packageHash',
        'Must be a SHA-256 hex digest.',
      );
    }
    if (_serializedPackage.isEmpty || _serializedPackage.length > 24 * 1024) {
      throw ArgumentError('MLS KeyPackage must be 1 byte to 24 KiB.');
    }
    final actualHash = sha256.convert(_serializedPackage).toString();
    if (actualHash != packageHash) {
      throw ArgumentError.value(
        packageHash,
        'packageHash',
        'Does not match package bytes.',
      );
    }
  }

  final String deviceId;
  final String packageId;
  final String packageHash;
  final Uint8List _serializedPackage;
  Uint8List get serializedPackage => Uint8List.fromList(_serializedPackage);

  factory MlsKeyPackageClaim.fromJson(Map<String, dynamic> json) {
    final deviceId = json['deviceId'];
    final packageId = json['packageId'];
    final packageHash = json['packageHash'];
    final encoded = json['keyPackage'];
    if (deviceId is! String ||
        !_isSafeMlsId(deviceId) ||
        packageId is! String ||
        !_isSafeMlsId(packageId) ||
        packageHash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(packageHash) ||
        encoded is! String ||
        encoded.isEmpty ||
        encoded.length > 32768) {
      throw const FormatException('Malformed MLS KeyPackage claim.');
    }

    late final Uint8List bytes;
    try {
      bytes = Uint8List.fromList(base64Decode(encoded));
    } on FormatException {
      throw const FormatException('Malformed MLS KeyPackage base64.');
    }
    if (bytes.isEmpty ||
        bytes.length > 24 * 1024 ||
        base64Encode(bytes) != encoded) {
      throw const FormatException('Malformed MLS KeyPackage bytes.');
    }
    if (sha256.convert(bytes).toString() != packageHash) {
      throw const FormatException('MLS KeyPackage hash does not match its bytes.');
    }
    return MlsKeyPackageClaim(
      deviceId: deviceId,
      packageId: packageId,
      packageHash: packageHash,
      serializedPackage: bytes,
    );
  }
}

/// Opaque group-control event fetched from the MLS relay. The caller must
/// pass these bytes to OpenMLS for authentication and epoch validation.
class MlsRelayEvent {
  MlsRelayEvent({
    required this.id,
    required this.conversationId,
    required this.senderId,
    required this.senderDeviceId,
    required this.clientEventId,
    required this.eventType,
    required this.epoch,
    required this.payloadSha256,
    required Uint8List payload,
    required this.createdAt,
  }) : _payload = Uint8List.fromList(payload) {
    for (final entry in <String, String>{
      'id': id,
      'conversationId': conversationId,
      'senderId': senderId,
      'senderDeviceId': senderDeviceId,
    }.entries) {
      if (!_isUuid(entry.value)) {
        throw ArgumentError.value(
          entry.value,
          entry.key,
          'Expected a canonical UUID.',
        );
      }
    }
    if (!_isSafeMlsId(clientEventId)) {
      throw ArgumentError.value(clientEventId, 'clientEventId');
    }
    if (eventType != 'WELCOME' && eventType != 'COMMIT') {
      throw ArgumentError.value(eventType, 'eventType');
    }
    if (epoch < 0 || epoch > 2147483647) {
      throw ArgumentError.value(epoch, 'epoch');
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(payloadSha256)) {
      throw ArgumentError.value(payloadSha256, 'payloadSha256');
    }
    if (_payload.isEmpty || _payload.length > maxMlsRelayEventBytes) {
      throw ArgumentError('MLS relay payload must be 1 byte to 256 KiB.');
    }
    if (sha256.convert(_payload).toString() != payloadSha256) {
      throw ArgumentError('MLS relay payload digest mismatch.');
    }
  }

  final String id;
  final String conversationId;
  final String senderId;
  final String senderDeviceId;
  final String clientEventId;
  final String eventType;
  final int epoch;
  final String payloadSha256;
  final DateTime createdAt;
  final Uint8List _payload;
  Uint8List get payload => Uint8List.fromList(_payload);

  factory MlsRelayEvent.fromJson(Map<String, dynamic> json) {
    final payload = json['payload'];
    final createdAt = json['createdAt'];
    if (payload is! String ||
        payload.isEmpty ||
        payload.length > maxMlsRelayEventBase64Characters ||
        createdAt is! String) {
      throw const FormatException('Malformed MLS relay event.');
    }
    late final Uint8List bytes;
    late final DateTime timestamp;
    try {
      bytes = Uint8List.fromList(base64Decode(payload));
      timestamp = DateTime.parse(createdAt);
    } on FormatException {
      throw const FormatException('Malformed MLS relay event encoding.');
    }
    if (bytes.isEmpty ||
        bytes.length > maxMlsRelayEventBytes ||
        base64Encode(bytes) != payload) {
      throw const FormatException('Non-canonical or oversized MLS relay event payload.');
    }
    try {
      return MlsRelayEvent(
        id: json['id'] as String,
        conversationId: json['conversationId'] as String,
        senderId: json['senderId'] as String,
        senderDeviceId: json['senderDeviceId'] as String,
        clientEventId: json['clientEventId'] as String,
        eventType: json['eventType'] as String,
        epoch: json['epoch'] as int,
        payloadSha256: json['payloadSha256'] as String,
        payload: bytes,
        createdAt: timestamp,
      );
    } catch (_) {
      throw const FormatException('MLS relay event failed validation.');
    }
  }
}

/// One bounded page from the MLS control-event relay. The cursor is opaque;
/// callers should pass it unchanged to the next request.
class MlsRelayEventPage {
  MlsRelayEventPage({
    required List<MlsRelayEvent> events,
    required this.nextCursor,
  }) : events = List.unmodifiable(events) {
    final cursor = nextCursor;
    if (cursor != null && !_isUuid(cursor)) {
      throw ArgumentError.value(cursor, 'nextCursor', 'Invalid relay cursor.');
    }
    if (this.events.length > 50) {
      throw ArgumentError('An MLS relay page cannot contain more than 50 events.');
    }
    final ids = this.events.map((event) => event.id).toSet();
    if (ids.length != this.events.length) {
      throw ArgumentError('An MLS relay page cannot contain duplicate event IDs.');
    }
    if (nextCursor != null &&
        (this.events.isEmpty || this.events.last.id != nextCursor)) {
      throw ArgumentError('The next cursor must identify the last event in the page.');
    }
  }

  final List<MlsRelayEvent> events;
  final String? nextCursor;
}

bool _isUuid(String value) =>
    RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(value);

bool _isSafeMlsId(String value) =>
    value.isNotEmpty &&
    value.length <= 128 &&
    RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value);

void _requireId(String value, String name) {
  if (!_isSafeMlsId(value)) {
    throw ArgumentError.value(
      value,
      name,
      'Must be a safe 1–128 character identifier.',
    );
  }
}
