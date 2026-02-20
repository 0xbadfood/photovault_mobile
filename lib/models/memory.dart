import 'photo.dart';

class Memory {
  const Memory({
    required this.type,
    required this.title,
    this.description = '',
    required this.photos,
  });

  factory Memory.fromJson(Map<String, dynamic> json) {
    return Memory(
      type: json['type'] as String? ?? '',
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      photos: (json['photos'] as List<dynamic>?)
              ?.map((e) => Photo.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }

  final String type;
  final String title;
  final String description;
  final List<Photo> photos;
}
