import 'package:flutter/material.dart';

import '../../models/person.dart';
import '../../models/photo.dart';
import '../../network/web_api_client.dart';
import '../photos/photo_viewer_page.dart';

class PersonDetailPage extends StatefulWidget {
  const PersonDetailPage({
    super.key,
    required this.webApi,
    required this.person,
  });

  final WebApiClient webApi;
  final Person person;

  @override
  State<PersonDetailPage> createState() => _PersonDetailPageState();
}

class _PersonDetailPageState extends State<PersonDetailPage> {
  List<Photo> _photos = [];
  late Person _person;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _person = widget.person;
    _loadPhotos();
  }

  Future<void> _loadPhotos() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.webApi.fetchPersonPhotos(_person.id);
      if (mounted) {
        setState(() {
          _person = result.person;
          _photos = result.photos;
          _loading = false;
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

  Future<void> _renamePerson() async {
    final controller = TextEditingController(text: _person.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Person'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Name',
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
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (name == null || name.isEmpty) return;
    try {
      await widget.webApi.updatePersonName(_person.id, name);
      setState(() {
        _person = Person(
          id: _person.id,
          name: name,
          thumbnail: _person.thumbnail,
          photoCount: _person.photoCount,
        );
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to rename: $e')),
        );
      }
    }
  }

  Future<void> _deletePerson() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Person?'),
        content: Text('Delete "${_person.name}"? Photos will not be removed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    try {
      await widget.webApi.deletePerson(_person.id);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to delete: $e')),
        );
      }
    }
  }

  void _openPhoto(int index) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PhotoViewerPage(
          webApi: widget.webApi,
          photos: _photos,
          initialIndex: index,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_person.name),
        actions: [
          IconButton(
            onPressed: _renamePerson,
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Rename',
          ),
          IconButton(
            onPressed: _deletePerson,
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadPhotos,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!))
                : _photos.isEmpty
                    ? Center(
                        child: Text('No photos for ${_person.name}',
                            style: Theme.of(context).textTheme.bodyLarge))
                    : GridView.builder(
                        padding: const EdgeInsets.all(4),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 2,
                          crossAxisSpacing: 2,
                        ),
                        itemCount: _photos.length,
                        itemBuilder: (context, index) {
                          final photo = _photos[index];
                          final thumbUrl =
                              photo.thumbnailUrl.startsWith('http')
                                  ? photo.thumbnailUrl
                                  : '${widget.webApi.baseUrl}${photo.thumbnailUrl}';
                          return GestureDetector(
                            onTap: () => _openPhoto(index),
                            child: Image.network(
                              thumbUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                                child: const Icon(Icons.broken_image),
                              ),
                            ),
                          );
                        },
                      ),
      ),
    );
  }
}
