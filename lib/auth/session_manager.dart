import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class DeviceSession {
  const DeviceSession({
    required this.deviceId,
    required this.uniqueId,
    required this.clientUuid,
    required this.serverPublicKeyPem,
    required this.clientPrivateKeyPem,
    required this.lanHost,
    required this.lanPort,
    required this.inetHost,
    required this.inetPort,
    required this.serverWebappUrl,
  });

  final String deviceId;
  final String uniqueId;
  final String clientUuid;
  final String serverPublicKeyPem;
  final String clientPrivateKeyPem;
  final String lanHost;          // Zeroconf-discovered LAN IP
  final int lanPort;             // 6060 for config, 7070 for data
  final String inetHost;         // Internet-accessible hostname
  final int inetPort;            // Internet data transfer port
  final String serverWebappUrl;  // Remote webapp URL fallback
}

class SessionManager {
  SessionManager({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _kUsername = 'username';
  static const String _kPassword = 'password';
  static const String _kAuthToken = 'auth_token';
  static const String _kDeviceId = 'device_id';
  static const String _kUniqueId = 'unique_id';
  static const String _kClientUuid = 'client_uuid';
  static const String _kServerPublicKeyPem = 'server_public_key_pem';
  static const String _kClientPrivateKeyPem = 'client_private_key_pem';
  static const String _kLanHost = 'lan_host';
  static const String _kLanPort = 'lan_port';
  static const String _kInetHost = 'inet_host';
  static const String _kInetPort = 'inet_port';
  static const String _kServerWebappUrl = 'server_webapp_url';

  final FlutterSecureStorage _storage;

  Future<void> persistLogin({
    required String username,
    required String password,
    required String authToken,
  }) async {
    await _storage.write(key: _kUsername, value: username);
    await _storage.write(key: _kPassword, value: password);
    await _storage.write(key: _kAuthToken, value: authToken);
  }

  Future<(String, String)?> getCredentials() async {
    final username = await _storage.read(key: _kUsername);
    final password = await _storage.read(key: _kPassword);
    if (username == null || password == null) return null;
    return (username, password);
  }

  Future<String?> getToken() => _storage.read(key: _kAuthToken);

  Future<void> persistDeviceRegistration({
    required String deviceId,
    required String uniqueId,
    required String clientUuid,
    required String serverPublicKeyPem,
    required String clientPrivateKeyPem,
    required String lanHost,
    required int lanPort,
    required String inetHost,
    required int inetPort,
    required String serverWebappUrl,
  }) async {
    await _storage.write(key: _kDeviceId, value: deviceId);
    await _storage.write(key: _kUniqueId, value: uniqueId);
    await _storage.write(key: _kClientUuid, value: clientUuid);
    await _storage.write(key: _kServerPublicKeyPem, value: serverPublicKeyPem);
    await _storage.write(key: _kClientPrivateKeyPem, value: clientPrivateKeyPem);
    await _storage.write(key: _kLanHost, value: lanHost);
    await _storage.write(key: _kLanPort, value: lanPort.toString());
    await _storage.write(key: _kInetHost, value: inetHost);
    await _storage.write(key: _kInetPort, value: inetPort.toString());
    await _storage.write(key: _kServerWebappUrl, value: serverWebappUrl);
  }

  Future<bool> hasRegisteredDevice() async {
    return (await getDeviceSession()) != null;
  }

  Future<void> updateLanHost(String host) async {
    await _storage.write(key: _kLanHost, value: host);
  }

  Future<DeviceSession?> getDeviceSession() async {
    final id = await _storage.read(key: _kDeviceId);
    final uniqueId = await _storage.read(key: _kUniqueId);
    final clientUuid = await _storage.read(key: _kClientUuid);
    final serverPub = await _storage.read(key: _kServerPublicKeyPem);
    final clientPriv = await _storage.read(key: _kClientPrivateKeyPem);
    final lanHost = await _storage.read(key: _kLanHost);
    final lanPortRaw = await _storage.read(key: _kLanPort);
    final inetHost = await _storage.read(key: _kInetHost);
    final inetPortRaw = await _storage.read(key: _kInetPort);
    final serverWebappUrl = await _storage.read(key: _kServerWebappUrl);
    
    final lanPort = int.tryParse(lanPortRaw ?? '');
    final inetPort = int.tryParse(inetPortRaw ?? '');

    if (id == null ||
        uniqueId == null ||
        serverPub == null ||
        clientPriv == null ||
        lanHost == null ||
        lanPort == null) {
      return null;
    }

    // Keep protocol identifiers aligned: client_uuid must equal device_id.
    final effectiveClientUuid = clientUuid == id ? clientUuid! : id;
    if (clientUuid != effectiveClientUuid) {
      await _storage.write(key: _kClientUuid, value: effectiveClientUuid);
    }

    return DeviceSession(
      deviceId: id,
      uniqueId: uniqueId,
      clientUuid: effectiveClientUuid,
      serverPublicKeyPem: serverPub,
      clientPrivateKeyPem: clientPriv,
      lanHost: lanHost,
      lanPort: lanPort,
      inetHost: inetHost ?? '',
      inetPort: inetPort ?? 0,
      serverWebappUrl: serverWebappUrl?.trim() ?? '',
    );
  }

  static const String _kIsBackupEnabled = 'is_backup_enabled';
  static const String _kUiRefreshInterval = 'ui_refresh_interval';

  Future<void> setBackupEnabled(bool enabled) async {
    await _storage.write(key: _kIsBackupEnabled, value: enabled.toString());
  }

  Future<bool> isBackupEnabled() async {
    final val = await _storage.read(key: _kIsBackupEnabled);
    // Default to true if not set
    return val == null || val == 'true';
  }

  Future<void> setUiRefreshInterval(int seconds) async {
    await _storage.write(key: _kUiRefreshInterval, value: seconds.toString());
  }

  Future<int> getUiRefreshInterval() async {
    final val = await _storage.read(key: _kUiRefreshInterval);
    return int.tryParse(val ?? '') ?? 60; // Default 60s
  }

  Future<void> clearConfiguration() async {
    await _storage.delete(key: _kUsername);
    await _storage.delete(key: _kPassword);
    await _storage.delete(key: _kAuthToken);
    await _storage.delete(key: _kDeviceId);
    await _storage.delete(key: _kUniqueId);
    await _storage.delete(key: _kClientUuid);
    await _storage.delete(key: _kServerPublicKeyPem);
    await _storage.delete(key: _kClientPrivateKeyPem);
    await _storage.delete(key: _kLanHost);
    await _storage.delete(key: _kLanPort);
    await _storage.delete(key: _kInetHost);
    await _storage.delete(key: _kInetPort);
    await _storage.delete(key: _kServerWebappUrl);
    await _storage.delete(key: _kIsBackupEnabled);
    await _storage.delete(key: _kUiRefreshInterval);
  }
}
