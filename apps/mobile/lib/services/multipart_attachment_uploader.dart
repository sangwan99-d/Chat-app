import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';

import 'chat_api.dart';

class _DigestCollector implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest value) => digest = value;
  @override
  void close() {}
}

/// Streams a picked file into bounded S3 multipart chunks. The durable source
/// is the picker stream, while S3 ListParts is authoritative after restarts.
class MultipartAttachmentUploader {
  static const int maximumBytes = 500 * 1024 * 1024;
  static const int defaultPartBytes = 8 * 1024 * 1024;
  static const int _maximumAttempts = 4;

  Future<String> upload({
    required ChatApi api,
    required String conversationId,
    required PlatformFile file,
    String? attachmentId,
    String? expectedSha256,
    required Future<void> Function(String attachmentId) onSessionCreated,
    required Future<void> Function(Set<int> completedParts, int transferredBytes)
        onProgress,
  }) async {
    if (file.size < 1 || file.size > maximumBytes) {
      throw const ChatApiException('Choose a file up to 500 MiB.');
    }
    final stream = file.readStream;
    if (stream == null) {
      throw const ChatApiException(
        'This platform did not provide a streaming file handle. Re-select the file and try again.',
      );
    }

    var sessionId = attachmentId;
    Map<String, dynamic> session;
    if (sessionId == null) {
      session = await api.createMultipartAttachmentUpload(
        conversationId: conversationId,
        sizeBytes: file.size,
      );
      sessionId = session['attachmentId'] as String;
      await onSessionCreated(sessionId);
    } else {
      try {
        session = await api.multipartAttachmentParts(
          conversationId: conversationId,
          attachmentId: sessionId,
          from: 1,
          count: 100,
        );
      } on ChatApiException catch (error) {
        if (error.statusCode != 404 && error.statusCode != 410) rethrow;
        session = await api.createMultipartAttachmentUpload(
          conversationId: conversationId,
          sizeBytes: file.size,
        );
        sessionId = session['attachmentId'] as String;
        await onSessionCreated(sessionId);
      }
    }

    final activeSessionId = sessionId;

    // Fetch all current part URLs once. URLs are refreshed individually on retry.
    if (!session.containsKey('uploadParts')) {
      session = await api.multipartAttachmentParts(
        conversationId: conversationId,
        attachmentId: activeSessionId,
        from: 1,
        count: 100,
      );
    }
    final partSize = (session['partSizeBytes'] as int?) ?? defaultPartBytes;
    final partCount = (session['partCount'] as int?) ??
        (file.size / partSize).ceil();
    if (partSize < 1 || partSize > defaultPartBytes ||
        partCount != (file.size / partSize).ceil()) {
      throw const ChatApiException('The server returned incompatible multipart settings.');
    }

    final completed = <int>{};
    for (final value in (session['completedParts'] as List? ?? const [])) {
      if (value is Map && value['partNumber'] is int) {
        completed.add(value['partNumber'] as int);
      }
    }
    final urls = <int, Map<String, dynamic>>{};
    for (final value in (session['uploadParts'] as List? ?? const [])) {
      if (value is Map && value['partNumber'] is int) {
        urls[value['partNumber'] as int] = Map<String, dynamic>.from(value);
      }
    }

    final digestSink = _DigestCollector();
    final digestInput = sha256.startChunkedConversion(digestSink);
    var totalBytes = 0;
    var transferredBytes = 0;
    var partNumber = 1;
    var buffer = <int>[];

    Future<void> flushPart() async {
      if (buffer.isEmpty) return;
      final bytes = Uint8List.fromList(buffer);
      if (!completed.contains(partNumber)) {
        await _uploadPart(
          api: api,
          conversationId: conversationId,
          attachmentId: activeSessionId,
          partNumber: partNumber,
          bytes: bytes,
          initialUrl: urls[partNumber],
        );
        completed.add(partNumber);
      }
      transferredBytes += bytes.length;
      await onProgress(Set<int>.unmodifiable(completed), transferredBytes);
      partNumber++;
      buffer = <int>[];
    }

    try {
      await for (final incoming in stream) {
        if (incoming.isEmpty) continue;
        totalBytes += incoming.length;
        if (totalBytes > file.size || totalBytes > maximumBytes) {
          throw const ChatApiException('The selected file changed while it was being read.');
        }
        digestInput.add(incoming);
        var offset = 0;
        while (offset < incoming.length) {
          final available = partSize - buffer.length;
          final remaining = incoming.length - offset;
          final take = available < remaining ? available : remaining;
          buffer.addAll(incoming.getRange(offset, offset + take));
          offset += take;
          if (buffer.length == partSize) await flushPart();
        }
      }
      if (buffer.isNotEmpty) await flushPart();
      digestInput.close();
      if (totalBytes != file.size || partNumber - 1 != partCount) {
        throw const ChatApiException('The selected file could not be read completely.');
      }
      final digest = digestSink.digest?.toString();
      if (digest == null) throw const ChatApiException('Could not calculate the file fingerprint.');
      if (expectedSha256 != null && expectedSha256 != List.filled(64, '0').join() &&
          expectedSha256 != digest) {
        await api.abortMultipartAttachmentUpload(
          conversationId: conversationId,
          attachmentId: activeSessionId,
        );
        throw const ChatApiException(
          'The selected file does not match the saved upload. The old upload was cancelled.',
        );
      }
      await api.completeMultipartAttachmentUpload(
        conversationId: conversationId,
        attachmentId: activeSessionId,
      );
      return digest;
    } catch (_) {
      // Keep the server session and completed S3 parts so the next attempt can resume.
      rethrow;
    }
  }

  /// Hashes a newly re-selected file without buffering it in memory.
  Future<String> fingerprint(PlatformFile file) async {
    final stream = file.readStream;
    if (stream == null) {
      throw const ChatApiException('The selected file cannot be streamed on this device.');
    }
    final sink = _DigestCollector();
    final input = sha256.startChunkedConversion(sink);
    var size = 0;
    await for (final chunk in stream) {
      size += chunk.length;
      if (size > file.size || size > maximumBytes) {
        throw const ChatApiException('The selected file changed while it was being read.');
      }
      input.add(chunk);
    }
    input.close();
    if (size != file.size) {
      throw const ChatApiException('The selected file could not be read completely.');
    }
    final digest = sink.digest;
    if (digest == null) throw const ChatApiException('Could not calculate the file fingerprint.');
    return digest.toString();
  }

  Future<void> _uploadPart({
    required ChatApi api,
    required String conversationId,
    required String attachmentId,
    required int partNumber,
    required Uint8List bytes,
    Map<String, dynamic>? initialUrl,
  }) async {
    for (var attempt = 1; attempt <= _maximumAttempts; attempt++) {
      try {
        Map<String, dynamic>? url = attempt == 1 ? initialUrl : null;
        if (url == null) {
          final progress = await api.multipartAttachmentParts(
            conversationId: conversationId,
            attachmentId: attachmentId,
            from: partNumber,
            count: 1,
          );
          final alreadyThere = (progress['completedParts'] as List? ?? const [])
              .whereType<Map>()
              .any((part) => part['partNumber'] == partNumber);
          if (alreadyThere) return;

          final parts = (progress['uploadParts'] as List? ?? const [])
              .whereType<Map>()
              .where((part) => part['partNumber'] == partNumber)
              .toList();
          if (parts.isNotEmpty) url = Map<String, dynamic>.from(parts.first);
        }
        if (url == null || url['uploadUrl'] is! String) {
          throw const ChatApiException('The server did not issue a URL for a missing part.');
        }
        final headers = (url['headers'] as Map? ?? const {}).map(
          (key, value) => MapEntry(key.toString(), value.toString()),
        );
        await api.putMultipartAttachmentPart(
          uploadUrl: url['uploadUrl'] as String,
          headers: headers,
          bytes: bytes,
        );
        return;
      } on ChatApiException catch (error) {
        if (attempt == _maximumAttempts || !error.retryable) rethrow;
      } catch (_) {
        if (attempt == _maximumAttempts) rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 400 * attempt * attempt));
    }
  }
}
