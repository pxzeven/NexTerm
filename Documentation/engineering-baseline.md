# NexTerm — Engineering Baseline

Version: **1.0.2** · Repo: `pxzeven/NexTerm` (public) · Minimum macOS 13.0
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
| `Sources/TerminalView.swift` | Grid rendering, input/IME, PTY I/O, search, links, zsh integration |
| `Sources/MyanmarText.swift` | Burmese phrase grouping + flow-layout arithmetic (pure, tested) |
| `Sources/Terminal.swift` | VT parser + screen model, themes |
| `Sources/ScriptInterpreter.swift` | Script-file interpreter selection + shell quoting (pure, tested) |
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
| `Tests/` | Standalone `swiftc` regression suites (see §4) |
| `.github/workflows/ci.yml` | CI: tests + universal build + signature verify |
| `CHANGELOG.md` | Release history (Keep a Changelog format) |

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
  manifest verified with the embedded trust list of public keys
  (the manifest's `key_id` names the signing key; one key today,
  unchanged in 1.0.2); size caps are enforced during transfer,
  and exact size and SHA-256 are verified before the DMG is
  opened. Unsigned releases are refused with no fallback. See
  `Documentation/updater-design.md`.
- **Agent history:** read locally only (`~/.codex/session_index.jsonl`,
  `~/.claude/history.jsonl`, `~/.pi/agent/sessions/`); nothing is
  uploaded. Scanning runs off the main thread (refreshes
  coalesce, stale results are dropped) over a bounded tail
  window per file with capped lines and capped Pi enumeration,
  so large histories cannot freeze the sidebar or exhaust
  memory. There is no per-provider disable toggle yet — a
  known gap.
- **Script files:** executable scripts run directly (shebang
  decides, like Terminal.app). A non-executable script runs
  under an allowlisted shell from its shebang (`sh`, `bash`,
  `zsh`, `dash`, `ksh`) or the extension map
  (`.bash`/`.zsh`/`.sh` to the matching `/bin` shell,
  `.command` to the login shell); foreign shebangs are ignored
  so a script cannot smuggle an arbitrary interpreter past the
  file-type association. Paths are single-quote escaped.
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
The grouping/flow arithmetic lives in `Sources/MyanmarText.swift`
(extracted from TerminalView in 1.0.2 with behavior unchanged)
and is covered by `Tests/MyanmarRenderingTests.swift`.
Font fallback chain: Myanmar MN, Myanmar Sangam MN, Noto Sans
Myanmar, Padauk, Pyidaungsu. Known limit: the 3 pt below-baseline
reserve (Apple Terminal metric) can cramp descenders.

## 4. Tests and CI

`./Tests/run-tests.sh` builds and runs every suite as a
standalone `swiftc` binary (no Xcode project, no SPM, no
dependencies), each compiled with only the sources it covers;
all suites run even if one fails, and any failure exits
nonzero:

| Suite | Covers |
|---|---|
| `update-verification` | Signed-manifest core: signature, `key_id` selection, checksum, size, host policy, downgrade refusal, malformed inputs |
| `terminal-parser` | VT parser/grid: wrap, CSI, SGR, scroll regions, alt screen, OSC, flood caps, split UTF-8 |
| `myanmar-rendering` | Burmese phrase grouping/flow: kinzi, medials, stacked consonants, style splits, cursor prefix offsets |
| `agent-history` | Bounded streaming scan on synthetic JSONL fixtures: tail window, oversized lines, caps, ID sanitization |
| `script-interpreter` | Interpreter-selection table: extension × executable/non-executable × shebang/env/foreign |
| `pty` | Real PTY spawn: output, EOF, exit reaping, resize propagation, fd ownership |

CI (`.github/workflows/ci.yml`) runs on push to `main` and on
pull requests: `macos-14` runner, `permissions: contents:
read`, `actions/checkout@v4`, `./Tests/run-tests.sh`, then
`./build-app.sh` (universal, ad-hoc sign, `codesign --verify`
inside the build), an explicit `lipo -archs` assertion that
both arm64 and x86_64 slices are present, a second
`codesign --verify --deep --strict`, and the app zip uploaded
as a build artifact (ad-hoc signed, not notarized, not a
release). The workflow references no secrets, so fork pull
requests are safe by construction; release signing stays local
on the maintainer's Mac and CI never sees the private key.

## 5. Known limitations

- Ad-hoc signed, not notarized; Gatekeeper warning on downloaded
  copies.
- No Sixel/Kitty graphics, no Kitty keyboard protocol.
- Search and link detection are per-line (wrapped matches not
  caught).
- Shell integration is zsh only.
- Agent sidebar covers Codex, Claude Code, and Pi.
