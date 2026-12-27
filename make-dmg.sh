#!/bin/bash
# Production DMG script: build app -> staging (app + Applications
# symlink) -> UDZO compressed DMG. Called by release.command.

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

VERSION="$(grep -o 'let nexTermVersion = "[^"]*"' Sources/main.swift | cut -d'"' -f2)"
if [ -z "$VERSION" ]; then
  echo "Could not read version (Sources/main.swift)"
  exit 1
fi

bash "$SCRIPT_DIR/build-app.sh"

STAGE="$(mktemp -d)/NexTerm"
mkdir -p "$STAGE"
cp -R "NexTerm.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

# Stable filename so releases/latest/download/NexTerm-MacOS.dmg always works.
DMG="NexTerm-MacOS.dmg"
rm -f "$DMG"
hdiutil create -volname "NexTerm" -srcfolder "$STAGE" \
  -ov -format UDZO "$DMG" >/dev/null

echo
echo "DMG ready: $DMG"
echo "SHA256:"
shasum -a 256 "$DMG"

# Signed update manifest: signed with the release key in Keychain.
# Fails if the key is missing — the updater rejects unsigned
# releases, so this step cannot be skipped.
echo
echo "Signing update manifest…"
if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: swift not found. Install Xcode Command Line Tools:"
  echo "  xcode-select --install"
  exit 1
fi
if ! swift Scripts/sign-manifest.swift "$DMG" "$VERSION"; then
  echo
  echo "ERROR: Manifest signing failed."
  echo "If you have no release key yet, double-click"
  echo "make-release-key.command to create one, then run this again."
  echo "The DMG was built, but without a signed manifest"
  echo "the app's Check for Updates will reject it."
  exit 1
fi

echo
echo "==============================================="
echo " Upload these 3 files to GitHub release v$VERSION:"
echo "   1. $DMG"
echo "   2. update-manifest.json"
echo "   3. update-manifest.json.sig"
echo "==============================================="
