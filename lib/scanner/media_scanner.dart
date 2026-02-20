import 'dart:async';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../logging/client_logger.dart';
import '../db/local_media_dao.dart';
import '../models/local_media.dart';
import 'media_observer.dart';

class ScannerDebugSnapshot {
  const ScannerDebugSnapshot({
    required this.pagesScanned,
    required this.rowsDiscovered,
    required this.lastPageRows,
    required this.isScanning,
    this.lastScanAt,
    this.lastError,
  });

  final int pagesScanned;
  final int rowsDiscovered;
  final int lastPageRows;
  final bool isScanning;
  final DateTime? lastScanAt;
  final String? lastError;
}

class MediaScanner {
  MediaScanner({
    required LocalMediaDao mediaDao,
    MediaObserver? mediaObserver,
    MethodChannel? mediaStoreChannel,
    this.headless = false,
  })  : _mediaDao = mediaDao,
        _mediaObserver = mediaObserver ?? MediaObserver(),
        _channel = mediaStoreChannel ??
            const MethodChannel('photovault/media_store');

  /// When true, skip interactive permission requests (no Activity available).
  final bool headless;

  final LocalMediaDao _mediaDao;
  final MediaObserver _mediaObserver;
  final MethodChannel _channel;

  Isolate? _worker;
  ReceivePort? _receivePort;
  final Completer<void> _initialScanCompleter = Completer<void>();
  ScannerDebugSnapshot _debug = const ScannerDebugSnapshot(
    pagesScanned: 0,
    rowsDiscovered: 0,
    lastPageRows: 0,
    isScanning: false,
  );

  ScannerDebugSnapshot get debugSnapshot => _debug;

  Future<int> start() async {
    _debug = const ScannerDebugSnapshot(
      pagesScanned: 0,
      rowsDiscovered: 0,
      lastPageRows: 0,
      isScanning: true,
    );
    
    int newItemsCount = 0;

    try {
      await _ensureMediaPermissions();

      _receivePort = ReceivePort();
      _worker = await Isolate.spawn(_scannerWorker, _receivePort!.sendPort);

      newItemsCount = await _runPagedScan();
      if (!_initialScanCompleter.isCompleted) {
        _initialScanCompleter.complete();
      }

      await _mediaObserver.start();
    } catch (e) {
      _debug = ScannerDebugSnapshot(
        pagesScanned: _debug.pagesScanned,
        rowsDiscovered: _debug.rowsDiscovered,
        lastPageRows: _debug.lastPageRows,
        isScanning: false,
        lastScanAt: _debug.lastScanAt,
        lastError: e.toString(),
      );
      rethrow;
    }
    return newItemsCount;
  }

  Future<void> stop() async {
    await _mediaObserver.stop();
    _receivePort?.close();
    _worker?.kill(priority: Isolate.immediate);
  }

  Future<int> _runPagedScan() async {
    const pageSize = 200;
    var offset = 0;
    var pages = 0;
    var totalRows = 0;
    final scannedPaths = <String>{};

    await ClientLogger.instance.log(
      tag: 'SCANNER',
      message: 'Starting paged scan',
    );

    while (true) {
      final rows = await _channel.invokeMethod<List<dynamic>>(
        'queryMediaPage',
        <String, Object>{
          'limit': pageSize,
          'offset': offset,
          'kinds': ['image', 'video'],
          // TODO: persist and pass incremental high-water mark timestamp.
          'modifiedAfter': 0,
        },
      );

      final count = rows?.length ?? 0;
      await ClientLogger.instance.log(
        tag: 'SCANNER',
        message: 'Query page result offset=$offset count=$count',
      );

      final parsed = (rows ?? const <dynamic>[])
          .cast<Map<Object?, Object?>>()
          .map((e) => LocalMedia(
                path: e['path'] as String,
                uploadName: (e['upload_name'] as String?) ?? '',
                mimeType: e['mime_type'] as String? ?? 'application/octet-stream',
                fileSize: (e['file_size'] as num?)?.toInt() ?? 0,
                lastModified: (e['last_modified'] as num?)?.toInt() ?? 0,
                checksum: null,
                transmitStatus: TransmitStatus.pending,
                isNew: true,
              ))
          .toList(growable: false);

      if (parsed.isEmpty) {
        _debug = ScannerDebugSnapshot(
          pagesScanned: pages,
          rowsDiscovered: totalRows,
          lastPageRows: 0,
          isScanning: false,
          lastScanAt: DateTime.now(),
          lastError: _debug.lastError,
        );
        break;
      }

      await _mediaDao.upsertMediaBatch(parsed);
      for (final item in parsed) {
        scannedPaths.add(item.path);
      }
      pages += 1;
      totalRows += parsed.length;
      _debug = ScannerDebugSnapshot(
        pagesScanned: pages,
        rowsDiscovered: totalRows,
        lastPageRows: parsed.length,
        isScanning: true,
        lastScanAt: DateTime.now(),
        lastError: _debug.lastError,
      );

      if (parsed.length < pageSize) {
        _debug = ScannerDebugSnapshot(
          pagesScanned: pages,
          rowsDiscovered: totalRows,
          lastPageRows: parsed.length,
          isScanning: false,
          lastScanAt: DateTime.now(),
          lastError: _debug.lastError,
        );
        break;
      }
      offset += parsed.length;
    }

    await ClientLogger.instance.log(
      tag: 'SCANNER',
      message: 'Scan complete totalRows=$totalRows',
    );

    await _mediaDao.pruneRowsNotInPaths(scannedPaths);
    return totalRows;
  }

  Future<void> _ensureMediaPermissions() async {
    await ClientLogger.instance.log(
      tag: 'SCANNER',
      message: 'Checking permissions... (headless=$headless)',
    );

    // Android 13+ (SDK 33) requires granular permissions.
    final photos = await Permission.photos.status;
    final videos = await Permission.videos.status;

    bool photosOk = photos.isGranted || photos.isLimited;
    bool videosOk = videos.isGranted || videos.isLimited;

    if (photosOk && videosOk) return;

    // Fallback for Android < 13: Storage permission
    final storage = await Permission.storage.status;
    if (storage.isGranted || storage.isLimited) return;

    // If running headless (background service), we cannot show permission dialogs.
    // Permissions must have been granted earlier via the UI (HomeShell).
    if (headless) {
      await ClientLogger.instance.log(
        tag: 'SCANNER',
        message: 'Headless mode: permissions not granted yet, skipping scan.',
      );
      throw StateError(
        'Media permissions not granted. Open the app to grant access.',
      );
    }

    // Interactive: request permissions
    if (!photosOk || !videosOk) {
      final resultMap = await [
        Permission.photos,
        Permission.videos,
      ].request();

      final photosRes = resultMap[Permission.photos]!;
      final videosRes = resultMap[Permission.videos]!;

      await ClientLogger.instance.log(
        tag: 'SCANNER',
        message: 'Permission request result photos=$photosRes videos=$videosRes',
      );

      photosOk = photosRes.isGranted || photosRes.isLimited;
      videosOk = videosRes.isGranted || videosRes.isLimited;
    }

    if (photosOk && videosOk) return;

    // Fallback: try legacy storage permission
    if (!storage.isGranted && !storage.isLimited) {
      if (!storage.isPermanentlyDenied) {
        await ClientLogger.instance.log(
          tag: 'SCANNER',
          message: 'Requesting legacy storage permission...',
        );
        final storageRes = await Permission.storage.request();
        await ClientLogger.instance.log(
          tag: 'SCANNER',
          message: 'Storage permission result=$storageRes',
        );
        if (storageRes.isGranted || storageRes.isLimited) return;
      }
    }

    throw StateError(
      'Media permissions are required to scan photos/videos. '
      'Please grant access in app settings.',
    );
  }

  static void _scannerWorker(SendPort sendPort) {
    sendPort.send('scanner_worker_started');
  }
}
