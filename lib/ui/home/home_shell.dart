import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../auth/session_manager.dart';
import '../../logging/client_logger.dart';
import '../../network/web_api_client.dart';
import '../../sync/sync_coordinator.dart';
import '../albums/albums_tab.dart';
import '../people/people_tab.dart';
import '../settings/settings_tab.dart';
import 'dashboard_tab.dart';
import '../photos/timeline_tab.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.webApi,
    required this.syncCoordinator,
    required this.onDeleteConfiguration,
  });

  final WebApiClient webApi;
  final SyncCoordinator syncCoordinator;
  final Future<void> Function() onDeleteConfiguration;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _currentIndex = 0;
  bool _webApiReady = false;
  String? _webApiError;

  List<Widget>? _tabs;

  @override
  void initState() {
    super.initState();
    _loginToWebApp();

    // Defer permission + sync start until the Activity/UI is fully rendered,
    // so the system permission dialogs can actually appear.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 1. Media permissions (photos & videos)
      await _ensureMediaPermissions();

      // 2. Battery optimization exemption
      await _ensureBatteryExemption();

      // 3. Start sync only after permissions are resolved
      widget.syncCoordinator.start().catchError((e) {
        ClientLogger.instance.log(tag: 'APP', message: 'Sync start failed: $e');
      });
    });
  }

  Future<void> _ensureMediaPermissions() async {
    try {
      // Android 13+ granular permissions
      final photos = await Permission.photos.status;
      final videos = await Permission.videos.status;

      if ((photos.isGranted || photos.isLimited) &&
          (videos.isGranted || videos.isLimited)) {
        await ClientLogger.instance.log(
          tag: 'PERM', message: 'Media permissions already granted',
        );
        return;
      }

      // Check legacy storage as fallback
      final storage = await Permission.storage.status;
      if (storage.isGranted || storage.isLimited) {
        await ClientLogger.instance.log(
          tag: 'PERM', message: 'Legacy storage permission already granted',
        );
        return;
      }

      // Request granular permissions first
      await ClientLogger.instance.log(
        tag: 'PERM', message: 'Requesting media permissions...',
      );
      final results = await [Permission.photos, Permission.videos].request();
      final photosRes = results[Permission.photos]!;
      final videosRes = results[Permission.videos]!;
      await ClientLogger.instance.log(
        tag: 'PERM',
        message: 'Permission result photos=$photosRes videos=$videosRes',
      );

      if ((photosRes.isGranted || photosRes.isLimited) &&
          (videosRes.isGranted || videosRes.isLimited)) {
        return;
      }

      // Fallback: legacy storage permission for older Android
      if (!storage.isPermanentlyDenied) {
        final storageRes = await Permission.storage.request();
        await ClientLogger.instance.log(
          tag: 'PERM', message: 'Legacy storage result=$storageRes',
        );
      }
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'PERM', message: 'Permission flow error: $e',
      );
    }
  }

  Future<void> _loginToWebApp() async {
    try {
      // Try to get stored credentials from SessionManager
      final sessionManager = SessionManager();
      final credentials = await sessionManager.getCredentials();
      if (credentials == null) {
        setState(() {
          _webApiError = 'No stored credentials available';
          _webApiReady = false;
        });
        return;
      }

      // Ensure the webapp client has the remote fallback URL.
      // This is needed because the WebApiClient may have been created during
      // discovery (before device registration provides serverWebappUrl).
      final device = await sessionManager.getDeviceSession();
      if (device != null && device.serverWebappUrl.isNotEmpty) {
        widget.webApi.updateRemoteUrl(device.serverWebappUrl);
      }

      final (username, password) = credentials;

      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'Auto-login to webapp for user=$username',
      );

      await widget.webApi.login(userid: username, password: password);

      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'Webapp auto-login success',
      );

      if (mounted) {
        setState(() {
          _webApiReady = true;
          _tabs = [
            DashboardTab(
              webApi: widget.webApi,
              syncCoordinator: widget.syncCoordinator,
            ),
            TimelineTab(webApi: widget.webApi),
            AlbumsTab(webApi: widget.webApi),
            PeopleTab(webApi: widget.webApi),
            SettingsTab(
              webApi: widget.webApi,
              onDeleteConfiguration: widget.onDeleteConfiguration,
            ),
          ];
        });
      }
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'Webapp auto-login failed: $e',
      );
      if (mounted) {
        setState(() {
          _webApiError = e.toString();
          _webApiReady = false;
        });
      }
    }
  }

  Future<void> _ensureBatteryExemption() async {
    try {
      final status = await Permission.ignoreBatteryOptimizations.status;
      if (status.isGranted) {
        await ClientLogger.instance.log(
          tag: 'SYNC',
          message: 'Battery optimization exemption already granted',
        );
        return;
      }

      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Requesting battery optimization exemption',
      );
      final requested = await Permission.ignoreBatteryOptimizations.request();
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization request result=$requested',
      );

      if (!mounted || requested.isGranted) return;

      final openSettings = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Allow Background Backup'),
          content: const Text(
            'To keep uploads running in background (especially on Samsung), '
            'allow this app to ignore battery optimizations.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Open Settings'),
            ),
          ],
        ),
      );

      if (openSettings == true) {
        await openAppSettings();
      }
    } on PlatformException catch (e) {
      if ((e.message ?? '').contains('already running')) {
        await Future<void>.delayed(const Duration(seconds: 2));
        try {
          final retried = await Permission.ignoreBatteryOptimizations.request();
          await ClientLogger.instance.log(
            tag: 'SYNC',
            message: 'Battery optimization retry result=$retried',
          );
        } catch (_) {}
        return;
      }
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization platform error: $e',
      );
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'SYNC',
        message: 'Battery optimization flow failed: $e',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_webApiReady) {
      return Scaffold(
        appBar: AppBar(title: const Text('PhotoVault')),
        body: Center(
          child: _webApiError != null
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_off,
                          size: 48,
                          color: Theme.of(context).colorScheme.error),
                      const SizedBox(height: 12),
                      Text(
                        'Could not connect to PhotoVault webapp',
                        style: Theme.of(context).textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _webApiError!,
                        style: Theme.of(context).textTheme.bodySmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonal(
                        onPressed: () {
                          setState(() {
                            _webApiError = null;
                          });
                          _loginToWebApp();
                        },
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('Connecting to PhotoVault...'),
                  ],
                ),
        ),
      );
    }

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _tabs!,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() => _currentIndex = index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.photo_library_outlined),
            selectedIcon: Icon(Icons.photo_library),
            label: 'Photos',
          ),
          NavigationDestination(
            icon: Icon(Icons.photo_album_outlined),
            selectedIcon: Icon(Icons.photo_album),
            label: 'Albums',
          ),
          NavigationDestination(
            icon: Icon(Icons.face_outlined),
            selectedIcon: Icon(Icons.face),
            label: 'People',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
