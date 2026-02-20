import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class ForegroundNotificationService {
  static const String _channelId = 'photovault_sync_channel';
  static const int _notificationId = 41001;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: androidInit);
    await _plugin.initialize(settings);

    const channel = AndroidNotificationChannel(
      _channelId,
      'PhotoVault Sync',
      description: 'Foreground sync notifications for media backup',
      importance: Importance.low,
    );

    final android = _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(channel);
    _initialized = true;
  }

  Future<void> showOngoing({required String title, required String body}) async {
    await initialize();
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        'PhotoVault Sync',
        channelDescription: 'Foreground sync notifications for media backup',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        autoCancel: false,
        onlyAlertOnce: true,
        category: AndroidNotificationCategory.progress,
      ),
    );

    await _plugin.show(_notificationId, title, body, details);
  }

  Future<void> clear() async {
    await _plugin.cancel(_notificationId);
  }
}
