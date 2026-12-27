# NexTerm — Updater Threat Model & Signed-Manifest Design (Roadmap Task 3)

Date: 2026-12-27 · App version at design time: 2.8.6 · Status:
**implemented in 2.8.7 (Roadmap Task 4).** The runtime updater
verifies the signed manifest before offering an update and verifies
size + SHA-256 before opening the DMG; unsigned releases are refused
with no fallback. The maintainer generated the release keypair on his Mac
(private key in his Keychain) and the public key is embedded in
`Sources/UpdateVerification.swift`.

## 1. Previous flow (replaced by Task 4 in 2.8.7)

`Sources/UpdateChecker.swift`:

1. Auto-check on launch, at most once per 24 h, Settings toggle default on
   (`:23-28`); manual check from the NexTerm menu.
2. `GET https://api.github.com/repos/pxzeven/NexTerm/releases/latest`
   unauthenticated (`:38-41`). While the repo is private this 404s and
   the updater is inert.
3. Parses `tag_name`, compares versions leniently — non-numeric parts
   become 0 (`:142-153`) — and shows release notes.
4. On Download: takes the **first** asset whose name ends in `.dmg`
   (`:95-98`), downloads its `browser_download_url` **as-is, host and
   scheme unchecked** (`:99-103`), with a 120 s timeout but **no size
   cap and no expected-size check** (`:111-113`).
5. Moves the file to `~/Downloads/NexTerm-<version>.dmg` and opens it
   with `NSWorkspace.shared.open` (`:124-128`) — **no checksum, no
   signature, no publisher verification of any kind**. The user then
   drag-installs manually; the running app is never overwritten.

Error handling is otherwise reasonable: HTTP status checked, manual
checks alert, auto-checks stay silent, failures keep the installed app.

## 2. Threat model

Assets: the user's Mac account (a terminal update that runs code is
full account compromise), the release signing key, update availability.

| Threat | Today | With this design |
|---|---|---|
| GitHub account/repo compromised; malicious release + DMG published | App downloads and opens it. **Full compromise path.** | Attacker lacks the offline Ed25519 private key, so the manifest signature fails; app refuses before opening anything. |
| Release asset swapped after publish (CDN/storage tampering) | Undetected. | SHA-256 in the signed manifest mismatches; refused. |
| MITM / hostile network | TLS to api.github.com is the only protection; download URL host unchecked. | TLS plus signature + hash; manifest URL must match the trusted prefix exactly. |
| Downgrade to an old vulnerable version | Possible if "latest" points backwards. | Manifest version must be strictly greater than the running version. |
| Oversized / truncated download (disk fill, partial DMG) | No cap, no size check. | 100 MB hard cap; exact size verified before hashing. |
| Wrong product / future schema confusion | Tag string only. | `product` must be `NexTerm`; unknown `schema_version` refused. |
| Manifest requires newer macOS than the user has | Not modelled. | `minimum_macos` checked against the running system. |
| Signing key compromised | n/a | Worst case returns to today's exposure for users on builds trusting that key. Mitigated by offline storage + rotation plan (§5). |
| Update denial (404, offline, rate limit) | Alert (manual) / silent (auto). | Unchanged; installed app untouched. |

Out of scope: a compromised Mac or a replaced NexTerm binary (the
embedded public key is only as trustworthy as the installed app),
Apple-side Gatekeeper policy, and supply-chain attacks on the build
machine itself.

## 3. Trust boundaries

- **Trusted:** the installed NexTerm binary (including the embedded
  Ed25519 public key), macOS CryptoKit, the offline private key.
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
  "product": "NexTerm",
  "version": "2.9.0",
  "minimum_macos": "13.0",
  "artifacts": [
    {
      "filename": "NexTerm-MacOS.dmg",
      "url": "https://github.com/pxzeven/NexTerm/releases/download/v2.9.0/NexTerm-MacOS.dmg",
      "sha256": "LOWERCASE_HEX_SHA256",
      "size": 1234567,
      "architecture": "universal"
    }
  ]
}
```

Verification (`Sources/UpdateVerification.swift`, pure Foundation +
CryptoKit, no Cocoa — testable standalone):

1. Manifest ≤ 64 KB; signature exactly 64 bytes; public key 32 bytes.
2. `Curve25519.Signing.PublicKey.isValidSignature` over the raw bytes
   (CryptoKit, available since macOS 10.15; target is 13.0).
3. Parse; require `schema_version == 1`, `product == "NexTerm"`.
4. Strict dotted-numeric versions (2–4 components; `v2.9`, `2.9.x`,
   `2.9.0-beta` rejected — the current lenient compare is not reused).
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
   where the bytes came from. (Task 4 should still refuse redirects
   to non-HTTPS.)
7. Downloaded file: exact size first (catches truncation), then
   streaming SHA-256 compare. Only then may the DMG be opened.

All failures are typed `UpdateVerificationError` cases so Task 4 can
show precise messages and tests can assert exact reasons.

**What the signature proves — and does not.** It proves the release
was authorized by whoever holds the NexTerm release private key. It
does **not** mean Apple identified the developer or notarized the
app; Gatekeeper warnings on downloaded copies remain possible and
the README keeps saying so. A checksum fetched from the same server
as the artifact would prove nothing — the signature over the
manifest is what makes the checksum meaningful.

## 5. Key lifecycle

**Done (2026-12-27):** The maintainer generated the real keypair on his Mac
and shared only the public key, now embedded as
`UpdateVerification.embeddedPublicKeyBase64`. The generation flow
below remains the documented procedure for rotation/recovery.

Generate — double-click **`make-release-key.command`** in the repo
root. It is Swift/CryptoKit-only (macOS ships LibreSSL, whose
Ed25519 support is unreliable — an earlier OpenSSL-based version
failed on the maintainer's Mac and was replaced; no external crypto tools are
used). It generates the Ed25519 keypair with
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

**Key format (contract for Task 4 tooling):** the Keychain item's
value is the base64 encoding of the 32-byte raw Ed25519 seed
(`Curve25519.Signing.PrivateKey.rawRepresentation`); the backup
file contains the same base64 string plus a newline. The Task 4
signing script reads the Keychain item, base64-decodes it, and
reconstructs the key with
`Curve25519.Signing.PrivateKey(rawRepresentation:)`. The public key
embedded in the app is the base64 of
`publicKey.rawRepresentation` (44 chars).

- **Storage:** primary copy in the maintainer's Mac Keychain (the release
  tooling reads it from there, so he never handles the key file);
  one backup copy in a password manager secure note or encrypted
  USB, in a different place. Never in Git, never in chat, never on
  the build VM. CI signing only via a tightly scoped secret store
  if/when releases are automated — not in ordinary test jobs, never
  available to fork PRs. If both copies are lost, recovery is the
  compromise/recovery path below (new keypair + manually distributed
  build); the installed app keeps working, only signed updates stop.
- **Rotation (planned):** ship a build trusting both old and new
  public keys, publish one release signed with the old key announcing
  nothing (users just update), then sign subsequent releases with the
  new key; drop the old key two releases later. The verification
  core takes the public key as a parameter, so dual-key support is a
  small Task-4-era change when needed.
- **Compromise/recovery:** if the private key leaks, anyone can sign
  a malicious manifest for builds trusting that key. Recovery is a
  new keypair + a manually distributed build (GitHub release + README
  notice) embedding the new public key; old builds cannot be
  remotely re-keyed. This is why offline storage matters more than
  any code here.

## 6. Release process (implemented)

1. Bump version, then double-click `release.command`.
2. `make-dmg.sh` builds the universal app + DMG, then runs
   `Scripts/sign-manifest.swift`: reads the Keychain release key,
   computes DMG SHA-256 + size, writes `update-manifest.json`
   (§4 schema), signs the exact bytes, self-verifies against the
   public half, writes `update-manifest.json.sig` (base64 text).
   Missing key or any signing failure fails the release loudly.
3. Upload DMG + `update-manifest.json` + `update-manifest.json.sig`
   as assets of release `v<version>`; publish.
7. Smoke-test: previous build's Check for Updates offers, downloads,
   verifies, and opens the DMG; a deliberately corrupted asset is
   refused (test in a draft release, not production).

## 7. Tests (this task)

`Tests/UpdateVerificationTests.swift` + `Tests/run-tests.sh`
(standalone `swiftc` harness; no SPM/Xcode project exists). The
Ed25519 keypair is generated in memory at runtime — test-only, never
shipped, no private key committed. Coverage: valid manifest/artifact,
invalid signature, tampered manifest, short signature, bad public
key, malformed JSON, unknown schema, wrong product, downgrade,
same-version, malformed versions, `minimum_macos` too high,
untrusted URLs (other host, http, other repo, query string, wrong
version path), path-traversal filename, unknown architecture,
malformed/uppercase SHA-256, oversized declared size, checksum
mismatch, truncated artifact, streaming file verify (valid +
corrupted), embedded-key parsing + foreign-signature rejection, signature-asset
base64 decoding.

**Honest status:** these tests have **not been run** — the dev
environment is a Linux VM without `swiftc`/CryptoKit. They were
written against the CryptoKit API and re-read carefully; first real
run is `./Tests/run-tests.sh` on the maintainer's Mac. No test pass is claimed
until that output exists.
