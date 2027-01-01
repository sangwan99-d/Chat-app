import 'package:flutter_test/flutter_test.dart';
import 'package:chat_mobile/services/shared_media.dart';

void main() {
  Map<String, dynamic> file(String name, String id, {String? date, int? size}) => {
    'id': id,
    'kind': 'FILE',
    'content': '{"attachmentId":"att-$id","name":"$name","sizeBytes":$size}',
    if (date != null) 'createdAt': date,
  };

  group('SharedMediaItem', () {
    test('classifies common media extensions case-insensitively', () {
      expect(SharedMediaItem.fromMessage(file('Photo.JPEG', '1'))!.kind,
        SharedMediaKind.image);
      expect(SharedMediaItem.fromMessage(file('clip.MP4', '2'))!.kind,
        SharedMediaKind.video);
      expect(SharedMediaItem.fromMessage(file('voice.M4A', '3'))!.kind,
        SharedMediaKind.audio);
      expect(SharedMediaItem.fromMessage(file('archive.zip', '4'))!.kind,
        SharedMediaKind.file);
    });

    test('ignores deleted, non-file and malformed attachments', () {
      expect(SharedMediaItem.fromMessage({
        'kind': 'FILE', 'deletedAt': '2027-01-01', 'content': '{}',
      }), isNull);
      expect(SharedMediaItem.fromMessage({'kind': 'TEXT', 'content': 'hello'}), isNull);
      expect(SharedMediaItem.fromMessage({'kind': 'FILE', 'content': 'not-json'}), isNull);
      expect(SharedMediaItem.fromMessage({
        'kind': 'FILE', 'content': '{"name":"missing id"}',
      }), isNull);
    });

    test('sorts newest first and preserves attachment metadata', () {
      final items = SharedMediaItem.fromMessages([
        file('older.png', 'old', date: '2026-12-30T10:00:00Z', size: 1200),
        file('newer.pdf', 'new', date: '2026-12-31T10:00:00Z', size: 4200),
      ]);
      expect(items.map((item) => item.name).toList(), ['newer.pdf', 'older.png']);
      expect(items.last.sizeBytes, 1200);
    });
  });
}
