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
}
