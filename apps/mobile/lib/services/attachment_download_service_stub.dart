import 'dart:html' as html;
import 'package:file_picker/file_picker.dart';
import 'chat_api.dart';

class AttachmentDownloadService {
  Future<String> download({
    required ChatApi api, required String conversationId,
    required String attachmentId, required String fileName,
    required int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    final url = await api.attachmentDownloadUrl(
      conversationId: conversationId, attachmentId: attachmentId,
    );
    final safeName = fileName.replaceAll('/', '_').replaceAll('\\', '_')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '_');
    final anchor = html.AnchorElement(href: url)
      ..download = safeName
      ..style.display = 'none';
    html.document.body?.children.add(anchor);
    anchor.click();
    anchor.remove();
    return 'Browser downloads · $safeName';
  }
}
