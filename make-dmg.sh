#!/bin/bash
# Production DMG ထုတ်တဲ့ script: app build -> staging (app + Applications
# symlink) -> UDZO compressed DMG။ release.command က ခေါ်သုံးတယ်။

set -e
cd "$(dirname "$0")"

VERSION="$(grep -o 'let nexTermVersion = "[^"]*"' Sources/main.swift | cut -d'"' -f2)"
if [ -z "$VERSION" ]; then
  echo "Version ဖတ်မရဘူး (Sources/main.swift)"
  exit 1
fi

./build-app.sh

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
echo "DMG ပြီးပြီ: $DMG"
echo "SHA256:"
shasum -a 256 "$DMG"

# Signed update manifest: Keychain က release key နဲ့ sign လုပ်တယ်။
# Key မရှိရင် fail ပြတယ် — sign မလုပ်ရသေးတဲ့ release ကို
# updater က လက်မခံလို့ ဒီအဆင့် ကျော်လို့မရဘူး။
echo
echo "Update manifest sign လုပ်နေတယ်…"
if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: swift မတွေ့ဘူး။ Xcode Command Line Tools install လုပ်ပါ:"
  echo "  xcode-select --install"
  exit 1
fi
if ! swift Scripts/sign-manifest.swift "$DMG" "$VERSION"; then
  echo
  echo "ERROR: Manifest sign လုပ်တာ fail သွားပြီ။"
  echo "Release key မရှိသေးရင် make-release-key.command ကို"
  echo "double-click လုပ်ပြီး key အရင်ဆောက်ပါ၊ ပြီးမှ ပြန် run ပါ။"
  echo "DMG က ထုတ်ပြီးသားပေမယ့် signed manifest မပါရင်"
  echo "app ရဲ့ Check for Updates က လက်ခံမှာ မဟုတ်ဘူး။"
  exit 1
fi

echo
echo "==============================================="
echo " GitHub release v$VERSION မှာ ဒီ ၃ ဖိုင် တင်ပါ:"
echo "   1. $DMG"
echo "   2. update-manifest.json"
echo "   3. update-manifest.json.sig"
echo "==============================================="
