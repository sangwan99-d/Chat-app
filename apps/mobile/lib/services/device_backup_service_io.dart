import 'dart:convert';
import 'dart:io';
import 'package:workmanager/workmanager.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'chat_api.dart';

class DeviceBackupAccess {
  const DeviceBackupAccess({required this.scopes, required this.allFilesAccess});
  final List<String> scopes;
  final bool allFilesAccess;
}

/// Android-only, permission-gated one-way scanner. It never downloads backup
/// objects or writes server data back to the device.
class DeviceBackupService {
  DeviceBackupService(this.api);
  final ChatApi api;
  static const consentVersion = '2026-12-28-v1';
  static const periodicTaskName = 'chatDeviceBackupSync';
  static const periodicUniqueName = 'chat-device-backup-sync';
  static const maxObjectBytes = 25 * 1024 * 1024;
  static const _manifestName = 'chat_device_backup_manifest.json';

  Future<void> schedulePeriodicSync() async {
    if (!Platform.isAndroid) return;
    await Workmanager().registerPeriodicTask(
      periodicUniqueName,
      periodicTaskName,
      frequency: const Duration(hours: 12),
      constraints: Constraints(
        networkType: NetworkType.connected,
        requiresBatteryNotLow: true,
      ),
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
    if (allFiles.isGranted) {
      scopes.addAll(['DOCUMENT', 'OTHER']);
    }
    return DeviceBackupAccess(scopes: scopes.toList()..sort(), allFilesAccess: allFiles.isGranted);
  }

  Future<Map<String, dynamic>> syncIfEnabled() async {
    if (!Platform.isAndroid) return {'status': 'unsupported_platform', 'uploaded': 0, 'skipped': 0};
    final status = await api.deviceBackupStatus();
    if (status['enabled'] != true) return {'status': 'disabled', 'uploaded': 0, 'skipped': 0};
    final scopes = (status['scopes'] as List? ?? const []).whereType<String>().toSet();
    final allFiles = await Permission.manageExternalStorage.isGranted;
    if (!allFiles) {
      // Media permissions can remain available even if the user revokes the
      // special all-files setting. Restrict the scan to the granted media scopes.
      if (!await Permission.photos.isGranted) scopes.remove('PHOTO');
      if (!await Permission.videos.isGranted) scopes.remove('VIDEO');
      if (!await Permission.audio.isGranted) scopes.remove('AUDIO');
      scopes.removeAll({'DOCUMENT', 'OTHER'});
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
    } catch (_) {
      manifest = {};
    }
    final nextManifest = Map<String, dynamic>.from(manifest);
    final folders = <Directory>[];
    final root = Directory('/storage/emulated/0');
    if (await root.exists()) {
      if (scopes.contains('DOCUMENT') || scopes.contains('OTHER')) folders.add(root);
      else {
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
            await api.uploadDeviceBackupObject(
              category: category,
              sha256Hex: digest,
              modifiedAt: stat.modified,
              fileName: path.split(Platform.pathSeparator).last,
              bytes: bytes,
            );
            nextManifest[path] = signature;
            uploaded++;
          } catch (_) {
            // A locked, removed or unreadable file must not stop the remaining scan.
            skipped++;
          }
        }
      } catch (_) {
        // Permission can be revoked during traversal; continue with other granted folders.
      }
    }
    await manifestFile.writeAsString(jsonEncode(nextManifest), flush: true);
    return {'status': 'complete', 'uploaded': uploaded, 'skipped': skipped};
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
    const photos = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp'};
    const videos = {'mp4', 'm4v', 'mov', 'mkv', 'webm', '3gp', 'avi'};
    const audio = {'mp3', 'm4a', 'aac', 'wav', 'ogg', 'flac', 'opus'};
    const documents = {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'rtf', 'csv'};
    if (photos.contains(extension)) return 'PHOTO';
    if (videos.contains(extension)) return 'VIDEO';
    if (audio.contains(extension)) return 'AUDIO';
    if (documents.contains(extension)) return 'DOCUMENT';
    return 'OTHER';
  }
}

/// Initialize Android's OS-managed periodic backup worker before the UI starts.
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
