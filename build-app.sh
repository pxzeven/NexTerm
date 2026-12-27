#!/bin/bash
# NexTerm.app ကို compile လုပ်ပေးတဲ့ script (build.command က ခေါ်သုံးတယ်)။

set -e
cd "$(dirname "$0")"

APP="NexTerm.app"
BIN="$APP/Contents/MacOS/NexTerm"

# Version ကို Sources/main.swift က nexTermVersion တစ်ခုတည်းကနေ ဖတ်တယ်
# (make-dmg.sh လည်း ဒီနည်းပဲ) — version နှစ်နေရာ ကွဲမနေအောင်။
# Build number က ဒီနေရာတစ်ခုတည်းမှာပဲ ထားတယ်။
BUILD="27"
VERSION="$(grep -o 'let nexTermVersion = "[^"]*"' Sources/main.swift | cut -d'"' -f2)"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *)
    echo "ERROR: Version ဖတ်မရဘူး (Sources/main.swift nexTermVersion)။"
    echo "Build ရပ်လိုက်တယ်။"
    exit 1
    ;;
esac

echo "======================================="
echo "  NexTerm build လုပ်နေတယ်…"
echo "======================================="
echo

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc မတွေ့ဘူး။ Xcode Command Line Tools အရင် install လုပ်ရမယ်။"
  echo "Install window ဖွင့်ပေးလိုက်မယ် — ပြီးသွားရင် ဒီ file ကို ထပ် run ပါ။"
  xcode-select --install || true
  echo
  read -n 1 -s -r -p "ပိတ်ဖို့ key တစ်ခုခု နှိပ်ပါ…"
  exit 1
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>NexTerm</string>
    <key>CFBundleDisplayName</key>
    <string>NexTerm</string>
    <key>CFBundleIdentifier</key>
    <string>com.liam.nexterm</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>NexTerm</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Liam. All rights reserved.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- Shell scripts (.command/.sh/.zsh/.bash) ကို NexTerm နဲ့
         ဖွင့်လို့ရအောင် register လုပ်တယ်။ Handler rank က
         Alternate ပဲ — default ကို အတင်းမယူဘူး၊ user က
         Get Info > Open with > Change All နဲ့ ကိုယ်တိုင် ရွေးမှ
         default ဖြစ်မယ် (macOS မှာ default terminal setting
         မရှိလို့ ဒီနည်းပဲ ရှိတယ်)။ -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Shell Script</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>command</string>
                <string>sh</string>
                <string>zsh</string>
                <string>bash</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.shell-script</string>
                <string>public.unix-executable</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Universal Binary: Apple Silicon (arm64) + Intel (x86_64) နှစ်ခုလုံး
# compile လုပ်ပြီး lipo နဲ့ တစ်ခုတည်း ပေါင်းတယ်။ တစ်ခုခု fail ရင်
# build ကို ရပ်ပစ်တယ် — arm64-only ကို universal လို့ လိမ်မထုတ်ဘူး။
if ! command -v lipo >/dev/null 2>&1; then
  echo "ERROR: lipo မတွေ့ဘူး။ Xcode Command Line Tools ပြန်သွင်းပါ:"
  echo "  xcode-select --install"
  exit 1
fi

SOURCES=(
  Sources/Terminal.swift
  Sources/Settings.swift
  Sources/Sidebar.swift
  Sources/TerminalView.swift
  Sources/UpdateChecker.swift
  Sources/UpdateVerification.swift
  Sources/main.swift
  Sources/pty.c
)

TMPBIN="$(mktemp -d)"
trap 'rm -rf "$TMPBIN"' EXIT

compile_arch() {
  local arch="$1"
  echo "Compile လုပ်နေတယ်… ($arch, ခဏစောင့်ပါ)"
  if ! swiftc -O \
    -target "${arch}-apple-macos13.0" \
    -import-objc-header Sources/pty.h \
    "${SOURCES[@]}" \
    -o "$TMPBIN/NexTerm-$arch"; then
    echo
    echo "ERROR: $arch compile fail သွားပြီ။"
    echo "Universal Binary မထုတ်နိုင်လို့ build ရပ်လိုက်တယ်"
    echo "(arm64-only app ကို universal လို့ မထုတ်ဘူး)။"
    echo "အပေါ်က compiler error ကို ကြည့်ပြီး ပြင်ပါ။"
    rm -f "$BIN"
    exit 1
  fi
}

compile_arch arm64
compile_arch x86_64

echo "Universal Binary ပေါင်းနေတယ်… (lipo)"
if ! lipo -create "$TMPBIN/NexTerm-arm64" "$TMPBIN/NexTerm-x86_64" -o "$BIN"; then
  echo "ERROR: lipo -create fail သွားပြီ။ Build ရပ်လိုက်တယ်။"
  rm -f "$BIN"
  exit 1
fi
chmod +x "$BIN"

ARCH_INFO="$(lipo -info "$BIN")"
echo "$ARCH_INFO"
case "$ARCH_INFO" in
  *arm64*x86_64*|*x86_64*arm64*) ;;
  *)
    echo "ERROR: Universal Binary မဖြစ်ဘူး (arm64 + x86_64 နှစ်ခုလုံး မပါဘူး)။"
    echo "Build ရပ်လိုက်တယ်။"
    rm -f "$BIN"
    exit 1
    ;;
esac

# App icon: icon.png ကနေ .icns ထုတ်တယ် (sips + iconutil, macOS မှာ အသင့်ပါ)
if [ -f icon.png ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 64 128 256 512; do
    sips -z $size $size icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  if ! iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    echo
    echo "ERROR: App icon (.icns) ထုတ်တာ fail သွားပြီ။"
    echo "Icon မပါတဲ့ app ကို မထုတ်ဘူး — build ရပ်လိုက်တယ်။"
    rm -rf "$APP"
    exit 1
  fi
fi

# Ad-hoc signing: local development build အတွက်ပဲ။ Developer ID
# မဟုတ်ဘူး၊ notarized လည်း မဟုတ်ဘူး — တခြား Mac မှာ Gatekeeper
# သတိပေးချက် ပေါ်နိုင်တယ် (README က Gatekeeper section ကြည့်ပါ)။
echo "Ad-hoc signing လုပ်နေတယ် (local development build — not notarized)…"
if ! codesign --force --deep --sign - "$APP"; then
  echo
  echo "ERROR: Code signing fail သွားပြီ။ Build ရပ်လိုက်တယ်။"
  echo "Sign မလုပ်ရသေးတဲ့ app ကို install မလုပ်ဘူး။"
  rm -rf "$APP"
  exit 1
fi

echo "Signature verify လုပ်နေတယ်…"
if ! codesign --verify --deep --strict --verbose=2 "$APP"; then
  echo
  echo "ERROR: Signature verification fail သွားပြီ။ Build ရပ်လိုက်တယ်။"
  echo "Verify မအောင်တဲ့ app ကို install မလုပ်ဘူး။"
  rm -rf "$APP"
  exit 1
fi

echo "Build ပြီးပြီ: $APP (NexTerm $VERSION build $BUILD)"
echo "Ad-hoc signed local build — not notarized, no Developer ID."
