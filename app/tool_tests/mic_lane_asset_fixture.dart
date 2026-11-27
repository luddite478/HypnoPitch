import 'dart:typed_data';
import 'dart:math' as math;

Uint8List fixture(
    {bool withMap = true, bool corruptMap = false, int framesPerStep = 1}) {
  final output = BytesBuilder();
  void tag(String value) => output.add(value.codeUnits);
  void integer(int value, int bytes) {
    final data = ByteData(bytes);
    if (bytes == 2) data.setUint16(0, value, Endian.little);
    if (bytes == 4) data.setUint32(0, value, Endian.little);
    if (bytes == 8) data.setUint64(0, value, Endian.little);
    output.add(data.buffer.asUint8List());
  }

  tag('RIFF');
  integer(0, 4);
  tag('WAVE');
  tag('fmt ');
  integer(16, 4);
  integer(1, 2);
  integer(1, 2);
  integer(48000, 4);
  integer(96000, 4);
  integer(2, 2);
  integer(16, 2);
  tag('data');
  integer(48 * framesPerStep, 4);
  for (var pass = 0; pass < 2; pass++) {
    for (var frame = 0; frame < 12 * framesPerStep; frame++) {
      final envelope = framesPerStep == 1
          ? 1.0
          : math.sin(frame * 0.017 + pass).abs() * math.sin(frame * 0.23);
      final sample = frame < 8 * framesPerStep
          ? ((pass == 0 ? 16384 : 8192) * envelope).round()
          : 0;
      integer(sample & 0xffff, 2);
    }
  }
  if (withMap) {
    tag('HPST');
    integer(8 + 2 * 60, 4);
    integer(2, 4);
    integer(2, 4);
    for (var pass = 0; pass < 2; pass++) {
      integer(0, 4);
      integer(pass, 4);
      integer(12 * framesPerStep, 8);
      integer(12, 4);
      integer(8 * framesPerStep, 8);
      integer(corruptMap ? 0 : 8, 4);
      integer(1, 4);
      integer(pass * 8 * framesPerStep, 8);
      integer(0, 8);
      integer(8 * framesPerStep, 8);
    }
  }
  final result = output.takeBytes();
  ByteData.sublistView(result).setUint32(4, result.length - 8, Endian.little);
  return result;
}
