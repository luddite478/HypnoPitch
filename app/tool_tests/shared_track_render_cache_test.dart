import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../lib/services/export/shared_track_render_cache.dart';

void main() {
  test('only render inputs affect the shared track key', () async {
    final directory = await Directory.systemTemp.createTemp('hp-render-key-');
    addTearDown(() => directory.delete(recursive: true));
    final sampleFile =
        await File('${directory.path}/take.wav').writeAsString('take');
    final section = <String, dynamic>{'num_steps': 1};
    final table = <String, dynamic>{
      'sections_count': 1,
      'sections': [section],
      'table_cells': [
        [
          {'sample_slot': 0}
        ]
      ],
      'layer_modes': {'0': 'sequence'},
    };
    final loops = [2, 4];
    final playback = <String, dynamic>{
      'bpm': 120,
      'song_mode': 0,
      'current_section_loop': 0,
      'sections_loops_num': loops,
      'master_fx': {'volume01': 1},
    };
    final sample = <String, dynamic>{
      'file_path': sampleFile.path,
      'sample_id': 'take',
      'color': '#FFFFFF',
    };
    final snapshot = <String, dynamic>{
      'schema_version': 4,
      'source': {
        'table': table,
        'playback': playback,
        'sample_bank': {
          'samples': [
            sample,
            {'sample_id': 'unused'}
          ]
        },
      },
    };
    Future<String> key([int offset = 0]) =>
        SharedTrackRenderCache.keyFor(snapshot, sampleOffsets: [offset, 0]);

    final before = await key();
    snapshot['created_at'] = 'later';
    playback['song_mode'] = 1;
    playback['current_section_loop'] = 1;
    sample['color'] = '#000000';
    loops[1] = 8;
    expect(await key(), before);
    expect(await key(12), isNot(before));
    loops[0] = 3;
    expect(await key(), isNot(before));
    loops[0] = 2;
    section['fade_out_ms'] = 250;
    expect(await key(), isNot(before));
    section.remove('fade_out_ms');
    await sampleFile.writeAsString('replacement take');
    expect(await key(), isNot(before));

    final mp3 = SharedTrackRenderCache.fileFor(directory, before, 'Track');
    expect(await SharedTrackRenderCache.isReusable(mp3), isFalse);
    await mp3.create(recursive: true);
    expect(await SharedTrackRenderCache.isReusable(mp3), isFalse);
    await mp3.writeAsBytes([1, 2, 3]);
    expect(await SharedTrackRenderCache.isReusable(mp3), isTrue);
  });
}
