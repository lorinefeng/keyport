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
bash poc/scripts/candidate.sh
python3 poc/scripts/disk_image.py

output="$PWD/.build/release/v$version"
mkdir -p "$output"
staging=$(mktemp -d "$output/.stage.XXXXXX")
trap 'rm -rf "$staging"' EXIT
archive="KeyPort-$version-macOS-arm64.zip"
dmg="KeyPort-$version-macOS-arm64-development.dmg"
prefix="https://github.com/lorinefeng/keyport/releases/download/v$version/"
cp ".build/candidate/$archive" "$staging/"
"$sparkle/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$prefix" --link "https://github.com/lorinefeng/keyport/releases" "$staging"
python3 - "$staging" "$prefix" "$archive" "$build" <<'PY'
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

folder, prefix, archive, build = sys.argv[1:]
folder = Path(folder)
appcast = (folder / "appcast.xml").read_text()
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
channel = ET.fromstring(appcast).find("channel")
assert channel is not None
item, = channel.findall("item")
assert item.findtext("sparkle:version", namespaces=ns) == build
enclosure = item.find("enclosure")
assert enclosure is not None and enclosure.attrib["url"] == prefix + archive
assert int(enclosure.attrib["length"]) == (folder / archive).stat().st_size
assert enclosure.attrib.get("{" + ns["sparkle"] + "}edSignature")
assert re.search(r"<!--[^>]*(?i:edSignature|signature)[^>]*-->",appcast), "更新清单缺少签名"
PY
cp ".build/disk-image/development/$dmg" ".build/candidate/SBOM.json" "$staging/"
(
  cd "$staging"
  shasum -a 256 "$archive" "$dmg" appcast.xml SBOM.json > SHA256SUMS.txt
)
mv -f "$staging/$archive" "$staging/$dmg" "$staging/appcast.xml" "$staging/SBOM.json" "$staging/SHA256SUMS.txt" "$output/"
printf '%s\n' "$output"
