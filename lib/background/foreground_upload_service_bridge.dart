import 'package:flutter/services.dart';

class ForegroundUploadServiceBridge {
  static const MethodChannel _channel =
      MethodChannel('photovault/foreground_upload');

  Future<void> start() async {
    await _channel.invokeMethod<void>('startForegroundUploadService');
  }

  Future<void> stop() async {
    await _channel.invokeMethod<void>('stopForegroundUploadService');
  }
}
