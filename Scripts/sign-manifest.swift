import CryptoKit
import Foundation
import Security

// NexTerm release manifest signer.
//
// Usage: swift Scripts/sign-manifest.swift <dmg-path> <version>
//
// Reads the Ed25519 private key from the NEXTERM_RELEASE_KEY
// environment variable when set (GitHub Actions secret; value is the
// base64-encoded 32-byte raw seed), otherwise from the macOS
// Keychain (service com.liam.nexterm.release-key, account
// release-signing; same base64 seed written by
// make-release-key.command),
// computes the DMG's SHA-256 + size, writes update-manifest.json
// (schema v1, including the signing key's `key_id` fingerprint)
// next to the DMG, signs the exact manifest bytes, and
// writes update-manifest.json.sig (base64 signature text).
// The private key is never printed.

let service = "com.liam.nexterm.release-key"
let account = "release-signing"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("ERROR: \(message)\n".data(using: .utf8)!)
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 else {
    fail("usage: swift Scripts/sign-manifest.swift <dmg-path> <version>")
}
let dmgPath = args[1]
let version = args[2]
let dmgURL = URL(fileURLWithPath: dmgPath)
let filename = dmgURL.lastPathComponent
guard filename == "NexTerm-MacOS.dmg" else {
    fail("DMG filename must be NexTerm-MacOS.dmg (got \(filename))")
}

// --- Read private key: env (CI) or Keychain (local), never printed ---
func privateKey(fromBase64 base64: String) -> Curve25519.Signing.PrivateKey? {
    guard let seed = Data(base64Encoded:
            base64.trimmingCharacters(in: .whitespacesAndNewlines)),
          seed.count == 32 else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
}
let privateKey: Curve25519.Signing.PrivateKey
if let envKey = ProcessInfo.processInfo.environment["NEXTERM_RELEASE_KEY"],
   !envKey.isEmpty {
    guard let key = privateKey(fromBase64: envKey) else {
        fail("NEXTERM_RELEASE_KEY is set but is not a valid "
            + "base64-encoded 32-byte Ed25519 seed.")
    }
    privateKey = key
} else {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let keyData = item as? Data,
          let keyBase64 = String(data: keyData, encoding: .utf8),
          let key = privateKey(fromBase64: keyBase64) else {
        fail("Release signing key not found in "
            + "Keychain. Run make-release-key.command first "
            + "(double-click it), then re-run release.command.")
    }
    privateKey = key
}

// --- Hash the DMG (streaming) -----------------------------------------
guard let handle = try? FileHandle(forReadingFrom: dmgURL) else {
    fail("Cannot read \(dmgPath)")
}
var hasher = SHA256()
var size: Int64 = 0
while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
    size += Int64(chunk.count)
    hasher.update(data: chunk)
}
try? handle.close()
guard size > 0 else { fail("DMG is empty: \(dmgPath)") }
let sha256 = hasher.finalize().map { String(format: "%02x", $0) }.joined()

// --- Write manifest (exact bytes are what gets signed) ----------------
// key_id: lowercase hex of the first 8 bytes of SHA-256 over the
// raw public key. Must stay identical to
// UpdateVerification.keyID(forPublicKey:) in
// Sources/UpdateVerification.swift, which selects the trusted
// key by this fingerprint.
let keyID = SHA256.hash(data: privateKey.publicKey.rawRepresentation)
    .prefix(8).map { String(format: "%02x", $0) }.joined()
let manifest: [String: Any] = [
    "schema_version": 1,
    "product": "NexTerm",
    "version": version,
    "minimum_macos": "13.0",
    "key_id": keyID,
    "artifacts": [[
        "filename": filename,
        "url": "https://github.com/pxzeven/NexTerm/releases/download/"
            + "v\(version)/\(filename)",
        "sha256": sha256,
        "size": size,
        "architecture": "universal",
    ]],
]
guard let manifestData = try? JSONSerialization.data(
    withJSONObject: manifest, options: [.sortedKeys, .prettyPrinted])
else { fail("Could not build manifest") }

let dir = dmgURL.deletingLastPathComponent()
let manifestURL = dir.appendingPathComponent("update-manifest.json")
let signatureURL = dir.appendingPathComponent("update-manifest.json.sig")
do {
    try manifestData.write(to: manifestURL, options: .atomic)
} catch {
    fail("Cannot write manifest: \(error)")
}

// --- Sign exact manifest bytes; verify against public half ------------
guard let signature = try? privateKey.signature(for: manifestData) else {
    fail("Signing failed")
}
guard privateKey.publicKey.isValidSignature(signature, for: manifestData)
else {
    fail("Self-verify failed: signature did not verify.")
}
let signatureText = signature.base64EncodedString() + "\n"
do {
    try signatureText.write(to: signatureURL, atomically: true,
                            encoding: .utf8)
} catch {
    fail("Cannot write signature: \(error)")
}

print("Signed manifest ready:")
print("  \(manifestURL.path)")
print("  \(signatureURL.path)")
print("  DMG sha256: \(sha256)")
print("  DMG size:   \(size) bytes")
print("  key_id:     \(keyID)")
