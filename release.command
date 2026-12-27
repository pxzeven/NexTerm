#!/bin/bash
# Double-click to build the production DMG.
cd "$(dirname "$0")"
./make-dmg.sh
echo
read -n 1 -s -r -p "Press any key to close…"
