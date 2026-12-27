#!/bin/bash
# Builds NexTerm and installs it into Applications.
# Just double-click. First launch may need right-click > Open.

set -e
cd "$(dirname "$0")"

APP="NexTerm.app"

./build-app.sh

echo
echo "Installing into Applications..."

pkill -x NexTerm >/dev/null 2>&1 || true
sleep 1

INSTALL_DIR="/Applications"
if [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="$HOME/Applications"
  mkdir -p "$INSTALL_DIR"
fi

DEST="$INSTALL_DIR/$APP"
rm -rf "$DEST"
ditto "$APP" "$DEST"
# No quarantine removal or re-signing: this copies the app that
# build-app.sh already signed and verified. A locally built app
# rarely triggers Gatekeeper; if it does, use right-click > Open
# as described in the README.

echo
echo "Installed: $DEST"
echo "Find NexTerm in Launchpad or Spotlight."
echo "If Gatekeeper warns on first launch, right-click NexTerm.app"
echo "and choose Open (ad-hoc signed, not notarized)."
echo

open "$DEST"
