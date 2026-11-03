import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/models/export_wave_aspect.dart';
import 'package:hypnopitch/services/export/sound_wave_export_encode_params.dart';

void main() {
  test('WaveEncodeParams.cacheBasename is stable for fixed inputs', () {
    final params = deriveWaveEncodeParams(
      durationSeconds: 30,
      aspect: ExportWaveAspectRatio.ratio4x5,
    );
    expect(params.frameCount, 750);
    expect(params.width, 864);
    expect(params.height, 1080);

    const digest64 = 'abcdef0123456789000000000000000000000000000000000000000000000000';
    expect(
      params.cacheBasename(digest64),
      'sw_abcdef0123456789_ratio4x5_25_864x1080_750_b72_v$kSoundWaveExportCacheFormatVersion.mp4',
    );
  });
}
