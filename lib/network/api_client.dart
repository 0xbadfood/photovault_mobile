import 'dart:convert';

import 'package:http/http.dart' as http;

import '../logging/client_logger.dart';

class DeviceRegistrationResponse {
  const DeviceRegistrationResponse({
    required this.deviceId,
    required this.uniqueId,
    required this.serverPublicKeyPem,
    required this.lanHost,
    required this.lanPort,
    required this.inetHost,
    required this.inetPort,
    required this.serverWebappUrl,
  });

  final String deviceId;
  final String uniqueId;
  final String serverPublicKeyPem;
  final String lanHost;
  final int lanPort;
  final String inetHost;
  final int inetPort;
  final String serverWebappUrl;
}

class ApiClient {
  ApiClient({required String baseUrl, http.Client? client})
      : _baseUrl = baseUrl,
        _client = client ?? http.Client();

  final String _baseUrl;
  final http.Client _client;

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Future<String> login({required String email, required String password}) async {
    await ClientLogger.instance.log(
      tag: 'CFG',
      message: 'HTTP login target=${_uri('/api/users/login')}',
    );
    final response = await _client.post(
      _uri('/api/users/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    );
    if (response.statusCode != 200) {
      throw StateError('Login failed with status ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final sessionId = json['session_id'] as String?;
    if (sessionId == null || sessionId.isEmpty) {
      throw StateError('Login response missing session_id');
    }
    return sessionId;
  }

  Future<DeviceRegistrationResponse> registerDevice({
    required String email,
    required String password,
    required String clientPublicKeyPem,
    required String deviceUuid,
    required String clientUuid,
  }) async {
    await ClientLogger.instance.log(
      tag: 'CFG',
      message: 'HTTP configure target=${_uri('/api/configure')}',
    );
    final response = await _client.post(
      _uri('/api/configure'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'email': email,
        'password': password,
        'public_key': clientPublicKeyPem,
        'device_uuid': deviceUuid,
        'client_uuid': clientUuid,
      }),
    );
    if (response.statusCode != 200) {
      throw StateError(
        'Device registration failed with status ${response.statusCode}',
      );
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final uniqueId = (json['unique_id'] as String?) ?? '';
    if (uniqueId.isEmpty) {
      throw StateError('Device registration response missing unique_id');
    }

    // Extract LAN address from the baseUrl used for registration
    final configuredUri = Uri.parse(_baseUrl);
    final lanHost = configuredUri.host;
    final lanPort = configuredUri.hasPort ? configuredUri.port : 6060;

    // Extract inet fallback from server response
    final inetHost = (json['inet_host'] as String?) ?? '';
    final inetPortStr = (json['inet_port'] as String?) ?? '';
    final inetPort = int.tryParse(inetPortStr) ?? 0;
    final serverWebappUrl = ((json['server_webapp_url'] as String?) ?? '').trim();

    return DeviceRegistrationResponse(
      deviceId: deviceUuid,
      uniqueId: uniqueId,
      serverPublicKeyPem: (json['server_public_key'] as String?) ?? '',
      lanHost: lanHost,
      lanPort: lanPort,
      inetHost: inetHost,
      inetPort: inetPort,
      serverWebappUrl: serverWebappUrl,
    );
  }
}
