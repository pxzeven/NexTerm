#!/bin/bash
# Double-click လုပ်ရုံနဲ့ production DMG ထုတ်ပေးတယ်။
cd "$(dirname "$0")"
./make-dmg.sh
echo
read -n 1 -s -r -p "ပိတ်ဖို့ key တစ်ခုခု နှိပ်ပါ…"
