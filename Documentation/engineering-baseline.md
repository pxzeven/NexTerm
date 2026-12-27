# NexTerm — Engineering Baseline (Roadmap Task 1)

Date: 2026-12-27 · Version audited: **2.8.5 (build 24)** · Repo: `pxzeven/NexTerm` (private; owner plans to make it public later; no Apple Developer Program)
Scope: audit only. No code or scripts were changed for this baseline. Tasks 2–6 not started.

## 1. Project structure and build process

Flat layout, no Xcode project, no Swift Package, no third-party dependencies.
All Swift files import only `Cocoa` (system frameworks: AppKit/CoreText via Cocoa).

| File | LOC | Role |
|---|---|---|
| `Sources/main.swift` | 1,212 | App/window/tab/split management, menus, script-file opening |
| `Sources/TerminalView.swift` | 1,656 | Grid rendering (incl. Burmese flow layout), input/IME, PTY I/O, search, links, zsh integration |
| `Sources/Terminal.swift` | 757 | VT parser + screen model, themes |
| `Sources/Sidebar.swift` | 377 | Agent-session sidebar (Codex/Claude/Pi) |
| `Sources/Settings.swift` | 376 | Settings store + panel |
| `Sources/UpdateChecker.swift` | 166 | GitHub Releases update check/download |
| `Sources/pty.c` / `pty.h` | 78 / 16 | POSIX PTY spawn + winsize |
| `build-app.sh` | 161 | Compile + bundle + icon + ad-hoc sign |
| `build.command` | 35 | Build + install to /Applications + launch (double-click) |
| `make-dmg.sh` / `release.command` | 29 / 6 | Production DMG (app + Applications symlink, UDZO, prints SHA-256) |
| `README.md` | 323 | User/dev docs (Burmese + English) |
| `icon.png` | — | 1024×1024 app icon source (binary; not in GitHub repo yet) |

Total ≈ 4,638 LOC source + 231 LOC scripts.

Build facts:

- Version duplicated in two places: `Sources/main.swift:6` (`nexTermVersion = "2.8.5"`)
  and the Info.plist heredoc in `build-app.sh:37-40` (build 24 / 2.8.5). Drift risk.
- Minimum macOS **13.0**: `LSMinimumSystemVersion` (`build-app.sh:47-48`) and
  compile target `-target ${arch}-apple-macos13.0` (`build-app.sh:112`).
- Architectures: **universal** — compiles `arm64` and `x86_64` separately
  (`build-app.sh:126-127`), merges with `lipo -create` (`:130`), verifies both
  slices via `lipo -info` and fails otherwise (`:137-147`). A failed arch compile
  aborts the build and deletes the partial binary (`:111-123`) — it never ships
  arm64-only labelled universal.
- Bundle ID `com.liam.nexterm` (`build-app.sh:35-36`). Document types register
  `.command/.sh/.zsh/.bash` at handler rank **Alternate** (`:59-81`) — user opts in
  via Finder Get Info > Open With > Change All.
- Icon: `sips` + `iconutil` from `icon.png` (`build-app.sh:150-158`); `iconutil`
  failure is swallowed with `|| true` (`:157`) — app can ship icon-less silently.
- Signing: ad-hoc only. `codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true`
  (`build-app.sh:160`). **No `codesign --verify` anywhere.**
- Install (`build.command`): builds, `pkill -x NexTerm` (`:15`), copies to
  `/Applications` (fallback `~/Applications`, `:18-26`), then
  `xattr -dr com.apple.quarantine "$DEST"` (`:27`) and re-signs ad-hoc with errors
  suppressed (`:28`), then launches (`:35`).
- DMG (`make-dmg.sh`): version grepped from `main.swift` (`:8`), staging folder
  with app + `/Applications` symlink (`:16-19`), `hdiutil create -format UDZO`
  (`:23-24`), prints SHA-256 (`:28-29`). DMG itself is unsigned; no checksum file
  or manifest is published alongside (SHA is console output only).

## 2. Findings verification (roadmap §0.1–0.3 + engine)

| # | Finding | Applies? | Evidence |
|---|---|---|---|
| 0.1a | Signing errors suppressed (`\|\| true`, output discarded) | **Yes** | `build-app.sh:160`, `build.command:28` |
| 0.1b | Recursive quarantine removal in install flow | **Yes** | `build.command:27` `xattr -dr com.apple.quarantine "$DEST"` |
| 0.1c | README instructs quarantine removal | **Yes** | `README.md:320-323` (also honestly states ad-hoc/not notarized) |
| 0.1d | No signature verification step | **Yes** | no `codesign --verify` in any script |
| 0.2a | Updater opens DMG with no checksum/signature verification | **Yes** | `UpdateChecker.swift:113-128`: download → move to ~/Downloads → `NSWorkspace.shared.open(dest)`; no hash, no signature, no manifest |
| 0.2b | No trusted-host policy on download URL | **Yes** | `UpdateChecker.swift:98-103`: first asset whose name ends `.dmg`; `browser_download_url` taken as-is from API JSON, host/scheme never checked. Release-page fallback `html_url` also unchecked (`:105-108`) |
| 0.2c | No download size cap / expected-size check | **Yes** | `UpdateChecker.swift:111-113` timeout only (120 s); asset `size` field ignored |
| 0.2d | Update error handling | Partial (OK) | HTTP status checked (`:52-66`, `:115-122`); manual check alerts, auto-check silent; current app never overwritten (DMG opened for manual drag-install). Version compare is lenient: non-numeric parts → 0 (`:142-153`), so a malformed tag can compare as older/newer unexpectedly |
| 0.2e | Auto-check default on, 24 h throttle | By design | `UpdateChecker.swift:23-28`; Settings toggle `Settings.swift:142`, `:329`, `:370`. Note: repo is currently **private**, so the unauthenticated API call 404s and updates cannot be seen until the repo is public |
| 0.3a | Agent history read locally | Yes (local-only) | `Sidebar.swift:77` `~/.codex/session_index.jsonl`, `:96` `~/.claude/history.jsonl`, `:117` `~/.pi/agent/sessions/**.jsonl`. OpenCode/Hermes not implemented. No upload path found |
| 0.3b | Per-provider disable option | **No** | No setting gates scanning; sidebar scan runs when sidebar shown. Only update auto-check has a toggle |
| 0.3c | Whole-file reads of history | **Yes (risk)** | `Sidebar.swift:43-46` `String(contentsOfFile:)` loads entire JSONL into memory; no size cap or incremental parse. Results capped (120 sessions `:40`, Pi 40) but input is not |
| 0.3d | Logging of terminal/agent content | No | No `print`/`NSLog`/`os_log`/`Logger` in `Sources/` (grep clean) |
| 0.3e | Network inventory | Clean | Only network calls in the app: the two `URLSession` tasks in `UpdateChecker.swift:41` and `:113`. Cmd+click links open in browser (`TerminalView.swift:1345`, scheme allowlist http/https/mailto) |
| 0.3f | Other local writes | Documented here | zsh integration writes `~/.nexterm/zdotdir/{.zshenv,.zprofile,.zshrc}` (`TerminalView.swift:1596-1607`), sourcing user files first, sets `COMBINING_CHARS` (`:1632`); Settings/UserDefaults; update DMG to ~/Downloads |
| PTY | Return-value checks | Partial | Checked: `posix_openpt`, `grantpt`, `unlockpt`, `ptsname_r`, `fork` (`pty.c:22-39`), slave `open` (`:43`). **Unchecked:** `setsid()` (`:42`), `ioctl(TIOCSCTTY)` (`:45`), `dup2` ×3 (`:46-48`), `ioctl(TIOCSWINSZ)` (`:17`), `chdir` fallback result (`:54-60`), `setenv` (`:61-66`). Child `_exit(127)` on exec failure (`:74`) |
| PTY | Lifecycle/reaping | OK | `SIGHUP` + background `waitpid` (`TerminalView.swift:383-390`); master fd closed on read-thread EOF, not in shutdown (fd-reuse race fixed in v2.8.0 audit) |
| Parser | Flood limits | OK | CSI params ≤ 64 chars (`Terminal.swift:384`), OSC ≤ 4096 (`:396`), REP ≤ 10,000 (`:461`), scroll ≤ rows (`:457-458`), incoming buffer cap 8 MB (`TerminalView.swift:279`), scrollback 5,000 lines chunked trim |
| Burmese | Rendering approach | As designed | Same-style Burmese cells grouped into a phrase, shaped whole via CoreText, drawn at natural width; following cells flow-shifted; no width cap (cap caused phrase shrinking). Cursor inside phrase = exact prefix measurement. Font fallback chain Myanmar MN → Sangam MN → Noto Sans Myanmar → Padauk → Pyidaungsu (`TerminalView.swift:140-155`). Known limit: 3 pt below-baseline reserve (Apple Terminal metric) can cramp descenders; no automated visual tests |
| Resume | Injection safety | OK, string-based | Session IDs sanitized to `[A-Za-z0-9_-]` (`Sidebar.swift:70-72`); folder/Pi path single-quote escaped (`:27-29`, used `:85-86`, `:104-105`, `:130`). Still a shell command string typed into the pane (not structured argv) — safe today because every interpolated value is sanitized/quoted, but fragile if a provider adds fields. Resume only on explicit click/Return (`:217`, `:327`) |

## 3. Tests and CI

- **No tests exist.** No test target, no `Package.swift`, no Xcode project,
  no `.github/workflows`, no test command. (Verified by file search.)
- All verification so far: manual testing by the owner on his M1 MacBook,
  plus static checks in the Linux dev VM (syntax/grep/plist parse).
- Consequence: parser, PTY, Burmese, updater, and agent-scan behavior have
  zero regression protection. This is the largest structural gap after 0.1/0.2.

## 4. Build/test actually run for this baseline

**Clean build NOT run.** This audit environment is a Linux VM
(`Linux … x86_64 GNU/Linux`); `swiftc`, `lipo`, `codesign`, `hdiutil` are
unavailable, so the macOS build cannot execute here. No build or test pass
is claimed.

Checked instead:

- `bash -n` on all four scripts — syntax OK.
- Full source read/grep with the file:line evidence above.
- Info.plist heredoc inspected in `build-app.sh:26-84` (version, min OS,
  document types). Not parsed by `plutil` (unavailable on Linux).

Owner-side build history: v2.8.2 was built and run on the owner's M1;
v2.8.3–2.8.5 builds are **unconfirmed** on macOS at baseline time.

## 5. Task 2 plan (safe build script) — next, pending review

Small, script-only change; no Swift changes.

Files: `build-app.sh`, `build.command`, `README.md` (install/Gatekeeper section).
`make-dmg.sh`/`release.command` inherit via `build-app.sh`; touch only if needed.

Changes:

1. `build-app.sh`: remove `>/dev/null 2>&1 || true` from codesign (`:160`);
   add `codesign --verify --deep --strict --verbose=2 "$APP"` after signing;
   fail the build (non-zero exit, clear message) if signing or verify fails.
   Label output "ad-hoc signed local build — not notarized".
2. `build-app.sh`: `iconutil` failure (`:157`) — warn loudly instead of
   silent `|| true` (keep non-fatal: icon is cosmetic; decide at review).
3. `build.command`: remove `xattr -dr com.apple.quarantine` (`:27`) and the
   suppressed re-sign (`:28`). The locally built app copied by `ditto` does
   not need quarantine removal to launch; if Gatekeeper ever blocks, the
   README right-click > Open path is the documented route.
4. `README.md:320-323`: drop the `xattr` instruction; keep honest
   ad-hoc/not-notarized wording + right-click > Open.
5. Optional, same task if approved: single source of truth for version
   (generate Info.plist version from `nexTermVersion`) to kill drift.

Risks: signing verify could fail on some macOS versions for ad-hoc bundles
with document types — must be tested on the owner's Mac before merge;
removing quarantine step changes first-launch UX for DMG-downloaded copies
(documented, intentional). No behavior change inside the app.

Tests: `bash -n` here; owner runs `build.command` on M1 and confirms
(a) build succeeds, (b) `codesign --verify` output clean, (c) app launches
from /Applications, (d) deliberately breaking signing (e.g. rename app
mid-build) fails non-zero. No automated test harness exists yet (Task 5).

## 6. Sequencing note (Tasks 3–6, not started)

3. Updater threat model + signed-manifest design (Ed25519) + verification
   tests — design first; key custody decision needed from owner.
4. Updater implementation per Task 3 design.
5. Core regression tests (parser/PTY/Burmese/agent fixtures) + CI.
   Note: introducing SPM/Xcode test target is the main structural decision;
   a lightweight `swiftc`-compiled test runner may fit this repo better.
6. Performance/compatibility baseline (memory, flood, common TUIs, Burmese
   screenshots).

Recommended order stands as roadmap §8: Task 2 (script safety, small) →
Task 3/4 (updater, the real security exposure once repo is public) →
Task 5 (tests) → Task 6. Making the repo public before Task 4 ships means
the unverified-DMG updater goes live; consider sequencing public launch
after Task 4, or accept and document the risk.
