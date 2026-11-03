#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$APP_DIR"

SAMPLES_DIR="${SAMPLES_DIR:-samples}"
MANIFEST_FILE="${SAMPLES_MANIFEST_FILE:-samples_manifest.json}"
MIGRATIONS_FILE="${SAMPLE_IDENTITY_MIGRATIONS_FILE:-sample_identity_migrations.json}"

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

ASSET_DIRS=$(find "$SAMPLES_DIR/" -type d | sort)
TEMP_ASSETS=$(mktemp)
echo "$ASSET_DIRS" > "$TEMP_ASSETS"
cleanup() {
  rm -f "$TEMP_ASSETS"
}
trap cleanup EXIT

yq eval '.flutter.assets = []' -i pubspec.yaml

while IFS= read -r asset_dir; do
  if [[ -n "$asset_dir" && "$asset_dir" != "$SAMPLES_DIR/" ]]; then
    normalized_path=$(echo "$asset_dir" | sed 's|//|/|g')
    yq eval ".flutter.assets += [\"$normalized_path/\"]" -i pubspec.yaml
  fi
done < "$TEMP_ASSETS"

yq eval '.flutter.assets += [".env"]' -i pubspec.yaml
yq eval '.flutter.assets += ["icons/"]' -i pubspec.yaml
yq eval ".flutter.assets += [\"$MANIFEST_FILE\"]" -i pubspec.yaml

echo "✅ Built-in sample manifest and assets are prepared."
