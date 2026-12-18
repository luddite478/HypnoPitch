#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$APP_DIR"

SAMPLES_DIR="${SAMPLES_DIR:-samples}"
MANIFEST_FILE="${SAMPLES_MANIFEST_FILE:-samples_manifest.json}"
MIGRATIONS_FILE="${SAMPLE_IDENTITY_MIGRATIONS_FILE:-sample_identity_migrations.json}"

python3 - "$SAMPLES_DIR" <<'PY'
from pathlib import Path
import sys

from sample_scanner import AUDIO_EXTENSIONS

root = Path(sys.argv[1])
audio = [
    path for path in root.rglob("*")
    if path.is_file() and path.suffix.lower() in AUDIO_EXTENSIONS
]
if not audio:
    sys.exit(f"No built-in audio found in {root}")
for path in audio:
    if path.suffix != ".flac":
        sys.exit(f"Built-in samples must use .flac: {path}")
PY

echo "📂 Scanning built-in samples → ${MANIFEST_FILE}..."
SAMPLE_SCANNER_ARGS=(--samples-dir "$SAMPLES_DIR" --output-file "$MANIFEST_FILE")
if [[ -f "$MIGRATIONS_FILE" ]]; then
  SAMPLE_SCANNER_ARGS+=(--identity-migrations "$MIGRATIONS_FILE")
fi
if [[ "${SAMPLE_SCANNER_ALLOW_REVISED_AUDIO:-}" == "1" || "${SAMPLE_SCANNER_ALLOW_REVISED_AUDIO:-}" == "true" ]]; then
  SAMPLE_SCANNER_ARGS+=(--allow-revised-builtin-audio)
fi
python3 sample_scanner.py "${SAMPLE_SCANNER_ARGS[@]}"

echo "📦 Updating Flutter asset list for built-in samples..."
if ! command -v yq >/dev/null 2>&1; then
  echo "Missing required command: yq" >&2
  exit 1
fi

export BUILTIN_ASSET_ROOT="${SAMPLES_DIR%/}/"
export BUILTIN_ASSET_DIRS
BUILTIN_ASSET_DIRS=$(find "${SAMPLES_DIR%/}" -type d | LC_ALL=C sort | sed 's|$|/|')
export BUILTIN_MANIFEST_ASSET="$MANIFEST_FILE"
if [[ "$(yq '.flutter.assets[] | select(split(strenv(BUILTIN_ASSET_ROOT)) | .[0] == "")' pubspec.yaml)" != "$BUILTIN_ASSET_DIRS" ]] ||
   ! yq -e '.flutter.assets[] | select(. == strenv(BUILTIN_MANIFEST_ASSET))' pubspec.yaml >/dev/null; then
  yq -i '.flutter.assets = (
    strenv(BUILTIN_ASSET_DIRS) | split("\n")
  ) + (
    .flutter.assets | map(select(split(strenv(BUILTIN_ASSET_ROOT)) | .[0] != "")) |
    map(select(. != strenv(BUILTIN_MANIFEST_ASSET)))
  ) + [strenv(BUILTIN_MANIFEST_ASSET)]' pubspec.yaml
fi

echo "✅ Built-in sample manifest and assets are prepared."
