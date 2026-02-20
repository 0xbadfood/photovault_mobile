import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

class ClientLogger {
  ClientLogger._();

  static final ClientLogger instance = ClientLogger._();

  final Lock _lock = Lock();
  File? _file;
  bool _ready = false;

  Future<void> init() async {
    if (_ready) return;
    await _lock.synchronized(() async {
      if (_ready) return;
      final baseDir = await getApplicationSupportDirectory();
      final logsDir = Directory(p.join(baseDir.path, 'logs'));
      await logsDir.create(recursive: true);
      _file = File(p.join(logsDir.path, 'client.log'));
      if (!await _file!.exists()) {
        await _file!.create(recursive: true);
      }
      _ready = true;
    });
  }

  int _writesSinceRotateCheck = 0;
  static const int _rotateCheckInterval = 100;

  Future<void> log({
    required String tag,
    required String message,
  }) async {
    await _lock.synchronized(() async {
      await init();
      _writesSinceRotateCheck++;
      if (_writesSinceRotateCheck >= _rotateCheckInterval) {
        _writesSinceRotateCheck = 0;
        await _rotateIfNeeded();
      }
      final line = '[${DateTime.now().toIso8601String()}][$tag] $message';
      await _file!.writeAsString('$line\n', mode: FileMode.append, flush: false);
      // Only print to logcat in debug builds to avoid blocking the
      // Android main thread via platform channel in production.
      assert(() { debugPrint(line); return true; }());
    });
  }

  Future<String> readTail({int maxBytes = 80000}) async {
    return _lock.synchronized(() async {
      await init();
      final data = await _file!.readAsBytes();
      if (data.length <= maxBytes) {
        return String.fromCharCodes(data);
      }
      final tail = data.sublist(data.length - maxBytes);
      return String.fromCharCodes(tail);
    });
  }

  Future<String> logFilePath() async {
    await init();
    return _file!.path;
  }

  Future<String> nativeLogFilePath() async {
    final baseDir = await getApplicationSupportDirectory();
    return p.join(baseDir.path, 'logs', 'native.log');
  }

  Future<void> _rotateIfNeeded() async {
    final file = _file!;
    if (!await file.exists()) {
      await file.create(recursive: true);
      return;
    }
    final size = await file.length();
    const maxSize = 2 * 1024 * 1024;
    if (size < maxSize) return;
    final backup = File('${file.path}.1');
    if (await backup.exists()) {
      await backup.delete();
    }
    await file.rename(backup.path);
    _file = File(file.path);
    await _file!.create(recursive: true);
  }
}
