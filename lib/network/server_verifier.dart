import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Service for verifying server identity and connectivity
class ServerVerifier {
  /// Verify if the server at the given URL matches the expected unique_id
  Future<bool> verifyServer({
    required String baseUrl,
    required String expectedUniqueId,
  }) async {
    try {
      final response = await http.get(
        Uri.parse('$baseUrl/api/ping'),
        headers: {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        final serverUniqueId = json['unique_id'] as String?;
        return serverUniqueId == expectedUniqueId;
      }
    } catch (e) {
      // Connection failed, timeout, or parse error
    }
    return false;
  }

  /// Quick connectivity check to an IP:port
  Future<bool> isReachable({
    required String host,
    required int port,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      await socket.close();
      return true;
    } catch (e) {
      return false;
    }
  }
}
