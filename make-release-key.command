#!/bin/bash
# NexTerm release signing key setup (double-click to run).
#
# Generates an Ed25519 keypair on THIS Mac using Swift/CryptoKit only
# (the crypto CLI bundled with macOS has unreliable Ed25519 support,
# so no external crypto tools are used at all). The private key is stored in
# the macOS Keychain (service com.liam.nexterm.release-key, account
# release-signing) as a base64-encoded 32-byte raw seed. Only the
# public key is printed. Embed the printed public key in the app;
# keep the private key secret — never share it, never commit it.

set -u
umask 077

BACKUP="$HOME/Desktop/NexTerm-release-key-backup.txt"

pause() {
  echo
  read -n 1 -s -r -p "Press any key to close…"
  echo
}

fail() {
  echo
  echo "ERROR: $1" >&2
  echo "(See the error detail above.)" >&2
  pause
  exit 1
}

echo "==============================================="
echo " NexTerm Release Key Setup"
echo "==============================================="
echo

if ! command -v swift >/dev/null 2>&1; then
  echo "swift not found." >&2
  echo "Run this first:  xcode-select --install" >&2
  echo "Then double-click this script again." >&2
  pause
  exit 1
fi

# --- Swift helper (CryptoKit + Security only) --------------------------
# Subcommands: check | create | show-public | export-backup <path> | selftest
# Private key format in Keychain: base64 string of the 32-byte raw
# Ed25519 seed (Curve25519.Signing.PrivateKey.rawRepresentation).
# Scripts/sign-manifest.swift reads exactly this format.
# macOS mktemp requires the XXXXXX template at the very end of the
# path — a suffix after it (e.g. .swift) makes it fail. Create the
# temp file first, then rename it to add the .swift extension.
SWIFT_TMP="$(mktemp "${TMPDIR:-/tmp}/nexterm-key.XXXXXX")" \
  || fail "Could not create temp file."
SWIFT_FILE="$SWIFT_TMP.swift"
mv "$SWIFT_TMP" "$SWIFT_FILE" \
  || fail "Could not create temp file."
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
# stderr is NOT suppressed anywhere below: if Swift fails, the
# real error is shown.
EXISTING_PUB="$(swift "$SWIFT_FILE" check)"
CHECK_STATUS=$?
if [ "$CHECK_STATUS" -eq 0 ]; then
  echo "A release key already exists in your Keychain."
  echo
  echo "    [s] Show the existing public key only (safe)"
  echo "    [o] OVERWRITE with a new key (old key is destroyed!)"
  echo "    [Enter] Abort (default)"
  echo
  read -r -p "Choose [s/o/Enter]: " CHOICE
  case "$CHOICE" in
    s|S)
      echo
      echo "Public key:"
      echo
      echo "    $EXISTING_PUB"
      pause
      exit 0
      ;;
    o|O)
      read -r -p "Are you sure? The old key cannot be recovered. Type OVERWRITE: " CONFIRM
      [ "$CONFIRM" = "OVERWRITE" ] || fail "Aborted. Existing key untouched."
      ;;
    *)
      echo "Aborted, nothing changed."
      pause
      exit 0
      ;;
  esac
elif [ "$CHECK_STATUS" -ne 3 ]; then
  fail "Keychain check failed (exit $CHECK_STATUS)."
fi

# --- Generate + store --------------------------------------------------
echo "Generating key (CryptoKit)…"
PUB="$(swift "$SWIFT_FILE" create)" \
  || fail "Key generation failed."
[ "${#PUB}" -eq 44 ] || fail "Unexpected public key format (expected 44 chars, got ${#PUB})."

swift "$SWIFT_FILE" selftest >/dev/null \
  || fail "Self-test failed."
echo "Self-test passed — the Keychain key can sign and verify."

echo
echo "==============================================="
echo "Done!"
echo "==============================================="
echo
echo "Public key (embed this in the app):"
echo
echo "    $PUB"
echo
echo "The private key is stored in your macOS Keychain."
echo "Never share it, send it in chat, or commit it to Git."
echo

# --- Optional backup ---------------------------------------------------
read -r -p "Export a backup to Desktop? [y/N]: " BK
case "$BK" in
  y|Y)
    if [ -e "$BACKUP" ]; then
      echo "$BACKUP already exists — not overwriting. Move it first."
    elif swift "$SWIFT_FILE" export-backup "$BACKUP"; then
      echo "Backup exported: $BACKUP"
      echo "Move it to a password manager or USB drive,"
      echo "    then delete the Desktop copy. Do not leave it there."
        else
      echo "Backup export failed (see the error above)."
      echo "    The key is still safely in your Keychain."
    fi
    ;;
  *)
    echo "No backup exported. Run this script again later"
    echo "to view the public key again."
    ;;
esac

pause
