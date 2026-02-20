class Album {
  const Album({
    required this.id,
    required this.name,
    this.description = '',
    this.albumType = 'manual',
    this.photoCount = 0,
    this.coverUrl,
  });

  factory Album.fromJson(Map<String, dynamic> json) {
    return Album(
      id: json['id'] as int,
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      albumType: json['album_type'] as String? ?? 'manual',
      photoCount: json['photo_count'] as int? ?? 0,
      coverUrl: json['cover_url'] as String?,
    );
  }

  final int id;
  final String name;
  final String description;
  final String albumType;
  final int photoCount;
  final String? coverUrl;
}
