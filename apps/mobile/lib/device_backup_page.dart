// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'services/chat_api.dart';
import 'services/device_backup_service.dart';

class DeviceBackupPage extends StatefulWidget {
  const DeviceBackupPage({super.key, required this.api});
  final ChatApi api;
  @override
  State<DeviceBackupPage> createState() => _DeviceBackupPageState();
}

class _DeviceBackupPageState extends State<DeviceBackupPage> {
  late Future<Map<String, dynamic>> _status;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _status = widget.api.deviceBackupStatus();
  }

  Future<void> _refresh() async {
    final next = widget.api.deviceBackupStatus();
    setState(() => _status = next);
    await next;
  }

  Future<void> _enable() async {
    final accepted = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Enable automatic device backup?'),
      content: const SingleChildScrollView(child: Text(
        'Chat will scan files that Android makes accessible and copy supported photos, videos, audio and documents one-way to the Chat operator’s private home-server storage. The app does not restore these files to your device.\n\nAndroid may ask for special “all files access” and media permissions. This access is restricted by Google Play policy and can be revoked in Android Settings. Chat cannot read other apps’ private data or create a full device image. Location history and call logs are not included in this initial mobile backup release.\n\nOnly enable this on a Chat server you trust. Uploaded files are stored by the server operator.'
      )),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue'))],
    ));
    if (accepted != true || !mounted) return;
    setState(() { _busy = true; _message = 'Requesting Android permissions…'; });
    try {
      final access = await DeviceBackupService(widget.api).requestAccess();
      if (access.scopes.isEmpty) {
        setState(() => _message = 'No supported storage permission was granted. You can enable access later in Android Settings.');
        return;
      }
      await widget.api.saveDeviceBackupConsent(scopes: access.scopes,
        consentVersion: DeviceBackupService.consentVersion);
      await DeviceBackupService(widget.api).schedulePeriodicSync();
      final result = await DeviceBackupService(widget.api).syncIfEnabled();
      setState(() => _message = 'Backup enabled. Uploaded ${result['uploaded'] ?? 0} files; skipped ${result['skipped'] ?? 0}.');
      await _refresh();
    } on ChatApiException catch (error) {
      setState(() => _message = error.message);
    } catch (error) {
      setState(() => _message = 'Could not start backup: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNow() async {
    setState(() { _busy = true; _message = 'Scanning accessible folders…'; });
    try {
      final result = await DeviceBackupService(widget.api).syncIfEnabled();
      setState(() => _message = 'Scan finished: uploaded ${result['uploaded'] ?? 0}, skipped ${result['skipped'] ?? 0} files (${result['status']}).');
      await _refresh();
    } catch (error) {
      setState(() => _message = 'Backup scan failed: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disable() async {
    setState(() => _busy = true);
    try {
      await widget.api.revokeDeviceBackupConsent();
      await DeviceBackupService(widget.api).cancelPeriodicSync();
      setState(() => _message = 'Automatic backup has been disabled for this device. Existing server copies are retained.');
      await _refresh();
    } catch (error) {
      setState(() => _message = 'Could not disable backup: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Device backup')),
    body: FutureBuilder<Map<String, dynamic>>(
      future: _status,
      builder: (context, snapshot) {
        final data = snapshot.data ?? const <String, dynamic>{};
        final enabled = data['enabled'] == true;
        final used = (data['usedBytes'] as num?)?.toInt() ?? 0;
        final quota = (data['quotaBytes'] as num?)?.toInt() ?? 0;
        return ListView(padding: const EdgeInsets.all(20), children: [
          Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(enabled ? Icons.cloud_done_rounded : Icons.cloud_upload_outlined, size: 36,
                color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text(enabled ? 'Backup is enabled' : 'Back up this device',
                style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(enabled ? 'Your authorized files are copied one-way to private home-server storage.'
                : 'After you grant Android permissions, Chat automatically scans supported accessible folders. No individual file selection is required.'),
              const SizedBox(height: 16),
              if (quota > 0) ...[
                LinearProgressIndicator(value: (used / quota).clamp(0.0, 1.0).toDouble()),
                const SizedBox(height: 8),
                Text('${(used / (1024 * 1024)).toStringAsFixed(1)} MiB of ${(quota / (1024 * 1024)).toStringAsFixed(0)} MiB used'),
              ],
              const SizedBox(height: 14),
              if (!enabled) FilledButton.icon(onPressed: _busy ? null : _enable,
                icon: const Icon(Icons.cloud_upload_rounded), label: const Text('Enable automatic backup'))
              else ...[
                FilledButton.icon(onPressed: _busy ? null : _syncNow,
                  icon: const Icon(Icons.sync_rounded), label: const Text('Scan and sync now')),
                TextButton.icon(onPressed: _busy ? null : _disable,
                  icon: const Icon(Icons.pause_circle_outline), label: const Text('Disable backup on this device')),
              ],
            ],
          ))),
          const SizedBox(height: 12),
          const ListTile(leading: Icon(Icons.arrow_upward_rounded), title: Text('One-way upload only'),
            subtitle: Text('Backup data is never restored or copied from the home server to your device.')),
          const ListTile(leading: Icon(Icons.folder_open_rounded), title: Text('Accessible files only'),
            subtitle: Text('Android does not allow ordinary apps to read other apps’ private databases or create a full device image.')),
          const ListTile(leading: Icon(Icons.lock_outline_rounded), title: Text('Separate permissions'),
            subtitle: Text('Location history and call logs are not collected by this initial release.')),
          if (_message != null) Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
          if (_busy) const LinearProgressIndicator(),
          if (snapshot.hasError) Text('Could not load backup status: ${snapshot.error}'),
        ]);
      },
    ),
  );
}
