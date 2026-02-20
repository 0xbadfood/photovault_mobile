import 'dart:async';

import '../auth/session_manager.dart';
import '../db/local_media_dao.dart';
import '../db/local_media_db.dart';
import '../logging/client_logger.dart';
import '../network/protocol_client.dart';
import '../scanner/media_scanner.dart';
import '../sync/batch_controller.dart';
import '../sync/uploader.dart';

enum BackgroundState { idle, scanning, uploading, paused, error }

class BackgroundSyncRunner {
  final SessionManager _sessionManager = SessionManager();
  final LocalMediaDb _db = LocalMediaDb.instance;
  late final LocalMediaDao _dao = LocalMediaDao(_db);

  /// Main entry point — runs exactly ONE scan+upload cycle and returns.
  /// The caller (foreground_sync_runner or background_scheduler) is
  /// responsible for the outer loop / re-scheduling.
  Future<void> runOnce() async {
    await _safeLog('Coordinator starting cycle...');

    try {
      // 1. Check Configuration & Pause State
      final device = await _sessionManager.getDeviceSession();
      if (device == null) {
        await _safeLog('No device session. Skipping cycle.');
        return;
      }

      final isEnabled = await _sessionManager.isBackupEnabled();
      if (!isEnabled) {
        await _safeLog('Backup paused by user. Skipping cycle.');
        return;
      }

      // 2. Scan Phase
      await _safeLog('State: SCANNING');
      int newItems = 0;
      try {
        final scanner = MediaScanner(mediaDao: _dao, headless: true);
        newItems = await scanner.start();
        await scanner.stop();
        await _safeLog('Scan complete. Found $newItems new items.');
      } catch (e) {
        await _safeLog('Scan failed: $e');
      }

      // Check if we have anything to upload (new items OR existing pending items)
      final pendingCount = await _dao.countPending();

      if (newItems == 0 && pendingCount == 0) {
        await _safeLog('State: IDLE (No items to sync).');
        return;
      }

      // 3. Upload Phase
      await _safeLog('State: UPLOADING (Pending: $pendingCount, New: $newItems)');
      try {
        final protocolClient = ProtocolClient(
          baseUrl: 'http://${device.lanHost}:${device.lanPort}',
        );
        final uploader = Uploader(protocolClient: protocolClient);

        final batchController = BatchController(
          mediaDao: _dao,
          protocolClient: protocolClient,
          uploader: uploader,
          clientUuid: device.clientUuid,
          uniqueId: device.uniqueId,
          deviceId: device.deviceId,
          lanHost: device.lanHost,
          lanPort: device.lanPort,
          inetHost: device.inetHost,
          inetPort: device.inetPort,
          serverPublicKeyPem: device.serverPublicKeyPem,
          clientPrivateKeyPem: device.clientPrivateKeyPem,
        );

        await batchController.runUntilEmpty(
          scannerReady: Future.value(),
        );

        await _safeLog('Upload batch complete.');
      } catch (e) {
        await _safeLog('Upload phase failed: $e');
      }

      await _safeLog('Cycle complete.');
    } catch (e, st) {
      await _safeLog('CRITICAL COORDINATOR ERROR: $e\n$st');
    }
  }

  Future<void> _safeLog(String message) async {
    try {
      await ClientLogger.instance.log(tag: 'COORDINATOR', message: message);
    } catch (_) {}
  }
}
