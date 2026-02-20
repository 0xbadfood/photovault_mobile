class Person {
  const Person({
    required this.id,
    required this.name,
    this.thumbnail,
    this.photoCount = 0,
  });

  factory Person.fromJson(Map<String, dynamic> json) {
    return Person(
      id: json['id'] as int,
      name: json['name'] as String? ?? 'Unknown',
      thumbnail: json['thumbnail'] as String?,
      photoCount: json['photo_count'] as int? ?? 0,
    );
  }

  final int id;
  final String name;
  final String? thumbnail;
  final int photoCount;
}
