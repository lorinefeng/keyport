#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

app="$PWD/.build/KeyPort.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")
expected_key=$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$app/Contents/Info.plist")
stable_vault=$(/usr/libexec/PlistBuddy -c 'Print KeyPortStableVault' "$app/Contents/Info.plist" 2>/dev/null || true)
if [ "$build" -gt 25 ] && [ "$stable_vault" != true ]; then
  if ! codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app/Contents/MacOS/keyportd" 2>/dev/null; then
    printf '%s\n' '开发预览的公开更新需使用 KEYPORT_STABLE_VAULT=1 构建，以保持钥匙串身份。' >&2
    exit 1
  fi
fi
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
python3 - "$staging" "$prefix" "$archive" "$build" "$(cat poc/release/minimum-macos.txt)" "$stable_vault" <<'PY'
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

folder, prefix, archive, build, minimum, stable_vault = sys.argv[1:]
folder = Path(folder)
verification = json.loads((folder / "package-verification.json").read_text())
assert str(verification["build"]) == build, "候选包构建号与当前应用不一致"
if stable_vault == "true":
    assert verification["runtimeFromCopiedApp"].get("stableVaultStarted"), "候选包的固定钥匙串组件未通过启动测试"
    if int(build) >= 30:
        runtime = verification["runtimeFromCopiedApp"]
        assert runtime.get("stableGatewayLauncherStarted"), "候选包的固定启动组件未通过测试"
        pinned_launcher = Path("poc/release/gateway-launcher-v1.sha256").read_text().strip()
        assert runtime["stableGatewayLauncherSHA256"] == pinned_launcher, "候选包的固定启动组件身份已变化"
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
