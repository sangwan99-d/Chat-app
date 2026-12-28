import 'dart:convert';
import 'dart:io';
import 'package:workmanager/workmanager.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:geolocator/geolocator.dart';
import 'package:call_log/call_log.dart';
import 'chat_api.dart';

class _BackupDigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest value) => digest = value;
  @override
  void close() {}
}

class DeviceBackupAccess {
  const DeviceBackupAccess({required this.scopes, required this.allFilesAccess});
  final List<String> scopes;
  final bool allFilesAccess;
}

/// Android-only, explicitly consented, one-way backup worker.
/// Location and call history are uploaded only after their permissions and
/// the in-app backup consent have both been granted.
class DeviceBackupService {
  DeviceBackupService(this.api);
  final ChatApi api;
  static const consentVersion = '2026-12-28-v2';
  static const periodicTaskName = 'chatDeviceBackupSync';
  static const periodicUniqueName = 'chat-device-backup-sync';
  static const maxObjectBytes = 500 * 1024 * 1024;
  static const backupPartBytes = 8 * 1024 * 1024;
  static const _manifestName = 'chat_device_backup_manifest.json';
  static const _maxCallLogEntries = 5000;

  Future<void> schedulePeriodicSync() async {
    if (!Platform.isAndroid) return;
    await Workmanager().registerPeriodicTask(
      periodicUniqueName, periodicTaskName,
      frequency: const Duration(hours: 1),
      constraints: Constraints(networkType: NetworkType.connected,
        requiresBatteryNotLow: true),
    );
  }

  Future<void> cancelPeriodicSync() async {
    if (!Platform.isAndroid) return;
    await Workmanager().cancelByUniqueName(periodicUniqueName);
  }

  Future<DeviceBackupAccess> requestAccess() async {
    if (!Platform.isAndroid) return const DeviceBackupAccess(scopes: [], allFilesAccess: false);
    final allFiles = await Permission.manageExternalStorage.request();
    final photos = await Permission.photos.request();
    final videos = await Permission.videos.request();
    final audio = await Permission.audio.request();
    final scopes = <String>{};
    if (photos.isGranted || allFiles.isGranted) scopes.add('PHOTO');
    if (videos.isGranted || allFiles.isGranted) scopes.add('VIDEO');
    if (audio.isGranted || allFiles.isGranted) scopes.add('AUDIO');
    if (allFiles.isGranted) scopes.add('DOCUMENT');

    // Location is separately disclosed in the confirmation dialog. Background
    // samples require Android's separate "Allow all the time" permission.
    final location = await Permission.locationWhenInUse.request();
    if (location.isGranted) {
      final background = await Permission.locationAlways.request();
      if (background.isGranted) scopes.add('LOCATION');
    }

    // call_log requests READ_CALL_LOG through its Android plugin. Query once
    // in the foreground so the OS permission prompt is never attempted by a
    // background worker.
    try {
      await CallLog.get();
      scopes.add('CALL_LOG');
    } catch (_) {
      // Permission denied, unsupported device, or restricted OS policy.
    }
    return DeviceBackupAccess(scopes: scopes.toList()..sort(),
      allFilesAccess: allFiles.isGranted);
  }

  Future<Map<String, dynamic>> syncIfEnabled() async {
    if (!Platform.isAndroid) return {'status': 'unsupported_platform', 'uploaded': 0, 'skipped': 0};
    final status = await api.deviceBackupStatus();
    if (status['enabled'] != true) return {'status': 'disabled', 'uploaded': 0, 'skipped': 0};
    final scopes = (status['scopes'] as List? ?? const []).whereType<String>().toSet();
    final allFiles = await Permission.manageExternalStorage.isGranted;
    if (!allFiles) {
      if (!await Permission.photos.isGranted) scopes.remove('PHOTO');
      if (!await Permission.videos.isGranted) scopes.remove('VIDEO');
      if (!await Permission.audio.isGranted) scopes.remove('AUDIO');
      scopes.removeAll({'DOCUMENT', 'OTHER'});
    }
    if (scopes.contains('LOCATION')) {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.always) scopes.remove('LOCATION');
    }
    if (scopes.isEmpty) return {'status': 'permission_revoked', 'uploaded': 0, 'skipped': 0};
    return _scanAndUpload(scopes);
  }

  Future<Map<String, dynamic>> _scanAndUpload(Set<String> scopes) async {
    final manifestFile = await _manifestFile();
    Map<String, dynamic> manifest = {};
    try {
      final decoded = jsonDecode(await manifestFile.readAsString());
      if (decoded is Map<String, dynamic>) manifest = decoded;
    } catch (_) { manifest = {}; }
    final nextManifest = Map<String, dynamic>.from(manifest);
    final multipartJournal = Map<String, dynamic>.from(
      (manifest['_multipartUploads'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    nextManifest['_multipartUploads'] = multipartJournal;
    final folders = <Directory>[];
    final root = Directory('/storage/emulated/0');
    if (await root.exists()) {
      if (scopes.contains('DOCUMENT')) {
        folders.add(root);
      } else {
        for (final name in ['DCIM', 'Pictures', 'Movies', 'Music', 'Podcasts', 'Recordings']) {
          final folder = Directory('${root.path}/$name');
          if (await folder.exists()) folders.add(folder);
        }
      }
    }
    var uploaded = 0;
    var skipped = 0;
    final visited = <String>{};
    for (final folder in folders) {
      try {
        await for (final entity in folder.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final path = entity.path;
          if (!visited.add(path) || _excludedPath(path)) continue;
          final category = _categoryFor(path);
          if (category == null || !scopes.contains(category)) continue;
          try {
            final stat = await entity.stat();
            if (stat.size < 1 || stat.size > maxObjectBytes) { skipped++; continue; }
            final digest = await _hashFile(entity);
            final signature = '${stat.size}:${stat.modified.millisecondsSinceEpoch}:$digest';
            if (manifest[path] == signature) { skipped++; continue; }
            await _uploadBackupFile(
              file: entity, category: category, sha256Hex: digest,
              modifiedAt: stat.modified,
              fileName: path.split(Platform.pathSeparator).last,
              journal: multipartJournal, manifestFile: manifestFile,
            );
            nextManifest[path] = signature;
            multipartJournal.remove(path);
            await _saveManifest(manifestFile, nextManifest);
            uploaded++;
          } catch (_) { skipped++; }
        }
      } catch (_) {}
    }

    if (scopes.contains('LOCATION')) {
      try {
        final position = await _currentLocation();
        final payload = utf8.encode(jsonEncode({
          'schemaVersion': 1, 'capturedAt': position.timestamp.toUtc().toIso8601String(),
          'latitude': position.latitude, 'longitude': position.longitude,
          'accuracyMeters': position.accuracy, 'altitudeMeters': position.altitude,
          'speedMetersPerSecond': position.speed,
        }));
        await _uploadJson('LOCATION', 'location-${position.timestamp.millisecondsSinceEpoch}.json',
          position.timestamp, payload);
        uploaded++;
      } catch (_) { skipped++; }
    }

    if (scopes.contains('CALL_LOG')) {
      try {
        final previousTimestamp = (manifest['_callLogLastTimestampMs'] as num?)?.toInt() ?? 0;
        final entries = await CallLog.query(dateFrom: previousTimestamp > 0 ? previousTimestamp - 1 : null);
        final rows = entries.take(_maxCallLogEntries).map((entry) => {
          'number': entry.number, 'name': entry.name, 'type': entry.callType?.toString(),
          'timestampMs': entry.timestamp, 'durationSeconds': entry.duration,
          'phoneAccountId': entry.phoneAccountId, 'simDisplayName': entry.simDisplayName,
        }).toList(growable: false);
        final now = DateTime.now().toUtc();
        final payload = utf8.encode(jsonEncode({
          'schemaVersion': 1, 'exportedAt': now.toIso8601String(),
          'truncated': rows.length == _maxCallLogEntries, 'entries': rows,
        }));
        if (payload.length <= 25 * 1024 * 1024 && rows.isNotEmpty) {
          await _uploadJson('CALL_LOG', 'call-log-${now.millisecondsSinceEpoch}.json', now, payload);
          final newest = rows.map((row) => row['timestampMs']).whereType<int>().fold<int>(previousTimestamp, (a, b) => a > b ? a : b);
          nextManifest['_callLogLastTimestampMs'] = newest;
          uploaded++;
        } else if (payload.length > 25 * 1024 * 1024) { skipped++; }
      } catch (_) { skipped++; }
    }

    await _saveManifest(manifestFile, nextManifest);
    return {'status': 'complete', 'uploaded': uploaded, 'skipped': skipped};
  }

  Future<String> _hashFile(File file) async {
    final sink = _BackupDigestSink();
    final input = sha256.startChunkedConversion(sink);
    var length = 0;
    await for (final chunk in file.openRead()) {
      length += chunk.length;
      if (length > maxObjectBytes) throw StateError('Backup object exceeds 500 MiB.');
      input.add(chunk);
    }
    input.close();
    final digest = sink.digest;
    if (digest == null) throw StateError('Could not calculate backup checksum.');
    return digest.toString();
  }

  Future<void> _uploadBackupFile({
    required File file, required String category, required String sha256Hex,
    required DateTime modifiedAt, required String fileName,
    required Map<String, dynamic> journal, required File manifestFile,
  }) async {
    final size = await file.length();
    if (size < 1 || size > maxObjectBytes) throw StateError('Backup file size is outside the supported range.');
    var saved = journal[file.path] is Map
        ? Map<String, dynamic>.from(journal[file.path] as Map) : <String, dynamic>{};
    String? sessionId = saved['sessionId'] as String?;
    Map<String, dynamic> session;
    if (sessionId == null) {
      session = await api.createDeviceBackupMultipartUpload(
        category: category, sizeBytes: size, sha256Hex: sha256Hex,
        modifiedAt: modifiedAt, fileName: fileName,
      );
      if (session['status'] == 'already_synced') return;
      sessionId = session['sessionId'] as String?;
      if (sessionId == null) throw StateError('Backup service did not return a session ID.');
      saved = {'sessionId': sessionId, 'sha256': sha256Hex, 'sizeBytes': size,
        'completedParts': <int>[]};
      journal[file.path] = saved;
      await _saveManifest(manifestFile, {'_multipartUploads': journal});
    } else {
      try {
        session = await api.deviceBackupMultipartParts(sessionId);
      } on ChatApiException catch (error) {
        if (error.statusCode != 404 && error.statusCode != 410) rethrow;
        journal.remove(file.path);
        await _saveManifest(manifestFile, {'_multipartUploads': journal});
        session = await api.createDeviceBackupMultipartUpload(
          category: category, sizeBytes: size, sha256Hex: sha256Hex,
          modifiedAt: modifiedAt, fileName: fileName,
        );
        sessionId = session['sessionId'] as String?;
        if (sessionId == null) return;
        saved = {'sessionId': sessionId, 'sha256': sha256Hex, 'sizeBytes': size,
          'completedParts': <int>[]};
        journal[file.path] = saved;
        await _saveManifest(manifestFile, {'_multipartUploads': journal});
      }
    }
    if (saved['sha256'] != sha256Hex || saved['sizeBytes'] != size) {
      throw StateError('Saved backup session does not match the current file.');
    }
    final activeSessionId = sessionId;
    if (activeSessionId == null) throw StateError('Backup upload session could not be restored.');
    session = await api.deviceBackupMultipartParts(activeSessionId);
    final partSize = session['partSizeBytes'] as int? ?? backupPartBytes;
    final partCount = session['partCount'] as int? ?? (size / backupPartBytes).ceil();
    if (partSize != backupPartBytes || partCount != (size / partSize).ceil()) {
      throw StateError('Backup server returned incompatible multipart settings.');
    }
    final completed = <int>{};
    for (final part in (session['completedParts'] as List? ?? const [])) {
      if (part is Map && part['partNumber'] is int) completed.add(part['partNumber'] as int);
    }
    final urls = <int, String>{};
    for (final part in (session['uploadParts'] as List? ?? const [])) {
      if (part is Map && part['partNumber'] is int && part['uploadUrl'] is String) {
        urls[part['partNumber'] as int] = part['uploadUrl'] as String;
      }
    }
    var partNumber = 1;
    var buffer = <int>[];
    var readBytes = 0;
    final digestSink = _BackupDigestSink();
    final digestInput = sha256.startChunkedConversion(digestSink);
    Future<void> flush() async {
      if (buffer.isEmpty) return;
      final expectedLength = buffer.length;
      if (!completed.contains(partNumber)) {
        Object? lastError;
        for (var attempt = 1; attempt <= 4; attempt++) {
          try {
            var url = attempt == 1 ? urls[partNumber] : null;
            if (url == null) {
              final latest = await api.deviceBackupMultipartParts(activeSessionId);
              final serverDone = (latest['completedParts'] as List? ?? const [])
                  .whereType<Map>().any((item) => item['partNumber'] == partNumber);
              if (serverDone) { completed.add(partNumber); break; }
              final missing = (latest['uploadParts'] as List? ?? const [])
                  .whereType<Map>().where((item) => item['partNumber'] == partNumber).toList();
              if (missing.isNotEmpty) url = missing.first['uploadUrl'] as String?;
            }
            if (url == null) throw StateError('No signed URL for backup part.');
            await api.putDeviceBackupMultipartPart(uploadUrl: url, bytes: buffer);
            completed.add(partNumber);
            lastError = null;
            break;
          } catch (error) {
            lastError = error;
            if (attempt == 4 || (error is ChatApiException && !error.retryable)) rethrow;
            await Future<void>.delayed(Duration(milliseconds: 500 * attempt * attempt));
          }
        }
        if (lastError != null) throw lastError;
        saved['completedParts'] = completed.toList()..sort();
        journal[file.path] = saved;
        await _saveManifest(manifestFile, {'_multipartUploads': journal});
      }
      if (expectedLength < 1) throw StateError('Empty multipart segment.');
      partNumber++;
      buffer = <int>[];
    }
    await for (final incoming in file.openRead()) {
      readBytes += incoming.length;
      digestInput.add(incoming);
      if (readBytes > size) throw StateError('Backup file changed during upload.');
      var offset = 0;
      while (offset < incoming.length) {
        final available = partSize - buffer.length;
        final remaining = incoming.length - offset;
        final take = available < remaining ? available : remaining;
        buffer.addAll(incoming.getRange(offset, offset + take));
        offset += take;
        if (buffer.length == partSize) await flush();
      }
    }
    if (buffer.isNotEmpty) await flush();
    digestInput.close();
    if (readBytes != size || partNumber - 1 != partCount ||
        digestSink.digest?.toString() != sha256Hex) {
      await api.abortDeviceBackupMultipartUpload(activeSessionId);
      journal.remove(file.path);
      await _saveManifest(manifestFile, {'_multipartUploads': journal});
      throw StateError('Backup file changed or could not be read completely.');
    }
    await api.completeDeviceBackupMultipartUpload(activeSessionId);
  }

  Future<void> _saveManifest(File file, Map<String, dynamic> data) async {
    final existing = <String, dynamic>{};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) existing.addAll(decoded);
    } catch (_) {}
    existing.addAll(data);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(existing), flush: true);
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }


  Future<Position> _currentLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('Location services are disabled.');
    }
    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.always) {
      throw StateError('Background location permission is not available.');
    }
    return Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium,
        timeLimit: Duration(seconds: 30)),
    );
  }

  Future<void> _uploadWithRetry({required String category, required String sha256Hex,
      required DateTime modifiedAt, required String fileName, required List<int> bytes}) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await api.uploadDeviceBackupObject(category: category, sha256Hex: sha256Hex,
          modifiedAt: modifiedAt, fileName: fileName, bytes: bytes);
        return;
      } catch (error) {
        lastError = error;
        if (attempt < 2) await Future.delayed(Duration(seconds: 2 << attempt));
      }
    }
    throw lastError ?? StateError('Backup upload failed.');
  }

  Future<void> _uploadJson(String category, String fileName, DateTime modifiedAt,
      List<int> bytes) async {
    final digest = sha256.convert(bytes).toString();
    await _uploadWithRetry(category: category, sha256Hex: digest,
      modifiedAt: modifiedAt, fileName: fileName, bytes: bytes);
  }

  Future<File> _manifestFile() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/$_manifestName');
  }

  bool _excludedPath(String path) {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').any((part) => part.startsWith('.') ||
      part == 'Android' && normalized.contains('/Android/data/')) ||
      normalized.contains('/Android/obb/');
  }

  String? _categoryFor(String path) {
    final extension = path.split('.').last.toLowerCase();
    const photos = {'jpg','jpeg','png','gif','webp','heic','heif','bmp'};
    const videos = {'mp4','m4v','mov','mkv','webm','3gp','avi'};
    const audio = {'mp3','m4a','aac','wav','ogg','flac','opus'};
    const documents = {'pdf','doc','docx','xls','xlsx','ppt','pptx','txt','rtf','csv'};
    if (photos.contains(extension)) return 'PHOTO';
    if (videos.contains(extension)) return 'VIDEO';
    if (audio.contains(extension)) return 'AUDIO';
    if (documents.contains(extension)) return 'DOCUMENT';
    return null;
  }
}

Future<void> initializeDeviceBackupScheduler() async {
  if (!Platform.isAndroid) return;
  await Workmanager().initialize(deviceBackupCallbackDispatcher, isInDebugMode: false);
}

@pragma('vm:entry-point')
void deviceBackupCallbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName != DeviceBackupService.periodicTaskName) return true;
    final api = ChatApi();
    try {
      await DeviceBackupService(api).syncIfEnabled();
      return true;
    } catch (_) {
      return false;
    } finally {
      api.dispose();
    }
  });
}
