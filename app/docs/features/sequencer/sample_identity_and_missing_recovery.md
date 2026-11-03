# Sample identity and missing-sample recovery

This is the short operational guide. The full reference is
[pattern_export_import_and_sample_identity.md](./pattern_export_import_and_sample_identity.md).

## Identity model

- Built-in samples live under `app/samples/` and resolve through `app/samples_manifest.json`.
- Custom/imported samples use `custom:<sha256>` and resolve through the user library index.
- Paths are metadata/hints. The manifest is the compatibility contract.
- Old projects may contain `builtin.*`, hash aliases, legacy path hints, or temp-style ids like `sample_17_Hat_02_SP.wav`; the resolver supports all of these when they uniquely map to a current sample.

## Common changes

### Add new built-in samples

1. Add audio files under `app/samples/`.
2. Run `./run-ios.sh ...` locally or `./deploy_stores.sh` for release.
3. The shared prep step regenerates `samples_manifest.json` and updates `pubspec.yaml` assets.

### Rename or move folders/files only

No manual manifest edit should be needed.

- If audio bytes are unchanged, the scanner matches by hash and keeps compatibility.
- Both `run-ios.sh` and `deploy_stores.sh` run `scripts/prepare_samples.sh`, so local and release builds use the same scan path.

### Re-encode audio in place

Use the explicit flag so accidental audio changes still fail loudly:

```bash
SAMPLE_SCANNER_ALLOW_REVISED_AUDIO=1 ./run-ios.sh stage device "" ""
```

For release:

```bash
SAMPLE_SCANNER_ALLOW_REVISED_AUDIO=1 ./deploy_stores.sh
```

### Rename/move and re-encode at the same time

Add a folder migration rule first:

```json
{
  "folder_migrations": [
    {
      "old_prefix": "samples/Drums/Acoustic/Plates/",
      "new_prefix": "samples/Drums/Acoustic/Cymbals/"
    }
  ]
}
```

Then run with `SAMPLE_SCANNER_ALLOW_REVISED_AUDIO=1`. This lets the scanner derive old paths from new paths and keep old project ids reachable.

### Delete built-in samples

Treat this as a compatibility decision. Old projects may still reference the deleted id. Use `--allow-removed-id` only when the break is intentional.

## Missing Samples dialog

If a project opens with missing samples:

1. Check the missing id/name shown in the dialog.
2. Confirm the file exists in `app/samples/` or the custom library.
3. Run the relevant build script so the manifest and assets are refreshed.
4. If the change was rename + re-encode, add/update `sample_identity_migrations.json`.
5. If the sample is truly gone, use Locate file, Replace from library, or Skip.

## Build scripts

- `scripts/prepare_samples.sh`: shared sample prep used by local and release scripts.
- `run-ios.sh`: local iOS run/deploy; preserves app storage unless the exact extra arg `clear` is passed.
- `deploy_stores.sh`: production deploy; runs the same sample prep before Fastlane builds.

## Rule of thumb

Rename freely. Re-encode deliberately. For rename + re-encode, add a migration rule.
