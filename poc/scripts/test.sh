#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD/.build"
cargo test --manifest-path integrations/onecli/Cargo.toml --locked --target-dir "$root/onecli-core"
cargo test --manifest-path integrations/mcp/Cargo.toml --locked --target-dir "$root/mcp-adapters"
out="$root/checks/MacOS"
mkdir -p "$out"
ln -sfn "$root/KeyPort.app/Contents/Resources" "$root/checks/Resources"
cd poc/native
export KEYPORT_TEST_PRESET_FIXTURES="$PWD/../registry"
swiftc -swift-version 5 -D KEYPORT_BOUNDARY_TEST -import-objc-header Bridge.h "$root/network.o" "$root/onecli-core/release/libkeyport_onecli.a" -lcurl -lsqlite3 Wire.swift Catalog.swift Resources.swift Manifest.swift ManifestHTTP.swift MediaTransfer.swift EmbeddedMedia.swift Provisioning.swift ResourceTransfer.swift CallReceipts.swift Projects.swift Usage.swift Streaming.swift Store.swift Video.swift Engine.swift Grants.swift GatewayDispatch.swift ../tests/Boundary.swift ../tests/ProvisioningBoundary.swift ../tests/GenerationBoundary.swift -o "$out/boundary"
cp "$out/boundary" "$out/other-identity"
codesign -f -s - -i org.keyport.test.boundary "$out/boundary"
codesign -f -s - -i org.keyport.test.other "$out/other-identity"
"$out/boundary" "$PWD/../tests/fixtures/controlled.mp4"
"$out/boundary" --catalog
"$out/boundary" --legacy-access
"$out/boundary" --keychain-recovery
"$out/boundary" --resource-editor
"$out/boundary" --resource-workflow
"$out/boundary" --local-access
"$out/boundary" --token-usage
"$out/boundary" --gateway-registration
"$out/boundary" --queued-revocation
"$out/boundary" --resource-archive
"$out/boundary" --generation-properties
"$out/boundary" --multipart
"$out/boundary" --tailscale-egress
python3 ../tests/media_transfer.py "$out/boundary"
python3 ../tests/private_api.py
python3 ../tests/provisioning.py
python3 ../tests/manifest_models.py
python3 ../tests/localization.py
swiftc -swift-version 5 -parse-as-library KeyPortStrings.swift ../tests/LocalizationLookup.swift -o "$out/localization-lookup"
"$out/localization-lookup"
