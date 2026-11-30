#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

version=2.10.1
expected=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
cache="$PWD/.build/sparkle-$version"
archive="$cache/verified.tar.xz"
mkdir -p "$cache"
valid() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | awk '{print $1}')" = "$expected" ]; }
if ! valid "$archive"; then
    download=$(mktemp "$cache/download.XXXXXX")
    trap 'rm -f "$download"' EXIT
    curl --fail --location --silent --show-error --retry 2 --connect-timeout 15 --max-time 240 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$download"
    valid "$download" || { echo "Sparkle 压缩包校验失败" >&2; exit 1; }
    mv "$download" "$archive"
fi
# 从固定哈希的归档中重新提取，防止复用未经校验的缓存框架。
staging=$(mktemp -d "$cache/dist.XXXXXX")
trap 'rm -rf "$staging"' EXIT
tar -xf "$archive" -C "$staging"
test -d "$staging/Sparkle.framework"
if [ -d "$cache/dist" ]; then
    mv "$cache/dist" "$staging/old"
fi
mv "$staging" "$cache/dist"
trap - EXIT
rm -rf "$cache/dist/old"
printf '%s\n' "$cache/dist"
