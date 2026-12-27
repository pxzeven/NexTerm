import Foundation
import CryptoKit

// Update verification core.
//
// Pure, testable verification logic for the signed-manifest updater,
// wired into UpdateChecker. No Cocoa dependency.
//
// Design: Documentation/updater-design.md

/// Signed release manifest (schema_version 1). The detached Ed25519
/// signature is computed over the exact manifest bytes as fetched;
/// this struct is only the parsed view of those bytes.
struct UpdateManifest: Codable, Equatable {
    struct Artifact: Codable, Equatable {
        let filename: String
        let url: String
        let sha256: String
        let size: Int64
        let architecture: String
    }

    let schemaVersion: Int
    let product: String
    let version: String
    let minimumMacOS: String
    /// Optional fingerprint of the signing key (see
    /// `UpdateVerification.keyID(forPublicKey:)`). Absent in
    /// manifests published before key-rotation readiness; when
    /// present it must name a trusted key and the signature
    /// must verify under exactly that key.
    let keyID: String?
    let artifacts: [Artifact]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case product
        case version
        case minimumMacOS = "minimum_macos"
        case keyID = "key_id"
        case artifacts
    }
}

enum UpdateVerificationError: Error, Equatable {
    case publicKeyNotConfigured
    case invalidPublicKey
    case invalidSignatureLength
    case signatureMismatch
    /// The manifest's `key_id` names no trusted key. Rejected
    /// outright, even if the signature would verify under a
    /// different trusted key.
    case unknownKeyID(String)
    case malformedManifest
    case unknownSchemaVersion(Int)
    case wrongProduct(String)
    case malformedVersion(String)
    case downgradeOrSameVersion(manifest: String, current: String)
    case minimumMacOSTooHigh(required: String, system: String)
    case noArtifacts
    case malformedArtifact(String)
    case untrustedURL(String)
    case artifactTooLarge(size: Int64, cap: Int64)
    case artifactSizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch
}

enum UpdateVerification {
    /// Base64 of the raw 32-byte Ed25519 public key. The private half
    /// lives only in the maintainer's Mac Keychain (generated 2026-12-27 via
    /// make-release-key.command; see updater-design.md, key
    /// lifecycle). Only this public half is ever shared or committed.
    static let embeddedPublicKeyBase64 =
        "HVv3AoiZuofxOg5yhrlDRGLznq3LV7A7rN9jbuKBKMM="

    static let supportedSchemaVersion = 1
    static let expectedProduct = "NexTerm"
    /// Hard cap on manifest and artifact download size (100 MB).
    /// The current universal DMG is a few MB; this only stops abuse.
    static let maxDownloadBytes: Int64 = 100 * 1024 * 1024
    static let maxManifestBytes = 64 * 1024
    /// Only this repository's release-download path is trusted for the
    /// artifact URL recorded in the manifest. GitHub redirects that
    /// URL to release-assets.githubusercontent.com at download time;
    /// the redirect target is transport, not trust (the signed
    /// manifest + SHA-256 decide acceptance). See design doc.
    static let trustedDownloadPrefix =
        "https://github.com/pxzeven/NexTerm/releases/download/"
    static let allowedArchitectures: Set<String> = ["universal", "arm64", "x86_64"]
    /// Release asset names for the signed manifest and its detached
    /// base64 Ed25519 signature. The release tooling writes exactly
    /// these names; the updater accepts exactly these names.
    static let manifestAssetName = "update-manifest.json"
    static let signatureAssetName = "update-manifest.json.sig"
    static let maxSignatureBytes = 1024

    /// Decode a `.sig` asset: base64 text (whitespace tolerated) of
    /// the 64-byte Ed25519 signature. Anything else is rejected.
    static func decodeSignatureAsset(_ data: Data) throws -> Data {
        guard data.count <= maxSignatureBytes,
              let text = String(data: data, encoding: .utf8) else {
            throw UpdateVerificationError.invalidSignatureLength
        }
        let cleaned = text.filter { !$0.isWhitespace }
        guard let signature = Data(base64Encoded: cleaned),
              signature.count == 64 else {
            throw UpdateVerificationError.invalidSignatureLength
        }
        return signature
    }

    static func embeddedPublicKey() throws -> Data {
        guard let data = Data(base64Encoded: embeddedPublicKeyBase64),
              data.count == 32 else {
            throw UpdateVerificationError.publicKeyNotConfigured
        }
        return data
    }

    /// One trusted signing key: its fingerprint (`key_id` in
    /// the manifest) plus the raw 32-byte Ed25519 public key.
    struct TrustedKey: Equatable {
        let keyID: String
        let publicKey: Data

        init(publicKey: Data) {
            self.keyID = UpdateVerification.keyID(forPublicKey: publicKey)
            self.publicKey = publicKey
        }
    }

    /// Ordered list of trusted signing keys, newest last.
    /// Exactly one entry today — the current release key, which
    /// is unchanged. A future planned rotation ships a build
    /// whose list adds the successor key before manifests start
    /// being signed with it, so existing installs can verify
    /// the transition in-band (updater-design.md, key
    /// lifecycle). Never add a key here that is not also
    /// generated and stored offline by the maintainer.
    static let trustedPublicKeysBase64: [String] = [
        embeddedPublicKeyBase64,
    ]

    static func trustedKeys() throws -> [TrustedKey] {
        let keys = try trustedPublicKeysBase64.map { base64 -> TrustedKey in
            guard let data = Data(base64Encoded: base64),
                  data.count == 32 else {
                throw UpdateVerificationError.publicKeyNotConfigured
            }
            return TrustedKey(publicKey: data)
        }
        guard !keys.isEmpty else {
            throw UpdateVerificationError.publicKeyNotConfigured
        }
        return keys
    }

    /// Short fingerprint identifying a signing key in the
    /// manifest's `key_id`: lowercase hex of the first 8 bytes
    /// of SHA-256 over the raw public key (16 hex characters).
    /// It only selects which trusted key must verify; the
    /// signature check itself is the security decision.
    /// Scripts/sign-manifest.swift computes the identical
    /// value — keep the two in sync.
    static func keyID(forPublicKey publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Verify signature over the exact manifest bytes against a
    /// single trusted key, then validate every field.
    static func verifyManifest(data: Data,
                               signature: Data,
                               publicKey: Data,
                               currentVersion: String,
                               systemVersion: String) throws -> UpdateManifest {
        try verifyManifest(data: data, signature: signature,
                           trustedKeys: [TrustedKey(publicKey: publicKey)],
                           currentVersion: currentVersion,
                           systemVersion: systemVersion)
    }

    /// Verify signature over the exact manifest bytes, then validate
    /// every field. Throws a typed error on the first failure; on
    /// success returns the parsed manifest. Nothing is downloaded or
    /// opened here.
    ///
    /// Key selection: a manifest carrying `key_id` must name a
    /// trusted key, and the signature must verify under exactly
    /// that key — an unknown `key_id` rejects outright, and a
    /// signature from any other key (trusted or not) is a
    /// mismatch. A manifest without `key_id` (published before
    /// rotation readiness) verifies against the trusted list,
    /// which holds exactly one key today.
    static func verifyManifest(data: Data,
                               signature: Data,
                               trustedKeys: [TrustedKey],
                               currentVersion: String,
                               systemVersion: String) throws -> UpdateManifest {
        guard data.count <= maxManifestBytes else {
            throw UpdateVerificationError.malformedManifest
        }
        guard !trustedKeys.isEmpty else {
            throw UpdateVerificationError.publicKeyNotConfigured
        }
        // Every trusted key must be well-formed, and its stated
        // fingerprint must match the key bytes, so a `key_id`
        // can never select a key other than the one it names.
        var keysByID: [String: Curve25519.Signing.PublicKey] = [:]
        for trusted in trustedKeys {
            guard trusted.publicKey.count == 32,
                  trusted.keyID == keyID(forPublicKey: trusted.publicKey),
                  let key = try? Curve25519.Signing.PublicKey(
                    rawRepresentation: trusted.publicKey) else {
                throw UpdateVerificationError.invalidPublicKey
            }
            keysByID[trusted.keyID] = key
        }
        guard signature.count == 64 else {
            throw UpdateVerificationError.invalidSignatureLength
        }
        // The manifest is parsed before its signature is checked
        // only to read `key_id` for key selection; no field is
        // trusted or acted on until the signature verifies over
        // the exact bytes below.
        let parsed = try? JSONDecoder().decode(UpdateManifest.self,
                                               from: data)
        if let keyID = parsed?.keyID {
            guard let key = keysByID[keyID] else {
                throw UpdateVerificationError.unknownKeyID(keyID)
            }
            guard key.isValidSignature(signature, for: data) else {
                throw UpdateVerificationError.signatureMismatch
            }
        } else {
            // No key_id (or unparseable bytes): any trusted key
            // may verify. If none does, it is a signature
            // mismatch — including for tampered bytes that no
            // longer parse. Signed-but-malformed bytes fall
            // through to the malformed-manifest error below.
            guard keysByID.values.contains(where: {
                $0.isValidSignature(signature, for: data)
            }) else {
                throw UpdateVerificationError.signatureMismatch
            }
        }
        guard let manifest = parsed else {
            throw UpdateVerificationError.malformedManifest
        }
        try validate(manifest, currentVersion: currentVersion,
                     systemVersion: systemVersion)
        return manifest
    }

    static func validate(_ manifest: UpdateManifest,
                         currentVersion: String,
                         systemVersion: String) throws {
        guard manifest.schemaVersion == supportedSchemaVersion else {
            throw UpdateVerificationError.unknownSchemaVersion(manifest.schemaVersion)
        }
        guard manifest.product == expectedProduct else {
            throw UpdateVerificationError.wrongProduct(manifest.product)
        }
        let manifestVersion = try parseVersion(manifest.version)
        let current = try parseVersion(currentVersion)
        guard compare(manifestVersion, current) == .orderedDescending else {
            throw UpdateVerificationError.downgradeOrSameVersion(
                manifest: manifest.version, current: currentVersion)
        }
        let minimum = try parseVersion(manifest.minimumMacOS)
        let system = try parseVersion(systemVersion)
        guard compare(system, minimum) != .orderedAscending else {
            throw UpdateVerificationError.minimumMacOSTooHigh(
                required: manifest.minimumMacOS, system: systemVersion)
        }
        guard !manifest.artifacts.isEmpty else {
            throw UpdateVerificationError.noArtifacts
        }
        for artifact in manifest.artifacts {
            try validate(artifact, manifestVersion: manifest.version)
        }
    }

    static func validate(_ artifact: UpdateManifest.Artifact,
                         manifestVersion: String) throws {
        // Filename: plain basename, expected naming, no traversal.
        // Stable filename: releases/latest/download/NexTerm-MacOS.dmg
        let allowedNames = ["NexTerm-MacOS.dmg"]
        guard allowedNames.contains(artifact.filename) else {
            throw UpdateVerificationError.malformedArtifact(artifact.filename)
        }
        guard allowedArchitectures.contains(artifact.architecture) else {
            throw UpdateVerificationError.malformedArtifact(artifact.architecture)
        }
        guard artifact.size > 0 else {
            throw UpdateVerificationError.malformedArtifact("size")
        }
        guard artifact.size <= maxDownloadBytes else {
            throw UpdateVerificationError.artifactTooLarge(
                size: artifact.size, cap: maxDownloadBytes)
        }
        guard isLowercaseHexSHA256(artifact.sha256) else {
            throw UpdateVerificationError.malformedArtifact("sha256")
        }
        try validateArtifactURL(artifact.url,
                                manifestVersion: manifestVersion,
                                filename: artifact.filename)
    }

    /// The manifest-recorded URL must be exactly the trusted GitHub
    /// release-download URL for this version and filename: HTTPS,
    /// host github.com, no credentials, query, or fragment.
    static func validateArtifactURL(_ urlString: String,
                                    manifestVersion: String,
                                    filename: String) throws {
        let expected = trustedDownloadPrefix
            + "v\(manifestVersion)/\(filename)"
        guard urlString == expected,
              let url = URL(string: urlString),
              url.scheme == "https",
              url.host == "github.com",
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            throw UpdateVerificationError.untrustedURL(urlString)
        }
    }

    /// Pick the universal artifact when present, else the first.
    static func selectArtifact(
        from manifest: UpdateManifest) -> UpdateManifest.Artifact? {
        manifest.artifacts.first { $0.architecture == "universal" }
            ?? manifest.artifacts.first
    }

    /// Verify downloaded bytes against the signed artifact entry:
    /// exact size first (catches truncation), then SHA-256.
    static func verifyArtifact(data: Data,
                               artifact: UpdateManifest.Artifact) throws {
        guard Int64(data.count) <= maxDownloadBytes else {
            throw UpdateVerificationError.artifactTooLarge(
                size: Int64(data.count), cap: maxDownloadBytes)
        }
        guard Int64(data.count) == artifact.size else {
            throw UpdateVerificationError.artifactSizeMismatch(
                expected: artifact.size, actual: Int64(data.count))
        }
        guard sha256Hex(data) == artifact.sha256 else {
            throw UpdateVerificationError.checksumMismatch
        }
    }

    /// Streaming variant for a downloaded file: hashes in chunks so a
    /// 100 MB artifact is never fully loaded into memory.
    static func verifyArtifactFile(
        at fileURL: URL,
        artifact: UpdateManifest.Artifact) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            total += Int64(chunk.count)
            guard total <= maxDownloadBytes else {
                throw UpdateVerificationError.artifactTooLarge(
                    size: total, cap: maxDownloadBytes)
            }
            hasher.update(data: chunk)
        }
        guard total == artifact.size else {
            throw UpdateVerificationError.artifactSizeMismatch(
                expected: artifact.size, actual: total)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == artifact.sha256 else {
            throw UpdateVerificationError.checksumMismatch
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isLowercaseHexSHA256(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy {
            ("0"..."9").contains($0) || ("a"..."f").contains($0)
        }
    }

    /// Strict dotted-numeric version: 2–4 numeric components, no
    /// prefix, no suffix. "1.1.0" and "13.0" pass; "v1.1", "1.1.x",
    /// "1.1.0-beta", "" fail.
    static func parseVersion(_ s: String) throws -> [Int] {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count) else {
            throw UpdateVerificationError.malformedVersion(s)
        }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isNumber }),
                  let value = Int(part) else {
                throw UpdateVerificationError.malformedVersion(s)
            }
            numbers.append(value)
        }
        return numbers
    }

    static func compare(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y {
                return x < y ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}
