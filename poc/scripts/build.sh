#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=13.0
cd "$(dirname "$0")/../.."
app="$PWD/.build/KeyPort.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$bin" "$resources/examples" "$agents"
python3 - "$app" <<'PY'
import pathlib,plistlib,sys
app=pathlib.Path(sys.argv[1])
label="org.keyport.poc.gateway"
info=dict(CFBundleIdentifier="org.keyport.poc.desktop",CFBundleExecutable="KeyPort",CFBundleName="KeyPort",CFBundleIconFile="AppIcon",CFBundlePackageType="APPL",CFBundleVersion="5",CFBundleShortVersionString="0.1",LSMinimumSystemVersion="13.0",NSHighResolutionCapable=True)
(app/"Contents/Info.plist").write_bytes(plistlib.dumps(info))
agent=dict(Label=label,BundleProgram="Contents/MacOS/keyportd",MachServices={label+".public":True,label+".admin":True},RunAtLoad=True,KeepAlive=True,ProcessType="Background")
(app/("Contents/Library/LaunchAgents/"+label+".plist")).write_bytes(plistlib.dumps(agent))
PY
cd poc/native
clang -O2 -c Network.c -o ../../.build/network.o
common=(-swift-version 5 -O -import-objc-header Bridge.h ../../.build/network.o -lsqlite3 -lcurl)
swiftc "${common[@]}" Wire.swift Resources.swift Store.swift Video.swift Engine.swift Grants.swift Daemon.swift -o "$bin/keyportd"
swiftc -swift-version 5 -O Wire.swift CLI.swift -o "$bin/keyport-cli"
swiftc "${common[@]}" Wire.swift Resources.swift Desktop.swift -o "$bin/KeyPort"
cd ../..
cp poc/registry/*.json poc/registry/LICENSE-CC-Switch poc/skills/keyport/SKILL.md poc/examples/fixture-server.mjs "$resources/"
cp poc/examples/*.mjs "$resources/examples/"
integrations/agent/package.sh "$resources" "$bin"
swift poc/scripts/prepare_logo.swift poc/assets/logo.png "$resources" "$PWD/.build/KeyPort.iconset"
iconutil -c icns "$PWD/.build/KeyPort.iconset" -o "$resources/AppIcon.icns"
codesign --force --sign - --options runtime "$bin/keyportd" "$bin/keyport-cli"
codesign --force --sign - --options runtime "$app"
codesign --verify --deep --strict "$app"
mkdir -p .build/bin
ln -sfn "$bin/keyport-cli" .build/bin/keyport
echo "$app"
