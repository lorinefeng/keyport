#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD/.build"
out="$root/checks/MacOS"
mkdir -p "$out"
ln -sfn "$root/KeyPort.app/Contents/Resources" "$root/checks/Resources"
cd poc/native
swiftc -swift-version 5 -import-objc-header Bridge.h "$root/network.o" -lcurl -lsqlite3 Wire.swift Resources.swift Store.swift Video.swift Engine.swift Grants.swift ../tests/Boundary.swift -o "$out/boundary"
cp "$out/boundary" "$out/other-identity"
codesign -f -s - -i org.keyport.test.boundary "$out/boundary"
codesign -f -s - -i org.keyport.test.other "$out/other-identity"
"$out/boundary" "$PWD/../tests/fixtures/controlled.mp4"
python3 ../tests/private_api.py
