import 'photo.dart';

class TimelineGroup {
  const TimelineGroup({
    required this.date,
    required this.count,
    required this.photos,
  });

  factory TimelineGroup.fromJson(Map<String, dynamic> json) {
    return TimelineGroup(
      date: json['date'] as String? ?? 'Unknown Date',
      count: json['count'] as int? ?? 0,
      photos: (json['photos'] as List<dynamic>?)
              ?.map((e) => Photo.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
    );
  }

  final String date;
  final int count;
  final List<Photo> photos;
}
