import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../../models/photo.dart';
import '../../network/web_api_client.dart';

class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage({
    super.key,
    required this.webApi,
    required this.photos,
    this.initialIndex = 0,
  });

  final WebApiClient webApi;
  final List<Photo> photos;
  final int initialIndex;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage> {
  late PageController _pageController;
  late int _currentIndex;
  bool _showOverlay = true;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: _currentIndex);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    _pageController.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Photo get _currentPhoto => widget.photos[_currentIndex];

  String _resolveUrl(String url) {
    if (url.startsWith('http')) return url;
    return '${widget.webApi.baseUrl}$url';
  }

  void _toggleOverlay() {
    setState(() => _showOverlay = !_showOverlay);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // Photo/Video pager
          PageView.builder(
            controller: _pageController,
            itemCount: widget.photos.length,
            onPageChanged: (index) {
              setState(() => _currentIndex = index);
            },
            itemBuilder: (context, index) {
              final photo = widget.photos[index];
              if (photo.isVideo) {
                return _VideoPlayerView(
                  key: ValueKey('video_${photo.id}'),
                  videoUrl: _resolveUrl(photo.imageUrl),
                  isActive: index == _currentIndex,
                  onTapOverlay: _toggleOverlay,
                );
              }
              return GestureDetector(
                onTap: _toggleOverlay,
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 4.0,
                  child: Center(
                    child: Image.network(
                      _resolveUrl(photo.imageUrl),
                      fit: BoxFit.contain,
                      loadingBuilder: (_, child, progress) {
                        if (progress == null) return child;
                        return Center(
                          child: CircularProgressIndicator(
                            value: progress.expectedTotalBytes != null
                                ? progress.cumulativeBytesLoaded /
                                    progress.expectedTotalBytes!
                                : null,
                            color: Colors.white70,
                          ),
                        );
                      },
                      errorBuilder: (_, __, ___) => const Center(
                        child: Icon(Icons.broken_image,
                            color: Colors.white38, size: 64),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),

          // Top bar overlay
          if (_showOverlay)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
                child: SafeArea(
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.arrow_back,
                            color: Colors.white),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_currentPhoto.dateTaken != null)
                              Text(
                                _currentPhoto.dateTaken!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            Text(
                              '${_currentIndex + 1} / ${widget.photos.length}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Bottom bar overlay
          if (_showOverlay)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _OverlayButton(
                          icon: Icons.share,
                          label: 'Share',
                          onTap: () => _shareCurrentPhoto(context),
                        ),
                        _OverlayButton(
                          icon: Icons.photo_album,
                          label: 'Album',
                          onTap: () {
                            // TODO: Open add-to-album dialog
                          },
                        ),
                        if (_currentPhoto.description != null &&
                            _currentPhoto.description!.isNotEmpty)
                          _OverlayButton(
                            icon: Icons.info_outline,
                            label: 'Info',
                            onTap: () => _showInfo(context),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _shareCurrentPhoto(BuildContext ctx) async {
    final photo = _currentPhoto;
    final url = _resolveUrl(photo.imageUrl);

    // Show a brief loading indicator
    final messenger = ScaffoldMessenger.of(ctx);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Preparing to share…'),
        duration: Duration(seconds: 1),
      ),
    );

    try {
      // Download the file to a temp directory
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) {
        throw Exception('Download failed (${response.statusCode})');
      }

      final tempDir = await getTemporaryDirectory();
      final fileName = p.basename(Uri.parse(url).path);
      final file = File('${tempDir.path}/$fileName');
      await file.writeAsBytes(response.bodyBytes);

      // Determine MIME type from extension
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

      await Share.shareXFiles(
        [XFile(file.path, mimeType: mimeType)],
      );
    } catch (e) {
      if (!ctx.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Share failed: $e')),
      );
    }
  }

  void _showInfo(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.grey[900],
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        final photo = _currentPhoto;
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Photo Details',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              if (photo.dateTaken != null)
                _InfoRow('Date', photo.dateTaken!),
              if (photo.description != null)
                _InfoRow('Description', photo.description!),
              if (photo.mediaType != null)
                _InfoRow('Type', photo.mediaType!),
              if (photo.sharedWith.isNotEmpty)
                _InfoRow('Shared with', photo.sharedWith.join(', ')),
              if (photo.sharedBy != null)
                _InfoRow('Shared by', photo.sharedBy!),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Video player widget
// ---------------------------------------------------------------------------

class _VideoPlayerView extends StatefulWidget {
  const _VideoPlayerView({
    super.key,
    required this.videoUrl,
    required this.isActive,
    required this.onTapOverlay,
  });

  final String videoUrl;
  final bool isActive;
  final VoidCallback onTapOverlay;

  @override
  State<_VideoPlayerView> createState() => _VideoPlayerViewState();
}

class _VideoPlayerViewState extends State<_VideoPlayerView> {
  late VideoPlayerController _controller;
  bool _initialized = false;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  Future<void> _initController() async {
    _controller = VideoPlayerController.networkUrl(
      Uri.parse(widget.videoUrl),
    );

    try {
      await _controller.initialize();
      if (!mounted) return;
      _controller.setLooping(true);
      if (widget.isActive) {
        _controller.play();
      }
      setState(() => _initialized = true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _hasError = true);
    }
  }

  @override
  void didUpdateWidget(covariant _VideoPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_initialized) return;
    // Pause when swiped away, resume when swiped back
    if (widget.isActive && !oldWidget.isActive) {
      _controller.play();
    } else if (!widget.isActive && oldWidget.isActive) {
      _controller.pause();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _togglePlayback() {
    if (!_initialized) return;
    setState(() {
      if (_controller.value.isPlaying) {
        _controller.pause();
      } else {
        _controller.play();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return GestureDetector(
        onTap: widget.onTapOverlay,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: Colors.white38, size: 64),
              SizedBox(height: 12),
              Text(
                'Unable to play video',
                style: TextStyle(color: Colors.white54, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    if (!_initialized) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white70),
      );
    }

    return GestureDetector(
      onTap: () {
        _togglePlayback();
        widget.onTapOverlay();
      },
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Video
          Center(
            child: AspectRatio(
              aspectRatio: _controller.value.aspectRatio,
              child: VideoPlayer(_controller),
            ),
          ),

          // Play/pause icon (briefly shown)
          if (!_controller.value.isPlaying)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                color: Colors.black45,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.play_arrow,
                color: Colors.white,
                size: 48,
              ),
            ),

          // Progress bar at the bottom
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: VideoProgressIndicator(
              _controller,
              allowScrubbing: true,
              colors: const VideoProgressColors(
                playedColor: Colors.white,
                bufferedColor: Colors.white24,
                backgroundColor: Colors.white10,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared helper widgets
// ---------------------------------------------------------------------------

class _OverlayButton extends StatelessWidget {
  const _OverlayButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 24),
            const SizedBox(height: 4),
            Text(label,
                style: const TextStyle(color: Colors.white70, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(label,
                style: const TextStyle(
                    color: Colors.white54, fontSize: 13)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(color: Colors.white, fontSize: 13)),
          ),
        ],
      ),
    );
  }
}

