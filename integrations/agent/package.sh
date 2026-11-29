#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
resources=$1
bin=$2
version=24.22.3
case "$(uname -m)" in
  arm64) architecture=arm64
    checksum=ff6e17d4874b76d272212b908cc020d6e815fba5a6c7eaaa06add725840307fd ;;
  *) echo "当前开发包支持 Apple Silicon" >&2
    exit 1 ;;
esac
dist="node-v$version-darwin-$architecture"
cache="$root/.build/toolchains/node"
archive="$cache/$dist.tar.gz"
mkdir -p "$cache"
verified() {
  [ -f "$archive" ] && [ "$(shasum -a 256 "$archive" | awk '{print $1}')" = "$checksum" ]
}
if ! verified; then
  curl --fail --silent --show-error --location --retry 2 \
    "https://nodejs.org/dist/v$version/$dist.tar.gz" -o "$archive.part"
  mv "$archive.part" "$archive"
  verified
fi
if [ ! -x "$cache/$dist/bin/node" ] || [ ! -f "$cache/$dist/LICENSE" ]; then
  tar -xzf "$archive" -C "$cache" "$dist/bin/node" "$dist/LICENSE"
fi
support="$resources/AgentSupport"
mkdir -p "$support"
cp "$root"/integrations/agent/package{,-lock}.json "$root/integrations/agent/sync.mjs" "$support/"
cp "$cache/$dist/LICENSE" "$support/LICENSE-Node"
cp "$cache/$dist/bin/node" "$bin/keyport-node"
npm ci --prefix "$support" --omit=dev --ignore-scripts --no-audit --no-fund
cat > "$cache/jit.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.cs.allow-jit</key><true/></dict></plist>
PLIST
signing_options=(--force --sign "${KEYPORT_SIGN_IDENTITY:--}" --options runtime)
if [ "${KEYPORT_SIGN_TIMESTAMP:-0}" = 1 ]; then
  signing_options+=(--timestamp)
fi
codesign "${signing_options[@]}" --entitlements "$cache/jit.plist" "$bin/keyport-node"
"$bin/keyport-node" --version
