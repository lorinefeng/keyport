#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=13.0
cd "$(dirname "$0")/../.."
root="$PWD"
cargo build --manifest-path integrations/onecli/Cargo.toml --locked --release --target-dir "$root/.build/onecli-core"
cargo build --manifest-path integrations/mcp/Cargo.toml --locked --release --target-dir "$root/.build/mcp-adapters"
app="$PWD/.build/KeyPort.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$bin" "$resources/examples" "$agents"
cp "$root/.build/mcp-adapters/release/keyport-config" "$bin/"
python3 - "$app" <<'PY'
import pathlib,plistlib,sys
app=pathlib.Path(sys.argv[1])
label="org.keyport.poc.gateway"
info=dict(CFBundleIdentifier="org.keyport.poc.desktop",CFBundleExecutable="KeyPort",CFBundleName="KeyPort",CFBundleIconFile="AppIcon",CFBundlePackageType="APPL",CFBundleVersion="6",CFBundleShortVersionString="0.1",LSMinimumSystemVersion="13.0",NSHighResolutionCapable=True)
(app/"Contents/Info.plist").write_bytes(plistlib.dumps(info))
agent=dict(Label=label,BundleProgram="Contents/MacOS/keyportd",MachServices={label+".public":True,label+".admin":True},RunAtLoad=True,KeepAlive=True,ProcessType="Background")
(app/("Contents/Library/LaunchAgents/"+label+".plist")).write_bytes(plistlib.dumps(agent))
PY
cd poc/native
clang -O2 -c Network.c -o ../../.build/network.o
common=(-swift-version 5 -O -import-objc-header Bridge.h ../../.build/network.o "$root/.build/onecli-core/release/libkeyport_onecli.a" -lsqlite3 -lcurl)
swiftc "${common[@]}" Wire.swift Catalog.swift Resources.swift Store.swift Video.swift Engine.swift Grants.swift Daemon.swift -o "$bin/keyportd"
swiftc -swift-version 5 -O Wire.swift CLI.swift -o "$bin/keyport-cli"
swiftc "${common[@]}" Wire.swift Catalog.swift Resources.swift Desktop.swift -o "$bin/KeyPort"
cd ../..
cp poc/registry/*.json poc/registry/LICENSE-CC-Switch poc/skills/keyport/SKILL.md poc/examples/fixture-server.mjs "$resources/"
cp poc/examples/*.mjs "$resources/examples/"
integrations/agent/package.sh "$resources" "$bin"
cp integrations/registry/catalog.generated.json "$resources/ProviderRegistry.json"
mkdir -p "$resources/ProviderIcons" "$resources/ThirdParty/CC-Switch"
python3 - "$resources/ProviderIcons" <<'PY'
from pathlib import Path
import re
import sys

for src in Path("integrations/registry/cc-switch/icons").glob("*.svg"):
    svg = src.read_text()
    # CoreSVG 需要绝对画布尺寸。源文件与哈希保留在 Registry 输入中。
    head, body = svg.split(">", 1)
    head = re.sub(r'(width|height)="1em"', r'\1="24"', head)
    head = re.sub(r' style="[^"]*"', "", head)
    (Path(sys.argv[1]) / src.name).write_text(head + ">" + body)
PY
cp integrations/registry/cc-switch/LICENSE "$resources/ThirdParty/CC-Switch/LICENSE"
mkdir -p "$resources/Actions" "$resources/ThirdParty/Lucide"
cp poc/assets/actions/*.svg "$resources/Actions/"
cp poc/assets/actions/LICENSE-lucide "$resources/ThirdParty/Lucide/LICENSE"
cp upstreams.lock.json "$resources/ThirdParty/"
mkdir -p "$resources/ThirdParty/OneCLI"
cp integrations/onecli/{LICENSE,NOTICE} "$resources/ThirdParty/OneCLI/"
swift poc/scripts/prepare_logo.swift poc/assets/logo.png "$resources" "$PWD/.build/KeyPort.iconset"
iconutil -c icns "$PWD/.build/KeyPort.iconset" -o "$resources/AppIcon.icns"
codesign --force --sign - --options runtime "$bin/keyportd" "$bin/keyport-cli" "$bin/keyport-config"
codesign --force --sign - --options runtime "$app"
codesign --verify --deep --strict "$app"
mkdir -p .build/bin
ln -sfn "$bin/keyport-cli" .build/bin/keyport
echo "$app"
