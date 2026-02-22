import 'dart:io';

import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../network/protocol_client.dart';
import 'backup_setting.dart';
import 'transmit_queue.dart';

class UploadProgress {
  const UploadProgress({
    required this.path,
    required this.offset,
    required this.totalSize,
  });

  final String path;
  final int offset;
  final int totalSize;

  double get fraction => totalSize == 0 ? 0 : offset / totalSize;
}

class Uploader {
  Uploader({required ProtocolClient protocolClient})
      : _protocolClient = protocolClient;

  final ProtocolClient _protocolClient;
  static const MethodChannel _mediaStoreChannel =
      MethodChannel('photovault/media_store');
  final Map<String, String> _checksumCache = <String, String>{};

  Future<bool> uploadItem({
    required TransmitItem item,
    required String deviceId,
    required String uniqueId,
    required void Function(UploadProgress progress) onProgress,
  }) async {
    final safeUploadName = p.basename(item.uploadName);
    if (item.path.startsWith('content://')) {
      return _uploadContentUri(
        item: item,
        safeUploadName: safeUploadName,
        deviceId: deviceId,
        uniqueId: uniqueId,
        onProgress: onProgress,
      );
    }

    final file = File(item.path);
    if (!await file.exists()) {
      return false;
    }

    final raf = await file.open(mode: FileMode.read);
    try {
      final fileLength = await raf.length();
      final buffer = Uint8List(item.chunkSize);

      while (item.offset < fileLength) {
        while (await BackupSetting.isStopped()) {
          await Future<void>.delayed(const Duration(seconds: 60));
        }

        await raf.setPosition(item.offset);
        final read = await raf.readInto(buffer);
        if (read <= 0) break;

        final payload = Uint8List.sublistView(buffer, 0, read);
        final isLast = item.offset + read >= fileLength;

        final result = await _protocolClient.sendChunk(
          deviceId: deviceId,
          uniqueId: uniqueId,
          filePath: item.path,
          uploadNameHint: safeUploadName,
          fileSizeHint: fileLength,
          offset: item.offset,
          chunk: payload,
          isLastChunk: isLast,
        );

        if (!result.accepted) {
          return false;
        }

        item.offset = result.nextOffset;
        onProgress(
          UploadProgress(
            path: item.path,
            offset: item.offset,
            totalSize: fileLength,
          ),
        );
      }

      return item.offset >= fileLength;
    } finally {
      await raf.close();
    }
  }

  Future<bool> _uploadContentUri({
    required TransmitItem item,
    required String safeUploadName,
    required String deviceId,
    required String uniqueId,
    required void Function(UploadProgress progress) onProgress,
  }) async {
    final fileLength = item.fileSize;
    if (fileLength <= 0) {
      return false;
    }
    final checksum = await _contentChecksum(item.path, fileLength, item.chunkSize);

    while (item.offset < fileLength) {
      while (await BackupSetting.isStopped()) {
        await Future<void>.delayed(const Duration(seconds: 60));
      }

      final remaining = fileLength - item.offset;
      final requestSize = remaining > item.chunkSize ? item.chunkSize : remaining;

      final payload = await _mediaStoreChannel.invokeMethod<Uint8List>(
        'readMediaChunk',
        <String, Object>{
          'path': item.path,
          'offset': item.offset,
          'length': requestSize,
        },
      );

      final chunk = payload ?? Uint8List(0);
      if (chunk.isEmpty) {
        break;
      }

      final isLast = item.offset + chunk.length >= fileLength;
      final result = await _protocolClient.sendChunk(
        deviceId: deviceId,
        uniqueId: uniqueId,
        filePath: item.path,
        uploadNameHint: safeUploadName,
        fileSizeHint: fileLength,
        fileChecksumHint: checksum,
        offset: item.offset,
        chunk: chunk,
        isLastChunk: isLast,
      );

      if (!result.accepted) {
        return false;
      }

      item.offset = result.nextOffset;
      onProgress(
        UploadProgress(
          path: item.path,
          offset: item.offset,
          totalSize: fileLength,
        ),
      );
    }

    return item.offset >= fileLength;
  }

  Future<String> _contentChecksum(String path, int fileLength, int chunkSize) async {
    final cached = _checksumCache[path];
    if (cached != null) {
      return cached;
    }

    final digestSink = _DigestSink();
    final output = sha256.startChunkedConversion(digestSink);
    var offset = 0;
    while (offset < fileLength) {
      final remaining = fileLength - offset;
      final requestSize = remaining > chunkSize ? chunkSize : remaining;
      final payload = await _mediaStoreChannel.invokeMethod<Uint8List>(
        'readMediaChunk',
        <String, Object>{
          'path': path,
          'offset': offset,
          'length': requestSize,
        },
      );
      final chunk = payload ?? Uint8List(0);
      if (chunk.isEmpty) {
        break;
      }
      output.add(chunk);
      offset += chunk.length;
    }
    output.close();
    final value = digestSink.value?.toString() ?? '';
    _checksumCache[path] = value;
    return value;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
