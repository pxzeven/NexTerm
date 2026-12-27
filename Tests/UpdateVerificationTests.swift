import Foundation
import CryptoKit

// Standalone test harness for Sources/UpdateVerification.swift.
// Run on macOS:  ./Tests/run-tests.sh
//
// The Ed25519 keypair is generated fresh at runtime and is TEST-ONLY:
// it is never shipped in the app and signs only in-memory fixtures.
// No private key is committed anywhere.

@main
struct UpdateVerificationTests {
    static var passed = 0
    static var failed = 0

    static func check(_ name: String, _ condition: Bool) {
        if condition {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
        }
    }

    static func expectError(_ name: String,
                            _ expected: UpdateVerificationError,
                            _ body: () throws -> Void) {
        do {
            try body()
            check(name, false)
        } catch let error as UpdateVerificationError {
            check(name, error == expected)
        } catch {
            check(name, false)
        }
    }

    // Build a manifest JSON with overridable fields.
    static func manifestData(
        schema: Int = 1,
        product: String = "NexTerm",
        version: String = "1.1.0",
        minimumMacOS: String = "13.0",
        filename: String? = nil,
        url: String? = nil,
        sha256: String? = nil,
        size: Int64? = nil,
        architecture: String = "universal",
        keyID: String? = nil,
        artifactBytes: Data
    ) -> Data {
        let name = filename ?? "NexTerm-MacOS.dmg"
        var object: [String: Any] = [
            "schema_version": schema,
            "product": product,
            "version": version,
            "minimum_macos": minimumMacOS,
            "artifacts": [[
                "filename": name,
                "url": url ?? "https://github.com/pxzeven/NexTerm/releases/download/v\(version)/\(name)",
                "sha256": sha256 ?? UpdateVerification.sha256Hex(artifactBytes),
                "size": size ?? Int64(artifactBytes.count),
                "architecture": architecture,
            ]],
        ]
        if let keyID = keyID {
            object["key_id"] = keyID
        }
        return try! JSONSerialization.data(withJSONObject: object,
                                           options: [.sortedKeys])
    }

    static func main() {
        // Test-only keypair, generated in memory.
        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKey = signingKey.publicKey.rawRepresentation
        let artifactBytes = Data("fake-dmg-bytes-for-tests".utf8)
        let current = "1.0.0"
        let system = "14.0"

        func verify(_ data: Data,
                     signature: Data? = nil,
                     key: Data? = nil) throws -> UpdateManifest {
            let sig = try signature ?? signingKey.signature(for: data)
            return try UpdateVerification.verifyManifest(
                data: data, signature: sig, publicKey: key ?? publicKey,
                currentVersion: current, systemVersion: system)
        }

        func verifyTrusted(_ data: Data,
                           signature: Data,
                           trustedKeys:
                               [UpdateVerification.TrustedKey])
            throws -> UpdateManifest {
            try UpdateVerification.verifyManifest(
                data: data, signature: signature,
                trustedKeys: trustedKeys,
                currentVersion: current, systemVersion: system)
        }

        // 1. Valid manifest + signature passes; artifact verifies.
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let manifest = try verify(data)
            check("valid manifest passes", manifest.version == "1.1.0")
            let artifact = UpdateVerification.selectArtifact(from: manifest)
            check("universal artifact selected",
                  artifact?.architecture == "universal")
            try UpdateVerification.verifyArtifact(
                data: artifactBytes, artifact: artifact!)
            check("valid artifact bytes pass", true)
        } catch {
            check("valid manifest passes (\(error))", false)
        }

        // 2. Invalid signature (signed by a different key).
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let otherKey = Curve25519.Signing.PrivateKey()
            let badSig = try otherKey.signature(for: data)
            expectError("invalid signature rejected", .signatureMismatch) {
                _ = try verify(data, signature: badSig)
            }
        } catch { check("invalid signature setup", false) }

        // 3. Tampered manifest (valid sig for original bytes only).
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let sig = try signingKey.signature(for: data)
            var tampered = data
            tampered[tampered.count - 2] ^= 0x01
            expectError("tampered manifest rejected", .signatureMismatch) {
                _ = try verify(tampered, signature: sig)
            }
        } catch { check("tampered setup", false) }

        // 4. Wrong-length signature and bad public key.
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            expectError("short signature rejected", .invalidSignatureLength) {
                _ = try verify(data, signature: Data(count: 32))
            }
            expectError("bad public key rejected", .invalidPublicKey) {
                _ = try verify(data, key: Data(count: 16))
            }
        }

        // 5. Malformed JSON (validly signed garbage).
        do {
            let garbage = Data("not json".utf8)
            expectError("malformed JSON rejected", .malformedManifest) {
                _ = try verify(garbage)
            }
        }

        // 6. Unknown schema version.
        do {
            let data = manifestData(schema: 2, artifactBytes: artifactBytes)
            expectError("unknown schema rejected", .unknownSchemaVersion(2)) {
                _ = try verify(data)
            }
        }

        // 7. Wrong product.
        do {
            let data = manifestData(product: "OtherTerm",
                                    artifactBytes: artifactBytes)
            expectError("wrong product rejected", .wrongProduct("OtherTerm")) {
                _ = try verify(data)
            }
        }

        // 8. Downgrade and same-version refused.
        do {
            let older = manifestData(version: "0.9.0",
                                     artifactBytes: artifactBytes)
            expectError("downgrade rejected",
                        .downgradeOrSameVersion(manifest: "0.9.0",
                                                current: current)) {
                _ = try verify(older)
            }
            let same = manifestData(version: current,
                                    artifactBytes: artifactBytes)
            expectError("same version rejected",
                        .downgradeOrSameVersion(manifest: current,
                                                current: current)) {
                _ = try verify(same)
            }
        }

        // 9. Malformed versions.
        for bad in ["v1.1.0", "1.1.x", "1.1.0-beta", "2", ""] {
            let data = manifestData(version: bad, filename: "NexTerm-MacOS.dmg",
                                    url: "https://github.com/pxzeven/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg",
                                    artifactBytes: artifactBytes)
            expectError("malformed version '\(bad)' rejected",
                        .malformedVersion(bad)) {
                _ = try verify(data)
            }
        }

        // 10. minimum_macos above system.
        do {
            let data = manifestData(minimumMacOS: "15.0",
                                    artifactBytes: artifactBytes)
            expectError("minimum_macos too high rejected",
                        .minimumMacOSTooHigh(required: "15.0",
                                             system: system)) {
                _ = try verify(data)
            }
        }

        // 11. Untrusted URLs: other host, http, other repo, query.
        let badURLs = [
            "https://evil.example.com/pxzeven/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg",
            "http://github.com/pxzeven/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg",
            "https://github.com/someoneelse/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg",
            "https://github.com/pxzeven/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg?x=1",
            "https://github.com/pxzeven/NexTerm/releases/download/v0.9.0/NexTerm-MacOS.dmg",
        ]
        for bad in badURLs {
            let data = manifestData(url: bad, artifactBytes: artifactBytes)
            expectError("untrusted URL rejected: \(bad.prefix(48))…",
                        .untrustedURL(bad)) {
                _ = try verify(data)
            }
        }

        // 12. Malformed artifact metadata.
        do {
            let badName = manifestData(filename: "../NexTerm-MacOS.dmg",
                                       artifactBytes: artifactBytes)
            expectError("path-traversal filename rejected",
                        .malformedArtifact("../NexTerm-MacOS.dmg")) {
                _ = try verify(badName)
            }
            let badArch = manifestData(architecture: "ppc",
                                       artifactBytes: artifactBytes)
            expectError("unknown architecture rejected",
                        .malformedArtifact("ppc")) {
                _ = try verify(badArch)
            }
            let badHash = manifestData(sha256: "XYZ",
                                       artifactBytes: artifactBytes)
            expectError("malformed sha256 rejected",
                        .malformedArtifact("sha256")) {
                _ = try verify(badHash)
            }
            let upperHash = manifestData(
                sha256: UpdateVerification.sha256Hex(artifactBytes).uppercased(),
                artifactBytes: artifactBytes)
            expectError("uppercase sha256 rejected",
                        .malformedArtifact("sha256")) {
                _ = try verify(upperHash)
            }
        }

        // 13. Oversized artifact declared in manifest.
        do {
            let huge = UpdateVerification.maxDownloadBytes + 1
            let data = manifestData(size: huge, artifactBytes: artifactBytes)
            expectError("oversized declared size rejected",
                        .artifactTooLarge(
                            size: huge,
                            cap: UpdateVerification.maxDownloadBytes)) {
                _ = try verify(data)
            }
        }

        // 14. Artifact byte checks: checksum mismatch, truncated.
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let manifest = try verify(data)
            let artifact = manifest.artifacts[0]
            var wrong = artifactBytes
            wrong[0] ^= 0xFF
            expectError("checksum mismatch rejected", .checksumMismatch) {
                try UpdateVerification.verifyArtifact(data: wrong,
                                                      artifact: artifact)
            }
            let truncated = artifactBytes.dropLast(3)
            expectError("truncated artifact rejected",
                        .artifactSizeMismatch(
                            expected: Int64(artifactBytes.count),
                            actual: Int64(truncated.count))) {
                try UpdateVerification.verifyArtifact(data: Data(truncated),
                                                      artifact: artifact)
            }
        } catch { check("artifact checks setup (\(error))", false) }

        // 15. Streaming file verification (valid + corrupted).
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let artifact = try verify(data).artifacts[0]
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("nexterm-update-test.dmg")
            try artifactBytes.write(to: tmp)
            try UpdateVerification.verifyArtifactFile(at: tmp,
                                                      artifact: artifact)
            check("streaming file verify passes", true)
            try Data("corrupted".utf8).write(to: tmp)
            expectError("streaming corrupted file rejected",
                        .artifactSizeMismatch(
                            expected: Int64(artifactBytes.count), actual: 9)) {
                try UpdateVerification.verifyArtifactFile(at: tmp,
                                                          artifact: artifact)
            }
            try? FileManager.default.removeItem(at: tmp)
        } catch { check("streaming setup (\(error))", false) }

        // 16. Embedded production key parses (32 bytes), and a
        // manifest signed by any other key is rejected against it.
        do {
            let embedded = try UpdateVerification.embeddedPublicKey()
            check("embedded public key parses (32 bytes)",
                  embedded.count == 32)
            let data = manifestData(artifactBytes: artifactBytes)
            let foreignSig = try signingKey.signature(for: data)
            expectError("foreign signature rejected by embedded key",
                        .signatureMismatch) {
                _ = try UpdateVerification.verifyManifest(
                    data: data, signature: foreignSig,
                    publicKey: embedded, currentVersion: current,
                    systemVersion: system)
            }
        } catch {
            check("embedded key setup (\(error))", false)
        }

        // 17. Signature asset decoding: base64 text round-trips,
        // garbage / wrong length / oversized are rejected.
        do {
            let data = manifestData(artifactBytes: artifactBytes)
            let sig = try signingKey.signature(for: data)
            let asset = Data((sig.base64EncodedString() + "\n").utf8)
            let decoded = try UpdateVerification.decodeSignatureAsset(asset)
            check("signature asset base64 round-trips", decoded == sig)
            expectError("garbage signature asset rejected",
                        .invalidSignatureLength) {
                _ = try UpdateVerification.decodeSignatureAsset(
                    Data("not base64!!".utf8))
            }
            expectError("short signature asset rejected",
                        .invalidSignatureLength) {
                _ = try UpdateVerification.decodeSignatureAsset(
                    Data(Data(count: 32).base64EncodedString().utf8))
            }
            expectError("oversized signature asset rejected",
                        .invalidSignatureLength) {
                _ = try UpdateVerification.decodeSignatureAsset(
                    Data(count: UpdateVerification.maxSignatureBytes + 1))
            }
            check("manifest asset names are the release contract",
                  UpdateVerification.manifestAssetName
                      == "update-manifest.json"
                  && UpdateVerification.signatureAssetName
                      == "update-manifest.json.sig")
        } catch {
            check("signature asset setup (\(error))", false)
        }

        // 18. key_id + trust list (rotation readiness, Phase A):
        // matching key_id verifies, unknown/mismatched key_id
        // rejects, no key_id keeps verifying (back-compat), and
        // a two-key trust list accepts the successor key only
        // when the manifest names it (or names none).
        do {
            let ownID = UpdateVerification.keyID(forPublicKey: publicKey)
            check("key_id fingerprint is 16 lowercase hex chars",
                  ownID.count == 16 && ownID.allSatisfy {
                      ("0"..."9").contains($0) || ("a"..."f").contains($0)
                  })
            check("key_id fingerprint is deterministic",
                  ownID == UpdateVerification.keyID(forPublicKey: publicKey))

            // Matching key_id verifies and is exposed on the manifest.
            let matched = manifestData(keyID: ownID,
                                       artifactBytes: artifactBytes)
            let matchedManifest = try verify(matched)
            check("matching key_id verifies",
                  matchedManifest.keyID == ownID)

            // No key_id: back-compat with pre-key_id manifests.
            let legacy = manifestData(artifactBytes: artifactBytes)
            check("manifest without key_id still verifies",
                  try verify(legacy).keyID == nil)

            // Unknown key_id rejects even though the signature is
            // valid under the trusted key.
            let unknown = manifestData(keyID: "0000000000000000",
                                       artifactBytes: artifactBytes)
            expectError("unknown key_id rejected",
                        .unknownKeyID("0000000000000000")) {
                _ = try verify(unknown)
            }
            let empty = manifestData(keyID: "",
                                     artifactBytes: artifactBytes)
            expectError("empty key_id rejected", .unknownKeyID("")) {
                _ = try verify(empty)
            }

            // Foreign key: its own key_id is unknown to the trust
            // list; naming the trusted key_id does not help,
            // because the signature must verify under that key.
            let foreignKey = Curve25519.Signing.PrivateKey()
            let foreignID = UpdateVerification.keyID(
                forPublicKey: foreignKey.publicKey.rawRepresentation)
            check("foreign key_id differs from trusted key_id",
                  foreignID != ownID)
            let foreignNamed = manifestData(keyID: foreignID,
                                            artifactBytes: artifactBytes)
            expectError("foreign key_id rejected",
                        .unknownKeyID(foreignID)) {
                _ = try verify(foreignNamed,
                               signature: foreignKey.signature(
                                   for: foreignNamed))
            }
            let foreignSigned = manifestData(keyID: ownID,
                                             artifactBytes: artifactBytes)
            expectError("foreign signature with trusted key_id rejected",
                        .signatureMismatch) {
                _ = try verify(foreignSigned,
                               signature: foreignKey.signature(
                                   for: foreignSigned))
            }

            // Dual-trust list [current, successor]: successor-
            // signed manifest naming the successor verifies;
            // naming the current key while signed by the
            // successor is a mismatch; naming neither verifies
            // under the list (legacy manifests during overlap).
            let successorKey = Curve25519.Signing.PrivateKey()
            let successorID = UpdateVerification.keyID(
                forPublicKey: successorKey.publicKey.rawRepresentation)
            let dualTrust = [
                UpdateVerification.TrustedKey(publicKey: publicKey),
                UpdateVerification.TrustedKey(
                    publicKey: successorKey.publicKey.rawRepresentation),
            ]
            let successorNamed = manifestData(
                keyID: successorID, artifactBytes: artifactBytes)
            check("successor key_id verifies under dual trust",
                  try verifyTrusted(
                    successorNamed,
                    signature: successorKey.signature(for: successorNamed),
                    trustedKeys: dualTrust).keyID == successorID)
            let misnamed = manifestData(keyID: ownID,
                                        artifactBytes: artifactBytes)
            expectError("key_id/signer mismatch rejected under dual trust",
                        .signatureMismatch) {
                _ = try verifyTrusted(
                    misnamed,
                    signature: successorKey.signature(for: misnamed),
                    trustedKeys: dualTrust)
            }
            let unnamed = manifestData(artifactBytes: artifactBytes)
            check("unnamed manifest verifies under dual trust",
                  try verifyTrusted(
                    unnamed,
                    signature: successorKey.signature(for: unnamed),
                    trustedKeys: dualTrust).version == "1.1.0")

            // Shipped trust list: exactly the current embedded
            // key, fingerprint consistent with the key bytes.
            let shipped = try UpdateVerification.trustedKeys()
            let embedded = try UpdateVerification.embeddedPublicKey()
            check("shipped trust list holds the single current key",
                  shipped.count == 1
                  && shipped[0].publicKey == embedded
                  && shipped[0].keyID == UpdateVerification.keyID(
                      forPublicKey: shipped[0].publicKey))
        } catch {
            check("key_id setup (\(error))", false)
        }

        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
