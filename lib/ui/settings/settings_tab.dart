import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

import '../../logging/client_logger.dart';
import '../../network/web_api_client.dart';
import '../../sync/backup_setting.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({
    super.key,
    required this.webApi,
    required this.onDeleteConfiguration,
  });

  final WebApiClient webApi;
  final Future<void> Function() onDeleteConfiguration;

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab>
    with AutomaticKeepAliveClientMixin {
  bool _sharingLogs = false;
  bool _backupStopped = false;

  @override
  void initState() {
    super.initState();
    _loadBackupState();
  }

  Future<void> _loadBackupState() async {
    final stopped = await BackupSetting.isStopped();
    if (mounted) {
      setState(() {
        _backupStopped = stopped;
      });
    }
  }

  @override
  bool get wantKeepAlive => true;

  Future<void> _openLogs() async {
    try {
      final tail = await ClientLogger.instance.readTail();
      final nativeTail = await _readNativeTail();
      final combined = nativeTail.isEmpty
          ? tail
          : '$tail\n\n----- native.log -----\n$nativeTail';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Client Logs'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: SelectableText(
                combined.isEmpty ? 'No logs yet.' : combined,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _sharingLogs ? null : _shareLogs,
              child: _sharingLogs
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Share'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to open logs: $e')),
      );
    }
  }

  Future<void> _shareLogs() async {
    setState(() => _sharingLogs = true);
    try {
      final path = await ClientLogger.instance.logFilePath();
      final nativePath = await ClientLogger.instance.nativeLogFilePath();
      final files = <XFile>[XFile(path)];
      if (await File(nativePath).exists()) {
        files.add(XFile(nativePath));
      }
      await Share.shareXFiles(
        files,
        text: 'PhotoVault client logs',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to share logs: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _sharingLogs = false);
      }
    }
  }

  Future<String> _readNativeTail({int maxBytes = 80000}) async {
    try {
      final nativePath = await ClientLogger.instance.nativeLogFilePath();
      final file = File(nativePath);
      if (!await file.exists()) {
        return '';
      }
      final data = await file.readAsBytes();
      if (data.length <= maxBytes) {
        return String.fromCharCodes(data);
      }
      return String.fromCharCodes(data.sublist(data.length - maxBytes));
    } catch (_) {
      return '';
    }
  }

  Future<void> _checkPermissions() async {
    final photos = await Permission.photos.status;
    final videos = await Permission.videos.status;
    final storage = await Permission.storage.status;
    final battery = await Permission.ignoreBatteryOptimizations.status;

    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Permission Status'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Photos: $photos'),
            Text('Videos: $videos'),
            Text('Storage: $storage'),
            Text('Ignore Battery Opt: $battery'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _changePassword() async {
    final currentController = TextEditingController();
    final newController = TextEditingController();
    final confirmController = TextEditingController();

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Change Password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: currentController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Current password',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: newController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'New password',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: confirmController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirm new password',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (newController.text != confirmController.text) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Passwords do not match')),
                );
                return;
              }
              Navigator.pop(ctx, true);
            },
            child: const Text('Change'),
          ),
        ],
      ),
    );

    if (result != true) return;

    try {
      await widget.webApi.changePassword(
        currentPassword: currentController.text,
        newPassword: newController.text,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Password changed successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to change password: $e')),
        );
      }
    }
  }

  Future<void> _logout() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Logout?'),
        content: const Text(
            'This will clear your configuration and return to server discovery.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Logout'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await widget.webApi.logout();
      await widget.onDeleteConfiguration();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Logout failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        centerTitle: false,
      ),
      body: ListView(
        children: [
          const SizedBox(height: 8),
          // Account section
          _SectionHeader('Account'),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('User'),
            subtitle: Text(widget.webApi.userid ?? 'Not logged in'),
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('Change Password'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _changePassword,
          ),
          const Divider(height: 32),

          // Backup section
          _SectionHeader('Backup'),
          SwitchListTile(
            secondary: const Icon(Icons.backup_outlined),
            title: const Text('Stop Backup'),
            subtitle: const Text('Pauses background uploading'),
            value: _backupStopped,
            onChanged: (val) {
              setState(() => _backupStopped = val);
              BackupSetting.setStopped(val);
            },
          ),
          const Divider(height: 32),

          // Info section
          _SectionHeader('About'),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('PhotoVault'),
            subtitle: const Text('v1.0.0'),
          ),
          const Divider(height: 32),

          // Debug section
          _SectionHeader('Debug'),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('View Logs'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openLogs,
          ),
          ListTile(
            leading: const Icon(Icons.security_outlined),
            title: const Text('Check Permissions'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _checkPermissions,
          ),
          const Divider(height: 32),

          // Danger zone
          _SectionHeader('Danger Zone'),
          ListTile(
            leading: Icon(Icons.logout, color: theme.colorScheme.error),
            title: Text('Logout & Clear Configuration',
                style: TextStyle(color: theme.colorScheme.error)),
            subtitle: const Text('Returns to server discovery'),
            onTap: _logout,
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}
