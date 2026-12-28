import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'chat_api.dart';

class AttachmentDownloadService {
  static const int maximumBytes = 25 * 1024 * 1024;
  Future<String> download({
    required ChatApi api, required String conversationId,
    required String attachmentId, required String fileName,
    required int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    if (expectedSizeBytes != null && expectedSizeBytes > maximumBytes) {
      throw const ChatApiException('Large-file streaming downloads are currently supported on Android and desktop. Web downloads are limited to 25 MiB.');
    }
    final bytes = await api.downloadAttachmentBytes(
      conversationId: conversationId, attachmentId: attachmentId,
    );
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save attachment', fileName: fileName,
      bytes: Uint8List.fromList(bytes),
    );
    if (path == null) throw const ChatApiException('Download was cancelled.');
    return path;
  }
}
