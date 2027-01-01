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

  group('ConversationList.filterByStatus', () {
    final conversations = [
      {'title': 'Read chat', 'unreadCount': 0, 'myPreferences': <String, dynamic>{}},
      {'title': 'Unread chat', 'unreadCount': 3, 'myPreferences': <String, dynamic>{}},
      {'title': 'Archived unread', 'unreadCount': 2,
        'myPreferences': <String, dynamic>{'archivedAt': '2026-12-30T10:00:00.000Z'}},
    ];

    test('returns every active conversation by default', () {
      expect(ConversationList.filterByStatus(conversations),
        [conversations[0], conversations[1]]);
    });

    test('unread filter returns only unread active conversations', () {
      expect(ConversationList.filterByStatus(conversations, unreadOnly: true),
        [conversations[1]]);
    });

    test('archived filter is separate from unread filtering', () {
      expect(ConversationList.filterByStatus(conversations, archived: true),
        [conversations[2]]);
      expect(ConversationList.filterByStatus(
        conversations, archived: true, unreadOnly: true),
        [conversations[2]]);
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
