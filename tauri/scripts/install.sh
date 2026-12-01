#!/bin/bash
# Builds a signed SnelWachtwoord Proef and installs it as an update on the same path.
# Every build is signed with the same Apple Development identity, so macOS keeps recognizing the
# app's Accessibility grant and its Keychain item across updates.
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="/Applications/SnelWachtwoord Proef.app"
BUILD_NUMBER="$(date +%Y%m%d%H%M%S)"

pnpm install --frozen-lockfile
pnpm tauri build --config "{\"bundle\":{\"macOS\":{\"bundleVersion\":\"$BUILD_NUMBER\"}}}"
BUILT="src-tauri/target/release/bundle/macos/SnelWachtwoord Proef.app"

codesign --verify --strict --deep "$BUILT"
osascript -e 'tell application id "nl.webwerf.snelwachtwoord.proef" to quit' 2>/dev/null || true
sleep 1
if [ -e "$TARGET" ]; then trash "$TARGET"; fi
ditto "$BUILT" "$TARGET"

codesign --verify --strict --deep "$TARGET"
echo "✅ Installed build $BUILD_NUMBER at $TARGET"
codesign -d -r- "$TARGET" 2>&1 | grep designated
