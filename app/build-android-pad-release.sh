#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

PACK_ASSETS_DIR="android/samples_pack/src/main/assets"
PACK_SAMPLES_DIR="$PACK_ASSETS_DIR/samples"
SOURCE_SAMPLES_DIR="samples"
PUBSPEC_FILE="pubspec.yaml"
PUBSPEC_BACKUP=".pubspec.yaml.pad.backup"
PAD_BUILD_LOCK=".android-pad-build.lock"
AAB_PATH="build/app/outputs/bundle/prodRelease/app-prod-release.aab"

if [[ ! -d "$SOURCE_SAMPLES_DIR" ]]; then
  echo "Missing source samples directory: $SOURCE_SAMPLES_DIR" >&2
  exit 1
fi

if ! mkdir "$PAD_BUILD_LOCK"; then
  echo "Another PAD build is using this checkout: $PAD_BUILD_LOCK" >&2
  exit 1
fi

cleanup() {
  if [[ -f "$PUBSPEC_BACKUP" ]]; then
    mv "$PUBSPEC_BACKUP" "$PUBSPEC_FILE"
    flutter pub get >/dev/null || true
  fi
  rmdir "$PAD_BUILD_LOCK"
}
trap cleanup EXIT

bash scripts/prepare_samples.sh

echo "Syncing built-in samples into Android asset pack..."
mkdir -p "$PACK_SAMPLES_DIR"
rsync -a --prune-empty-dirs --delete --delete-excluded \
  --include='*/' --include='*.flac' --exclude='*' \
  "$SOURCE_SAMPLES_DIR/" "$PACK_SAMPLES_DIR/"

echo "Preparing temporary Android release pubspec (without bundled samples/)..."
cp "$PUBSPEC_FILE" "$PUBSPEC_BACKUP"
python3 - <<'PY'
from pathlib import Path

path = Path("pubspec.yaml")
lines = path.read_text(encoding="utf-8").splitlines(True)
result = []
for line in lines:
    stripped = line.strip()
    # Keep everything except flutter asset declarations that bundle samples/.
    if stripped.startswith("- samples/"):
        continue
    result.append(line)
path.write_text("".join(result), encoding="utf-8")
PY

# Force a clean Android/Flutter asset build. Incremental outputs can leave
# stale samples/ files under base/flutter_assets even after pubspec removes
# them, which makes the Play base module exceed the 200 MB compressed limit.
flutter clean
flutter pub get

# Also strip any remaining incremental Flutter build cache for this pubspec.
rm -rf .dart_tool/flutter_build

echo "Building Android AAB with PAD (flavor=prod, release)..."
flutter build appbundle --flavor prod --release --no-pub

python3 - "$AAB_PATH" <<'PY'
from collections import Counter
import json
from pathlib import Path
import sys
from zipfile import ZipFile

manifest = json.loads(Path("samples_manifest.json").read_text())
expected = Counter("samples_pack/assets/" + entry["path"]
                   for entry in manifest["samples"].values())
with ZipFile(sys.argv[1]) as bundle:
    packaged = Counter(
        entry.filename for entry in bundle.infolist()
        if "/samples/" in entry.filename and not entry.is_dir()
    )
if packaged != expected:
    sys.exit(
        f"Android sample bundle mismatch: {sum((expected - packaged).values())} missing, "
        f"{sum((packaged - expected).values())} extra. Check the PAD and base module assets."
    )
PY

echo "Build complete:"
echo "  $AAB_PATH"
