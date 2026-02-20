import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import 'auth/auth_repository.dart';
import 'auth/session_manager.dart';
import 'background/background_scheduler.dart';
import 'background/foreground_sync_runner.dart';
import 'db/local_media_dao.dart';
import 'db/local_media_db.dart';
import 'discovery/server_discovery_service.dart';
import 'logging/client_logger.dart';
import 'network/api_client.dart';
import 'network/protocol_client.dart';
import 'network/web_api_client.dart';
import 'scanner/media_scanner.dart';
import 'sync/sync_coordinator.dart';
import 'ui/discovery/server_discovery_page.dart';
import 'ui/home/home_shell.dart';
import 'ui/login/login_page.dart';

@pragma('vm:entry-point')
Future<void> foregroundServiceEntrypoint() async {
  await foregroundServiceMain();
}

/// Detect a reinstall by checking a sentinel file in the app data directory.
///
/// `FlutterSecureStorage` (Android Keystore) can survive uninstall, but the
/// app data directory is always wiped. If the sentinel is missing while
/// secure storage has data, we know a reinstall happened — clear stale config.
Future<void> _clearStaleStorageIfReinstalled() async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    final sentinel = File('${dir.path}/.pv_installed');

    if (await sentinel.exists()) {
      // Normal launch — sentinel exists.
      return;
    }

    // Sentinel missing. Check if secure storage has stale data.
    const storage = FlutterSecureStorage();
    final staleDeviceId = await storage.read(key: 'device_id');

    if (staleDeviceId != null) {
      // Reinstall detected — wipe stale secure storage.
      await ClientLogger.instance.log(
        tag: 'APP',
        message: 'Reinstall detected — clearing stale secure storage',
      );
      await SessionManager(storage: storage).clearConfiguration();
    }

    // Create the sentinel for future launches.
    await sentinel.create(recursive: true);
  } catch (e) {
    // Best-effort; don't block app launch.
    await ClientLogger.instance.log(
      tag: 'APP',
      message: 'Reinstall guard error (non-fatal): $e',
    );
  }
}

Future<void> main() async {
  // Keep headless service entrypoint reachable for native FlutterEngine startup.
  assert(() {
    foregroundServiceEntrypoint;
    foregroundServiceMain;
    return true;
  }());
  WidgetsFlutterBinding.ensureInitialized();
  await ClientLogger.instance.init();
  await ClientLogger.instance.log(tag: 'APP', message: 'App boot');

  // Wipe stale config left by a previous installation.
  await _clearStaleStorageIfReinstalled();

  await Workmanager().initialize(
    backgroundSyncCallbackDispatcher,
  );
  runApp(const PhotoVaultApp());
}

class PhotoVaultApp extends StatefulWidget {
  const PhotoVaultApp({super.key});

  @override
  State<PhotoVaultApp> createState() => _PhotoVaultAppState();
}

class _PhotoVaultAppState extends State<PhotoVaultApp> {
  final SessionManager _sessionManager = SessionManager();
  final LocalMediaDb _mediaDb = LocalMediaDb.instance;

  LocalMediaDao? _mediaDao;
  ProtocolClient? _protocolClient;
  AuthRepository? _authRepository;
  WebApiClient? _webApiClient;
  bool _isInitializing = true;

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    final hasConfig = await _sessionManager.hasRegisteredDevice();

    if (hasConfig) {
      final device = await _sessionManager.getDeviceSession();
      if (device != null) {
        // Initialize with saved config, skip discovery
        final baseUrl = 'http://${device.lanHost}:${device.lanPort}';
        await ClientLogger.instance.log(
          tag: 'APP',
          message: 'Auto-initializing with saved config: $baseUrl',
        );
        _onServerConfigured(baseUrl, serverWebappUrl: device.serverWebappUrl);
      }
    }

    if (mounted) {
      setState(() {
        _isInitializing = false;
      });
    }
  }

  void _onServerConfigured(String baseUrl, {String? serverWebappUrl}) {
    final mediaDao = LocalMediaDao(_mediaDb);
    final apiClient = ApiClient(baseUrl: baseUrl);
    final protocolClient = ProtocolClient(baseUrl: baseUrl);
    final authRepository = AuthRepository(
      apiClient: apiClient,
      sessionManager: _sessionManager,
    );

    // Extract host for the webapp client (port 8877)
    final configuredUri = Uri.parse(baseUrl);
    final serverHost = configuredUri.host;
    final webApiClient = WebApiClient(
      serverHost: serverHost,
      serverWebappUrl: serverWebappUrl,
    );

    setState(() {
      _mediaDao = mediaDao;
      _protocolClient = protocolClient;
      _authRepository = authRepository;
      _webApiClient = webApiClient;
    });
  }

  void _onServerSelected(ServerEndpoint endpoint) {
    final baseUrl = 'http://${endpoint.host}:${endpoint.port}';
    ClientLogger.instance.log(
      tag: 'CFG',
      message:
          'Server selected via discovery host=${endpoint.host} port=${endpoint.port}',
    );
    // serverWebappUrl is not available at discovery time; it comes after
    // device registration. The fallback will be configured on next app launch.
    _onServerConfigured(baseUrl);
  }

  @override
  Widget build(BuildContext context) {
    if (_isInitializing) {
      return MaterialApp(
        title: 'Photovault Client',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        ),
        home: const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    final authRepository = _authRepository;
    if (authRepository == null) {
      return MaterialApp(
        title: 'Photovault Client',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        ),
        home: ServerDiscoveryPage(onServerSelected: _onServerSelected),
      );
    }

    final mediaDao = _mediaDao!;
    final protocolClient = _protocolClient!;
    final webApiClient = _webApiClient!;

    return MaterialApp(
      title: 'Photovault Client',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: LoginPage(
        authRepository: authRepository,
        statusPageBuilder: (_) => HomeShell(
          webApi: webApiClient,
          onDeleteConfiguration: _resetToDiscovery,
          syncCoordinator: SyncCoordinator(
            mediaDao: mediaDao,
            sessionManager: _sessionManager,
          ),
        ),
      ),
    );
  }

  Future<void> _resetToDiscovery() async {
    if (!mounted) return;
    setState(() {
      _mediaDao = null;
      _protocolClient = null;
      _authRepository = null;
      _webApiClient = null;
    });
  }
}
