import 'dart:async';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../db/local_media_dao.dart';
import '../discovery/server_discovery_service.dart';
import '../logging/client_logger.dart';
import '../network/protocol_client.dart';
import '../network/server_verifier.dart';
import '../sync/uploader.dart';
import '../auth/session_manager.dart';
import 'transmit_queue.dart';

class BatchProgress {
  const BatchProgress({
    required this.currentFile,
    required this.offset,
    required this.total,
  });

  final String currentFile;
  final int offset;
  final int total;
}

class BatchController {
  BatchController({
    required LocalMediaDao mediaDao,
    required ProtocolClient protocolClient,
    required Uploader uploader,
    required String clientUuid,
    required String uniqueId,
    required String deviceId,
    required String lanHost,
    required int lanPort,
    required String inetHost,
    required int inetPort,
    required String serverPublicKeyPem,
    required String clientPrivateKeyPem,
    this.batchSize = 20,
    this.chunkSize = 8 * 1024 * 1024,
  })  : _mediaDao = mediaDao,
        _protocolClient = protocolClient,
        _uploader = uploader,
        _clientUuid = clientUuid,
        _uniqueId = uniqueId,
        _deviceId = deviceId,
        _lanHost = lanHost,
        _lanPort = lanPort,
        _inetHost = inetHost,
        _inetPort = inetPort,
        _serverPublicKeyPem = serverPublicKeyPem,
        _clientPrivateKeyPem = clientPrivateKeyPem;

  final LocalMediaDao _mediaDao;
  final ProtocolClient _protocolClient;
  final Uploader _uploader;
  final String _clientUuid;
  final String _uniqueId;
  final String _deviceId;
  final String _lanHost;
  final int _lanPort;
  final String _inetHost;
  final int _inetPort;
  final String _serverPublicKeyPem;
  final String _clientPrivateKeyPem;

  final int batchSize;
  final int chunkSize;

  final TransmitQueue _queue = TransmitQueue();
  final StreamController<BatchProgress> _progressController =
      StreamController.broadcast();
  final StreamController<String> _errorController =
      StreamController.broadcast();

  Stream<BatchProgress> get progressStream => _progressController.stream;
  Stream<String> get errorStream => _errorController.stream;

  Isolate? _worker;
  ReceivePort? _receivePort;
  
  // Track bytes transferred for periodic LAN discovery
  int _bytesTransferredSinceLastCheck = 0;
  static const int _lanCheckThreshold = 50 * 1024 * 1024; // 50 MB

  Future<void> start({required Future<void> scannerReady}) async {
    _receivePort = ReceivePort();
    _worker = await Isolate.spawn(
      _batchWorker,
      _receivePort!.sendPort,
    );

    await scannerReady;
    unawaited(_runLoop());
  }

  Future<void> stop() async {
    await _errorController.close();
    await _progressController.close();
    _receivePort?.close();
    _worker?.kill(priority: Isolate.immediate);
  }

  Future<void> _runLoop({bool singleRun = false}) async {
    while (true) {
      try {
        final init = await _protocolClient.dataConnectionInit(
          clientUuid: _clientUuid,
          uniqueId: _uniqueId,
          deviceId: _deviceId,
          lanHost: _lanHost,
          lanPort: _lanPort,
          inetHost: _inetHost,
          inetPort: _inetPort,
          serverPublicKeyPem: _serverPublicKeyPem,
          clientPrivateKeyPem: _clientPrivateKeyPem,
        );

        await _mediaDao.updateFromServerInit(
          completedPaths: init.completedPaths,
          partialOffsets: init.partialOffsets,
        );

        while (true) {
          if (_queue.isEmpty) {
            await _buildQueueFromDb(init.partialOffsets);
          }

          if (_queue.isEmpty) {
            if (singleRun) return; // Exit if queue is empty in single-run mode
            await Future<void>.delayed(const Duration(seconds: 60));
            continue;
          }

          // Process the current batch, accumulating completed IDs
          final completedIds = <int>[];

          while (_queue.isNotEmpty) {
            final item = _queue.removeFirst();
            if (item == null) continue;

            final ok = await _sendWithRetry(item);
            if (!ok) {
              await _mediaDao.markError(item.fileId);
            } else {
              completedIds.add(item.fileId);
              // Track bytes transferred and check for LAN periodically
              _bytesTransferredSinceLastCheck += item.fileSize;
              
              if (_protocolClient.isUsingInet && _bytesTransferredSinceLastCheck >= _lanCheckThreshold) {
                await _checkForLanAndReconnect();
                _bytesTransferredSinceLastCheck = 0;
              }
            }
          }

          // Flush all completed IDs in a single transaction (Fix 5)
          if (completedIds.isNotEmpty) {
            await _mediaDao.markDoneBatch(completedIds);
          }
        }
      } catch (e) {
        _queue.clear();
        await _protocolClient.closeAllTransfers();
        if (!_errorController.isClosed) {
          _errorController.add(e.toString());
        }
        if (singleRun) rethrow; // Propagate error in single-run mode to allow retry control by caller
        await Future<void>.delayed(const Duration(seconds: 10));
      }
    }
  }

  /// Runs the batch processor until the queue is empty, then returns.
  /// Used by the background coordinator to perform a 'Upload Phase'.
  Future<void> runUntilEmpty({required Future<void> scannerReady}) async {
    _receivePort = ReceivePort();
    _worker = await Isolate.spawn(
      _batchWorker,
      _receivePort!.sendPort,
    );

    await scannerReady;
    await _runLoop(singleRun: true);
    await stop();
  }

  Future<void> _buildQueueFromDb(Map<String, int> partialOffsets) async {
    final rows = await _mediaDao.fetchUndoneBatch(limit: batchSize);
    for (final row in rows) {
      _queue.add(
        TransmitItem(
          fileId: row.id ?? -1,
          path: row.path,
          uploadName: p.basename(row.uploadName.isEmpty ? row.path : row.uploadName),
          fileSize: row.fileSize,
          offset: partialOffsets[row.path] ?? 0,
          chunkSize: chunkSize,
        ),
      );
    }
  }

  Future<bool> _sendWithRetry(TransmitItem item) async {
    while (item.retryCount < 10) {
      bool uploaded = false;
      try {
        uploaded = await _uploader.uploadItem(
          item: item,
          deviceId: _deviceId,
          uniqueId: _uniqueId,
          onProgress: (progress) {
            _progressController.add(
              BatchProgress(
                currentFile: progress.path,
                offset: progress.offset,
                total: progress.totalSize,
              ),
            );
          },
        );
      } catch (e) {
        uploaded = false;
        if (!_errorController.isClosed) {
          _errorController.add(
            'Upload failed for ${item.path} at offset ${item.offset}: $e',
          );
        }
      }

      if (uploaded) {
        await _mediaDao.markDone(item.fileId);
        return true;
      }

      item.retryCount += 1;
      await _mediaDao.markPartial(item.fileId);

      final backoff = Duration(seconds: 1 << (item.retryCount.clamp(0, 5)));
      await Future<void>.delayed(backoff);
    }

    return false;
  }

  /// Check if LAN is available and reconnect if so
  Future<void> _checkForLanAndReconnect() async {
    try {
      await ClientLogger.instance.log(
        tag: 'BATCH',
        message: 'Checking for LAN availability (transferred ${(_bytesTransferredSinceLastCheck / (1024 * 1024)).toStringAsFixed(1)} MB via inet)',
      );

      // Try to discover LAN server
      final verifier = ServerVerifier();
      final savedIpReachable = await verifier.isReachable(
        host: _lanHost,
        port: 6060,
        timeout: const Duration(seconds: 1),
      );

      if (savedIpReachable) {
        // Verify it's the correct server
        final verified = await verifier.verifyServer(
          baseUrl: 'http://$_lanHost:$_lanPort',
          expectedUniqueId: _uniqueId,
        );

        if (verified) {
          await ClientLogger.instance.log(
            tag: 'BATCH',
            message: 'LAN available! Reconnecting to $_lanHost (switching from inet)',
          );

          // Close current inet connection and reconnect via LAN
          await _protocolClient.closeAllTransfers();
          
          // The next connection will use LAN
          return;
        }
      }

      // Try Zeroconf discovery
      final discovered = await ServerDiscoveryService().discoverFirst(
        timeout: const Duration(seconds: 2),
      );

      if (discovered != null) {
        final verified = await verifier.verifyServer(
          baseUrl: 'http://${discovered.host}:${discovered.port}',
          expectedUniqueId: _uniqueId,
        );

        if (verified) {
          await ClientLogger.instance.log(
            tag: 'BATCH',
            message: 'LAN discovered at ${discovered.host}! Reconnecting (switching from inet)',
          );

          // Update saved LAN host
          await SessionManager().updateLanHost(discovered.host);

          // Close current inet connection and reconnect via LAN
          await _protocolClient.closeAllTransfers();
          
          return;
        }
      }

      await ClientLogger.instance.log(
        tag: 'BATCH',
        message: 'LAN not available, continuing with inet',
      );
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'BATCH',
        message: 'LAN check failed: $e',
      );
    }
  }

  static void _batchWorker(SendPort sendPort) {
    sendPort.send('batch_worker_started');
  }
}
