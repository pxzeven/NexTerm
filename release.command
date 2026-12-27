#!/bin/bash
# Double-click to build the production DMG.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
bash "$SCRIPT_DIR/make-dmg.sh"
echo
read -n 1 -s -r -p "Press any key to close…"
