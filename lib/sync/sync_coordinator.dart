import 'dart:async';

import 'package:flutter/foundation.dart';

import '../auth/session_manager.dart';
import '../background/background_scheduler.dart';
import '../background/foreground_notification_service.dart';
import '../background/foreground_upload_service_bridge.dart';
import '../db/local_media_dao.dart';
import '../discovery/server_discovery_service.dart';
import '../logging/client_logger.dart';
import '../network/protocol_client.dart';
import '../network/server_verifier.dart';
import '../scanner/media_scanner.dart';
import 'batch_controller.dart';
import 'uploader.dart';

class BackupStatusSnapshot {
  const BackupStatusSnapshot({
    required this.total,
    required this.completed,
    required this.pending,
    required this.currentFile,
    required this.currentOffset,
    required this.currentTotal,
    required this.scannerPagesScanned,
    required this.scannerRowsDiscovered,
    required this.scannerLastPageRows,
    required this.scannerIsScanning,
    required this.scannerLastScanAt,
    required this.scannerLastError,
    required this.syncLastError,
  });

  final int total;
  final int completed;
  final int pending;
  final String? currentFile;
  final int currentOffset;
  final int currentTotal;
  final int scannerPagesScanned;
  final int scannerRowsDiscovered;
  final int scannerLastPageRows;
  final bool scannerIsScanning;
  final DateTime? scannerLastScanAt;
  final String? scannerLastError;
  final String? syncLastError;
}

class SyncCoordinator extends ChangeNotifier {
  SyncCoordinator({
    required LocalMediaDao mediaDao,
    required SessionManager sessionManager,
  })  : _mediaDao = mediaDao,
        _sessionManager = sessionManager;

  final LocalMediaDao _mediaDao;
  final SessionManager _sessionManager;
  final BackgroundScheduler _backgroundScheduler = BackgroundScheduler();
  final ForegroundNotificationService _foregroundNotificationService =
      ForegroundNotificationService();

  final ForegroundUploadServiceBridge _foregroundBridge =
      ForegroundUploadServiceBridge();

  Timer? _pollTimer;
  DateTime? _lastConnSummaryAt;
  String _effectiveHost = '-';
  int _configuredPort = -1;
  String _inetHost = '-';
  int _inetPort = -1;

  // Dirty-check fields to avoid unnecessary notifyListeners()
  int _lastTotal = -1;
  int _lastCompleted = -1;
  int _lastPending = -1;

  BackupStatusSnapshot _snapshot = const BackupStatusSnapshot(
    total: 0,
    completed: 0,
    pending: 0,
    currentFile: null,
    currentOffset: 0,
    currentTotal: 0,
    scannerPagesScanned: 0,
    scannerRowsDiscovered: 0,
    scannerLastPageRows: 0,
    scannerIsScanning: false,
    scannerLastScanAt: null,
    scannerLastError: null,
    syncLastError: null,
  );

  BackupStatusSnapshot get snapshot => _snapshot;

  Future<void> start() async {
    await ClientLogger.instance.log(tag: 'SYNC', message: 'Foreground sync start');
    
    // Start native foreground service (headless engine)
    try {
      await _foregroundBridge.start();
      await ClientLogger.instance.log(
        tag: 'SYNC', 
        message: 'Native foreground service started',
      );
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'SYNC', 
        message: 'Failed to start native foreground service: $e',
      );
    }

    await _backgroundScheduler.ensureScheduled();
    await _foregroundNotificationService.showOngoing(
      title: 'PhotoVault Sync',
      body: 'Monitoring backup status',
    );

    final device = await _sessionManager.getDeviceSession();
    if (device == null) {
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Device registration missing - waiting for login',
      );
      return;
    }

    var lanHost = device.lanHost;
    bool verified = false;

    // Try saved IP first
    final verifier = ServerVerifier();
    final savedIpReachable = await verifier.isReachable(
      host: lanHost,
      port: 6060,
    );

    if (savedIpReachable) {
      verified = await verifier.verifyServer(
        baseUrl: 'http://$lanHost:${device.lanPort}',
        expectedUniqueId: device.uniqueId,
      );

      if (verified) {
        await ClientLogger.instance.log(
          tag: 'SYNC',
          message: 'Using saved LAN IP: $lanHost (verified)',
        );
      }
    }

    // Fallback to Zeroconf if needed
    if (!verified) {
      final endpoint = await ServerDiscoveryService().discoverFirst(
        timeout: const Duration(seconds: 3),
      );

      if (endpoint != null) {
        verified = await verifier.verifyServer(
          baseUrl: 'http://${endpoint.host}:${endpoint.port}',
          expectedUniqueId: device.uniqueId,
        );

        if (verified) {
          lanHost = endpoint.host;
          await _sessionManager.updateLanHost(lanHost);
          await ClientLogger.instance.log(
            tag: 'SYNC',
            message: 'Discovered and verified new LAN IP: $lanHost',
          );
        }
      }
    }

    _effectiveHost = lanHost;
    _configuredPort = device.lanPort;
    _inetHost = device.inetHost;
    _inetPort = device.inetPort;

    await ClientLogger.instance.log(
      tag: 'SYNC',
      message:
          'Foreground sync: lanHost=$lanHost verified=$verified inetHost=$_inetHost:$_inetPort',
    );

    // We do NOT start BatchController or MediaScanner here anymore.
    // The BackgroundSyncRunner (via foreground service / workmanager) handles the actual work.
    // We just poll the DB to show progress.

    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      final counts = await _mediaDao.getCounts();

      // Only rebuild UI if counts actually changed (dirty-check)
      final changed = counts.totalDiscovered != _lastTotal ||
          counts.completed != _lastCompleted ||
          counts.pending != _lastPending;

      _snapshot = BackupStatusSnapshot(
        total: counts.totalDiscovered,
        completed: counts.completed,
        pending: counts.pending,
        currentFile: null,
        currentOffset: 0,
        currentTotal: 0,
        scannerPagesScanned: 0,
        scannerRowsDiscovered: 0,
        scannerLastPageRows: 0,
        scannerIsScanning: false,
        scannerLastScanAt: null,
        scannerLastError: null,
        syncLastError: _snapshot.syncLastError,
      );

      await _logConnectionSummaryIfDue();

      if (changed) {
        _lastTotal = counts.totalDiscovered;
        _lastCompleted = counts.completed;
        _lastPending = counts.pending;
        notifyListeners();
      }
    });
  }

  Future<void> clearConfiguration() async {
    await ClientLogger.instance.log(tag: 'SYNC', message: 'Clearing configuration');
    await _backgroundScheduler.cancelAll();
    await _sessionManager.clearConfiguration();
  }

  Future<void> triggerBackgroundHandoff({String reason = 'unknown'}) async {
    await ClientLogger.instance.log(
      tag: 'SYNC',
      message: 'Triggering background handoff reason=$reason',
    );
    await _backgroundScheduler.ensureScheduled();
    await _backgroundScheduler.triggerNow();
    await ClientLogger.instance.log(
      tag: 'SYNC',
      message: 'Background handoff queued reason=$reason',
    );
  }

  @override
  void dispose() {
    ClientLogger.instance.log(tag: 'SYNC', message: 'Foreground sync dispose');
    _pollTimer?.cancel();
    _foregroundNotificationService.clear();
    // Do not stop foreground bridge service here - we want it to persist even if UI is closed
    // actually, if we want "keep alive", we should keep it.
    // If the user kills the UI, they might expect backup to continue.
    // But Android lifecycle might kill it if we don't bind.
    // SyncCoordinator lifecycle is tied to UI.
    // Let's leave it running.
    super.dispose();
  }

  Future<void> _logConnectionSummaryIfDue() async {
    final now = DateTime.now();
    final last = _lastConnSummaryAt;
    if (last != null && now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _lastConnSummaryAt = now;

    final rawError = _snapshot.syncLastError ?? '-';
    final lastError = rawError.length > 140
        ? '${rawError.substring(0, 140)}...'
        : rawError;
    await ClientLogger.instance.log(
      tag: 'SYNC',
      message:
          'ConnSummary fg lanHost=$_effectiveHost lanPort=$_configuredPort inetHost=$_inetHost:$_inetPort total=${_snapshot.total} completed=${_snapshot.completed} pending=${_snapshot.pending} last_error=$lastError',
    );
  }
}
