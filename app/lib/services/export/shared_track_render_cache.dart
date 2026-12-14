import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

abstract final class SharedTrackRenderCache {
  /// Share always renders the whole arrangement in Song order. Positions and
  /// the editor's transport mode do not affect the audio it produces.
  static Future<String> keyFor(
    Map<String, dynamic> snapshot, {
    required List<int> sampleOffsets,
  }) async {
    final source = snapshot['source'] as Map<String, dynamic>;
    final table =
        Map<String, dynamic>.of(source['table'] as Map<String, dynamic>)
          ..remove('layer_modes');
    final playback = source['playback'] as Map<String, dynamic>;
    final bank = source['sample_bank'] as Map<String, dynamic>;
    final samples = bank['samples'] as List<dynamic>;
    final usedSlots = <int>{};
    for (final row in table['table_cells'] as List<dynamic>) {
      for (final cell in row as List<dynamic>) {
        final slot = cell['sample_slot'] as int;
        if (slot >= 0) usedSlots.add(slot);
      }
    }

    final files = <String, Future<FileStat>>{};
    final usedSamples =
        await Future.wait((usedSlots.toList()..sort()).map((slot) async {
      final sample =
          Map<String, dynamic>.of(samples[slot] as Map<String, dynamic>)
            ..remove('display_name')
            ..remove('color')
            ..remove('mic_source_path');
      final path = sample['file_path'] as String?;
      final stat = path == null
          ? null
          : await files.putIfAbsent(path, () => File(path).stat());
      return {
        'slot': slot,
        'sample': sample,
        'offset_frames': sampleOffsets[slot],
        'file_size': stat?.size,
        'file_modified': stat?.modified.microsecondsSinceEpoch,
      };
    }));

    // Bump the render version when the offline MP3 pipeline changes its output.
    return sha256
        .convert(utf8.encode(jsonEncode({
          'render_version': 2,
          'schema': snapshot['schema_version'],
          'id': snapshot['id'],
          'name': snapshot['name'],
          'table': table,
          'bpm': playback['bpm'],
          'loops': (playback['sections_loops_num'] as List<dynamic>)
              .take(table['sections_count'] as int)
              .toList(),
          'master_fx': playback['master_fx'],
          'samples': usedSamples,
        })))
        .toString();
  }

  static File fileFor(Directory directory, String key, String projectName) {
    final name = projectName
        .replaceAll(RegExp(r'[^\p{L}\p{N} _.-]', unicode: true), '_')
        .trim();
    return File(
        '${directory.path}/track-$key/${name.isEmpty ? 'Track' : name}.mp3');
  }

  static Future<bool> isReusable(File file) async {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) return false;
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // The cached file is still readable if touching its timestamp fails.
    }
    return true;
  }
}
