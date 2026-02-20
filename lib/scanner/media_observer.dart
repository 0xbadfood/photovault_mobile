import 'package:flutter/services.dart';

class MediaObserver {
  MediaObserver({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('photovault/media_store');

  final MethodChannel _channel;

  Future<void> start() async {
    await _channel.invokeMethod<void>('startMediaObserver');
  }

  Future<void> stop() async {
    await _channel.invokeMethod<void>('stopMediaObserver');
  }
}
