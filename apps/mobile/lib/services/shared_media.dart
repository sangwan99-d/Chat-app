import 'dart:convert';

enum SharedMediaKind { all, image, video, audio, file }

class SharedMediaItem {
  const SharedMediaItem({
    required this.message,
    required this.name,
    required this.kind,
    required this.sizeBytes,
    required this.createdAt,
  });

  final Map<String, dynamic> message;
  final String name;
  final SharedMediaKind kind;
  final int? sizeBytes;
  final DateTime? createdAt;

  static SharedMediaItem? fromMessage(Map<String, dynamic> message) {
    if (message['kind'] != 'FILE' || message['deletedAt'] != null) return null;
    try {
      final raw = jsonDecode(message['content'] as String? ?? '');
      if (raw is! Map<String, dynamic>) return null;
      if (raw['attachmentId'] is! String || (raw['attachmentId'] as String).isEmpty) {
        return null;
      }
      final suppliedName = (raw['name'] as String? ?? '').trim();
      final name = suppliedName.isEmpty ? 'Attachment' : suppliedName;
      final extension = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      final kind = const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'avif'}
              .contains(extension)
          ? SharedMediaKind.image
          : const {'mp4', 'mov', 'm4v', 'webm', 'mkv'}
                  .contains(extension)
              ? SharedMediaKind.video
              : const {'mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'}
                      .contains(extension)
                  ? SharedMediaKind.audio
                  : SharedMediaKind.file;
      return SharedMediaItem(
        message: Map<String, dynamic>.unmodifiable(message),
        name: name,
        kind: kind,
        sizeBytes: (raw['sizeBytes'] as num?)?.toInt(),
        createdAt: DateTime.tryParse(message['createdAt']?.toString() ?? ''),
      );
    } catch (_) {
      return null;
    }
  }

  static List<SharedMediaItem> fromMessages(Iterable<Map<String, dynamic>> messages) {
    final items = messages.map(SharedMediaItem.fromMessage)
        .whereType<SharedMediaItem>().toList();
    items.sort((a, b) {
      final aDate = a.createdAt;
      final bDate = b.createdAt;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    return items;
  }
}
