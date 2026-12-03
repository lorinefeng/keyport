#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

app="$PWD/.build/KeyPort.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")
expected_key=$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$app/Contents/Info.plist")
sparkle=$(bash poc/scripts/sparkle.sh)
account=org.keyport.release
test "$("$sparkle/bin/generate_keys" --account "$account" -p)" = "$expected_key"

output="$PWD/.build/release/v$version"
mkdir -p "$output"
staging=$(mktemp -d "$output/.stage.XXXXXX")
trap 'rm -rf "$staging"' EXIT
archive="KeyPort-$version-macOS-arm64.zip"
dmg="KeyPort-$version-macOS-arm64-development.dmg"
prefix="https://github.com/lorinefeng/keyport/releases/download/v$version/"
candidate="$PWD/.build/candidate"
image="$PWD/.build/disk-image/development"
if [ ! -f "$candidate/$archive" ] || [ ! -f "$image/$dmg" ]; then
  printf '%s\n' '请先生成候选 ZIP 和 DMG。发布暂存直接沿用候选包。' >&2
  exit 1
fi
cp "$candidate/$archive" "$candidate/SBOM.json" "$image/$dmg" "$staging/"
cat "$candidate/SHA256SUMS.txt" "$image/SHA256SUMS.txt" > "$staging/SHA256SUMS.txt"
(
  cd "$staging"
  shasum -a 256 -c SHA256SUMS.txt
)
python3 poc/scripts/disk_image.py --verify-image "$staging/$dmg" --archive "$staging/$archive" > "$staging/package-verification.json"
mkdir "$staging/feed"
ln "$staging/$archive" "$staging/feed/$archive"
"$sparkle/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$prefix" --link "https://github.com/lorinefeng/keyport/releases" "$staging/feed"
mv "$staging/feed/appcast.xml" "$staging/appcast.xml"
python3 - "$staging" "$prefix" "$archive" "$build" "$(cat poc/release/minimum-macos.txt)" <<'PY'
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

folder, prefix, archive, build, minimum = sys.argv[1:]
folder = Path(folder)
assert str(json.loads((folder / "package-verification.json").read_text())["build"]) == build, "候选包构建号与当前应用不一致"
appcast = (folder / "appcast.xml").read_text()
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
channel = ET.fromstring(appcast).find("channel")
assert channel is not None
item, = channel.findall("item")
assert item.findtext("sparkle:version", namespaces=ns) == build
assert item.findtext("sparkle:minimumSystemVersion", namespaces=ns) == minimum
enclosure = item.find("enclosure")
assert enclosure is not None and enclosure.attrib["url"] == prefix + archive
assert int(enclosure.attrib["length"]) == (folder / archive).stat().st_size
assert enclosure.attrib.get("{" + ns["sparkle"] + "}edSignature")
assert re.search(r"<!--[^>]*(?i:edSignature|signature)[^>]*-->",appcast), "更新清单缺少签名"
PY
(
  cd "$staging"
  shasum -a 256 "$archive" "$dmg" appcast.xml SBOM.json > SHA256SUMS.txt
)
mv -f "$staging/$archive" "$staging/$dmg" "$staging/appcast.xml" "$staging/SBOM.json" "$staging/SHA256SUMS.txt" "$output/"
printf '%s\n' "$output"
