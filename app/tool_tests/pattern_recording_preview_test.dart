import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/models/pattern.dart';
import 'package:hypnopitch/state/sequencer/mic_lane_asset.dart';
import 'package:hypnopitch/widgets/pattern_preview_widget.dart';
import 'package:hypnopitch/widgets/pattern_recording_preview.dart';

import 'mic_lane_asset_fixture.dart';

Uint8List _takeWithPause() {
  final bytes = fixture(framesPerStep: 6000);
  // Half a second of actual silence in the middle of the first one-second part.
  bytes.fillRange(44 + 12000 * 2, 44 + 36000 * 2, 0);
  return bytes;
}

void main() {
  test('reduced peaks retain the real quiet interval and original clip bounds',
      () async {
    final directory = Directory.systemTemp.createTempSync('preview-metadata-');
    try {
      final file = File('${directory.path}/take.wav')
        ..writeAsBytesSync(_takeWithPause());
      final asset = (await MicLaneAsset.load(file.path))!;
      expect(asset.sampleRate, 48000);
      expect(asset.parts.length, 2);
      expect(asset.parts.first.durationFrames, 72000);
      expect(asset.parts.first.originalFrames, 48000);
      expect(asset.partsAt(72000, 1).single.originalFrames, 48000);
      final peaks = asset.parts.first.peaks;
      expect(peaks.skip(100).take(180).every((peak) => peak == 0), isTrue);
      expect(peaks.take(90).any((peak) => peak > 0.4), isTrue);
      expect(peaks.skip(290).any((peak) => peak > 0.4), isTrue);
    } finally {
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('recordings fill their span while regular cells keep their color',
      (tester) async {
    final directory = Directory.systemTemp.createTempSync('preview-waveform-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final take = File('${directory.path}/take.wav')
      ..writeAsBytesSync(_takeWithPause());
    final cells = List.generate(16,
        (_) => List.generate(16, (_) => <String, dynamic>{'sample_slot': -1}));
    cells[2][0] = {'sample_slot': 0};
    cells[2][1] = {'sample_slot': 1};
    cells[14][3] = {'sample_slot': 2};
    cells[0][5] = {'sample_slot': 3};
    final snapshot = <String, dynamic>{
      'source': {
        'table': {
          'sections': [
            {'start_step': 0, 'num_steps': 16}
          ],
          'layers': [
            [4, 4, 4, 4]
          ],
          'table_cells': cells,
        },
        'playback': {'bpm': 120, 'song_mode': false},
        'sample_bank': {
          'samples': [
            {'loaded': true, 'sample_id': 'kick'},
            {
              'loaded': true,
              'mic_mode': 2,
              'mic_period_frames': 48000,
              'file_path': take.path
            },
            {'loaded': true, 'mic_mode': 0, 'mic_period_frames': 48000},
            {
              'loaded': true,
              'mic_mode': 2,
              'mic_period_frames': 96000,
              'mic_pass_count': 3
            },
          ],
        },
      },
    };
    final key = GlobalKey();
    final data = Future<Map<String, dynamic>?>.value(snapshot);
    final pattern = Pattern(
        id: 'preview',
        name: 'Preview',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        checkpointIds: []);
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
          home: Center(
              child: RepaintBoundary(
        key: key,
        child: SizedBox(
            width: 320,
            height: 160,
            child: PatternPreviewWidget(
              project: pattern,
              getProjectSnapshot: (_) => data,
              getSampleBankColors: (_) =>
                  [Colors.blue, Colors.orange, Colors.teal, Colors.purple],
              workingStateVersion: 0,
            )),
      ))));
      await tester.pumpAndSettle();
      final waveforms = tester.widget<FutureBuilder<Map<String, MicLaneAsset>>>(
          find.descendant(
              of: find.byType(PatternRecordingPreview),
              matching: find.byType(FutureBuilder<Map<String, MicLaneAsset>>)));
      await waveforms.future!;
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final pixels =
          (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      Color pixel(int x, int y) {
        final offset = (y * image.width + x) * 4;
        return Color.fromARGB(
            pixels.getUint8(offset + 3),
            pixels.getUint8(offset),
            pixels.getUint8(offset + 1),
            pixels.getUint8(offset + 2));
      }

      const empty = PatternPreviewWidget.patternEmptyCellColor;
      expect(pixel(10, 25).toARGB32(), Colors.blue.toARGB32());
      expect(pixel(30, 65), isNot(empty)); // Beyond the recording anchor.
      expect(pixel(30, 105), empty); // Past the eight-step recording.
      expect(pixel(70, 25), isNot(empty)); // Wrapped tail at the column top.
      final voiced = [for (var y = 25; y < 40; y++) pixel(34, y)];
      expect(voiced.any((color) => color != pixel(34, 65)), isTrue);
      expect(voiced.any((color) => color == pixel(34, 65)), isTrue);
      expect(pixel(34, 65), pixel(23, 65)); // Silence shows only clip tint.
      final imagePath = Platform.environment['HP_PREVIEW_IMAGE'];
      if (imagePath != null) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(imagePath).writeAsBytes(png!.buffer.asUint8List());
      }
      image.dispose();
    });
  });
}
