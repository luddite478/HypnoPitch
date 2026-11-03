import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'sound_wave_export_encode_params.dart';

class _DigestMemo {
  _DigestMemo({required this.sig, required this.digestHex});

  final String sig;
  final String digestHex;
}

/// Disk cache for silent sound-wave MP4s keyed by audio SHA-256 + [WaveEncodeParams].
abstract final class SoundWaveExportRenderCache {
  static const String folderName = 'sound_wave_export_cache';

  /// Rough ceiling for cache dir size; oldest files by [File.lastModifiedSync] removed first.
  static const int maxTotalBytes = 220 * 1024 * 1024;

  static const int minCachedMp4Bytes = 512;

  static final Map<String, _DigestMemo> _digestMemoByPath = {};
  static final Map<String, Future<String>> _inflightByCachePath = {};

  static Future<String> cacheDirectoryPath() async {
    final root = await getApplicationSupportDirectory();
    final dir = p.join(root.path, folderName);
    await Directory(dir).create(recursive: true);
    return dir;
  }

  /// Stat memoization per absolute path: skip full SHA-256 when size+mtime unchanged.
  static Future<String> digestForAudioPath(String audioAbsolutePath) async {
    final file = File(audioAbsolutePath);
    if (!await file.exists()) {
      throw StateError('Audio file not found: $audioAbsolutePath');
    }
    final stat = await file.stat();
    final key = file.absolute.path;
    final sig = '${stat.size}_${stat.modified.millisecondsSinceEpoch}';
    final memo = _digestMemoByPath[key];
    if (memo != null && memo.sig == sig) {
      return memo.digestHex;
    }
    final digestHex =
        await sha256.bind(file.openRead()).first.then((d) => d.toString());
    _digestMemoByPath[key] = _DigestMemo(sig: sig, digestHex: digestHex);
    return digestHex;
  }

  static Future<String> resolvedCachePath({
    required WaveEncodeParams params,
    required String digestHex64,
  }) async {
    final dir = await cacheDirectoryPath();
    return p.join(dir, params.cacheBasename(digestHex64));
  }

  /// Like [tryHitValidCache] but does not touch [File.lastModified] or trim;
  /// use while deciding whether to show the encode UI.
  static Future<String?> peekExistingValidCache(String path) async {
    final f = File(path);
    if (!await f.exists()) {
      return null;
    }
    final len = await f.length();
    if (len < minCachedMp4Bytes) {
      return null;
    }
    return path;
  }

  /// Returns [path] if a usable cached file exists; otherwise null (caller encodes).
  static Future<String?> tryHitValidCache(String path) async {
    final f = File(path);
    if (!await f.exists()) {
      return null;
    }
    final len = await f.length();
    if (len < minCachedMp4Bytes) {
      try {
        await f.delete();
      } catch (_) {}
      return null;
    }
    try {
      await f.setLastModified(DateTime.now());
    } catch (_) {}
    await trimOldestIfOverBudget(parentDir: p.dirname(path));
    return path;
  }

  /// Two concurrent exports for the same [cachePath] share one encode [job].
  static Future<String> runDedupedEncode(
    String cachePath,
    Future<void> Function(String tempOutputPath) job,
  ) async {
    final existing = _inflightByCachePath[cachePath];
    if (existing != null) {
      return existing;
    }
    final future = _encodeImpl(cachePath, job).whenComplete(() {
      _inflightByCachePath.remove(cachePath);
    });
    _inflightByCachePath[cachePath] = future;
    return future;
  }

  static Future<String> _encodeImpl(
    String cachePath,
    Future<void> Function(String tempOutputPath) job,
  ) async {
    final hit = await tryHitValidCache(cachePath);
    if (hit != null) {
      return hit;
    }
    final tmpPath = '$cachePath.${DateTime.now().microsecondsSinceEpoch}.tmp';
    try {
      await job(tmpPath);
      final tmpFile = File(tmpPath);
      if (!await tmpFile.exists()) {
        throw StateError('Sound wave encode did not produce temp output.');
      }
      try {
        await tmpFile.rename(cachePath);
      } on FileSystemException {
        await tmpFile.copy(cachePath);
        await tmpFile.delete();
      }
      await trimOldestIfOverBudget(parentDir: p.dirname(cachePath));
      return cachePath;
    } catch (_) {
      try {
        final t = File(tmpPath);
        if (await t.exists()) {
          await t.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  /// Deletes oldest files in [parentDir] until total size ≤ [maxTotalBytes].
  static Future<void> trimOldestIfOverBudget({required String parentDir}) async {
    final dir = Directory(parentDir);
    if (!await dir.exists()) {
      return;
    }
    final entries = <({File file, DateTime modified, int len})>[];
    await for (final ent in dir.list(followLinks: false)) {
      if (ent is! File) continue;
      if (!ent.path.endsWith('.mp4')) continue;
      try {
        final stat = await ent.stat();
        entries.add(
          (file: ent, modified: stat.modified, len: stat.size),
        );
      } catch (_) {}
    }
    var total = entries.fold<int>(0, (a, e) => a + e.len);
    if (total <= maxTotalBytes) {
      return;
    }
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final e in entries) {
      if (total <= maxTotalBytes) {
        break;
      }
      try {
        await e.file.delete();
        total -= e.len;
      } catch (_) {}
    }
  }
}
