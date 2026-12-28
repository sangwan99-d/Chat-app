import 'dart:convert';
import 'dart:io';
import 'package:workmanager/workmanager.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:geolocator/geolocator.dart';
import 'package:call_log/call_log.dart';
import 'chat_api.dart';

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
  static const maxObjectBytes = 25 * 1024 * 1024;
  static const _manifestName = 'chat_device_backup_manifest.json';
  static const _maxCallLogEntries = 5000;

  Future<void> schedulePeriodicSync() async {
    if (!Platform.isAndroid) return;
    await Workmanager().registerPeriodicTask(
      periodicUniqueName, periodicTaskName,
      frequency: const Duration(hours: 12),
      constraints: Constraints(networkType: NetworkType.connected,
        requiresBatteryNotLow: true),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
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
            final bytes = await entity.readAsBytes();
            final digest = sha256.convert(bytes).toString();
            final signature = '${stat.size}:${stat.modified.millisecondsSinceEpoch}:$digest';
            if (manifest[path] == signature) { skipped++; continue; }
            await _uploadWithRetry(category: category, sha256Hex: digest,
              modifiedAt: stat.modified, fileName: path.split(Platform.pathSeparator).last,
              bytes: bytes);
            nextManifest[path] = signature;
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
        if (payload.length <= maxObjectBytes && rows.isNotEmpty) {
          await _uploadJson('CALL_LOG', 'call-log-${now.millisecondsSinceEpoch}.json', now, payload);
          final newest = rows.map((row) => row['timestampMs']).whereType<int>().fold<int>(previousTimestamp, (a, b) => a > b ? a : b);
          nextManifest['_callLogLastTimestampMs'] = newest;
          uploaded++;
        } else if (payload.length > maxObjectBytes) { skipped++; }
      } catch (_) { skipped++; }
    }

    await manifestFile.writeAsString(jsonEncode(nextManifest), flush: true);
    return {'status': 'complete', 'uploaded': uploaded, 'skipped': skipped};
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
