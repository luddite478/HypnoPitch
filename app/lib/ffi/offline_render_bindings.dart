import 'dart:ffi' as ffi;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'native_library.dart';

class OfflineRenderBindings {
  static final generation = NativeLibrary.instance
      .lookupFunction<ffi.Uint32 Function(), int Function()>(
          'playback_render_generation');

  static final cancel = NativeLibrary.instance
      .lookupFunction<ffi.Void Function(), void Function()>(
          'playback_cancel_render');

  static final progress = NativeLibrary.instance
      .lookupFunction<ffi.Int32 Function(), int Function()>(
          'playback_render_progress');

  static Future<int> render(String path, int generation) {
    return Isolate.run(() {
      final render = NativeLibrary.instance.lookupFunction<
          ffi.Int64 Function(ffi.Pointer<Utf8>, ffi.Uint32),
          int Function(ffi.Pointer<Utf8>, int)>('playback_render_wav');
      final nativePath = path.toNativeUtf8();
      try {
        return render(nativePath, generation);
      } finally {
        calloc.free(nativePath);
      }
    });
  }

  static final cancelled = NativeLibrary.instance
      .lookupFunction<ffi.Int32 Function(ffi.Uint32), int Function(int)>(
          'playback_render_cancelled');

  static Future<int> finish(
    String scratch,
    String wav,
    String? mp3,
    int frames,
    int fadeIn,
    int fadeOut,
    int generation,
  ) {
    return Isolate.run(() {
      final finish = NativeLibrary.instance.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>, ffi.Int64, ffi.Int32, ffi.Int32, ffi.Uint32),
          int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>,
              int, int, int, int)>('conversion_finish_render');
      final input = scratch.toNativeUtf8();
      final pcm = wav.toNativeUtf8();
      final compressed = mp3?.toNativeUtf8() ?? ffi.nullptr.cast<Utf8>();
      try {
        return finish(
            input, pcm, compressed, frames, fadeIn, fadeOut, generation);
      } finally {
        calloc.free(input);
        calloc.free(pcm);
        if (mp3 != null) calloc.free(compressed);
      }
    });
  }
}
