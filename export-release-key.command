#!/bin/bash
# Copy the NexTerm release signing key from the Mac Keychain to
# the clipboard so it can be pasted into a GitHub Actions secret.
# The key is never printed to the terminal.
cd "$(dirname "$0")"

SERVICE="com.liam.nexterm.release-key"
ACCOUNT="release-signing"

if ! security find-generic-password -s "$SERVICE" -a "$ACCOUNT" -w 2>/dev/null | tr -d '\n' | pbcopy; then
  echo "ERROR: release key not found in Keychain."
  echo "Run make-release-key.command first."
  read -n 1 -s -r -p "Press any key to close…"
  exit 1
fi

# Verify something plausible landed on the clipboard without
# displaying it: a base64 32-byte seed is 44 characters.
LEN="$(pbpaste | wc -c | tr -d ' ')"
if [ "$LEN" != "44" ]; then
  echo "ERROR: clipboard content has unexpected length ($LEN)."
  echo "Nothing was changed in Keychain. Try again."
  read -n 1 -s -r -p "Press any key to close…"
  exit 1
fi

echo "Release key copied to clipboard (not shown)."
echo
echo "Paste it into GitHub:"
echo "  Repository > Settings > Secrets and variables > Actions"
echo "  > New repository secret"
echo "  Name:  NEXTERM_RELEASE_KEY"
echo "  Value: paste from clipboard"
echo
echo "WARNING: this key authorizes NexTerm updates. Never share"
echo "it, never commit it to a repository, and clear your"
echo "clipboard after pasting (copy any other text)."
echo
read -n 1 -s -r -p "Press any key to close…"
