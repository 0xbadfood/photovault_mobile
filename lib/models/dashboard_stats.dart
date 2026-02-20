class DashboardStats {
  const DashboardStats({
    required this.storage,
    required this.media,
    required this.system,
    required this.ai,
  });

  factory DashboardStats.fromJson(Map<String, dynamic> json) {
    return DashboardStats(
      storage: StorageStats.fromJson(
          json['storage'] as Map<String, dynamic>? ?? {}),
      media:
          MediaStats.fromJson(json['media'] as Map<String, dynamic>? ?? {}),
      system: SystemStats.fromJson(
          json['system'] as Map<String, dynamic>? ?? {}),
      ai: AiStats.fromJson(json['ai'] as Map<String, dynamic>? ?? {}),
    );
  }

  final StorageStats storage;
  final MediaStats media;
  final SystemStats system;
  final AiStats ai;
}

class StorageStats {
  const StorageStats({
    this.usedBytes = 0,
    this.fileCount = 0,
  });

  factory StorageStats.fromJson(Map<String, dynamic> json) {
    return StorageStats(
      usedBytes: json['used_bytes'] as int? ?? 0,
      fileCount: json['file_count'] as int? ?? 0,
    );
  }

  final int usedBytes;
  final int fileCount;
}

class MediaStats {
  const MediaStats({
    this.photos = 0,
    this.screenshots = 0,
    this.videos = 0,
    this.albums = 0,
  });

  factory MediaStats.fromJson(Map<String, dynamic> json) {
    return MediaStats(
      photos: json['photos'] as int? ?? 0,
      screenshots: json['screenshots'] as int? ?? 0,
      videos: json['videos'] as int? ?? 0,
      albums: json['albums'] as int? ?? 0,
    );
  }

  final int photos;
  final int screenshots;
  final int videos;
  final int albums;
}

class SystemStats {
  const SystemStats({
    this.diskTotal = 0,
    this.diskUsed = 0,
    this.diskFree = 0,
    this.diskPercent = 0,
    this.cpuPercent = 0,
    this.memoryPercent = 0,
    this.memoryUsed = 0,
    this.memoryTotal = 0,
    this.platform = '',
    this.platformRelease = '',
    this.uptimeSeconds = 0,
    this.error,
  });

  factory SystemStats.fromJson(Map<String, dynamic> json) {
    return SystemStats(
      diskTotal: json['disk_total'] as int? ?? 0,
      diskUsed: json['disk_used'] as int? ?? 0,
      diskFree: json['disk_free'] as int? ?? 0,
      diskPercent: (json['disk_percent'] as num?)?.toDouble() ?? 0,
      cpuPercent: (json['cpu_percent'] as num?)?.toDouble() ?? 0,
      memoryPercent: (json['memory_percent'] as num?)?.toDouble() ?? 0,
      memoryUsed: json['memory_used'] as int? ?? 0,
      memoryTotal: json['memory_total'] as int? ?? 0,
      platform: json['platform'] as String? ?? '',
      platformRelease: json['platform_release'] as String? ?? '',
      uptimeSeconds: json['uptime_seconds'] as int? ?? 0,
      error: json['error'] as String?,
    );
  }

  final int diskTotal;
  final int diskUsed;
  final int diskFree;
  final double diskPercent;
  final double cpuPercent;
  final double memoryPercent;
  final int memoryUsed;
  final int memoryTotal;
  final String platform;
  final String platformRelease;
  final int uptimeSeconds;
  final String? error;
}

class AiStats {
  const AiStats({
    this.peopleCount = 0,
    this.processedFaces = 0,
    this.processedDesc = 0,
  });

  factory AiStats.fromJson(Map<String, dynamic> json) {
    return AiStats(
      peopleCount: json['people_count'] as int? ?? 0,
      processedFaces: json['processed_faces'] as int? ?? 0,
      processedDesc: json['processed_desc'] as int? ?? 0,
    );
  }

  final int peopleCount;
  final int processedFaces;
  final int processedDesc;
}
