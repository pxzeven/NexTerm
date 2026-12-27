#!/bin/bash
# NexTerm ကို build လုပ်ပြီး Applications ထဲ auto install လုပ်ပေးမယ်။
# Double-click လုပ်ရုံပဲ။ ပထမဆုံးအကြိမ်မှာ right-click > Open လုပ်ရနိုင်တယ်။

set -e
cd "$(dirname "$0")"

APP="NexTerm.app"

./build-app.sh

echo
echo "Applications ထဲ install လုပ်နေတယ်..."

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
# Quarantine ဖြုတ်တာ / ပြန် sign လုပ်တာ မလုပ်ဘူး — build-app.sh က
# sign + verify ပြီးသား app ကိုပဲ copy လုပ်တယ်။ ကိုယ့် Mac မှာ
# build လုပ်ထားတဲ့ app မို့ Gatekeeper ပိတ်ဖို့ မရှိသလောက်ပဲ၊
# ပိတ်ခဲ့ရင်လည်း README ထဲက right-click > Open နည်းပဲ သုံးပါ။

echo
echo "Install ပြီးပြီ: $DEST"
echo "Launchpad / Spotlight မှာ NexTerm လို့ ရှာဖွင့်လို့ရပြီ။"
echo "ပထမဆုံးဖွင့်ချိန် Gatekeeper သတိပေးရင် NexTerm.app ကို"
echo "right-click > Open လုပ်ပါ (ad-hoc signed, not notarized)။"
echo

open "$DEST"
