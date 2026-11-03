enum ExportVisualType { photo, video }

class ExportVisualMetadata {
  const ExportVisualMetadata({
    required this.path,
    required this.type,
    required this.createdAt,
    required this.isManagedCopy,
    this.source,
  });

  final String path;
  final ExportVisualType type;
  final DateTime createdAt;
  final bool isManagedCopy;
  final String? source;

  factory ExportVisualMetadata.fromJson(Map<String, dynamic> json) {
    return ExportVisualMetadata(
      path: json['path'] as String,
      type: _typeFromJson(json['type'] as String?),
      createdAt: DateTime.parse(json['created_at'] as String),
      isManagedCopy: json['is_managed_copy'] as bool? ?? false,
      source: json['source'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'type': type.name,
        'created_at': createdAt.toIso8601String(),
        'is_managed_copy': isManagedCopy,
        if (source != null) 'source': source,
      };

  static ExportVisualType _typeFromJson(String? raw) {
    switch (raw) {
      case 'video':
        return ExportVisualType.video;
      case 'photo':
      default:
        return ExportVisualType.photo;
    }
  }
}
