import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../auth/session_manager.dart';
import '../../models/album.dart';
import '../../models/photo.dart';
import '../../models/timeline_group.dart';
import '../../network/web_api_client.dart';
import 'photo_viewer_page.dart';

class TimelineTab extends StatefulWidget {
  const TimelineTab({super.key, required this.webApi});

  final WebApiClient webApi;

  @override
  State<TimelineTab> createState() => _TimelineTabState();
}

class _TimelineTabState extends State<TimelineTab>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  late final TabController _tabController;

  List<TimelineGroup> _groups = [];
  bool _loading = true;
  String? _error;
  String _currentType = 'photo';
  DateTime? _lastFetchTime;
  int _refreshInterval = 60;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(_onTabChanged);
    _loadTimeline();
    _initRefreshInterval();
  }

  Future<void> _initRefreshInterval() async {
    _refreshInterval = await SessionManager().getUiRefreshInterval();
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    final types = ['photo', 'screenshot', 'video'];
    _currentType = types[_tabController.index];
    // Force refresh when switching tabs to ensure correct data type is shown immediately
    // or we could throttle this too, but for tab switches, immediate feedback is usually better.
    // However, the user asked for throttling. Let's make it smart: distinct throttle per type?
    // For simplicity, we'll reset _lastFetchTime when type changes to force a fetch.
    _lastFetchTime = null; 
    _loadTimeline();
  }

  Future<void> _loadTimeline({bool forceRefresh = false}) async {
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
      final groups = await widget.webApi.fetchTimeline(type: _currentType);
      if (mounted) {
        setState(() {
          _groups = groups;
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

  /// Collect all photos across groups into a flat list for viewer navigation.
  List<Photo> get _allPhotos =>
      _groups.expand((g) => g.photos).toList();

  void _openPhoto(Photo photo) {
    final allPhotos = _allPhotos;
    final index = allPhotos.indexWhere((p) => p.id == photo.id);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PhotoViewerPage(
          webApi: widget.webApi,
          photos: allPhotos,
          initialIndex: index >= 0 ? index : 0,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Share group with external apps
  // ---------------------------------------------------------------------------

  Future<void> _shareGroup(TimelineGroup group) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text('Downloading ${group.photos.length} files…'),
        duration: const Duration(seconds: 2),
      ),
    );

    try {
      final tempDir = await getTemporaryDirectory();
      final xFiles = <XFile>[];

      for (final photo in group.photos) {
        final url = photo.imageUrl.startsWith('http')
            ? photo.imageUrl
            : '${widget.webApi.baseUrl}${photo.imageUrl}';
        final response = await http.get(Uri.parse(url));
        if (response.statusCode != 200) continue;

        final fileName = p.basename(Uri.parse(url).path);
        final file = File('${tempDir.path}/$fileName');
        await file.writeAsBytes(response.bodyBytes);

        final ext = p.extension(fileName).toLowerCase();
        String mimeType;
        switch (ext) {
          case '.jpg':
          case '.jpeg':
            mimeType = 'image/jpeg';
          case '.png':
            mimeType = 'image/png';
          case '.gif':
            mimeType = 'image/gif';
          case '.webp':
            mimeType = 'image/webp';
          case '.mp4':
            mimeType = 'video/mp4';
          case '.mov':
            mimeType = 'video/quicktime';
          case '.avi':
            mimeType = 'video/x-msvideo';
          case '.mkv':
            mimeType = 'video/x-matroska';
          case '.webm':
            mimeType = 'video/webm';
          default:
            mimeType = photo.isVideo ? 'video/*' : 'image/*';
        }
        xFiles.add(XFile(file.path, mimeType: mimeType));
      }

      if (xFiles.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('No files to share')),
        );
        return;
      }

      await Share.shareXFiles(xFiles);
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Share failed: $e')),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Add group photos to an album
  // ---------------------------------------------------------------------------

  Future<void> _addGroupToAlbum(TimelineGroup group) async {
    final photoIds = group.photos.map((p) => p.id).toList();
    final result = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _AlbumPickerSheet(
        webApi: widget.webApi,
        photoIds: photoIds,
        dateLabel: group.date,
      ),
    );

    if (result == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${photoIds.length} photos added to album'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Photos'),
        centerTitle: false,
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Photos'),
            Tab(text: 'Screenshots'),
            Tab(text: 'Videos'),
          ],
        ),
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadTimeline(forceRefresh: true),
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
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
                                      _loadTimeline(forceRefresh: true),
                                  child: const Text('Check Again'),
                                ),
                              ]
                            : [
                                Icon(Icons.error_outline,
                                    size: 48,
                                    color: Theme.of(context).colorScheme.error),
                                const SizedBox(height: 12),
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                FilledButton.tonal(
                                  onPressed: () =>
                                      _loadTimeline(forceRefresh: true),
                                  child: const Text('Retry'),
                                ),
                              ],
                      ),
                    ),
                  )
                : _groups.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.photo_library_outlined,
                                size: 64,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                            const SizedBox(height: 12),
                            Text(
                              'No ${_currentType}s yet',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                        ),
                      )
                    : _buildTimeline(),
      ),
    );
  }

  Widget _buildTimeline() {
    return CustomScrollView(
      slivers: [
        for (final group in _groups) ...[
          // Date header with action buttons
          SliverToBoxAdapter(
            child: Padding(
              padding:
                  const EdgeInsets.only(left: 16, right: 4, top: 12, bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      group.date,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.share_outlined, size: 20),
                    tooltip: 'Share all',
                    onPressed: () => _shareGroup(group),
                    visualDensity: VisualDensity.compact,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  IconButton(
                    icon: const Icon(Icons.photo_album_outlined, size: 20),
                    tooltip: 'Add to album',
                    onPressed: () => _addGroupToAlbum(group),
                    visualDensity: VisualDensity.compact,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          // Photo grid
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            sliver: SliverGrid(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final photo = group.photos[index];
                  return _PhotoTile(
                    photo: photo,
                    baseUrl: widget.webApi.baseUrl,
                    onTap: () => _openPhoto(photo),
                  );
                },
                childCount: group.photos.length,
              ),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 2,
                crossAxisSpacing: 2,
              ),
            ),
          ),
        ],
        const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Album picker bottom sheet
// ---------------------------------------------------------------------------

class _AlbumPickerSheet extends StatefulWidget {
  const _AlbumPickerSheet({
    required this.webApi,
    required this.photoIds,
    required this.dateLabel,
  });

  final WebApiClient webApi;
  final List<int> photoIds;
  final String dateLabel;

  @override
  State<_AlbumPickerSheet> createState() => _AlbumPickerSheetState();
}

class _AlbumPickerSheetState extends State<_AlbumPickerSheet> {
  List<Album>? _albums;
  bool _loading = true;
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    _loadAlbums();
  }

  Future<void> _loadAlbums() async {
    try {
      final albums = await widget.webApi.fetchAlbums();
      if (mounted) setState(() { _albums = albums; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _albums = []; _loading = false; });
    }
  }

  Future<void> _addToAlbum(int albumId) async {
    setState(() => _adding = true);
    try {
      await widget.webApi.addPhotosToAlbum(albumId, widget.photoIds);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _adding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e')),
        );
      }
    }
  }

  Future<void> _createAlbumAndAdd() async {
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final controller = TextEditingController(text: widget.dateLabel);
        return AlertDialog(
          title: const Text('New Album'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Album name',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Create'),
            ),
          ],
        );
      },
    );

    if (name == null || name.isEmpty) return;

    setState(() => _adding = true);
    try {
      final albumId = await widget.webApi.createAlbum(name: name);
      if (albumId != null) {
        await widget.webApi.addPhotosToAlbum(albumId, widget.photoIds);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _adding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Text(
                  'Add to Album',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const Spacer(),
                Text(
                  '${widget.photoIds.length} photos',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Create new album option
          ListTile(
            leading: Icon(Icons.add_circle_outline,
                color: Theme.of(context).colorScheme.primary),
            title: const Text('Create new album'),
            enabled: !_adding,
            onTap: _createAlbumAndAdd,
          ),
          const Divider(height: 1),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            )
          else if (_albums != null && _albums!.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _albums!.length,
                itemBuilder: (context, index) {
                  final album = _albums![index];
                  return ListTile(
                    leading: const Icon(Icons.photo_album_outlined),
                    title: Text(album.name),
                    subtitle: Text('${album.photoCount} photos'),
                    enabled: !_adding,
                    onTap: () => _addToAlbum(album.id),
                  );
                },
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No albums yet',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_adding)
            const Padding(
              padding: EdgeInsets.all(16),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Photo tile
// ---------------------------------------------------------------------------

class _PhotoTile extends StatelessWidget {
  const _PhotoTile({
    required this.photo,
    required this.baseUrl,
    required this.onTap,
  });

  final Photo photo;
  final String baseUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final thumbnailUrl = photo.thumbnailUrl.startsWith('http')
        ? photo.thumbnailUrl
        : '$baseUrl${photo.thumbnailUrl}';

    return GestureDetector(
      onTap: onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CachedNetworkImage(
            imageUrl: thumbnailUrl,
            fit: BoxFit.cover,
            placeholder: (context, url) => Container(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: const Icon(Icons.image, size: 24, color: Colors.grey),
            ),
            errorWidget: (context, url, error) => Container(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: const Icon(Icons.broken_image, size: 32),
            ),
            memCacheHeight: 400, // Optimize memory usage for grid thumbnails
          ),
          if (photo.isVideo)
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Icon(Icons.play_arrow,
                    color: Colors.white, size: 16),
              ),
            ),
        ],
      ),
    );
  }
}

