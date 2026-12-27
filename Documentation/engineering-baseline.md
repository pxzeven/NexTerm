# NexTerm — Engineering Baseline

Version: **1.0.0** · Repo: `pxzeven/NexTerm` (public) · Minimum macOS 13.0
Signing: ad-hoc only (no Apple Developer Program, not notarized — the
README states this plainly and documents the Gatekeeper right-click >
Open path; quarantine is never stripped and Gatekeeper is never
disabled).

## 1. Project structure and build process

Flat layout, no Xcode project, no Swift Package, no third-party
dependencies. Swift files import only system frameworks (Cocoa,
Foundation, CryptoKit).

| File | Role |
|---|---|
| `Sources/main.swift` | App/window/tab/split management, menus, script-file opening, About/What's New |
| `Sources/TerminalView.swift` | Grid rendering (incl. Burmese flow layout), input/IME, PTY I/O, search, links, zsh integration |
| `Sources/Terminal.swift` | VT parser + screen model, themes |
| `Sources/Sidebar.swift` | Agent-session sidebar (Codex/Claude/Pi) |
| `Sources/Settings.swift` | Settings store + panel |
| `Sources/UpdateChecker.swift` | GitHub Releases update check/download |
| `Sources/UpdateVerification.swift` | Signed-manifest verification core (pure Foundation + CryptoKit) |
| `Sources/pty.c` / `pty.h` | POSIX PTY spawn + winsize |
| `build-app.sh` | Compile + bundle + icon + ad-hoc sign + verify |
| `build.command` | Build + install to /Applications + launch (double-click) |
| `make-dmg.sh` / `release.command` | Production DMG + signed update manifest |
| `make-release-key.command` | One-time Ed25519 release-key setup (Keychain) |
| `Scripts/sign-manifest.swift` | Manifest creation + signing |
| `Tests/` | Standalone `swiftc` test harness for update verification |

Build facts:

- Single source of truth for the version: `nexTermVersion` in
  `Sources/main.swift`; `build-app.sh` reads it from there.
- Architectures: **universal** — compiles `arm64` and `x86_64`
  separately, merges with `lipo -create`, verifies both slices and
  fails otherwise.
- Bundle ID `com.liam.nexterm`. Document types register
  `.command/.sh/.zsh/.bash` at handler rank **Alternate** — the user
  opts in via Finder Get Info > Open With > Change All.
- Icon: `sips` + `iconutil` from `icon.png`; icon generation failure
  fails the build.
- Signing: ad-hoc. Signing errors are never suppressed, and
  `codesign --verify --deep --strict` runs after signing; a sign or
  verify failure aborts the build and deletes the partial app.
- DMG: always named `NexTerm-MacOS.dmg` (stable
  `releases/latest/download/NexTerm-MacOS.dmg` link), published
  together with `update-manifest.json` and
  `update-manifest.json.sig`.

## 2. Security and privacy posture

- **Updater:** downloads are accepted only against an Ed25519-signed
  manifest verified with the embedded public key; exact size and
  SHA-256 are verified before the DMG is opened. Unsigned releases
  are refused with no fallback. See `Documentation/updater-design.md`.
- **Agent history:** read locally only (`~/.codex/session_index.jsonl`,
  `~/.claude/history.jsonl`, `~/.pi/agent/sessions/`); nothing is
  uploaded. There is no per-provider disable toggle yet, and history
  files are read whole (no size cap) — both known gaps.
- **Logging:** no logging of terminal or agent content.
- **Network:** the only network calls in the app are the updater's
  GitHub Releases requests. Cmd+click links open in the browser with
  an http/https/mailto scheme allowlist.
- **Local writes:** zsh integration under `~/.nexterm/zdotdir/`
  (sources the user's files first, sets `COMBINING_CHARS`),
  Settings/UserDefaults, and verified update DMGs to ~/Downloads.
- **Resume safety:** session IDs are sanitized and paths
  single-quote escaped before being typed into a pane; resume runs
  only on explicit click/Return.
- **Parser limits:** CSI/OSC length caps, REP and scroll caps, an
  incoming-buffer cap, and chunked scrollback trimming bound flood
  behavior.

## 3. Burmese rendering

Same-style Burmese cells are grouped into a phrase, shaped whole via
CoreText, and drawn at natural width; following cells are
flow-shifted, with no width cap (a cap caused phrase shrinking).
Cursor placement inside a phrase uses exact prefix measurement.
Font fallback chain: Myanmar MN, Myanmar Sangam MN, Noto Sans
Myanmar, Padauk, Pyidaungsu. Known limit: the 3 pt below-baseline
reserve (Apple Terminal metric) can cramp descenders.

## 4. Tests

`Tests/UpdateVerificationTests.swift` + `Tests/run-tests.sh` cover
the signed-manifest verification core (signature, checksum, size,
host policy, downgrade refusal, malformed inputs). Run with
`./Tests/run-tests.sh` on macOS. There is no CI yet, and the
parser/PTY/Burmese rendering paths have no automated regression
tests — the largest remaining structural gap.

## 5. Known limitations

- Ad-hoc signed, not notarized; Gatekeeper warning on downloaded
  copies.
- No Sixel/Kitty graphics, no Kitty keyboard protocol.
- Search and link detection are per-line (wrapped matches not
  caught).
- Shell integration is zsh only.
- Agent sidebar covers Codex, Claude Code, and Pi.
