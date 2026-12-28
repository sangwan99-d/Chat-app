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
  late Future<List<Map<String, dynamic>>> _objects;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _status = widget.api.deviceBackupStatus();
    _objects = widget.api.deviceBackupObjects();
  }

  Future<void> _refresh() async {
    final next = widget.api.deviceBackupStatus();
    final objects = widget.api.deviceBackupObjects();
    setState(() { _status = next; _objects = objects; });
    await next;
  }

  Future<void> _enable() async {
    final accepted = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Enable automatic device backup?'),
      content: const SingleChildScrollView(child: Text(
        'Chat needs permission to back up supported photos, videos, audio and documents, periodic device location samples, and call-history records to the Chat operator’s private family server. Location is sampled periodically (not continuously); call history may include phone numbers, contact names, call types, times and durations. These categories are uploaded only after you accept this disclosure and grant the corresponding Android permissions. Android may restrict call-log access, and other apps’ private data is not accessible. You can revoke permissions or disable backup in Android Settings and in Chat.'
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

  Future<void> _deleteObject(Map<String, dynamic> object) async {
    final id = object['id'];
    if (id is! String) return;
    final name = object['originalName'] is String ? object['originalName'] as String : 'this backup item';
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Delete backup copy?'),
      content: Text('Delete "$name" from the home server? The original file on this device will not be changed.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    setState(() { _busy = true; _message = 'Deleting server copy…'; });
    try {
      await widget.api.deleteDeviceBackupObject(id);
      setState(() => _message = 'Backup copy deleted from the home server.');
      await _refresh();
    } catch (error) {
      setState(() => _message = 'Could not delete backup copy: $error');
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
        final reserved = (data['reservedBytes'] as num?)?.toInt() ?? 0;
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
              Text(enabled ? 'Your authorized files (up to 500 MiB each), periodic location samples and permitted call-history records are copied one-way to private home-server storage.'
                : 'After you grant Android permissions, Chat scans supported accessible folders and streams files up to 500 MiB each to private home-server storage. No individual file selection is required.'),
              const SizedBox(height: 16),
              if (quota > 0) ...[
                LinearProgressIndicator(value: ((used + reserved) / quota).clamp(0.0, 1.0).toDouble()),
                const SizedBox(height: 8),
                Text('${(used / (1024 * 1024)).toStringAsFixed(1)} MiB stored · ${(reserved / (1024 * 1024)).toStringAsFixed(1)} MiB uploading · ${(quota / (1024 * 1024)).toStringAsFixed(0)} MiB quota'),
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
            subtitle: Text('Android does not allow ordinary apps to read other apps’ private databases or create a full device image. Location collection requires background-location permission; call-log access depends on Android permission and distribution policy.')),
          const SizedBox(height: 18),
          Text('Stored backup copies', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _objects,
            builder: (context, objectSnapshot) {
              if (objectSnapshot.connectionState == ConnectionState.waiting) {
                return const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator());
              }
              if (objectSnapshot.hasError) {
                return Text('Could not load stored copies: ${objectSnapshot.error}');
              }
              final objects = objectSnapshot.data ?? const <Map<String, dynamic>>[];
              if (objects.isEmpty) return const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.inventory_2_outlined),
                title: Text('No stored backup copies for this device yet.'),
              );
              return Column(children: objects.map((object) {
                final size = (object['sizeBytes'] as num?)?.toInt() ?? 0;
                final category = object['category'] is String ? object['category'] as String : 'BACKUP';
                final name = object['originalName'] is String ? object['originalName'] as String : 'Backup item';
                final date = object['createdAt'] is String
                  ? DateTime.tryParse(object['createdAt'] as String)?.toLocal() : null;
                final subtitle = '${(size / (1024 * 1024)).toStringAsFixed(2)} MiB'
                  '${date == null ? '' : ' • ${date.toString().substring(0, 16)}'}';
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(category == 'LOCATION' ? Icons.location_on_outlined
                    : category == 'CALL_LOG' ? Icons.call_outlined : Icons.insert_drive_file_outlined),
                  title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('$category • $subtitle'),
                  trailing: IconButton(
                    tooltip: 'Delete server copy',
                    onPressed: _busy ? null : () => _deleteObject(object),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                );
              }).toList());
            },
          ),
          if (_message != null) Padding(padding: const EdgeInsets.all(12), child: Text(_message!)),
          if (_busy) const LinearProgressIndicator(),
          if (snapshot.hasError) Text('Could not load backup status: ${snapshot.error}'),
        ]);
      },
    ),
  );
}
