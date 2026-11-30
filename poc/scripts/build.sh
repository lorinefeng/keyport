#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=13.0
cd "$(dirname "$0")/../.."
root="$PWD"
signing_identity="${KEYPORT_SIGN_IDENTITY:--}"
signing_options=(--force --sign "$signing_identity" --options runtime)
if [ "${KEYPORT_SIGN_TIMESTAMP:-0}" = 1 ]; then
  signing_options+=(--timestamp)
fi
npm ci --prefix integrations/registry --ignore-scripts --no-audit --no-fund
node integrations/registry/generate.mjs --check
cargo build --manifest-path integrations/onecli/Cargo.toml --locked --release --target-dir "$root/.build/onecli-core"
cargo build --manifest-path integrations/mcp/Cargo.toml --locked --release --target-dir "$root/.build/mcp-adapters"
output="$PWD/.build/KeyPort.app"
staging=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/KeyPort.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$bin" "$resources/examples" "$agents"
cp "$root/.build/mcp-adapters/release/keyport-config" "$bin/"
sparkle_link=()
if [ "${KEYPORT_SKIP_SPARKLE:-0}" != 1 ]; then
  sparkle=$(bash poc/scripts/sparkle.sh)
  frameworks="$app/Contents/Frameworks"
  mkdir -p "$frameworks" "$resources/ThirdParty/Sparkle"
  ditto "$sparkle/Sparkle.framework" "$frameworks/Sparkle.framework"
  cp "$sparkle/LICENSE" "$resources/ThirdParty/Sparkle/"
  sparkle_link=(-F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
python3 - "$app" <<'PY'
import base64,os,pathlib,plistlib,re,sys
app=pathlib.Path(sys.argv[1])
label="org.keyport.poc.gateway"
build=os.environ.get("KEYPORT_BUILD","12")
version=os.environ.get("KEYPORT_VERSION","0.2.0")
assert re.fullmatch(r"[1-9][0-9]*",build) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+",version)
info=dict(CFBundleIdentifier="org.keyport.poc.desktop",CFBundleExecutable="KeyPort",CFBundleName="KeyPort",CFBundleDisplayName="KeyPort",CFBundleIconFile="AppIcon",CFBundlePackageType="APPL",CFBundleVersion=build,CFBundleShortVersionString=version,LSMinimumSystemVersion="13.0",NSHighResolutionCapable=True)
info["CFBundleURLTypes"] = [dict(CFBundleURLName="org.keyport.resource",CFBundleTypeRole="Viewer",CFBundleURLSchemes=["keyport"])]
update_key = pathlib.Path(os.environ.get("KEYPORT_UPDATE_PUBLIC_KEY_FILE","poc/release/update-public-key.txt"))
if update_key.is_file() and os.environ.get("KEYPORT_SKIP_SPARKLE") != "1":
    public_key=update_key.read_text().strip()
    assert len(base64.b64decode(public_key,validate=True)) == 32
    feed="https://github.com/lorinefeng/keyport/releases/latest/download/appcast.xml"
    if os.environ.get("KEYPORT_UPDATE_TEST") == "1":
        feed=os.environ["KEYPORT_UPDATE_TEST_FEED"]
        assert re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/appcast\.xml",feed)
        info["NSAppTransportSecurity"]={"NSAllowsLocalNetworking":True}
        info["CFBundleIdentifier"]="org.keyport.update-trial"
        info["CFBundleURLTypes"]=[]
    info.update(SUFeedURL=feed,SUPublicEDKey=public_key,SUEnableAutomaticChecks=True,
                SUAllowsAutomaticUpdates=False,SUVerifyUpdateBeforeExtraction=True,SURequireSignedFeed=True)
(app/"Contents/Info.plist").write_bytes(plistlib.dumps(info))
agent=dict(Label=label,BundleProgram="Contents/MacOS/keyportd",MachServices={label+".public":True,label+".admin":True},RunAtLoad=True,KeepAlive=True,ProcessType="Background")
(app/("Contents/Library/LaunchAgents/"+label+".plist")).write_bytes(plistlib.dumps(agent))
PY
cd poc/native
clang -O2 -c Network.c -o ../../.build/network.o
common=(-swift-version 5 -O -import-objc-header Bridge.h ../../.build/network.o "$root/.build/onecli-core/release/libkeyport_onecli.a" -lsqlite3 -lcurl)
swiftc "${common[@]}" Wire.swift Catalog.swift Resources.swift Streaming.swift Store.swift Video.swift Engine.swift Grants.swift GatewayDispatch.swift Daemon.swift -o "$bin/keyportd"
swiftc -swift-version 5 -O Wire.swift CLI.swift -o "$bin/keyport-cli"
swiftc "${common[@]}" "${sparkle_link[@]}" Wire.swift Catalog.swift Resources.swift Release.swift Desktop.swift -o "$bin/KeyPort"
cd ../..
cp poc/registry/*.json poc/registry/LICENSE-CC-Switch poc/skills/keyport/SKILL.md poc/examples/fixture-server.mjs "$resources/"
cp poc/examples/*.mjs "$resources/examples/"
integrations/agent/package.sh "$resources" "$bin"
cp integrations/registry/catalog.generated.json "$resources/ProviderRegistry.json"
mkdir -p "$resources/ProviderIcons" "$resources/ThirdParty/CC-Switch"
node integrations/registry/render-icons.mjs "$resources/ProviderIcons"
cp integrations/registry/cc-switch/LICENSE "$resources/ThirdParty/CC-Switch/LICENSE"
mkdir -p "$resources/Actions" "$resources/ThirdParty/Lucide"
cp poc/assets/actions/*.svg "$resources/Actions/"
cp poc/assets/actions/LICENSE-lucide "$resources/ThirdParty/Lucide/LICENSE"
cp upstreams.lock.json "$resources/ThirdParty/"
mkdir -p "$resources/ThirdParty/OneCLI"
cp integrations/onecli/{LICENSE,NOTICE} "$resources/ThirdParty/OneCLI/"
python3 poc/scripts/cargo_notices.py "$resources/ThirdParty/Rust"
swift poc/scripts/prepare_logo.swift poc/assets/brand "$resources" "$PWD/.build/KeyPort.iconset"
iconutil -c icns "$PWD/.build/KeyPort.iconset" -o "$resources/AppIcon.icns"
codesign "${signing_options[@]}" "$bin/keyportd" "$bin/keyport-cli" "$bin/keyport-config"
if [ -d "$app/Contents/Frameworks/Sparkle.framework" ]; then
  framework="$app/Contents/Frameworks/Sparkle.framework"
  sparkle_version="$framework/Versions/Current"
  codesign "${signing_options[@]}" "$sparkle_version/Autoupdate" "$sparkle_version/Updater.app"
  for service in "$sparkle_version"/XPCServices/*.xpc; do
    codesign "${signing_options[@]}" "$service"
  done
  codesign "${signing_options[@]}" "$framework"
fi
codesign "${signing_options[@]}" "$app"
codesign --verify --deep --strict "$app"
if [ -d "$output" ]; then mv "$output" "$staging/previous.app"; fi
if ! mv "$app" "$output"; then
  if [ -d "$staging/previous.app" ]; then mv "$staging/previous.app" "$output"; fi
  exit 1
fi
mkdir -p .build/bin
ln -sfn "$output/Contents/MacOS/keyport-cli" .build/bin/keyport
echo "$output"
