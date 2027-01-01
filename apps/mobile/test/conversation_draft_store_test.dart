import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:chat/services/conversation_draft_store.dart';
import 'package:flutter_test/flutter_test.dart';

class MemorySecureKeyValueStore implements SecureKeyValueStore {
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
  late MemorySecureKeyValueStore storage;
  late SecureConversationDraftStore drafts;

  setUp(() {
    storage = MemorySecureKeyValueStore();
    drafts = SecureConversationDraftStore(storage: storage);
  });

  test('stores and restores drafts under conversation-scoped secure keys', () async {
    await drafts.save('conversation-a', 'A private unsent note');
    await drafts.save('conversation-b', 'Another draft');

    expect(await drafts.read('conversation-a'), 'A private unsent note');
    expect(await drafts.read('conversation-b'), 'Another draft');
    expect(storage.values.keys, containsAll([
      'chat.draft.conversation-a',
      'chat.draft.conversation-b',
    ]));
  });

  test('persists completed attachment retry metadata without file bytes or signed URLs', () async {
    final pending = SecurePendingAttachmentStore(storage: storage);
    final record = PendingAttachmentRecord(
      clientMessageId: 'client-message-123', fileName: 'report.pdf',
      sizeBytes: 2048, sha256: List.filled(64, 'a').join(), caption: 'Quarterly report',
      submissionStarted: true, attachmentId: '00000000-0000-4000-8000-000000000123', uploaded: true,
    );
    await pending.save('conversation-a', record);
    final restored = await pending.read('conversation-a');
    expect(restored?.clientMessageId, record.clientMessageId);
    expect(restored?.attachmentId, record.attachmentId);
    expect(restored?.uploaded, isTrue);
    expect(storage.values['chat.pending-attachment.conversation-a'], isNot(contains('uploadUrl')));
    expect(storage.values['chat.pending-attachment.conversation-a'], isNot(contains('bytes')));
  });

  test('persists resumable multipart session and completed part numbers up to 500 MiB', () async {
    final pending = SecurePendingAttachmentStore(storage: storage);
    final record = PendingAttachmentRecord(
      clientMessageId: 'multipart-message-123', fileName: 'archive.zip',
      sizeBytes: 500 * 1024 * 1024, sha256: List.filled(64, '0').join(),
      caption: '', submissionStarted: false,
      attachmentId: '00000000-0000-4000-8000-000000000124', uploaded: false,
      completedParts: [1, 2, 8, 63],
    );
    await pending.save('conversation-large', record);
    final restored = await pending.read('conversation-large');
    expect(restored?.sizeBytes, 500 * 1024 * 1024);
    expect(restored?.attachmentId, record.attachmentId);
    expect(restored?.completedParts, [1, 2, 8, 63]);
    final json = jsonDecode(storage.values['chat.pending-attachment.conversation-large']!);
    expect(json['version'], 2);
    expect(json, isNot(contains('uploadUrl')));
    expect(json, isNot(contains('fileBytes')));
  });

  test('accepts a valid UUID attachment ID and rejects malformed IDs', () async {
    final pending = SecurePendingAttachmentStore(storage: storage);
    final valid = {
      'version': 1,
      'clientMessageId': 'client-message-123',
      'fileName': 'report.pdf',
      'sizeBytes': 2048,
      'sha256': 'a' * 64,
      'caption': '',
      'submissionStarted': true,
      'uploaded': true,
      'attachmentId': '00000000-0000-4000-8000-000000000123',
    };
    storage.values['chat.pending-attachment.valid'] = jsonEncode(valid);
    expect((await pending.read('valid'))?.attachmentId,
        '00000000-0000-4000-8000-000000000123');

    storage.values['chat.pending-attachment.invalid'] =
        jsonEncode({...valid, 'attachmentId': 'not-a-uuid'});
    expect(await pending.read('invalid'), isNull);
    expect(storage.values, isNot(contains('chat.pending-attachment.invalid')));
  });

  test('requires an attachment ID after upload is marked complete', () async {
    final pending = SecurePendingAttachmentStore(storage: storage);
    final incomplete = {
      'version': 1,
      'clientMessageId': 'client-message-123',
      'fileName': 'report.pdf',
      'sizeBytes': 2048,
      'sha256': 'a' * 64,
      'caption': '',
      'submissionStarted': true,
      'uploaded': true,
      'attachmentId': null,
    };
    storage.values['chat.pending-attachment.incomplete'] = jsonEncode(incomplete);
    expect(await pending.read('incomplete'), isNull);
  });

  test('drops malformed attachment retry metadata', () async {
    storage.values['chat.pending-attachment.conversation-a'] = '{"version":1,"uploaded":true}';
    final pending = SecurePendingAttachmentStore(storage: storage);
    expect(await pending.read('conversation-a'), isNull);
    expect(storage.values, isEmpty);
  });

  test('stale attachment completion cannot clear a newer retry record', () async {
    final pending = SecurePendingAttachmentStore(storage: storage);
    PendingAttachmentRecord record(String id) => PendingAttachmentRecord(
      clientMessageId: id, fileName: 'a.bin', sizeBytes: 1,
      sha256: 'b' * 64, caption: '', submissionStarted: false, uploaded: false,
    );
    await pending.save('conversation-a', record('client-first'));
    await pending.save('conversation-a', record('client-second'));
    await pending.clear('conversation-a', expectedClientMessageId: 'client-first');
    expect((await pending.read('conversation-a'))?.clientMessageId, 'client-second');
  });

  test('clearing one draft does not affect another conversation', () async {
    await drafts.save('conversation-a', 'Keep this');
    await drafts.save('conversation-b', 'Remove this');

    await drafts.clear('conversation-b');

    expect(await drafts.read('conversation-a'), 'Keep this');
    expect(await drafts.read('conversation-b'), isNull);
  });

  test('saving whitespace removes the stored draft', () async {
    await drafts.save('conversation-a', 'Draft');
    await drafts.save('conversation-a', '  \n  ');
    expect(await drafts.read('conversation-a'), isNull);
  });

  test('rejects oversized drafts and invalid conversation identifiers', () async {
    await expectLater(
      drafts.save('conversation-a', 'x' * 4001),
      throwsArgumentError,
    );
    expect(() => drafts.read('  '), throwsArgumentError);
    expect(storage.values, isEmpty);
  });

  test('reuses a pending message ID for the same payload across retries', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.getOrCreate('conversation-a', 'hello');
    final retry = await pending.getOrCreate('conversation-a', 'hello');

    expect(retry, first);
    expect(first, matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
  });

  test('restores queued text and reply metadata for offline delivery', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final id = await pending.getOrCreate(
      'conversation-a',
      'offline message',
      replyToMessageId: 'reply-message-1',
    );

    final restored = await pending.readPending('conversation-a');

    expect(restored?.id, id);
    expect(restored?.content, 'offline message');
    expect(restored?.replyToMessageId, 'reply-message-1');
  });

  test('does not replace an unresolved message when its reply target changes', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.getOrCreate(
      'conversation-a', 'same text', replyToMessageId: 'reply-one',
    );

    await expectLater(
      pending.getOrCreate('conversation-a', 'same text', replyToMessageId: 'reply-two'),
      throwsStateError,
    );

    final restored = await pending.readPending('conversation-a');
    expect(restored?.id, first);
    expect(restored?.replyToMessageId, 'reply-one');
  });

  test('migrates a legacy pending record without changing its retry ID', () async {
    storage.values['chat.pending-message.conversation-a'] = jsonEncode({
      'id': 'legacy-retry-123',
      'payload': base64UrlEncode('legacy text'.codeUnits),
    });
    final pending = SecurePendingMessageStore(storage: storage);

    final id = await pending.getOrCreate('conversation-a', 'legacy text');
    final restored = await pending.readPending('conversation-a');

    expect(id, 'legacy-retry-123');
    expect(restored?.content, 'legacy text');
  });

  test('restores and upgrades a legacy pending record when reconnecting', () async {
    storage.values['chat.pending-message.conversation-a'] = jsonEncode({
      'id': 'legacy-retry-123',
      'payload': base64UrlEncode('legacy text'.codeUnits),
    });
    final pending = SecurePendingMessageStore(storage: storage);

    final restored = await pending.readPending('conversation-a');

    expect(restored?.id, 'legacy-retry-123');
    expect(restored?.content, 'legacy text');
    expect(jsonDecode(storage.values['chat.pending-message.conversation-a']!)['version'], 3);
  });

  test('does not overwrite an unresolved pending message with edited text', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.getOrCreate('conversation-a', 'hello');

    await expectLater(
      pending.getOrCreate('conversation-a', 'hello again'),
      throwsStateError,
    );

    final restored = await pending.readPending('conversation-a');
    expect(restored?.id, first);
    expect(restored?.content, 'hello');
  });

  test('concurrent pending sends share one retry identity', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final ids = await Future.wait([
      pending.getOrCreate('conversation-a', 'same message'),
      pending.getOrCreate('conversation-a', 'same message'),
      pending.getOrCreate('conversation-a', 'same message'),
    ]);

    expect(ids.toSet(), hasLength(1));
  });

  test('corrupt pending metadata is replaced with a safe retry identity', () async {
    storage.values['chat.pending-message.conversation-a'] = 'not-json';
    final pending = SecurePendingMessageStore(storage: storage);
    final id = await pending.getOrCreate('conversation-a', 'hello');

    expect(id, matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
    expect(jsonDecode(storage.values['chat.pending-message.conversation-a']!)['messages'][0]['id'], id);
  });

  test('a stale completion cannot clear the current pending retry record', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final current = await pending.getOrCreate('conversation-a', 'message');

    await pending.clear('conversation-a', expectedId: 'stale-retry-id');

    expect((await pending.readPending('conversation-a'))?.id, current);
    expect(await pending.getOrCreate('conversation-a', 'message'), current);
  });

  test('pending retry metadata stores a payload fingerprint, not raw text', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    await pending.getOrCreate('conversation-a', 'private message text');

    expect(storage.values['chat.pending-message.conversation-a'],
      isNot(contains('private message text')));
  });

  test('queues multiple offline messages in insertion order with distinct identities', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.enqueue('conversation-a', 'first message');
    final second = await pending.enqueue(
      'conversation-a', 'second message', replyToMessageId: 'reply-2',
    );

    final queue = await pending.readPendingMessages('conversation-a');
    expect(queue.map((record) => record.id), [first, second]);
    expect(queue.map((record) => record.content), ['first message', 'second message']);
    expect(queue.last.replyToMessageId, 'reply-2');
    expect(first, isNot(second));
  });

  test('acknowledging the queue head preserves later messages', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.enqueue('conversation-a', 'first');
    final second = await pending.enqueue('conversation-a', 'second');
    await pending.clear('conversation-a', expectedId: first);

    final queue = await pending.readPendingMessages('conversation-a');
    expect(queue, hasLength(1));
    expect(queue.single.id, second);
    expect(queue.single.content, 'second');
  });

  test('queue survives a failed head and refuses to exceed its safe bound', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.enqueue('conversation-a', 'head');
    final second = await pending.enqueue('conversation-a', 'tail');
    expect((await pending.readPendingMessages('conversation-a')).map((r) => r.id),
        [first, second]);
    for (var i = 2; i < SecurePendingMessageStore.maximumQueuedMessages; i++) {
      await pending.enqueue('conversation-a', 'message $i');
    }
    await expectLater(
      pending.enqueue('conversation-a', 'overflow'),
      throwsStateError,
    );
    expect(await pending.readPendingMessages('conversation-a'),
        hasLength(SecurePendingMessageStore.maximumQueuedMessages));
  });

  test('migrates a version 2 pending message into the ordered queue', () async {
    final content = 'version two pending';
    final replyTo = 'reply-legacy';
    final fingerprint = sha256.convert(utf8.encode(jsonEncode({
      'content': content,
      'replyToMessageId': replyTo,
    }))).toString();
    storage.values['chat.pending-message.conversation-a'] = jsonEncode({
      'version': 2,
      'id': 'legacy-v2-id-123',
      'fingerprint': fingerprint,
      'content': base64UrlEncode(utf8.encode(content)),
      'replyToMessageId': replyTo,
    });
    final pending = SecurePendingMessageStore(storage: storage);

    final queue = await pending.readPendingMessages('conversation-a');

    expect(queue.single.id, 'legacy-v2-id-123');
    expect(queue.single.content, content);
    expect(queue.single.replyToMessageId, replyTo);
    expect(jsonDecode(storage.values['chat.pending-message.conversation-a']!)['version'], 3);
  });

  test('clearing pending identity starts a new send identity', () async {
    final pending = SecurePendingMessageStore(storage: storage);
    final first = await pending.getOrCreate('conversation-a', 'hello');
    await pending.clear('conversation-a', expectedId: first);
    final next = await pending.getOrCreate('conversation-a', 'hello');

    expect(next, isNot(first));
  });
}
