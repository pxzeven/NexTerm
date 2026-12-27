#!/bin/bash
# Compiles NexTerm.app (called by build.command).

set -e
cd "$(dirname "$0")"

APP="NexTerm.app"
BIN="$APP/Contents/MacOS/NexTerm"

# Version is read from nexTermVersion in Sources/main.swift (single
# source of truth, same as make-dmg.sh). Build number lives here only.
BUILD="28"
VERSION="$(grep -o 'let nexTermVersion = "[^"]*"' Sources/main.swift | cut -d'"' -f2)"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *)
    echo "ERROR: Could not read version (nexTermVersion in Sources/main.swift)."
    echo "Build stopped."
    exit 1
    ;;
esac

echo "======================================="
echo "  Building NexTerm…"
echo "======================================="
echo

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install Xcode Command Line Tools first."
  echo "Opening the installer — run this file again when it finishes."
  xcode-select --install || true
  echo
  read -n 1 -s -r -p "Press any key to close…"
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
    <string>Copyright © 2026 pxzeven. All rights reserved.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- Register shell scripts (.command/.sh/.zsh/.bash) so they can
         open in NexTerm. Handler rank is Alternate: NexTerm never
         claims the default; the user chooses via Get Info > Open
         with > Change All (macOS has no default-terminal setting). -->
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

# Universal Binary: compile arm64 + x86_64 and merge with lipo.
# Any failure stops the build — never ship arm64-only as universal.
if ! command -v lipo >/dev/null 2>&1; then
  echo "ERROR: lipo not found. Reinstall Xcode Command Line Tools:"
  echo "  xcode-select --install"
  exit 1
fi

SOURCES=(
  Sources/Terminal.swift
  Sources/MyanmarText.swift
  Sources/Settings.swift
  Sources/Sidebar.swift
  Sources/ScriptInterpreter.swift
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
  echo "Compiling… ($arch, please wait)"
  if ! swiftc -O \
    -target "${arch}-apple-macos13.0" \
    -import-objc-header Sources/pty.h \
    "${SOURCES[@]}" \
    -o "$TMPBIN/NexTerm-$arch"; then
    echo
    echo "ERROR: $arch compile failed."
    echo "Build stopped: could not produce a Universal Binary"
    echo "(an arm64-only app will not be shipped as universal)."
    echo "See the compiler error above."
    rm -f "$BIN"
    exit 1
  fi
}

compile_arch arm64
compile_arch x86_64

echo "Merging Universal Binary… (lipo)"
if ! lipo -create "$TMPBIN/NexTerm-arm64" "$TMPBIN/NexTerm-x86_64" -o "$BIN"; then
  echo "ERROR: lipo -create failed. Build stopped."
  rm -f "$BIN"
  exit 1
fi
chmod +x "$BIN"

ARCH_INFO="$(lipo -info "$BIN")"
echo "$ARCH_INFO"
case "$ARCH_INFO" in
  *arm64*x86_64*|*x86_64*arm64*) ;;
  *)
    echo "ERROR: Not a Universal Binary (arm64 + x86_64 not both present)."
    echo "Build stopped."
    rm -f "$BIN"
    exit 1
    ;;
esac

# App icon: build .icns from icon.png (sips + iconutil, built into macOS)
if [ -f icon.png ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 64 128 256 512; do
    sips -z $size $size icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  if ! iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    echo
    echo "ERROR: App icon (.icns) generation failed."
    echo "Refusing to ship an app without an icon — build stopped."
    rm -rf "$APP"
    exit 1
  fi
fi

# Ad-hoc signing: local development builds only. Not Developer ID,
# not notarized — Gatekeeper may warn on other Macs (see the
# Gatekeeper section in the README).
echo "Ad-hoc signing (local development build — not notarized)…"
if ! codesign --force --deep --sign - "$APP"; then
  echo
  echo "ERROR: Code signing failed. Build stopped."
  echo "Refusing to install an unsigned app."
  rm -rf "$APP"
  exit 1
fi

echo "Verifying signature…"
if ! codesign --verify --deep --strict --verbose=2 "$APP"; then
  echo
  echo "ERROR: Signature verification failed. Build stopped."
  echo "Refusing to install an app that failed verification."
  rm -rf "$APP"
  exit 1
fi

echo "Build complete: $APP (NexTerm $VERSION build $BUILD)"
echo "Ad-hoc signed local build — not notarized, no Developer ID."
