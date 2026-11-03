import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

enum VideoVisualSourceType { photo, video }

class PickedVideoVisualSource {
  const PickedVideoVisualSource({
    required this.path,
    required this.type,
  });

  final String path;
  final VideoVisualSourceType type;

  String get channelValue {
    switch (type) {
      case VideoVisualSourceType.photo:
        return 'photo';
      case VideoVisualSourceType.video:
        return 'video';
    }
  }
}

class VideoExportService {
  VideoExportService({
    ImagePicker? picker,
    MethodChannel? channel,
  })  : _picker = picker ?? ImagePicker(),
        _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'hypnopitch/video_export';

  final ImagePicker _picker;
  final MethodChannel _channel;

  /// iOS, Android, desktop: [FilePicker] document-style UI. User selects
  /// one file; no app-wide photo/video library read permission. Suitable for
  /// media that lives in Files, iCloud Drive, "On My iPhone", etc.
  static const List<String> _visualFileExtensions = [
    'mp4',
    'mov',
    'm4v',
    'webm',
    'avi',
    'mkv',
    '3gp',
    'mpeg',
    'mpg',
    'jpg',
    'jpeg',
    'png',
    'heic',
    'heif',
    'gif',
    'webp',
  ];

  Future<PickedVideoVisualSource?> pickFromFiles() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: _visualFileExtensions,
      withData: false,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return null;

    final f = result.files.first;
    String? resolved = f.path;
    if (resolved == null || resolved.isEmpty) {
      if (f.bytes == null) return null;
      final temp = await getTemporaryDirectory();
      var ext = f.extension;
      if (ext == null || ext.isEmpty) {
        final name = f.name;
        final dot = name.lastIndexOf('.');
        ext =
            dot >= 0 && dot < name.length - 1 ? name.substring(dot + 1) : 'bin';
      }
      resolved = p.join(
        temp.path,
        'hypnopitch_visual_pick_${DateTime.now().microsecondsSinceEpoch}.$ext',
      );
      await File(resolved).writeAsBytes(f.bytes!);
    }

    if (resolved.isEmpty) return null;

    final x = XFile(resolved, name: f.name);
    return PickedVideoVisualSource(
      path: resolved,
      type: _resolveType(x),
    );
  }

  Future<bool> hasLimitedPhotoLibraryAccess() async {
    if (!Platform.isIOS) return false;
    final status = await Permission.photos.status;
    return status.isLimited;
  }

  /// System photo / media library picker. On iOS, [Permission.photos] is
  /// requested when the user has not granted or **limited** access so the
  /// system can show the permission or limited-library UI. If the user
  /// previously chose **Don’t allow** in a way that is **permanently**
  /// rejected, the system will not show a prompt again; return null and the
  /// UI should nudge the user to **Settings** (see [openAppSettings] in UI).
  Future<PickedVideoVisualSource?> pickFromGallery() async {
    if (Platform.isIOS) {
      var status = await Permission.photos.status;
      if (status.isPermanentlyDenied) {
        return null;
      }
      if (!status.isGranted && !status.isLimited) {
        status = await Permission.photos.request();
        if (status.isPermanentlyDenied) {
          return null;
        }
      }
    }
    final file = await _picker.pickMedia();
    if (file == null || file.path.isEmpty) return null;

    return PickedVideoVisualSource(
      path: file.path,
      type: _resolveType(file),
    );
  }

  Future<PickedVideoVisualSource?> pickFromCamera({
    required VideoVisualSourceType captureType,
  }) async {
    await _ensureCameraPermission();
    if (captureType == VideoVisualSourceType.video) {
      await _ensureMicrophonePermission();
    }

    final XFile? file;
    switch (captureType) {
      case VideoVisualSourceType.photo:
        file = await _picker.pickImage(source: ImageSource.camera);
        break;
      case VideoVisualSourceType.video:
        file = await _picker.pickVideo(source: ImageSource.camera);
        break;
    }
    if (file == null || file.path.isEmpty) return null;

    return PickedVideoVisualSource(
      path: file.path,
      type: captureType,
    );
  }

  Future<void> _ensureCameraPermission() async {
    var status = await Permission.camera.status;
    if (status.isPermanentlyDenied) {
      throw StateError(
        'Camera is off. On iOS: Settings → HypnoPitch → Camera → enable, then try again (the system will not re-show a prompt if access was removed in Settings).',
      );
    }
    status = await Permission.camera.request();
    if (status.isGranted) {
      return;
    }
    if (status.isPermanentlyDenied) {
      throw StateError(
        'Camera is off. Open iOS Settings → HypnoPitch → Camera and try again.',
      );
    }
    throw StateError(
      'Camera permission is required. Allow when prompted, or enable in iOS Settings → HypnoPitch → Camera.',
    );
  }

  Future<void> _ensureMicrophonePermission() async {
    var status = await Permission.microphone.status;
    if (status.isPermanentlyDenied) {
      throw StateError(
        'Microphone is off. On iOS: Settings → HypnoPitch → Microphone → enable, then try again (needed to record a video with sound).',
      );
    }
    status = await Permission.microphone.request();
    if (status.isGranted) {
      return;
    }
    if (status.isPermanentlyDenied) {
      throw StateError(
        'Microphone is off. Open iOS Settings → HypnoPitch → Microphone and try again.',
      );
    }
    throw StateError(
      'Microphone permission is required to record a video with sound. Allow in Settings if you previously denied it.',
    );
  }

  VideoVisualSourceType _resolveType(XFile file) {
    final mimeType = file.mimeType?.toLowerCase();
    if (mimeType != null) {
      if (mimeType.startsWith('video/')) {
        return VideoVisualSourceType.video;
      }
      if (mimeType.startsWith('image/')) {
        return VideoVisualSourceType.photo;
      }
    }

    final ext = p.extension(file.path).toLowerCase();
    const videoExtensions = <String>{
      '.mp4',
      '.mov',
      '.m4v',
      '.avi',
      '.mkv',
      '.webm',
      '.3gp',
      '.mpeg',
      '.mpg',
    };
    if (videoExtensions.contains(ext)) {
      return VideoVisualSourceType.video;
    }
    return VideoVisualSourceType.photo;
  }

  Future<String> exportVideo({
    required String audioPath,
    required PickedVideoVisualSource visualSource,
    Duration? targetDuration,
  }) async {
    if (!Platform.isIOS && !Platform.isAndroid) {
      throw UnsupportedError(
          'Video export is currently available on iOS and Android only.');
    }

    final audioFile = File(audioPath);
    if (!await audioFile.exists()) {
      throw StateError('Audio file not found: $audioPath');
    }

    final visualFile = File(visualSource.path);
    if (!await visualFile.exists()) {
      throw StateError('Media file not found: ${visualSource.path}');
    }

    final tempDir = await getTemporaryDirectory();
    final outputPath = p.join(
      tempDir.path,
      'hypnopitch_export_${DateTime.now().millisecondsSinceEpoch}.mp4',
    );

    final exportedPath = await _channel.invokeMethod<String>(
      'createVideoExport',
      <String, dynamic>{
        'audioPath': audioPath,
        'mediaPath': visualSource.path,
        'mediaType': visualSource.channelValue,
        'outputPath': outputPath,
        'targetDurationMs': targetDuration?.inMilliseconds,
      },
    );

    if (exportedPath == null || exportedPath.isEmpty) {
      throw StateError('Video export did not return an output path.');
    }

    return exportedPath;
  }
}
