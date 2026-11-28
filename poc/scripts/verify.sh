#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

npm ci --prefix integrations/registry --ignore-scripts --no-audit --no-fund
node integrations/registry/generate.mjs --check
node integrations/registry/generate.mjs
node integrations/registry/generate.mjs --check
poc/scripts/build.sh
poc/scripts/test.sh
python3 poc/tests/integration.py
python3 poc/tests/redirect.py

image=".build/KeyPort.app/Contents/Resources/AppIcon.icns"
/usr/bin/sips -g format "$image" | /usr/bin/grep -q 'format: icns'
codesign --verify --deep --strict ".build/KeyPort.app"
