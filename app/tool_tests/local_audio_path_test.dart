import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:hypnopitch/utils/local_audio_path.dart';

class _Paths extends PathProviderPlatform {
  final String documents;
  _Paths(this.documents);
  @override
  Future<String?> getApplicationDocumentsPath() async => documents;
}

void main() {
  late Directory documents;
  late PathProviderPlatform original;
  setUp(() {
    documents = Directory.systemTemp.createTempSync('mic-relocated-documents-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(documents.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = original;
    await documents.delete(recursive: true);
  });
  Future<File> asset(String relative) async {
    final file = File(p.join(documents.path, relative));
    await file.parent.create(recursive: true);
    return file.writeAsBytes([1, 2, 3]);
  }

  const stale =
      '/var/mobile/Containers/Data/Application/old-container/Documents';

  test('mic WAV at Documents root survives an iOS container change', () async {
    final file = await asset('Mic_take.wav');
    expect(await LocalAudioPath.resolve('$stale/Mic_take.wav'), file.path);
    expect(await LocalAudioPath.resolve('Mic_take.wav'), file.path);
  });
  test('continuous mic source relocates along with playback audio', () async {
    final file = await asset('Mic_take.wav.source.wav');
    expect(await LocalAudioPath.resolve('$stale/Mic_take.wav.source.wav'),
        file.path);
  });
  test('exact relative location wins over a same-name root file', () async {
    await asset('take.wav');
    final nested = await asset('Microphone/processed/take.wav');
    expect(await LocalAudioPath.resolve('$stale/Microphone/processed/take.wav'),
        nested.path);
  });
  test('file URLs and relative paths retain recording subdirectories',
      () async {
    final file = await asset('recordings/a take.wav');
    expect(
        await LocalAudioPath.resolve(
            Uri.file('$stale/recordings/a take.wav').toString()),
        file.path);
    expect(await LocalAudioPath.resolve('recordings/a take.wav'), file.path);
  });
  test(
      'existing absolute paths and legacy library basename fallback still work',
      () async {
    final file = await asset('library_samples/custom/folder/old.wav');
    expect(await LocalAudioPath.resolve(file.path), file.path);
    expect(await LocalAudioPath.resolve('/obsolete/old.wav'), file.path);
  });
  test('a genuinely missing file stays missing', () async {
    expect(await LocalAudioPath.resolve('$stale/missing.wav'), isNull);
  });
}
