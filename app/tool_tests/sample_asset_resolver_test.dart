// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/services/sample_asset_resolver.dart';
import 'package:hypnopitch/services/sample_reference_resolver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loads migrated bundle bytes for a legacy WAV project reference',
      () async {
    dotenv.testLoad(fileInput: '');
    final assets = SampleAssetResolver.instance;
    final manifest = await assets.loadSamplesManifest();
    final sample = manifest.entries.firstWhere((e) {
      final paths = (e.value as Map)['legacy_paths'] as List?;
      return paths?.any((path) =>
              path is String && path.endsWith('.wav') && path.contains(' ')) ??
          false;
    });
    final entry = sample.value as Map;
    final legacyPath = (entry['legacy_paths'] as List).firstWhere(
      (path) => path is String && path.endsWith('.wav') && path.contains(' '),
    ) as String;
    final reference = await SampleReferenceResolver.instance.resolve(
      filePathHint:
          '/previous/install/flutter_assets/${Uri.encodeFull(legacyPath)}',
    );
    expect(reference.kind, SampleReferenceKind.builtIn);
    expect(reference.canonicalSampleId, sample.key);
    expect(reference.assetPath, entry['path']);
    final bytes = await assets.loadAudioBytes(reference.assetPath!);
    expect(bytes!.take(4), 'fLaC'.codeUnits);

    final byShippedWavHash = await SampleReferenceResolver.instance.resolve(
      sampleId: '52f8042ac22e',
    );
    expect(byShippedWavHash.kind, SampleReferenceKind.builtIn);
    expect(byShippedWavHash.assetPath, 'samples/Acoustic/Accordion 1 A0.flac');
  });

  group('SampleAssetResolver.buildBuiltInAliasMapFromManifest', () {
    test('resolves canonical ids, legacy ids, and hash aliases', () {
      final aliases = SampleAssetResolver.buildBuiltInAliasMapFromManifest({
        'builtin.drums.electronic.kick.original_name': {
          'path': 'samples/Drums/Electronic/Renamed/Kick New.wav',
          'asset_key': 'samples/Drums/Electronic/Renamed/Kick%20New.wav',
          'display_name': 'Kick New',
          'built_in': true,
          'sha256': 'a' * 64,
          'legacy_hash_12': 'abc123abc123',
          'aliases': [
            'abc123abc123',
            'builtin.drums.electronic.renamed.kick_new',
          ],
          'legacy_ids': [
            'builtin.drums.electronic.kick.classic_909',
          ],
        },
      });

      expect(
        aliases['builtin.drums.electronic.kick.original_name']?.canonicalId,
        'builtin.drums.electronic.kick.original_name',
      );
      expect(
        aliases['builtin.drums.electronic.kick.classic_909']?.assetPath,
        'samples/Drums/Electronic/Renamed/Kick New.wav',
      );
      expect(
        aliases['builtin.drums.electronic.kick.classic_909']?.assetKey,
        'samples/Drums/Electronic/Renamed/Kick%20New.wav',
      );
      expect(
        aliases['builtin.drums.electronic.kick.classic_909']?.displayName,
        'Kick New',
      );
      expect(
        aliases['builtin.drums.electronic.kick.classic_909']?.aliasSource,
        'legacy_ids[]',
      );
      expect(
        aliases['abc123abc123']?.canonicalId,
        'builtin.drums.electronic.kick.original_name',
      );
      expect(
        aliases['builtin.drums.electronic.renamed.kick_new']?.canonicalId,
        'builtin.drums.electronic.kick.original_name',
      );
    });

    test('resolves a legacy snapshot sample id after a simulated move', () {
      const legacySampleId = 'builtin.drums.electronic.kick.classic_909';

      final aliases = SampleAssetResolver.buildBuiltInAliasMapFromManifest({
        'builtin.drums.electronic.kick.original_name': {
          'path': 'samples/Drums/Electronic/Renamed/Kick New.wav',
          'asset_key': 'samples/Drums/Electronic/Renamed/Kick%20New.wav',
          'display_name': 'Kick New',
          'built_in': true,
          'sha256': 'b' * 64,
          'legacy_hash_12': 'def456def456',
          'aliases': [
            'builtin.drums.electronic.renamed.kick_new',
          ],
          'legacy_ids': [
            legacySampleId,
          ],
        },
      });

      final resolution = aliases[legacySampleId];
      expect(resolution, isNotNull);
      expect(
        resolution?.canonicalId,
        'builtin.drums.electronic.kick.original_name',
      );
      expect(
        resolution?.assetPath,
        'samples/Drums/Electronic/Renamed/Kick New.wav',
      );
      expect(
        resolution?.assetKey,
        'samples/Drums/Electronic/Renamed/Kick%20New.wav',
      );
      expect(resolution?.displayName, 'Kick New');
    });
  });

  group('SampleAssetResolver.buildBuiltInPathHintMapFromManifest', () {
    test('resolves current and legacy paths', () {
      final map = SampleAssetResolver.buildBuiltInPathHintMapFromManifest({
        'builtin.drums.acoustic.plates.hi_hat.hi_hat_14': {
          'path': 'samples/Drums/Acoustic/Cymbals/Hi Hat/Hi Hat 14.wav',
          'asset_key':
              'samples/Drums/Acoustic/Cymbals/Hi%20Hat/Hi%20Hat%2014.wav',
          'legacy_paths': [
            'samples/Drums/Acoustic/Plates/Hi Hat/Hi Hat 14.wav',
          ],
          'legacy_asset_keys': [
            'samples/Drums/Acoustic/Plates/Hi%20Hat/Hi%20Hat%2014.wav',
          ],
          'display_name': 'Hi Hat 14',
        },
      });

      expect(
        map['samples/Drums/Acoustic/Cymbals/Hi Hat/Hi Hat 14.wav']?.canonicalId,
        'builtin.drums.acoustic.plates.hi_hat.hi_hat_14',
      );
      expect(
        map['samples/Drums/Acoustic/Cymbals/Hi%20Hat/Hi%20Hat%2014.wav']
            ?.canonicalId,
        'builtin.drums.acoustic.plates.hi_hat.hi_hat_14',
      );
      expect(
        map['samples/Drums/Acoustic/Plates/Hi Hat/Hi Hat 14.wav']?.canonicalId,
        'builtin.drums.acoustic.plates.hi_hat.hi_hat_14',
      );
      expect(
        map['Hi Hat 14.wav']?.canonicalId,
        'builtin.drums.acoustic.plates.hi_hat.hi_hat_14',
      );
    });

    test('resolves legacy temp ids with sample prefix by unique basename', () {
      final map = SampleAssetResolver.buildBuiltInPathHintMapFromManifest({
        'builtin.drums.electronic.cymbals.hi_hat.17_hat_02_sp': {
          'path': 'samples/Drums/Electronic/Cymbals/Hi-Hat/17_Hat_02_SP.wav',
          'asset_key':
              'samples/Drums/Electronic/Cymbals/Hi-Hat/17_Hat_02_SP.wav',
        },
      });

      expect(
        map['sample_17_Hat_02_SP.wav']?.canonicalId,
        'builtin.drums.electronic.cymbals.hi_hat.17_hat_02_sp',
      );
    });

    test('ignores basename hints when ambiguous', () {
      final map = SampleAssetResolver.buildBuiltInPathHintMapFromManifest({
        'builtin.one.kick': {
          'path': 'samples/One/Kick.wav',
        },
        'builtin.two.kick': {
          'path': 'samples/Two/Kick.wav',
        },
      });

      expect(map['samples/One/Kick.wav']?.canonicalId, 'builtin.one.kick');
      expect(map['samples/Two/Kick.wav']?.canonicalId, 'builtin.two.kick');
      expect(map['Kick.wav'], isNull);
    });
  });
}
