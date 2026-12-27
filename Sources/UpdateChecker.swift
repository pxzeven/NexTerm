import Cocoa

// Check for Updates via public GitHub Releases with cryptographic
// verification (Roadmap Task 4, design: Documentation/updater-design.md).
//
// Flow: latest release -> find update-manifest.json +
// update-manifest.json.sig assets -> verify Ed25519 signature over the
// exact manifest bytes with the embedded public key -> validate
// manifest fields -> only then offer the update. On Download: fetch
// the DMG to a temp file, enforce the size cap, verify exact size +
// SHA-256 (streaming) against the signed manifest, and ONLY then move
// it to ~/Downloads and open it. Any failure leaves the installed app
// untouched and never opens an unverified file. Releases without a
// signed manifest are refused — there is no unverified fallback.

/// Refuses redirects to non-HTTPS URLs. GitHub redirects release
/// downloads to release-assets.githubusercontent.com (HTTPS); that
/// target is untrusted transport — acceptance is decided by the
/// signature/hash, not by where bytes came from — but a downgrade to
/// plain HTTP is never followed.
private final class HTTPSRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

enum UpdateChecker {
    /// GitHub repo that hosts releases. Change here only.
    static let updateRepo = "pxzeven/NexTerm"

    private static let lastCheckKey = "NexTermLastUpdateCheck"
    private static let skippedKey = "NexTermSkippedVersion"
    private static var checking = false

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? nexTermVersion
    }

    private static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Auto-check on launch: at most once per 24h, silent unless a
    /// newer (non-skipped) verified version exists.
    static func checkOnLaunchIfNeeded() {
        guard SettingsStore.shared.autoCheckUpdates else { return }
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        check(manual: false)
    }

    static func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: lastCheckKey)
        let url = URL(string:
            "https://api.github.com/repos/\(updateRepo)/releases/latest")!
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json",
                     forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let guard_ = HTTPSRedirectGuard()
        let session = URLSession(configuration: .default,
                                 delegate: guard_, delegateQueue: nil)
        session.dataTask(with: req) { data, response, error in
            DispatchQueue.main.async {
                _ = guard_ // keep delegate alive until completion
                handleRelease(data: data, response: response,
                              error: error, manual: manual)
            }
        }.resume()
    }

    // MARK: - Stage 1: latest release metadata

    private static func handleRelease(data: Data?,
                                      response: URLResponse?,
                                      error: Error?, manual: Bool) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard error == nil, status == 200, let data = data,
              let obj = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let tag = obj["tag_name"] as? String else {
            checking = false
            if manual {
                let reason = error?.localizedDescription
                    ?? (status == 404
                        ? "No releases found yet."
                        : "GitHub returned HTTP \(status).")
                alert(title: "Couldn't Check for Updates",
                      body: reason, buttons: ["OK"])
            }
            return
        }
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // Strict version parse; malformed tags are refused, not guessed.
        guard let latestParts = try? UpdateVerification.parseVersion(latest),
              let currentParts = try? UpdateVerification.parseVersion(
                currentVersion) else {
            checking = false
            if manual {
                alert(title: "Couldn't Check for Updates",
                      body: "The latest release has an unrecognized "
                          + "version tag (\(tag)). Nothing was downloaded.",
                      buttons: ["OK"])
            }
            return
        }
        guard UpdateVerification.compare(latestParts, currentParts)
                == .orderedDescending else {
            checking = false
            if manual {
                alert(title: "You're Up to Date",
                      body: "NexTerm \(currentVersion) is the latest version.",
                      buttons: ["OK"])
            }
            return
        }
        // A newer release exists. It must carry a signed manifest —
        // old/unsigned releases are refused, never downloaded.
        let assets = obj["assets"] as? [[String: Any]] ?? []
        func assetURL(_ name: String) -> URL? {
            guard let asset = assets.first(where: {
                ($0["name"] as? String) == name
            }), let urlString = asset["browser_download_url"] as? String,
                  urlString == UpdateVerification.trustedDownloadPrefix
                      + "v\(latest)/\(name)",
                  let url = URL(string: urlString) else { return nil }
            return url
        }
        guard let manifestURL = assetURL(
                UpdateVerification.manifestAssetName),
              let signatureURL = assetURL(
                UpdateVerification.signatureAssetName) else {
            checking = false
            if manual {
                alert(title: "Update Cannot Be Verified",
                      body: "NexTerm \(latest) is available, but the "
                          + "release has no signed update manifest, so "
                          + "NexTerm will not download it. Nothing was "
                          + "downloaded.",
                      buttons: ["OK"])
            }
            return
        }
        let notes = (obj["body"] as? String) ?? ""
        fetchManifest(manifestURL: manifestURL,
                      signatureURL: signatureURL,
                      expectedVersion: latest,
                      notes: notes, manual: manual)
    }

    // MARK: - Stage 2: fetch + verify signed manifest

    private static func fetchManifest(manifestURL: URL,
                                      signatureURL: URL,
                                      expectedVersion: String,
                                      notes: String, manual: Bool) {
        fetchCapped(manifestURL,
                    cap: UpdateVerification.maxManifestBytes) { manifestData in
            guard let manifestData = manifestData else {
                checking = false
                if manual {
                    alert(title: "Update Cannot Be Verified",
                          body: "The signed update manifest could not "
                              + "be downloaded. Nothing was downloaded.",
                          buttons: ["OK"])
                }
                return
            }
            fetchCapped(signatureURL,
                        cap: UpdateVerification.maxSignatureBytes) { sigData in
                checking = false
                guard let sigData = sigData else {
                    if manual {
                        alert(title: "Update Cannot Be Verified",
                              body: "The update signature could not be "
                                  + "downloaded. Nothing was downloaded.",
                              buttons: ["OK"])
                    }
                    return
                }
                verifyAndOffer(manifestData: manifestData,
                               signatureData: sigData,
                               expectedVersion: expectedVersion,
                               notes: notes, manual: manual)
            }
        }
    }

    /// Download small data with a hard size cap. Completion runs on
    /// the main queue; nil means any failure (network, HTTP, cap).
    private static func fetchCapped(_ url: URL, cap: Int,
                                    completion: @escaping (Data?) -> Void) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let guard_ = HTTPSRedirectGuard()
        let session = URLSession(configuration: .default,
                                 delegate: guard_, delegateQueue: nil)
        session.dataTask(with: req) { data, response, error in
            DispatchQueue.main.async {
                _ = guard_
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard error == nil, status == 200, let data = data,
                      data.count <= cap else {
                    completion(nil)
                    return
                }
                completion(data)
            }
        }.resume()
    }

    private static func verifyAndOffer(manifestData: Data,
                                       signatureData: Data,
                                       expectedVersion: String,
                                       notes: String, manual: Bool) {
        let manifest: UpdateManifest
        do {
            let signature = try UpdateVerification.decodeSignatureAsset(
                signatureData)
            let publicKey = try UpdateVerification.embeddedPublicKey()
            manifest = try UpdateVerification.verifyManifest(
                data: manifestData, signature: signature,
                publicKey: publicKey, currentVersion: currentVersion,
                systemVersion: systemVersion)
            // The signed manifest must describe the release it was
            // fetched from — no mixing manifests across releases.
            guard manifest.version == expectedVersion else {
                throw UpdateVerificationError.malformedManifest
            }
        } catch {
            if manual {
                alert(title: "Update Cannot Be Verified",
                      body: "The update signature or manifest did not "
                          + "verify (\(describe(error))). NexTerm will "
                          + "not download it. Nothing was downloaded.",
                      buttons: ["OK"])
            }
            return
        }
        if !manual,
           UserDefaults.standard.string(forKey: skippedKey)
               == manifest.version {
            return
        }
        guard let artifact = UpdateVerification.selectArtifact(
            from: manifest) else {
            if manual {
                alert(title: "Update Cannot Be Verified",
                      body: "The signed manifest lists no usable "
                          + "download. Nothing was downloaded.",
                      buttons: ["OK"])
            }
            return
        }
        let trimmed = notes.count > 600
            ? String(notes.prefix(600)) + "…" : notes
        let choice = alert(
            title: "NexTerm \(manifest.version) Is Available",
            body: "You have \(currentVersion). This update is signed "
                + "and will be verified before it opens."
                + (trimmed.isEmpty ? "" : "\n\n" + trimmed),
            buttons: ["Download", "Later", "Skip This Version"])
        switch choice {
        case 0: download(artifact: artifact)
        case 2:
            UserDefaults.standard.set(manifest.version,
                                      forKey: skippedKey)
        default: break
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let e = error as? UpdateVerificationError else {
            return "verification failed"
        }
        switch e {
        case .signatureMismatch: return "signature mismatch"
        case .invalidSignatureLength: return "malformed signature"
        case .malformedManifest: return "malformed manifest"
        case .unknownSchemaVersion(let v): return "unknown schema \(v)"
        case .wrongProduct: return "wrong product"
        case .malformedVersion: return "malformed version"
        case .downgradeOrSameVersion: return "not newer than installed"
        case .minimumMacOSTooHigh(let required, _):
            return "requires macOS \(required)"
        case .untrustedURL: return "untrusted download URL"
        case .artifactTooLarge: return "download too large"
        case .artifactSizeMismatch: return "download size mismatch"
        case .checksumMismatch: return "checksum mismatch"
        case .noArtifacts, .malformedArtifact:
            return "malformed artifact entry"
        case .publicKeyNotConfigured, .invalidPublicKey:
            return "signing key not configured"
        }
    }

    // MARK: - Stage 3: download DMG, verify, only then open

    private static func download(artifact: UpdateManifest.Artifact) {
        guard let url = URL(string: artifact.url) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 300
        let guard_ = HTTPSRedirectGuard()
        let session = URLSession(configuration: .default,
                                 delegate: guard_, delegateQueue: nil)
        session.downloadTask(with: req) { tmp, response, error in
            DispatchQueue.main.async {
                _ = guard_
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard error == nil, let tmp = tmp, status == 200 else {
                    if let tmp = tmp {
                        try? FileManager.default.removeItem(at: tmp)
                    }
                    alert(title: "Download Failed",
                          body: error?.localizedDescription
                              ?? "GitHub returned HTTP \(status).",
                          buttons: ["OK"])
                    return
                }
                // Verify exact size + SHA-256 against the signed
                // manifest BEFORE the file reaches ~/Downloads or
                // is opened. Failure deletes the temp file.
                do {
                    try UpdateVerification.verifyArtifactFile(
                        at: tmp, artifact: artifact)
                } catch {
                    try? FileManager.default.removeItem(at: tmp)
                    alert(title: "Update Verification Failed",
                          body: "The downloaded file did not match the "
                              + "signed manifest (\(describe(error))). "
                              + "It was deleted and not opened. Your "
                              + "installed NexTerm is unchanged.",
                          buttons: ["OK"])
                    return
                }
                let dest = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Downloads/\(artifact.filename)")
                try? FileManager.default.removeItem(at: dest)
                do {
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    NSWorkspace.shared.open(dest)
                    alert(title: "Update Downloaded & Verified",
                          body: "Signature and checksum verified. Drag "
                              + "NexTerm into Applications to finish "
                              + "updating, then reopen it.",
                          buttons: ["OK"])
                } catch {
                    try? FileManager.default.removeItem(at: tmp)
                    alert(title: "Download Failed",
                          body: error.localizedDescription, buttons: ["OK"])
                }
            }
        }.resume()
    }

    @discardableResult
    private static func alert(title: String, body: String,
                              buttons: [String]) -> Int {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = body
        a.alertStyle = .informational
        buttons.forEach { a.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
