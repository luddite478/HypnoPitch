import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:hypnopitch/services/snapshot/archive_service.dart';
import 'package:hypnopitch/services/snapshot/snapshot_table_validator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/mic_lane_asset.dart';
import 'mic_lane_asset_fixture.dart';

void main() {
  late Directory directory;
  setUp(
      () => directory = Directory.systemTemp.createTempSync('mic-lane-test-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test(
      'resized passes retain original boundaries and independent vertical waves',
      () async {
    final file = File('${directory.path}/edited.wav')
      ..writeAsBytesSync(fixture());
    final asset = (await MicLaneAsset.load(file.path))!;
    expect(asset.sampleRate, 48000);
    expect(asset.parts.length, 2);
    expect(asset.parts.first.steps, 12);
    expect(asset.parts.first.visibleSteps, 8);
    expect(asset.parts.first.durationFrames, 12);
    expect(asset.parts.first.peaks.reduce((a, b) => a > b ? a : b),
        closeTo(0.5, 0.001));
    final second = asset.partsAt(12, 1).single;
    expect(second.visibleSteps, 8);
    expect(second.peaks.reduce((a, b) => a > b ? a : b), closeTo(0.25, 0.001));
    expect(asset.partsAt(11, 1), isEmpty);
  });

  test('one-part recordings without a map still expose waveform and duration',
      () async {
    final file = File('${directory.path}/overwrite.wav')
      ..writeAsBytesSync(fixture(withMap: false));
    final asset = (await MicLaneAsset.load(file.path))!;
    expect(asset.parts.single.durationFrames, 24);
    expect(asset.parts.single.peaks.any((peak) => peak > 0), isTrue);
  });

  test(
      'saved JSON and project archive preserve an out-of-Song part and its source',
      () async {
    final playback = fixture(framesPerStep: 6000);
    final source = fixture(withMap: false, framesPerStep: 6000);
    final project = <String, dynamic>{
      'schema_version': 3,
      'id': 'resize-reopen',
      'name': 'Retained tail',
      'source': {
        'table': {
          'sections_count': 1,
          'sections': [
            {'start_step': 0, 'num_steps': 12}
          ],
          'layers': [
            [4, 4, 4, 4, 4]
          ],
          'table_cells': List.generate(
              12,
              (row) => List.generate(
                  20,
                  (col) => {
                        'sample_slot': row == 0 && col == 0 ? 0 : -1,
                        if (row == 0 && col == 0) ...{
                          'play_once': true,
                          'mic_start_frame': 0,
                          'mic_pass_count': 2,
                          'mic_section_frames': 144000,
                        },
                        'settings': {'volume': .7, 'pitch': 1.0, 'pan': .4},
                      })),
        },
        'playback': {
          'song_mode': true,
          'sections_loops_num': [1]
        },
        'sample_bank': {
          'samples': [
            {
              'slot': 0,
              'loaded': true,
              'sample_id': 'edited-take',
              'mic_mode': 2,
              'mic_pass_count': 2,
              'mic_period_frames': 72000,
              'mic_total_frames': 144000,
              'mic_source_id': 'immutable-source',
              'mic_source_path': null,
            }
          ]
        },
      },
    };
    final latest = File('${directory.path}/latest.json');
    await latest.writeAsString(jsonEncode(project));
    final reopened =
        jsonDecode(await latest.readAsString()) as Map<String, dynamic>;
    expect(SnapshotTableValidator.isValidSnapshotSource(reopened, maxCols: 20),
        isTrue);
    final service = const SnapshotArchiveService();
    final archive = service.buildArchiveBytes(
        projectJson: jsonEncode(reopened),
        snapshotSchemaVersion: 3,
        embeddedSamples: [
          SnapshotArchiveEmbeddedSampleSource(
              sampleId: 'edited-take',
              fileName: 'edited.wav',
              sha256: sha256.convert(playback).toString(),
              bytes: playback),
          SnapshotArchiveEmbeddedSampleSource(
              sampleId: 'immutable-source',
              fileName: 'source.wav',
              sha256: sha256.convert(source).toString(),
              bytes: source),
        ]);
    final payload = service.parseArchiveBytes(archive);
    expect(jsonDecode(payload.projectJson), project);
    for (final entry in payload.manifest.embeddedSamples) {
      expect(
          sha256
              .convert(payload.embeddedSampleBytes[entry.sampleId]!)
              .toString(),
          entry.sha256);
    }
    final imported = File('${directory.path}/imported.wav');
    await imported.writeAsBytes(payload.embeddedSampleBytes['edited-take']!);
    final map = (await MicLaneAsset.load(imported.path))!;
    expect(map.parts.length,
        2); // Song plays one repeat; its second part remains saved.
    expect(map.partsAt(72000, 1).single.originalFrames, 48000);
    expect(map.partsAt(72000, 1).single.peaks.any((p) => p > 0), isTrue);
    expect(payload.embeddedSampleBytes['immutable-source'], source);
  });

  test('invalid maps fail without inventing expanded lane boundaries',
      () async {
    final file = File('${directory.path}/bad.wav')
      ..writeAsBytesSync(fixture(corruptMap: true));
    expect(await MicLaneAsset.load(file.path), isNull);
    expect(await MicLaneAsset.load('${directory.path}/missing.wav'), isNull);
  });
}
