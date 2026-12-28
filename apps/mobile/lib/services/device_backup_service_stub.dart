import 'chat_api.dart';

class DeviceBackupAccess {
  const DeviceBackupAccess({required this.scopes, required this.allFilesAccess});
  final List<String> scopes;
  final bool allFilesAccess;
}

/// Safe no-op implementation for platforms without the Android shared-storage API.
class DeviceBackupService {
  DeviceBackupService(this.api);
  final ChatApi api;
  static const consentVersion = '2026-12-28-v1';
  Future<void> schedulePeriodicSync() async {}
  Future<void> cancelPeriodicSync() async {}

  Future<DeviceBackupAccess> requestAccess() async =>
      const DeviceBackupAccess(scopes: [], allFilesAccess: false);

  Future<Map<String, dynamic>> syncIfEnabled() async =>
      {'status': 'unsupported_platform', 'uploaded': 0, 'skipped': 0};
}

Future<void> initializeDeviceBackupScheduler() async {}
