import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import '../logging/client_logger.dart';
import 'background_sync_runner.dart';

@pragma('vm:entry-point')
Future<void> foregroundServiceMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  ui.DartPluginRegistrant.ensureInitialized();

  final nativeTrace = const MethodChannel('photovault/native_trace');

  Future<void> trace(String message) async {
    try {
      await nativeTrace.invokeMethod<void>('log', <String, Object?>{
        'message': message,
      });
    } catch (_) {}
    try {
      await ClientLogger.instance.log(
        tag: 'BG',
        message: message,
      );
    } catch (_) {}
  }

  // Initialize logger before using it to prevent hanging
  try {
    await ClientLogger.instance.init();
  } catch (e) {
    // If init fails, trace will only use native logging
  }

  await trace('Foreground service isolate started');

  while (true) {
    try {
      await trace('Foreground service tick');
      await BackgroundSyncRunner().runOnce();
    } catch (e, st) {
      await trace('Foreground service runOnce failed: $e\n$st');
    }
    await Future<void>.delayed(const Duration(seconds: 45));
  }
}
