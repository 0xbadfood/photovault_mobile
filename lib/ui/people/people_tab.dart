import 'package:flutter/material.dart';

import '../../models/person.dart';
import '../../network/web_api_client.dart';
import 'person_detail_page.dart';

class PeopleTab extends StatefulWidget {
  const PeopleTab({super.key, required this.webApi});

  final WebApiClient webApi;

  @override
  State<PeopleTab> createState() => _PeopleTabState();
}

class _PeopleTabState extends State<PeopleTab>
    with AutomaticKeepAliveClientMixin {
  List<Person> _people = [];
  bool _loading = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadPeople();
  }

  Future<void> _loadPeople() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final people = await widget.webApi.fetchPeople();
      if (mounted) {
        setState(() {
          _people = people;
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('People'),
        centerTitle: false,
        actions: [
          if (_people.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(
                  '${_people.length} people',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadPeople,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: _error!.contains('no such table')
                          ? [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 24),
                              Text(
                                'Setting up your secure vault...',
                                style: Theme.of(context).textTheme.titleMedium,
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
                                onPressed: _loadPeople,
                                child: const Text('Check Again'),
                              ),
                            ]
                          : [
                              Text(_error!),
                              const SizedBox(height: 8),
                              FilledButton.tonal(
                                onPressed: _loadPeople,
                                child: const Text('Retry'),
                              ),
                            ],
                    ),
                  )
                : _people.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.face_outlined,
                                size: 64,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                            const SizedBox(height: 12),
                            Text('No people found',
                                style:
                                    Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 4),
                            Text('People will appear here after AI processing',
                                style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.all(16),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 16,
                          childAspectRatio: 0.75,
                        ),
                        itemCount: _people.length,
                        itemBuilder: (context, index) {
                          final person = _people[index];
                          String? thumbnailUrl;
                          if (person.thumbnail != null) {
                            if (person.thumbnail!.startsWith('http')) {
                              thumbnailUrl = person.thumbnail;
                            } else {
                              // Extract filename from path (handle both / and \)
                              final filename = person.thumbnail!
                                  .split('/')
                                  .last
                                  .split('\\')
                                  .last;
                              thumbnailUrl =
                                  '${widget.webApi.baseUrl}/resource/thumbnail/${widget.webApi.userid}/$filename';
                            }
                          }

                          return _PersonTile(
                            person: person,
                            thumbnailUrl: thumbnailUrl,
                            onTap: () {
                              Navigator.of(context)
                                  .push(
                                    MaterialPageRoute(
                                      builder: (_) => PersonDetailPage(
                                        webApi: widget.webApi,
                                        person: person,
                                      ),
                                    ),
                                  )
                                  .then((_) => _loadPeople());
                            },
                          );
                        },
                      ),
      ),
    );
  }
}

class _PersonTile extends StatelessWidget {
  const _PersonTile({
    required this.person,
    this.thumbnailUrl,
    required this.onTap,
  });

  final Person person;
  final String? thumbnailUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Expanded(
            child: AspectRatio(
              aspectRatio: 1,
              child: ClipOval(
                child: thumbnailUrl != null
                    ? Image.network(
                        thumbnailUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            _avatarPlaceholder(theme),
                      )
                    : _avatarPlaceholder(theme),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            person.name,
            style: theme.textTheme.bodySmall
                ?.copyWith(fontWeight: FontWeight.w500),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          Text(
            '${person.photoCount}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _avatarPlaceholder(ThemeData theme) {
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.face,
            size: 36, color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}
