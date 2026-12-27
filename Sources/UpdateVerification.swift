import Foundation
import CryptoKit

// Update verification core (Roadmap Tasks 3-4).
//
// Pure, testable verification logic for the signed-manifest updater,
// wired into UpdateChecker (Task 4). No Cocoa dependency.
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
    let artifacts: [Artifact]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case product
        case version
        case minimumMacOS = "minimum_macos"
        case artifacts
    }
}

enum UpdateVerificationError: Error, Equatable {
    case publicKeyNotConfigured
    case invalidPublicKey
    case invalidSignatureLength
    case signatureMismatch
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
    /// lives only in Liam's Mac Keychain (generated 2026-12-27 via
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

    /// Verify signature over the exact manifest bytes, then validate
    /// every field. Throws a typed error on the first failure; on
    /// success returns the parsed manifest. Nothing is downloaded or
    /// opened here.
    static func verifyManifest(data: Data,
                               signature: Data,
                               publicKey: Data,
                               currentVersion: String,
                               systemVersion: String) throws -> UpdateManifest {
        guard data.count <= maxManifestBytes else {
            throw UpdateVerificationError.malformedManifest
        }
        guard publicKey.count == 32,
              let key = try? Curve25519.Signing.PublicKey(
                rawRepresentation: publicKey) else {
            throw UpdateVerificationError.invalidPublicKey
        }
        guard signature.count == 64 else {
            throw UpdateVerificationError.invalidSignatureLength
        }
        guard key.isValidSignature(signature, for: data) else {
            throw UpdateVerificationError.signatureMismatch
        }
        let manifest: UpdateManifest
        do {
            manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
        } catch {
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
        let allowedNames = [
            "NexTerm-\(manifestVersion).dmg",
            "NexTerm-\(manifestVersion)-universal.dmg",
        ]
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
    /// prefix, no suffix. "2.9.0" and "13.0" pass; "v2.9", "2.9.x",
    /// "2.9.0-beta", "" fail. (The current runtime updater's lenient
    /// compare, which maps non-numeric parts to 0, is not reused.)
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
