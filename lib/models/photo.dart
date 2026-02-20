class Photo {
  const Photo({
    required this.id,
    required this.thumbnailUrl,
    required this.imageUrl,
    this.mediaType,
    this.description,
    this.dateTaken,
    this.sharedWith = const [],
    this.sharedBy,
    this.isReceived = false,
    this.isVideo = false,
  });

  factory Photo.fromJson(Map<String, dynamic> json) {
    return Photo(
      id: json['id'] as int,
      thumbnailUrl: json['thumbnail_url'] as String? ?? '',
      imageUrl: json['image_url'] as String? ?? '',
      mediaType: json['media_type'] as String? ?? json['type'] as String?,
      description: json['description'] as String?,
      dateTaken: json['date_taken'] as String?,
      sharedWith: (json['shared_with'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
      sharedBy: json['shared_by'] as String?,
      isReceived: json['is_received'] as bool? ?? false,
      isVideo: json['is_video'] as bool? ?? json['type'] == 'video',
    );
  }

  final int id;
  final String thumbnailUrl;
  final String imageUrl;
  final String? mediaType;
  final String? description;
  final String? dateTaken;
  final List<String> sharedWith;
  final String? sharedBy;
  final bool isReceived;
  final bool isVideo;
}
