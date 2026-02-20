import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart';

class ServerEndpoint {
  const ServerEndpoint({
    required this.host,
    required this.port,
    this.name,
  });

  final String host;
  final int port;
  final String? name;

  String get address => '$host:$port';
}

class ServerDiscoveryService {
  static const String serviceType = '_mediastore._tcp';

  Discovery? _discovery;
  final List<ServerEndpoint> _servers = [];
  StreamController<List<ServerEndpoint>>? _controller;

  Stream<List<ServerEndpoint>> discover() {
    _controller?.close();
    _controller = StreamController<List<ServerEndpoint>>();
    _servers.clear();
    debugPrint('[Discovery] scanning for $serviceType');
    _start();
    return _controller!.stream;
  }

  Future<ServerEndpoint?> discoverFirst({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final stream = discover();
    try {
      final endpoints = await stream.firstWhere((items) => items.isNotEmpty).timeout(
            timeout,
          );
      return endpoints.first;
    } catch (_) {
      return null;
    } finally {
      dispose();
    }
  }

  Future<void> _start() async {
    try {
      _discovery = await startDiscovery(serviceType, ipLookupType: IpLookupType.v4);
      _discovery?.addServiceListener((service, status) {
        debugPrint(
          '[Discovery] event status=$status name=${service.name} host=${service.host} addresses=${service.addresses} port=${service.port}',
        );
        if (status != ServiceStatus.found) {
          return;
        }

        // Prefer IP address from addresses list over hostname
        String? host;
        if (service.addresses != null && service.addresses!.isNotEmpty) {
          // Use the first IPv4 address from the list
          host = service.addresses!.first.address;
          debugPrint('[Discovery] using IP from addresses: $host');
        } else if (service.host != null && service.host!.isNotEmpty) {
          // Fallback to host field (might be hostname or IP)
          host = service.host;
          debugPrint('[Discovery] using host field: $host');
        }

        final port = service.port;
        if (host == null || port == null || host.isEmpty) {
          debugPrint('[Discovery] skipping service: missing host or port');
          return;
        }

        final endpoint = ServerEndpoint(
          host: host,
          port: port,
          name: service.name,
        );

        final alreadyExists = _servers.any(
          (s) => s.host == endpoint.host && s.port == endpoint.port,
        );
        if (!alreadyExists) {
          _servers.add(endpoint);
          debugPrint('[Discovery] found endpoint ${endpoint.address}');
          _controller?.add(List<ServerEndpoint>.from(_servers));
        }
      });
    } catch (_) {
      debugPrint('[Discovery] discovery failed');
      _controller?.add(List<ServerEndpoint>.from(_servers));
    }
  }

  void dispose() {
    final discovery = _discovery;
    if (discovery != null) {
      stopDiscovery(discovery);
      _discovery = null;
    }
    _controller?.close();
    _controller = null;
  }
}
