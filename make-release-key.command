#!/bin/bash
# NexTerm release signing key setup (double-click to run).
#
# Generates an Ed25519 keypair on THIS Mac using Swift/CryptoKit only
# (the crypto CLI bundled with macOS has unreliable Ed25519 support,
# so no external crypto tools are used at all). The private key is stored in
# the macOS Keychain (service com.liam.nexterm.release-key, account
# release-signing) as a base64-encoded 32-byte raw seed. Only the
# public key is printed. Send the printed public key to Kyaw Gyi;
# keep the private key secret — never share it, never commit it.

set -u
umask 077

BACKUP="$HOME/Desktop/NexTerm-release-key-backup.txt"

pause() {
  echo
  read -n 1 -s -r -p "ပိတ်ဖို့ key တစ်ခုခု နှိပ်ပါ… / Press any key to close…"
  echo
}

fail() {
  echo
  echo "ERROR: $1" >&2
  echo "(အပေါ်က error အသေးစိတ်ကို screenshot ရိုက်ပြီး Kyaw Gyi ကို ပို့ပါ)" >&2
  echo "(Screenshot the error detail above and send it to Kyaw Gyi.)" >&2
  pause
  exit 1
}

echo "==============================================="
echo " NexTerm Release Key Setup"
echo "==============================================="
echo

if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: swift မတွေ့ဘူး / swift not found." >&2
  echo "အရင် ဒါကို run ပါ / Run this first:  xcode-select --install" >&2
  echo "ပြီးရင် ဒီ script ကို ပြန် double-click လုပ်ပါ။" >&2
  pause
  exit 1
fi

# --- Swift helper (CryptoKit + Security only) --------------------------
# Subcommands: check | create | show-public | export-backup <path> | selftest
# Private key format in Keychain: base64 string of the 32-byte raw
# Ed25519 seed (Curve25519.Signing.PrivateKey.rawRepresentation).
# Task 4's signing script reads exactly this format.
SWIFT_FILE="$(mktemp "${TMPDIR:-/tmp}/nexterm-key.XXXXXX.swift")" \
  || fail "temp file ဆောက်လို့မရဘူး / Could not create temp file."
trap 'rm -f "$SWIFT_FILE"' EXIT

cat > "$SWIFT_FILE" <<'SWIFT'
import CryptoKit
import Foundation
import Security

let service = "com.liam.nexterm.release-key"
let account = "release-signing"

func err(_ message: String) -> Never {
    FileHandle.standardError.write("Swift error: \(message)\n".data(using: .utf8)!)
    exit(1)
}

func baseQuery() -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
    ]
}

/// Returns the stored private key, or nil if no item exists.
func loadPrivateKey() -> Curve25519.Signing.PrivateKey? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
          let base64 = String(data: data, encoding: .utf8),
          let seed = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines))
    else { err("Keychain read failed (OSStatus \(status)) or stored value is not base64") }
    do {
        return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    } catch {
        err("Stored key is not a valid 32-byte Ed25519 seed: \(error)")
    }
}

func printPublic(_ key: Curve25519.Signing.PrivateKey) {
    print(key.publicKey.rawRepresentation.base64EncodedString())
}

let args = CommandLine.arguments
guard args.count >= 2 else { err("missing subcommand") }

switch args[1] {
case "check":
    // Exit 0 + public key if a key exists; exit 3 if none.
    if let key = loadPrivateKey() {
        printPublic(key)
        exit(0)
    }
    exit(3)

case "show-public":
    guard let key = loadPrivateKey() else { err("no release key in Keychain") }
    printPublic(key)

case "create":
    let key = Curve25519.Signing.PrivateKey()
    let seedBase64 = key.rawRepresentation.base64EncodedString()
    SecItemDelete(baseQuery() as CFDictionary) // replace any previous key
    var add = baseQuery()
    add[kSecValueData as String] = Data(seedBase64.utf8)
    add[kSecAttrAccessible as String] =
        kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else {
        err("Keychain store failed (OSStatus \(status))")
    }
    printPublic(key)

case "export-backup":
    guard args.count >= 3 else { err("export-backup needs a path") }
    let path = args[2]
    guard !FileManager.default.fileExists(atPath: path) else {
        err("backup file already exists, refusing to overwrite: \(path)")
    }
    guard let key = loadPrivateKey() else { err("no release key in Keychain") }
    let contents = key.rawRepresentation.base64EncodedString() + "\n"
    do {
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: path)
    } catch {
        err("backup export failed: \(error)")
    }

case "selftest":
    guard let key = loadPrivateKey() else { err("no release key in Keychain") }
    let message = Data("nexterm-release-key-selftest".utf8)
    do {
        let signature = try key.signature(for: message)
        guard key.publicKey.isValidSignature(signature, for: message) else {
            err("self-test signature did not verify")
        }
    } catch {
        err("self-test signing failed: \(error)")
    }
    print("selftest-ok")

default:
    err("unknown subcommand: \(args[1])")
}
SWIFT

# --- Existing key? Never silently destroy it. -------------------------
# stderr is NOT suppressed anywhere below: if Swift fails, Liam sees
# the real error and can screenshot it.
EXISTING_PUB="$(swift "$SWIFT_FILE" check)"
CHECK_STATUS=$?
if [ "$CHECK_STATUS" -eq 0 ]; then
  echo "⚠️  Keychain ထဲမှာ release key ရှိပြီးသား!"
  echo "    A release key already exists in your Keychain."
  echo
  echo "    [s] လက်ရှိ key ရဲ့ public key ကိုပဲ ပြန်ပြ (လုံခြုံတယ်)"
  echo "        Show the existing public key only (safe)"
  echo "    [o] အသစ်ဆောက်ပြီး အဟောင်းကို အစားထိုး (အဟောင်း ပျက်မယ်!)"
  echo "        OVERWRITE with a new key (old key is destroyed!)"
  echo "    [Enter] ဘာမှမလုပ်ဘဲ ထွက် / Abort (default)"
  echo
  read -r -p "ရွေးပါ / Choose [s/o/Enter]: " CHOICE
  case "$CHOICE" in
    s|S)
      echo
      echo "Public key (ဒါပဲ Kyaw Gyi ကို ပို့ပါ / send ONLY this):"
      echo
      echo "    $EXISTING_PUB"
      pause
      exit 0
      ;;
    o|O)
      read -r -p "သေချာလား? အဟောင်း ပြန်မရတော့ဘူး။ OVERWRITE လို့ ရိုက်ပါ: " CONFIRM
      [ "$CONFIRM" = "OVERWRITE" ] || fail "ရပ်လိုက်ပြီ / Aborted. Existing key untouched."
      ;;
    *)
      echo "ဘာမှမလုပ်ဘဲ ထွက်ပြီ။ / Aborted, nothing changed."
      pause
      exit 0
      ;;
  esac
elif [ "$CHECK_STATUS" -ne 3 ]; then
  fail "Keychain စစ်လို့မရဘူး / Keychain check failed (exit $CHECK_STATUS)."
fi

# --- Generate + store --------------------------------------------------
echo "Key ဆောက်နေတယ်… / Generating key (CryptoKit)…"
PUB="$(swift "$SWIFT_FILE" create)" \
  || fail "Key ဆောက်လို့မရဘူး / Key generation failed."
[ "${#PUB}" -eq 44 ] || fail "Public key format မှားနေတယ် (44 chars ဖြစ်ရမယ်, got ${#PUB})."

swift "$SWIFT_FILE" selftest >/dev/null \
  || fail "Self-test မအောင်ဘူး / Self-test failed."
echo "✅ Self-test အောင်တယ် — Keychain က key နဲ့ sign/verify ရတယ်။"

echo
echo "==============================================="
echo " ပြီးပြီ! / Done!"
echo "==============================================="
echo
echo "Public key (ဒါပဲ Kyaw Gyi ကို ပို့ပါ / send ONLY this to Kyaw Gyi):"
echo
echo "    $PUB"
echo
echo "Private key က မင်း Mac ရဲ့ Keychain ထဲမှာ သိမ်းပြီးပြီ။"
echo "ဘယ်သူ့ကိုမှ မပေးနဲ့၊ chat ထဲ မပို့နဲ့၊ Git ထဲ မထည့်နဲ့။"
echo "The private key is in your macOS Keychain. Never share it."
echo

# --- Optional backup ---------------------------------------------------
read -r -p "Backup ဖိုင် Desktop ပေါ် ထုတ်မလား? / Export a backup to Desktop? [y/N]: " BK
case "$BK" in
  y|Y)
    if [ -e "$BACKUP" ]; then
      echo "⚠️  $BACKUP ရှိပြီးသား — အစားမထိုးဘူး။ အရင် ရွှေ့ထားပါ။"
    elif swift "$SWIFT_FILE" export-backup "$BACKUP"; then
      echo "Backup ထုတ်ပြီးပြီ: $BACKUP"
      echo "⚠️  အဲဒါကို password manager (သို့) USB ထဲ ရွှေ့ပြီး"
      echo "    Desktop က ဖိုင်ကို ဖျက်ပစ်ပါ။ Desktop ပေါ် မထားခဲ့နဲ့!"
      echo "    Move it to a password manager/USB, then DELETE the Desktop copy."
    else
      echo "⚠️  Backup ထုတ်လို့မရဘူး (အပေါ်က error ကြည့်ပါ)။"
      echo "    Key က Keychain ထဲမှာတော့ ရှိပြီးသားပါ။"
    fi
    ;;
  *)
    echo "Backup မထုတ်ဘူး။ နောက်မှ လိုရင် ဒီ script ကို ပြန် run ပြီး"
    echo "public key ပြန်ကြည့်လို့ရတယ်။"
    ;;
esac

pause
