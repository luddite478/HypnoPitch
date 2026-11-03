import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/export_visual_metadata.dart';
import '../../services/local_checkpoint_service.dart';
import '../../services/local_library_service.dart';
import '../../services/local_pattern_service.dart';
import 'video_export_service.dart';

class ExportVisualTrackingService {
  static const String _folderName = 'export_visuals';

  Future<ExportVisualMetadata> createManagedCopy({
    required PickedVideoVisualSource visualSource,
    required String sourceLabel,
  }) async {
    final inputFile = File(visualSource.path);
    if (!await inputFile.exists()) {
      throw StateError('Selected media file not found: ${visualSource.path}');
    }

    final appDocs = await getApplicationDocumentsDirectory();
    final targetDir = Directory(p.join(appDocs.path, _folderName));
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final ext = p.extension(visualSource.path);
    final filename =
        'visual_${DateTime.now().microsecondsSinceEpoch}${ext.isEmpty ? '' : ext.toLowerCase()}';
    final targetPath = p.join(targetDir.path, filename);
    await inputFile.copy(targetPath);

    return ExportVisualMetadata(
      path: targetPath,
      type: visualSource.type == VideoVisualSourceType.video
          ? ExportVisualType.video
          : ExportVisualType.photo,
      createdAt: DateTime.now(),
      source: sourceLabel,
      isManagedCopy: true,
    );
  }

  Future<void> deleteIfUnreferenced(
    ExportVisualMetadata? visual, {
    String? excludingCheckpointId,
    String? excludingPatternId,
    String? excludingLibraryItemId,
  }) async {
    if (visual == null || !visual.isManagedCopy) return;

    final stillReferenced = await _isReferenced(
      visual.path,
      excludingCheckpointId: excludingCheckpointId,
      excludingPatternId: excludingPatternId,
      excludingLibraryItemId: excludingLibraryItemId,
    );
    if (stillReferenced) return;

    try {
      final file = File(visual.path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      debugPrint('❌ [EXPORT_VISUAL] Failed to delete ${visual.path}: $e');
    }
  }

  Future<bool> _isReferenced(
    String visualPath, {
    String? excludingCheckpointId,
    String? excludingPatternId,
    String? excludingLibraryItemId,
  }) async {
    final libraryItems = await LocalLibraryService.loadLibrary();
    for (final item in libraryItems) {
      if (item.id == excludingLibraryItemId) continue;
      if (item.exportVisual?.path == visualPath) return true;
    }

    final patterns = await LocalPatternService.loadPatterns();
    for (final pattern in patterns) {
      final checkpoints =
          await LocalCheckpointService.loadCheckpoints(pattern.id);
      for (final checkpoint in checkpoints) {
        final isExcluded = checkpoint.id == excludingCheckpointId &&
            checkpoint.patternId == excludingPatternId;
        if (isExcluded) continue;
        if (checkpoint.exportVisual?.path == visualPath) return true;
      }
    }

    return false;
  }
}
