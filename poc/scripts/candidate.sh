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
python3 poc/scripts/compatibility.py "$staging/check/KeyPort.app"
for binary in "$staging/check/KeyPort.app/Contents/MacOS/"*; do
  if [ "$(lipo -archs "$binary")" != arm64 ]; then
    printf '架构不符合 Apple Silicon 候选包要求：%s\n' "$(basename "$binary")" >&2
    exit 1
  fi
  if ! otool -L "$binary" | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System\/Library)\// && $1 != "@rpath/Sparkle.framework/Versions/B/Sparkle" { bad=1 } END { exit bad }'; then
    printf '候选包二进制依赖了外部运行库：%s\n' "$(basename "$binary")" >&2
    exit 1
  fi
done

python3 poc/scripts/sbom.py "$app" > "$staging/SBOM.json"
(
  cd "$staging"
  shasum -a 256 "$archive" SBOM.json > SHA256SUMS.txt
)
mv -f "$staging/$archive" "$staging/SBOM.json" "$staging/SHA256SUMS.txt" "$out"
printf '%s\n' "$out/$archive"
