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

    test('handles empty conversations and unknown timestamps', () {
      expect(ConversationList.preview({'messages': []}), 'No messages yet');
      expect(ConversationList.preview({'messages': [{'kind': 'TEXT'}]}), 'Message');
    });
  });
}
