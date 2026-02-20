import 'package:flutter/material.dart';

import '../../auth/session_manager.dart';
import '../../models/dashboard_stats.dart';
import '../../network/web_api_client.dart';
import '../../sync/sync_coordinator.dart';

class DashboardTab extends StatefulWidget {
  const DashboardTab({
    super.key,
    required this.webApi,
    required this.syncCoordinator,
  });

  final WebApiClient webApi;
  final SyncCoordinator syncCoordinator;

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab>
    with AutomaticKeepAliveClientMixin {
  DashboardStats? _stats;
  bool _loading = true;
  String? _error;
  DateTime? _lastFetchTime;
  int _refreshInterval = 60;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.syncCoordinator.addListener(_onSyncChanged);
    _loadStats();
    _initRefreshInterval();
  }

  Future<void> _initRefreshInterval() async {
    _refreshInterval = await SessionManager().getUiRefreshInterval();
  }

  @override
  void dispose() {
    widget.syncCoordinator.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadStats({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _lastFetchTime != null &&
        DateTime.now().difference(_lastFetchTime!).inSeconds < _refreshInterval) {
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final stats = await widget.webApi.fetchDashboardStats();
      if (mounted) {
        setState(() {
          _stats = stats;
          _loading = false;
          _lastFetchTime = DateTime.now();
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  String _formatUptime(int seconds) {
    final days = seconds ~/ 86400;
    final hours = (seconds % 86400) ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (days > 0) return '${days}d ${hours}h';
    if (hours > 0) return '${hours}h ${minutes}m';
    return '${minutes}m';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('PhotoVault'),
        centerTitle: false,
        actions: [
          IconButton(
            onPressed: () => _loadStats(forceRefresh: true),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadStats(forceRefresh: true),
        child: _loading && _stats == null
            ? const Center(child: CircularProgressIndicator())
            : _error != null && _stats == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: _error!.contains('no such table')
                            ? [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 24),
                                Text(
                                  'Setting up your secure vault...',
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'This may take a moment on first run.',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 24),
                                FilledButton.tonal(
                                  onPressed: () =>
                                      _loadStats(forceRefresh: true),
                                  child: const Text('Check Again'),
                                ),
                              ]
                            : [
                                Icon(Icons.error_outline,
                                    size: 48, color: colorScheme.error),
                                const SizedBox(height: 12),
                                Text(_error!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: colorScheme.error)),
                                const SizedBox(height: 12),
                                FilledButton.tonal(
                                  onPressed: () =>
                                      _loadStats(forceRefresh: true),
                                  child: const Text('Retry'),
                                ),
                              ],
                      ),
                    ),
                  )
                : _buildContent(theme, colorScheme),
      ),
    );
  }

  Widget _buildContent(ThemeData theme, ColorScheme colorScheme) {
    final stats = _stats!;
    final syncSnapshot = widget.syncCoordinator.snapshot;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        // Backup Status Card
        _SectionCard(
          icon: Icons.cloud_upload,
          iconColor: Colors.blue,
          title: 'Backup Status',
          children: [
            _StatRow('Total discovered', '${syncSnapshot.total}'),
            _StatRow('Completed', '${syncSnapshot.completed}'),
            _StatRow('Pending', '${syncSnapshot.pending}'),
            if (syncSnapshot.currentFile != null)
              _StatRow('Current file', syncSnapshot.currentFile!),
          ],
        ),
        const SizedBox(height: 12),

        // Media Stats
        _SectionCard(
          icon: Icons.photo_library,
          iconColor: Colors.deepPurple,
          title: 'Media Library',
          children: [
            _StatRow('Photos', '${stats.media.photos}',
                icon: Icons.image, color: Colors.blue),
            _StatRow('Screenshots', '${stats.media.screenshots}',
                icon: Icons.screenshot, color: Colors.orange),
            _StatRow('Videos', '${stats.media.videos}',
                icon: Icons.videocam, color: Colors.red),
            _StatRow('Albums', '${stats.media.albums}',
                icon: Icons.photo_album, color: Colors.green),
          ],
        ),
        const SizedBox(height: 12),

        // Storage
        _SectionCard(
          icon: Icons.storage,
          iconColor: Colors.teal,
          title: 'Storage',
          children: [
            _StatRow('Used', _formatBytes(stats.storage.usedBytes)),
            _StatRow('Files', '${stats.storage.fileCount}'),
            if (stats.system.diskTotal > 0) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: stats.system.diskPercent / 100,
                  minHeight: 8,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${_formatBytes(stats.system.diskUsed)} / ${_formatBytes(stats.system.diskTotal)} '
                '(${stats.system.diskPercent.toStringAsFixed(1)}%)',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // AI Processing
        _SectionCard(
          icon: Icons.auto_awesome,
          iconColor: Colors.amber,
          title: 'AI Processing',
          children: [
            _StatRow('People detected', '${stats.ai.peopleCount}'),
            _StatRow('Face processing', '${stats.ai.processedFaces}'),
            _StatRow('Descriptions', '${stats.ai.processedDesc}'),
          ],
        ),
        const SizedBox(height: 12),

        // System
        if (stats.system.platform.isNotEmpty)
          _SectionCard(
            icon: Icons.computer,
            iconColor: Colors.grey,
            title: 'System',
            children: [
              _StatRow('Platform',
                  '${stats.system.platform} ${stats.system.platformRelease}'),
              if (stats.system.cpuPercent > 0)
                _StatRow(
                    'CPU', '${stats.system.cpuPercent.toStringAsFixed(1)}%'),
              if (stats.system.memoryTotal > 0)
                _StatRow('Memory',
                    '${_formatBytes(stats.system.memoryUsed)} / ${_formatBytes(stats.system.memoryTotal)} '
                    '(${stats.system.memoryPercent.toStringAsFixed(1)}%)'),
              if (stats.system.uptimeSeconds > 0)
                _StatRow('Uptime', _formatUptime(stats.system.uptimeSeconds)),
            ],
          ),
        const SizedBox(height: 24),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Shared widgets
// ---------------------------------------------------------------------------

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.children,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outlineVariant, width: 0.5),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: iconColor, size: 22),
                const SizedBox(width: 8),
                Text(title,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow(this.label, this.value, {this.icon, this.color});

  final String label;
  final String value;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: color ?? theme.colorScheme.primary),
            const SizedBox(width: 6),
          ],
          Text(label,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}
