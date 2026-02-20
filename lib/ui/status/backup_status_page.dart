import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

import '../../background/foreground_upload_service_bridge.dart';
import '../../logging/client_logger.dart';
import '../../sync/sync_coordinator.dart';

class BackupStatusPage extends StatefulWidget {
  const BackupStatusPage({
    super.key,
    required this.syncCoordinator,
    required this.onDeleteConfiguration,
  });

  final SyncCoordinator syncCoordinator;
  final Future<void> Function() onDeleteConfiguration;

  @override
  State<BackupStatusPage> createState() => _BackupStatusPageState();
}

class _BackupStatusPageState extends State<BackupStatusPage>
    with WidgetsBindingObserver {
  String? _error;
  bool _deletingConfig = false;
  bool _sharingLogs = false;
  bool _keepAliveRunning = false;
  DateTime? _lastHandoffAt;
  final ForegroundUploadServiceBridge _foregroundBridge =
      ForegroundUploadServiceBridge();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.syncCoordinator.addListener(_onChanged);
    unawaited(_startForegroundKeepAlive(reason: 'page_active'));
    widget.syncCoordinator
        .start()
        .then((_) => _ensureBatteryExemption())
        .catchError((Object e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.syncCoordinator.removeListener(_onChanged);
    widget.syncCoordinator.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(
      ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Lifecycle state=${state.name}',
      ),
    );
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      final now = DateTime.now();
      final last = _lastHandoffAt;
      if (last != null && now.difference(last) < const Duration(seconds: 4)) {
        unawaited(
          ClientLogger.instance.log(
            tag: 'SYNC',
            message: 'Skipping duplicate background handoff state=${state.name}',
          ),
        );
        return;
      }
      _lastHandoffAt = now;
      unawaited(_startForegroundKeepAlive(reason: 'lifecycle_${state.name}'));
      unawaited(
        widget.syncCoordinator.triggerBackgroundHandoff(
          reason: 'lifecycle_${state.name}',
        ),
      );
    } else if (state == AppLifecycleState.resumed) {
      _lastHandoffAt = null;
      unawaited(
        ClientLogger.instance.log(
          tag: 'SYNC',
          message: 'Lifecycle resumed; keeping foreground keep-alive running',
        ),
      );
    }
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.syncCoordinator.snapshot;
    final percent = status.currentTotal > 0
        ? (status.currentOffset / status.currentTotal * 100).toStringAsFixed(1)
        : '0.0';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Backup Status'),
        actions: [
          IconButton(
            onPressed: _sharingLogs ? null : _openLogs,
            icon: const Icon(Icons.article_outlined),
            tooltip: 'View logs',
          ),
          IconButton(
            onPressed: _deletingConfig ? null : _confirmDeleteConfiguration,
            icon: _deletingConfig
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.delete_forever),
            tooltip: 'Delete configuration',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Total discovered: ${status.total}'),
            Text('Completed: ${status.completed}'),
            Text('Pending: ${status.pending}'),
            const SizedBox(height: 12),
            Text('Current file: ${status.currentFile ?? '-'}'),
            Text('Progress: ${status.currentOffset}/${status.currentTotal} ($percent%)'),
            const SizedBox(height: 16),
            const Text(
              'Scanner Debug',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text('Scanner state: ${status.scannerIsScanning ? 'scanning' : 'idle'}'),
            Text('Pages scanned: ${status.scannerPagesScanned}'),
            Text('Rows discovered: ${status.scannerRowsDiscovered}'),
            Text('Last page rows: ${status.scannerLastPageRows}'),
            Text('Last scan at: ${status.scannerLastScanAt ?? '-'}'),
            if (status.scannerLastError != null)
              Text(
                'Scanner error: ${status.scannerLastError}',
                style: const TextStyle(color: Colors.orange),
              ),
            if (status.syncLastError != null) ...[
              const SizedBox(height: 8),
              Text(
                'Sync error: ${status.syncLastError}',
                style: const TextStyle(color: Colors.deepOrange),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeleteConfiguration() async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete configuration?'),
        content: const Text(
          'This will remove saved login/device configuration and return to '
          'server discovery.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (shouldDelete != true || !mounted) {
      return;
    }

    setState(() => _deletingConfig = true);
    try {
      await widget.syncCoordinator.clearConfiguration();
      await widget.onDeleteConfiguration();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _deletingConfig = false);
      }
    }
  }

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
      setState(() => _error = 'Failed to open logs: $e');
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
      setState(() => _error = 'Failed to share logs: $e');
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

  Future<void> _ensureBatteryExemption() async {
    try {
      final status = await Permission.ignoreBatteryOptimizations.status;
      if (status.isGranted) {
        await ClientLogger.instance.log(
          tag: 'SYNC',
          message: 'Battery optimization exemption already granted',
        );
        return;
      }

      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Requesting battery optimization exemption',
      );
      final requested = await Permission.ignoreBatteryOptimizations.request();
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization request result=$requested',
      );

      if (!mounted || requested.isGranted) return;

      final openSettings = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Allow Background Backup'),
          content: const Text(
            'To keep uploads running in background (especially on Samsung), '
            'allow this app to ignore battery optimizations.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Open Settings'),
            ),
          ],
        ),
      );

      if (openSettings == true) {
        await openAppSettings();
      }
    } on PlatformException catch (e) {
      if ((e.message ?? '').contains('already running')) {
        await Future<void>.delayed(const Duration(seconds: 2));
        try {
          final retried = await Permission.ignoreBatteryOptimizations.request();
          await ClientLogger.instance.log(
            tag: 'SYNC',
            message: 'Battery optimization retry result=$retried',
          );
        } catch (_) {}
        return;
      }
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization platform error: $e',
      );
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization flow failed: $e',
      );
    }
  }

  Future<void> _startForegroundKeepAlive({required String reason}) async {
    if (_keepAliveRunning) {
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Foreground keep-alive already running reason=$reason',
      );
      return;
    }
    try {
      await _foregroundBridge.start();
      _keepAliveRunning = true;
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Foreground keep-alive service started reason=$reason',
      );
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Failed to start foreground keep-alive service: $e',
      );
    }
  }

}
