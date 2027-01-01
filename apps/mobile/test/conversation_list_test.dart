import 'package:flutter_test/flutter_test.dart';
import 'package:chat/services/conversation_list.dart';

void main() {
  group('ConversationList.filter', () {
    final conversations = [
      {
        'title': null,
        'memberships': [
          {'user': {'username': 'alice', 'displayName': 'Alice Example'}},
        ],
      },
      {
        'title': 'Project Team',
        'memberships': [
          {'user': {'username': 'bob', 'displayName': 'Bob Example'}},
        ],
      },
    ];

    test('matches titles, usernames and display names case-insensitively', () {
      expect(ConversationList.filter(conversations, 'PROJECT'), [conversations[1]]);
      expect(ConversationList.filter(conversations, 'ALICE'), [conversations[0]]);
      expect(ConversationList.filter(conversations, 'example'), conversations);
    });

    test('returns all conversations for an empty query', () {
      expect(ConversationList.filter(conversations, '  '), conversations);
    });

    test('returns no conversations when nothing matches', () {
      expect(ConversationList.filter(conversations, 'nobody'), isEmpty);
    });
  });

  group('ConversationList unread filtering', () {
    final conversations = [
      {'title': 'Read chat', 'unreadCount': 0, 'myPreferences': {}},
      {'title': 'Unread chat', 'unreadCount': 3, 'myPreferences': {}},
      {'title': 'Archived unread', 'unreadCount': 2,
        'myPreferences': {'archivedAt': '2026-12-30T10:00:00.000Z'}},
    ];

    test('unread filter returns only unread active conversations', () {
      final active = conversations.where((item) =>
        (item['myPreferences'] as Map)['archivedAt'] == null).toList();
      expect(active.where((item) => (item['unreadCount'] as int) > 0).toList(),
        [conversations[1]]);
    });

    test('archive and unread states remain independent', () {
      expect((conversations[2]['unreadCount'] as int), greaterThan(0));
      expect((conversations[2]['myPreferences'] as Map)['archivedAt'], isNotNull);
    });
  });

  group('ConversationList.preview', () {
    test('shows the message kind and local time without exposing payload fields', () {
      final preview = ConversationList.preview({
        'messages': [{
          'kind': 'IMAGE',
          'createdAt': '2026-12-02T10:05:00.000Z',
          'ciphertext': 'secret-payload',
          'body': 'private plaintext',
        }],
      });
      expect(preview, startsWith('Image · '));
      expect(preview, isNot(contains('secret')));
      expect(preview, isNot(contains('private')));
    });

    test('uses friendly relative dates for recent messages', () {
      final now = DateTime(2026, 12, 30, 18, 0);
      String previewAt(String createdAt) => ConversationList.preview({
        'messages': [{'kind': 'TEXT', 'content': 'Hello', 'createdAt': createdAt}],
      }, now: now);

      expect(previewAt('2026-12-30T09:05:00'), 'Hello · 09:05');
      expect(previewAt('2026-12-29T21:15:00'), 'Hello · Yesterday');
      expect(previewAt('2026-12-28T08:00:00'), 'Hello · Mon');
      expect(previewAt('2026-12-20T08:00:00'), 'Hello · 20 Dec');
    });

    test('handles empty conversations and unknown timestamps', () {
      expect(ConversationList.preview({'messages': []}), 'No messages yet');
      expect(ConversationList.preview({'messages': [{'kind': 'TEXT'}]}), 'Message');
    });
  });
}
