enum TransmitStatus { pending, partial, done, error }

TransmitStatus transmitStatusFromDb(String value) {
  return TransmitStatus.values.firstWhere(
    (status) => status.name == value,
    orElse: () => TransmitStatus.pending,
  );
}

class LocalMedia {
  const LocalMedia({
    this.id,
    required this.path,
    required this.uploadName,
    required this.mimeType,
    required this.fileSize,
    required this.lastModified,
    this.checksum,
    required this.transmitStatus,
    required this.isNew,
  });

  final int? id;
  final String path;
  final String uploadName;
  final String mimeType;
  final int fileSize;
  final int lastModified;
  final String? checksum;
  final TransmitStatus transmitStatus;
  final bool isNew;

  Map<String, Object?> toDbMap() {
    return {
      'id': id,
      'path': path,
      'upload_name': uploadName,
      'mime_type': mimeType,
      'file_size': fileSize,
      'last_modified': lastModified,
      'checksum': checksum,
      'transmit_status': transmitStatus.name,
      'is_new': isNew ? 1 : 0,
    };
  }

  factory LocalMedia.fromDbMap(Map<String, Object?> map) {
    return LocalMedia(
      id: map['id'] as int?,
      path: map['path'] as String,
      uploadName: (map['upload_name'] as String?) ?? '',
      mimeType: map['mime_type'] as String,
      fileSize: map['file_size'] as int,
      lastModified: map['last_modified'] as int,
      checksum: map['checksum'] as String?,
      transmitStatus: transmitStatusFromDb(map['transmit_status'] as String),
      isNew: (map['is_new'] as int? ?? 0) == 1,
    );
  }

  LocalMedia copyWith({
    int? id,
    String? path,
    String? uploadName,
    String? mimeType,
    int? fileSize,
    int? lastModified,
    String? checksum,
    TransmitStatus? transmitStatus,
    bool? isNew,
  }) {
    return LocalMedia(
      id: id ?? this.id,
      path: path ?? this.path,
      uploadName: uploadName ?? this.uploadName,
      mimeType: mimeType ?? this.mimeType,
      fileSize: fileSize ?? this.fileSize,
      lastModified: lastModified ?? this.lastModified,
      checksum: checksum ?? this.checksum,
      transmitStatus: transmitStatus ?? this.transmitStatus,
      isNew: isNew ?? this.isNew,
    );
  }
}
