#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET
MACOSX_DEPLOYMENT_TARGET=$(cat poc/release/minimum-macos.txt)
swift_target="arm64-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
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
sparkle=$(bash poc/scripts/sparkle.sh)
frameworks="$app/Contents/Frameworks"
mkdir -p "$frameworks" "$resources/ThirdParty/Sparkle"
ditto "$sparkle/Sparkle.framework" "$frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$resources/ThirdParty/Sparkle/"
sparkle_link=(-F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
python3 - "$app" "${KEYPORT_STABLE_VAULT:-0}" <<'PY'
import base64,os,pathlib,plistlib,re,sys
app=pathlib.Path(sys.argv[1])
label="org.keyport.poc.gateway"
build=os.environ.get("KEYPORT_BUILD","46")
version=os.environ.get("KEYPORT_VERSION","0.6.3")
assert re.fullmatch(r"[1-9][0-9]*",build) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+",version)
info=dict(CFBundleIdentifier="org.keyport.poc.desktop",CFBundleExecutable="KeyPort",CFBundleName="KeyPort",CFBundleDisplayName="KeyPort",CFBundleIconFile="AppIcon",CFBundlePackageType="APPL",CFBundleVersion=build,CFBundleShortVersionString=version,LSMinimumSystemVersion=os.environ["MACOSX_DEPLOYMENT_TARGET"],NSHighResolutionCapable=True)
info["CFBundleURLTypes"] = [dict(CFBundleURLName="org.keyport.resource",CFBundleTypeRole="Viewer",CFBundleURLSchemes=["keyport"])]
public_key=pathlib.Path("poc/release/update-public-key.txt").read_text().strip()
assert len(base64.b64decode(public_key,validate=True)) == 32
feed="https://github.com/lorinefeng/keyport/releases/latest/download/appcast.xml"
info.update(SUFeedURL=feed,SUPublicEDKey=public_key,SUEnableAutomaticChecks=True,
            SUAllowsAutomaticUpdates=False,SUVerifyUpdateBeforeExtraction=True,SURequireSignedFeed=True)
if sys.argv[2] == "1":
    info["KeyPortStableVault"] = True
(app/"Contents/Info.plist").write_bytes(plistlib.dumps(info))
agent=dict(Label=label,BundleProgram="Contents/MacOS/keyportd",MachServices={label+".public":True,label+".admin":True},RunAtLoad=True,KeepAlive=True,ProcessType="Background")
(app/("Contents/Library/LaunchAgents/"+label+".plist")).write_bytes(plistlib.dumps(agent))
if sys.argv[2] == "1":
    agent.update(Label=label+".launcher",BundleProgram="Contents/MacOS/keyport-launcher")
    (app/("Contents/Library/LaunchAgents/"+agent["Label"]+".plist")).write_bytes(plistlib.dumps(agent))
PY
cd poc/native
clang -O2 -c Network.c -o ../../.build/network.o
common=(-target "$swift_target" -swift-version 5 -O -import-objc-header Bridge.h ../../.build/network.o "$root/.build/onecli-core/release/libkeyport_onecli.a" -lsqlite3 -lcurl)
vault_sources=()
if [ "${KEYPORT_STABLE_VAULT:-0}" = 1 ]; then
  public_key=$(cat "$root/poc/release/update-public-key.txt")
  test "$("$sparkle/bin/generate_keys" --account org.keyport.release -p)" = "$public_key"
  printf 'let stableVaultPublicKey = "%s"\n' "$public_key" > "$staging/StableVaultKey.swift"
  vault_sources=(-D KEYPORT_STABLE_VAULT VaultTransport.swift "$staging/StableVaultKey.swift")
  if [ -n "${KEYPORT_VAULT_BINARY:-}" ]; then
    cp "$KEYPORT_VAULT_BINARY" "$bin/keyport-vault"
  else
    swiftc -target "$swift_target" -swift-version 5 -O -whole-module-optimization -module-name KeyPortVault \
      -D KEYPORT_VAULT_HELPER \
      Wire.swift Store.swift VaultTransport.swift "$staging/StableVaultKey.swift" -o "$bin/keyport-vault"
    codesign --force --sign - --identifier org.keyport.vault.v1 --options runtime "$bin/keyport-vault"
  fi
  codesign --verify --strict "$bin/keyport-vault"
  if [ -f "$root/poc/release/vault-v1.sha256" ]; then
    test "$(shasum -a 256 "$bin/keyport-vault" | awk '{print $1}')" = "$(cat "$root/poc/release/vault-v1.sha256")" || {
      printf '%s\n' '钥匙串组件身份已变化。请通过 KEYPORT_VAULT_BINARY 提供原版组件。' >&2
      exit 1
    }
  fi
  if [ -n "${KEYPORT_LAUNCHER_BINARY:-}" ]; then
    cp "$KEYPORT_LAUNCHER_BINARY" "$bin/keyport-launcher"
  else
    swiftc -target "$swift_target" -swift-version 5 -O -whole-module-optimization -module-name KeyPortLauncher \
      Wire.swift VaultTransport.swift "$staging/StableVaultKey.swift" GatewayLauncher.swift -o "$bin/keyport-launcher"
    codesign --force --sign - --identifier org.keyport.gateway-launcher.v1 --options runtime "$bin/keyport-launcher"
  fi
  codesign --verify --strict "$bin/keyport-launcher"
  if [ -f "$root/poc/release/gateway-launcher-v1.sha256" ]; then
    test "$(shasum -a 256 "$bin/keyport-launcher" | awk '{print $1}')" = "$(cat "$root/poc/release/gateway-launcher-v1.sha256")" || {
      printf '%s\n' '后台启动组件身份已变化。请通过 KEYPORT_LAUNCHER_BINARY 提供原版组件。' >&2
      exit 1
    }
  fi
fi
swiftc "${common[@]}" ${vault_sources[@]+"${vault_sources[@]}"} Wire.swift Catalog.swift Resources.swift Manifest.swift ManifestHTTP.swift MediaTransfer.swift EmbeddedMedia.swift Provisioning.swift ResourceTransfer.swift CallReceipts.swift Projects.swift Usage.swift Streaming.swift Store.swift Video.swift Engine.swift Grants.swift GatewayDispatch.swift Daemon.swift -o "$bin/keyportd"
swiftc -target "$swift_target" -swift-version 5 -O ${vault_sources[@]+"${vault_sources[@]}"} Wire.swift CLI.swift -o "$bin/keyport-cli"
swiftc "${common[@]}" ${vault_sources[@]+"${vault_sources[@]}"} -D KEYPORT_DESKTOP_RECOVERY "${sparkle_link[@]}" Wire.swift Catalog.swift Resources.swift Manifest.swift Release.swift Desktop.swift ResourceBuilderGuide.swift ProvisioningPanel.swift UsageDashboard.swift GenerationDashboard.swift KeyPortDotSpinner.swift ProgressMotion.swift KeyPortStyle.swift KeyPortTheme.swift KeyPortShine.swift KeyPortStrings.swift \
  "$root"/poc/native/Pow/*.swift -o "$bin/KeyPort"
cd ../..
cp poc/skills/keyport/SKILL.md poc/examples/fixture-server.mjs "$resources/"
cp poc/examples/*.mjs "$resources/examples/"
integrations/agent/package.sh "$resources" "$bin"
cp integrations/registry/catalog.generated.json "$resources/ProviderRegistry.json"
mkdir -p "$resources/ProviderIcons" "$resources/ThirdParty/CC-Switch"
node integrations/registry/render-icons.mjs "$resources/ProviderIcons"
cp integrations/registry/cc-switch/LICENSE "$resources/ThirdParty/CC-Switch/LICENSE"
mkdir -p "$resources/Actions" "$resources/ThirdParty/Lucide"
cp poc/assets/actions/*.svg "$resources/Actions/"
cp poc/assets/actions/LICENSE-lucide "$resources/ThirdParty/Lucide/LICENSE"
mkdir -p "$resources/Fonts" "$resources/ThirdParty/InstrumentSerif" "$resources/ThirdParty/Doto"
cp poc/assets/fonts/*.ttf "$resources/Fonts/"
cp poc/assets/fonts/OFL-InstrumentSerif.txt "$resources/ThirdParty/InstrumentSerif/OFL.txt"
cp poc/assets/fonts/OFL-Doto.txt "$resources/ThirdParty/Doto/OFL.txt"
mkdir -p "$resources/ThirdParty/Pow"
cp poc/native/Pow/LICENSE "$resources/ThirdParty/Pow/LICENSE"
mkdir -p "$resources/ThirdParty/Uiverse"
sed -n '/^import SwiftUI/q; s|^// ||p; s|^//$||p' poc/native/KeyPortDotSpinner.swift > "$resources/ThirdParty/Uiverse/LICENSE"
cp upstreams.lock.json "$resources/ThirdParty/"
mkdir -p "$resources/ThirdParty/OneCLI"
cp integrations/onecli/{LICENSE,NOTICE} "$resources/ThirdParty/OneCLI/"
python3 poc/scripts/cargo_notices.py "$resources/ThirdParty/Rust"
swift poc/scripts/prepare_logo.swift poc/assets/brand "$resources" "$PWD/.build/KeyPort.iconset"
iconutil -c icns "$PWD/.build/KeyPort.iconset" -o "$resources/AppIcon.icns"
codesign "${signing_options[@]}" "$bin/keyportd" "$bin/keyport-cli" "$bin/keyport-config"
framework="$frameworks/Sparkle.framework"
sparkle_version="$framework/Versions/Current"
codesign "${signing_options[@]}" "$sparkle_version/Autoupdate" "$sparkle_version/Updater.app"
for service in "$sparkle_version"/XPCServices/*.xpc; do
  codesign "${signing_options[@]}" "$service"
done
codesign "${signing_options[@]}" "$framework"
desktop_signing_options=("${signing_options[@]}")
if [ "$signing_identity" = - ]; then
  desktop_signing_options+=(--entitlements "$root/poc/release/development-entitlements.plist")
fi
codesign "${desktop_signing_options[@]}" "$app"
if [ "${KEYPORT_STABLE_VAULT:-0}" = 1 ]; then
  python3 poc/scripts/authorize_vault.py "$app" "$sparkle/bin/sign_update" org.keyport.release
fi
codesign --verify --deep --strict "$app"
python3 poc/scripts/compatibility.py "$app"
if [ -d "$output" ]; then mv "$output" "$staging/previous.app"; fi
if ! mv "$app" "$output"; then
  if [ -d "$staging/previous.app" ]; then mv "$staging/previous.app" "$output"; fi
  exit 1
fi
mkdir -p .build/bin
ln -sfn "$output/Contents/MacOS/keyport-cli" .build/bin/keyport
echo "$output"
