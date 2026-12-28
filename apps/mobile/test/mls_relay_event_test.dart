import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chat/services/mls_protocol.dart';

void main() {
  test('validates MLS relay event digest and preserves opaque bytes', () {
    final bytes = Uint8List.fromList([3, 4, 5]);
    final event = MlsRelayEvent(
      id: '00000000-0000-4000-8000-000000000011',
      conversationId: '00000000-0000-4000-8000-000000000012',
      senderId: '00000000-0000-4000-8000-000000000013',
      senderDeviceId: '00000000-0000-4000-8000-000000000014',
      clientEventId: 'client_event_01',
      eventType: 'COMMIT',
      epoch: 7,
      payloadSha256: sha256.convert(bytes).toString(),
      payload: bytes,
      createdAt: DateTime.utc(2026, 12, 25),
    );
    final returned = event.payload;
    returned[0] = 0;
    expect(event.payload, bytes);
  });

  test('relay page preserves an opaque cursor and immutable event list', () {
    final page = MlsRelayEventPage(
      events: const [],
      nextCursor: 'cursor_123',
    );
    expect(page.events, isEmpty);
    expect(page.nextCursor, 'cursor_123');
  });

  test('rejects an invalid relay page cursor', () {
    expect(() => MlsRelayEventPage(
      events: const [],
      nextCursor: 'cursor with spaces',
    ), throwsArgumentError);
  });

  test('rejects a relay payload with a mismatched digest', () {
    expect(() => MlsRelayEvent(
      id: '00000000-0000-4000-8000-000000000011',
      conversationId: '00000000-0000-4000-8000-000000000012',
      senderId: '00000000-0000-4000-8000-000000000013',
      senderDeviceId: '00000000-0000-4000-8000-000000000014',
      clientEventId: 'client_event_01',
      eventType: 'WELCOME',
      epoch: 0,
      payloadSha256: List.filled(64, 'a').join(),
      payload: Uint8List.fromList([1]),
      createdAt: DateTime.utc(2026, 12, 25),
    ), throwsArgumentError);
  });

  test('parses canonical wire payload from relay JSON', () {
    final bytes = Uint8List.fromList([8, 9]);
    final parsed = MlsRelayEvent.fromJson({
      'id': '00000000-0000-4000-8000-000000000011',
      'conversationId': '00000000-0000-4000-8000-000000000012',
      'senderId': '00000000-0000-4000-8000-000000000013',
      'senderDeviceId': '00000000-0000-4000-8000-000000000014',
      'clientEventId': 'client_event_02',
      'eventType': 'WELCOME',
      'epoch': 0,
      'payloadSha256': sha256.convert(bytes).toString(),
      'payload': base64Encode(bytes),
      'createdAt': '2026-12-25T00:00:00.000Z',
    });
    expect(parsed.payload, bytes);
  });
}
