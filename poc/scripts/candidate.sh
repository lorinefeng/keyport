#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

app="$PWD/.build/KeyPort.app"
out="$PWD/.build/candidate"
mkdir -p "$out"
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
archive="KeyPort-$version-macOS-arm64.zip"
staging=$(mktemp -d "$out/.stage.XXXXXX")
trap 'rm -rf "$staging"' EXIT
ditto -c -k --keepParent --sequesterRsrc "$app" "$staging/$archive"

size=$(stat -f '%z' "$staging/$archive")
test "$size" -le $((90 * 1024 * 1024))
ditto -x -k "$staging/$archive" "$staging/check"
codesign --verify --deep --strict "$staging/check/KeyPort.app"

python3 poc/scripts/sbom.py "$app" > "$staging/SBOM.json"
(
  cd "$staging"
  shasum -a 256 "$archive" SBOM.json > SHA256SUMS.txt
)
mv -f "$staging/$archive" "$staging/SBOM.json" "$staging/SHA256SUMS.txt" "$out"
printf '%s\n' "$out/$archive"
