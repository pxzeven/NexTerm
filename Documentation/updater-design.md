# NexTerm — Updater Threat Model & Signed-Manifest Design

Status: **implemented and shipped in 1.0.0; hardened in 1.0.1**
(streaming download caps, `key_id` + trust-list rotation
readiness — design in §5, current key unchanged). The runtime
updater verifies the signed manifest before offering an update
and verifies size + SHA-256 before opening the DMG; unsigned
releases are refused with no fallback. The release private key
lives in the maintainer's macOS Keychain and the trusted public
keys are embedded in `Sources/UpdateVerification.swift`.

## 1. Current flow

`Sources/UpdateChecker.swift`:

1. Auto-check on launch, at most once per 24 h, Settings toggle
   default on; manual check from the NexTerm menu.
2. `GET https://api.github.com/repos/pxzeven/NexTerm/releases/latest`
   unauthenticated (public repo).
3. Finds the `update-manifest.json` and `update-manifest.json.sig`
   assets, downloads them with size caps enforced **during**
   transfer (below), and verifies the Ed25519 signature over the
   exact manifest bytes with the trusted embedded public key the
   manifest's `key_id` names (§4, §5). Manifest fields are then
   validated (product, schema, strictly-newer version, minimum
   macOS, trusted artifact URL).
4. Only then is the update offered. On Download, the DMG is fetched
   to a temporary file capped at the exact signed artifact size
   during transfer (100 MB hard cap in the manifest rules),
   exact size and streaming SHA-256 are verified against the
   signed manifest, and only on success is it moved to
   ~/Downloads and opened for manual drag-install. Any failure
   leaves the installed app untouched and never opens an
   unverified file.

**Streaming caps (1.0.1).** Manifest, signature and DMG downloads
are delegate-based (`URLSessionDataDelegate` /
`URLSessionDownloadDelegate` in `Sources/UpdateChecker.swift`,
with the HTTPS redirect guard kept as task delegate). A response
declaring more bytes than the cap — or, for the DMG, than the
signed `artifact.size` — is refused when the response arrives,
and the task is cancelled the moment cumulative bytes exceed
the limit, so retained memory and the temp file stay bounded
even if `Content-Length` lies or is absent (chunked). Cancelling
deletes the temp file and surfaces the same failure alerts as
before (auto-check stays silent); verification order and the
trust model are unchanged, and nothing unverified is ever
opened.

## 2. Threat model

Assets: the user's Mac account (a terminal update that runs code is
full account compromise), the release signing key, update availability.

| Threat | Without verification | With this design |
|---|---|---|
| GitHub account/repo compromised; malicious release + DMG published | Without signature verification the app would download and open it. **Full compromise path.** | Attacker lacks the offline Ed25519 private key, so the manifest signature fails; app refuses before opening anything. |
| Release asset swapped after publish (CDN/storage tampering) | Undetected. | SHA-256 in the signed manifest mismatches; refused. |
| MITM / hostile network | TLS to api.github.com is the only protection; download URL host unchecked. | TLS plus signature + hash; manifest URL must match the trusted prefix exactly. |
| Downgrade to an old vulnerable version | Possible if "latest" points backwards. | Manifest version must be strictly greater than the running version. |
| Oversized / truncated download (disk fill, partial DMG) | No cap, no size check. | Caps enforced during transfer (cancel past the limit, §1); 100 MB hard cap; exact size verified before hashing. |
| Wrong product / future schema confusion | Tag string only. | `product` must be `NexTerm`; unknown `schema_version` refused. |
| Manifest requires newer macOS than the user has | Not modelled. | `minimum_macos` checked against the running system. |
| Signing key compromised | n/a | Worst case returns to unverified-update exposure for users on builds trusting that key. Mitigated by offline storage + rotation plan (§5). |
| Update denial (404, offline, rate limit) | Alert (manual) / silent (auto). | Unchanged; installed app untouched. |

Out of scope: a compromised Mac or a replaced NexTerm binary (the
embedded public key is only as trustworthy as the installed app),
Apple-side Gatekeeper policy, and supply-chain attacks on the build
machine itself.

## 3. Trust boundaries

- **Trusted:** the installed NexTerm binary (including the embedded
  Ed25519 trust list of public keys), macOS CryptoKit, the
  offline private key.
- **Untrusted transport:** GitHub (API, release assets, redirects),
  the network, DNS, TLS endpoints. GitHub is a delivery mechanism,
  not a trust root — that is the whole point of the signature.
- **User decision point stays:** even after verification passes, the
  DMG is opened for manual drag-install; the updater never silently
  overwrites the running app.

## 4. Signed manifest design

Each release publishes three assets: the DMG, `update-manifest.json`,
and `update-manifest.json.sig` (detached Ed25519 signature over the
**exact manifest bytes** — no canonicalization step to get wrong).

```json
{
  "schema_version": 1,
  "key_id": "0123456789abcdef",
  "product": "NexTerm",
  "version": "1.1.0",
  "minimum_macos": "13.0",
  "artifacts": [
    {
      "filename": "NexTerm-MacOS.dmg",
      "url": "https://github.com/pxzeven/NexTerm/releases/download/v1.1.0/NexTerm-MacOS.dmg",
      "sha256": "LOWERCASE_HEX_SHA256",
      "size": 1234567,
      "architecture": "universal"
    }
  ]
}
```

`key_id` (schema v1, added in 1.0.1) is the signing key's
fingerprint: lowercase hex of the first 8 bytes of SHA-256 over
the raw public key (16 hex characters), computed identically by
`UpdateVerification.keyID(forPublicKey:)` and
`Scripts/sign-manifest.swift`. It only selects which trusted
key must verify; the signature check is the security decision.
Manifests published before 1.0.1 have no `key_id` and remain
valid (below).

Verification (`Sources/UpdateVerification.swift`, pure Foundation +
CryptoKit, no Cocoa — testable standalone):

1. Manifest ≤ 64 KB; signature exactly 64 bytes; every trusted
   public key 32 bytes, with a fingerprint matching its bytes.
2. Key selection: a manifest carrying `key_id` must name a
   trusted key, and the signature must verify under exactly
   that key — an unknown `key_id` rejects outright, and a
   signature from any other key (trusted or not) is a mismatch.
   A manifest without `key_id` verifies against the trusted
   list. `Curve25519.Signing.PublicKey.isValidSignature` over
   the raw bytes (CryptoKit, available since macOS 10.15;
   target is 13.0). No field is trusted or acted on until the
   signature verifies.
3. Parse; require `schema_version == 1`, `product == "NexTerm"`.
4. Strict dotted-numeric versions (2–4 components; `v1.1`, `1.1.x`,
   `1.1.0-beta` rejected).
   Manifest version must be **strictly greater** than the running
   version (downgrade/same refused); `minimum_macos` ≤ system version.
5. Every artifact: filename exactly `NexTerm-MacOS.dmg` (stable name so
   `releases/latest/download/NexTerm-MacOS.dmg` always works; no
   traversal), architecture in
   {universal, arm64, x86_64}, `0 < size ≤ 100 MB`, SHA-256 is 64
   lowercase hex chars.
6. Artifact URL must equal
   `https://github.com/pxzeven/NexTerm/releases/download/v<version>/<filename>`
   exactly — HTTPS, host `github.com`, no credentials/query/fragment.
   At download time GitHub redirects to
   `release-assets.githubusercontent.com`; that redirect is untrusted
   transport and needs no allowlist entry, because acceptance is
   decided by size + SHA-256 against the signed manifest, not by
   where the bytes came from. Redirects to non-HTTPS are refused.
7. Downloaded file: exact size first (catches truncation), then
   streaming SHA-256 compare. Only then may the DMG be opened.

All failures are typed `UpdateVerificationError` cases so the UI can
show precise messages and tests can assert exact reasons.

**What the signature proves — and does not.** It proves the release
was authorized by whoever holds the NexTerm release private key. It
does **not** mean Apple identified the developer or notarized the
app; Gatekeeper warnings on downloaded copies remain possible and
the README keeps saying so. A checksum fetched from the same server
as the artifact would prove nothing — the signature over the
manifest is what makes the checksum meaningful.

## 5. Key lifecycle

The maintainer generated the real keypair on the release Mac;
only the public key left that machine, now embedded as the sole
entry of the ordered trust list
`UpdateVerification.trustedPublicKeysBase64` (newest last). The
current key is unchanged by 1.0.1; what 1.0.1 adds is rotation
readiness (Phase A below). The generation flow below remains
the documented procedure for rotation/recovery.

Generate — double-click **`make-release-key.command`** in the repo
root. It is Swift/CryptoKit-only (macOS ships LibreSSL, whose
Ed25519 support is unreliable — no external crypto tools are used). It generates the Ed25519 keypair with
`Curve25519.Signing.PrivateKey`, stores the private key in the macOS
Keychain (service `com.liam.nexterm.release-key`, account
`release-signing`, `AfterFirstUnlockThisDeviceOnly`, via the
Security framework so the key never appears in a process argument),
self-tests sign/verify against the Keychain copy, and prints
**only** the raw 32-byte public key (base64) to embed in the app
for embedding. If a key already exists it refuses to silently
overwrite: it can re-show the existing public key, or overwrite
only after typing `OVERWRITE`. It also offers a one-time Desktop
backup export (`NexTerm-release-key-backup.txt`, `chmod 600`, never
overwrites an existing backup) with a warning to move it to a
password manager/USB and delete the Desktop copy. Errors are shown
in full, never suppressed.

**Key format (contract for the signing tooling):** the Keychain item's
value is the base64 encoding of the 32-byte raw Ed25519 seed
(`Curve25519.Signing.PrivateKey.rawRepresentation`); the backup
file contains the same base64 string plus a newline. The signing
script reads the Keychain item, base64-decodes it, and
reconstructs the key with
`Curve25519.Signing.PrivateKey(rawRepresentation:)`. The public key
embedded in the app is the base64 of
`publicKey.rawRepresentation` (44 chars).

- **Storage:** primary copy in the maintainer's Mac Keychain (the release
  tooling reads it from there, so the key file is never handled
  directly);
  one backup copy in a password manager secure note or encrypted
  USB, in a different place. Never in Git, never in chat, never on
  the build VM. CI signing only via a tightly scoped secret store
  if/when releases are automated — not in ordinary test jobs, never
  available to fork PRs. If both copies are lost, recovery is the
  compromise/recovery path below (new keypair + manually distributed
  build); the installed app keeps working, only signed updates stop.
- **Rotation, Phase A — dual-trust readiness (shipped in
  1.0.1, code only):** the single embedded key became an ordered
  trust list `[currentKey]` (one entry today) plus the manifest
  `key_id` field (§4). Every install ≥ 1.0.1 can therefore
  accept a future in-band transition. 1.0.0 installs remain
  single-key, which is fine: they can still update to 1.0.1
  signed by the current key. No key was generated, rotated or
  overwritten for this phase.
- **Rotation, Phase B — planned rotation (only when the
  maintainer decides):** generate keypair B offline (the
  `make-release-key.command` flow extended to a second Keychain
  item; key A untouched). Release N, signed by A with
  `key_id: A`, embeds trust list `[A, B]` and is the transition
  vehicle. Release N+1 is signed by B (`key_id: B`); installs
  that took N verify fine. Installs that skipped N cannot
  verify B, so either keep signing with A until adoption of
  the dual-trust build is judged sufficient, or dual-sign
  during the overlap window (specify the second signature
  asset's name before first use). Release N+2 drops A from the
  trust list; A is retired and kept offline. Maintainer
  decisions still open: pre-generate standby key B and store
  it separately, or generate it at rotation time; dual-sign
  overlap vs adoption-wait.
- **Compromise/loss, Phase C:** loss of A before Phase A
  shipped would have meant the old recovery (new key, manual
  download); after Phase A, loss is handled by Phase B if B
  was pre-generated and stored separately. Compromise is
  different and must be stated plainly: if A leaks, anyone can
  sign a malicious manifest for builds trusting A, and no
  signed in-band "revocation" or transition can be
  distinguished from an attacker-signed one. Recovery is
  out-of-band only — repo/README notice, new keypair, manually
  distributed build embedding the new public key; old builds
  cannot be remotely re-keyed. This is why offline storage
  (Keychain seed plus an encrypted offline backup in two
  places) matters more than any code here. Never commit a
  private key.

## 6. Release process (implemented)

1. Bump version, move the changelog's Unreleased entries under
   the new version in `CHANGELOG.md`, then double-click
   `release.command`. GitHub release notes copy from the
   changelog entry.
2. `make-dmg.sh` builds the universal app + DMG, then runs
   `Scripts/sign-manifest.swift`: reads the Keychain release key,
   computes DMG SHA-256 + size, writes `update-manifest.json`
   (§4 schema), signs the exact bytes, self-verifies against the
   public half, writes `update-manifest.json.sig` (base64 text).
   Missing key or any signing failure fails the release loudly.
3. Upload DMG + `update-manifest.json` + `update-manifest.json.sig`
   as assets of release `v<version>`; publish.
4. Smoke-test: previous build's Check for Updates offers, downloads,
   verifies, and opens the DMG; a deliberately corrupted asset is
   refused (test in a draft release, not production).

## 7. Tests

`Tests/UpdateVerificationTests.swift`, run by
`Tests/run-tests.sh` alongside the parser, Burmese-rendering,
PTY, agent-history and script-interpreter suites (standalone
`swiftc` harness; no SPM/Xcode project exists; CI runs the same
script, see `Documentation/engineering-baseline.md`). The
Ed25519 keypair is generated in memory at runtime — test-only,
never shipped, no private key committed. Coverage: valid
manifest/artifact, invalid signature, tampered manifest, short
signature, bad public key, malformed JSON, unknown schema,
wrong product, downgrade, same-version, malformed versions,
`minimum_macos` too high, untrusted URLs (other host, http,
other repo, query string, wrong version path), path-traversal
filename, unknown architecture, malformed/uppercase SHA-256,
oversized declared size, checksum mismatch, truncated
artifact, streaming file verify (valid + corrupted),
embedded-key parsing + foreign-signature rejection,
signature-asset base64 decoding, and (1.0.1) `key_id`
selection: matching `key_id` verifies, wrong/unknown `key_id`
rejected, a manifest without `key_id` still verifies against
the trust list.

Run them with `./Tests/run-tests.sh` on macOS.
