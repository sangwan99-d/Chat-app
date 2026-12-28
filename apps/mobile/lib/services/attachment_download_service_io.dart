import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'chat_api.dart';

class AttachmentDownloadService {
  static const int maximumBytes = 500 * 1024 * 1024;

  Future<String> download({
    required ChatApi api, required String conversationId,
    required String attachmentId, required String fileName,
    required int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    if (!RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}
    final directory = await getApplicationSupportDirectory();
    final downloadDirectory = Directory('${directory.path}/Chat Downloads');
    await downloadDirectory.create(recursive: true);
    final safeName = fileName.replaceAll('/', '_').replaceAll('\\', '_')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '_');
    final partial = File('${downloadDirectory.path}/.$attachmentId.part');
    final target = File('${downloadDirectory.path}/$attachmentId-$safeName');
    if (await target.exists()) {
      final length = await target.length();
      if (expectedSizeBytes != null && length == expectedSizeBytes) return target.path;
      await target.delete();
    }

    final client = http.Client();
    try {
      Object? lastError;
      for (var attempt = 1; attempt <= 4; attempt++) {
        try {
          var offset = await partial.exists() ? await partial.length() : 0;
          if (offset > maximumBytes || (expectedSizeBytes != null && offset > expectedSizeBytes)) {
            await partial.delete();
            offset = 0;
          }
          final url = await api.attachmentDownloadUrl(
            conversationId: conversationId, attachmentId: attachmentId,
          );
          final request = http.Request('GET', Uri.parse(url))..followRedirects = false;
          if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
          final response = await client.send(request).timeout(const Duration(minutes: 3));
          final append = offset > 0 && response.statusCode == 206;
          if (response.statusCode != 200 && !append) {
            if (offset > 0 && response.statusCode == 416) {
              final current = await partial.length();
              if (expectedSizeBytes != null && current == expectedSizeBytes) break;
              await partial.delete();
              throw const ChatApiException('The partial download expired; restarting it.', retryable: true);
            }
            throw ChatApiException('Attachment download failed (${response.statusCode}).',
              retryable: response.statusCode == 403 || response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500);
          }
          if (offset > 0 && response.statusCode == 200) offset = 0;
          final file = await partial.open(mode: append ? FileMode.append : FileMode.write);
          var received = offset;
          try {
            await for (final chunk in response.stream.timeout(const Duration(minutes: 3))) {
              received += chunk.length;
              if (received > maximumBytes ||
                  (expectedSizeBytes != null && received > expectedSizeBytes)) {
                throw const ChatApiException('Downloaded attachment exceeded its declared size.');
              }
              await file.writeFrom(chunk);
              onProgress?.call(received, expectedSizeBytes);
            }
            await file.flush();
          } finally {
            await file.close();
          }
          final actual = await partial.length();
          if (expectedSizeBytes != null && actual != expectedSizeBytes) {
            throw const ChatApiException('Download interrupted; the partial file is saved for resume.', retryable: true);
          }
          if (actual < 1) throw const ChatApiException('Downloaded attachment is empty.');
          await partial.rename(target.path);
          lastError = null;
          break;
        } catch (error) {
          lastError = error;
          if (attempt == 4 || (error is ChatApiException && !error.retryable)) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt * attempt));
        }
      }
      if (lastError != null) throw lastError;
      if (!await target.exists()) {
        // A complete partial may be left after a 416 response.
        if (await partial.exists() && expectedSizeBytes != null &&
            await partial.length() == expectedSizeBytes) {
          await partial.rename(target.path);
        } else {
          throw const ChatApiException('Download did not finish. Retry to resume.');
        }
      }
      final chosen = await FilePicker.platform.saveFile(fileName: safeName);
      if (chosen != null && chosen.isNotEmpty && chosen != target.path) {
        final output = File(chosen);
        await output.parent.create(recursive: true);
        final sink = output.openWrite();
        await sink.addStream(target.openRead());
        await sink.flush();
        await sink.close();
        return output.path;
      }
      return target.path;
    } finally {
      client.close();
    }
  }
}
)
        .hasMatch(attachmentId)) {
      throw const ChatApiException('Attachment identifier is invalid.');
    }
    if (expectedSizeBytes != null &&
        (expectedSizeBytes < 1 || expectedSizeBytes > maximumBytes)) {
      throw const ChatApiException('This attachment exceeds the 500 MiB download limit.');
    }
    final directory = await getApplicationSupportDirectory();
    final downloadDirectory = Directory('${directory.path}/Chat Downloads');
    await downloadDirectory.create(recursive: true);
    final safeName = fileName.replaceAll('/', '_').replaceAll('\\', '_')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '_');
    final partial = File('${downloadDirectory.path}/.$attachmentId.part');
    final target = File('${downloadDirectory.path}/$attachmentId-$safeName');
    if (await target.exists()) {
      final length = await target.length();
      if (expectedSizeBytes != null && length == expectedSizeBytes) return target.path;
      await target.delete();
    }

    final client = http.Client();
    try {
      Object? lastError;
      for (var attempt = 1; attempt <= 4; attempt++) {
        try {
          var offset = await partial.exists() ? await partial.length() : 0;
          if (offset > maximumBytes || (expectedSizeBytes != null && offset > expectedSizeBytes)) {
            await partial.delete();
            offset = 0;
          }
          final url = await api.attachmentDownloadUrl(
            conversationId: conversationId, attachmentId: attachmentId,
          );
          final request = http.Request('GET', Uri.parse(url))..followRedirects = false;
          if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
          final response = await client.send(request).timeout(const Duration(minutes: 3));
          final append = offset > 0 && response.statusCode == 206;
          if (response.statusCode != 200 && !append) {
            if (offset > 0 && response.statusCode == 416) {
              final current = await partial.length();
              if (expectedSizeBytes != null && current == expectedSizeBytes) break;
              await partial.delete();
              throw const ChatApiException('The partial download expired; restarting it.', retryable: true);
            }
            throw ChatApiException('Attachment download failed (${response.statusCode}).',
              retryable: response.statusCode == 403 || response.statusCode == 408 || response.statusCode == 429 || response.statusCode >= 500);
          }
          if (offset > 0 && response.statusCode == 200) offset = 0;
          final file = await partial.open(mode: append ? FileMode.append : FileMode.write);
          var received = offset;
          try {
            await for (final chunk in response.stream.timeout(const Duration(minutes: 3))) {
              received += chunk.length;
              if (received > maximumBytes ||
                  (expectedSizeBytes != null && received > expectedSizeBytes)) {
                throw const ChatApiException('Downloaded attachment exceeded its declared size.');
              }
              await file.writeFrom(chunk);
              onProgress?.call(received, expectedSizeBytes);
            }
            await file.flush();
          } finally {
            await file.close();
          }
          final actual = await partial.length();
          if (expectedSizeBytes != null && actual != expectedSizeBytes) {
            throw const ChatApiException('Download interrupted; the partial file is saved for resume.', retryable: true);
          }
          if (actual < 1) throw const ChatApiException('Downloaded attachment is empty.');
          await partial.rename(target.path);
          lastError = null;
          break;
        } catch (error) {
          lastError = error;
          if (attempt == 4 || (error is ChatApiException && !error.retryable)) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt * attempt));
        }
      }
      if (lastError != null) throw lastError;
      if (!await target.exists()) {
        // A complete partial may be left after a 416 response.
        if (await partial.exists() && expectedSizeBytes != null &&
            await partial.length() == expectedSizeBytes) {
          await partial.rename(target.path);
        } else {
          throw const ChatApiException('Download did not finish. Retry to resume.');
        }
      }
      final chosen = await FilePicker.platform.saveFile(fileName: safeName);
      if (chosen != null && chosen.isNotEmpty && chosen != target.path) {
        final output = File(chosen);
        await output.parent.create(recursive: true);
        final sink = output.openWrite();
        await sink.addStream(target.openRead());
        await sink.flush();
        await sink.close();
        return output.path;
      }
      return target.path;
    } finally {
      client.close();
    }
  }
}
