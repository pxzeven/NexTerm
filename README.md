<div align="center">

# NexTerm

**A native macOS terminal built for Burmese developers and AI coding agents.**

**မြန်မာစာ မှန်မှန်ကန်ကန် ပေါ်တဲ့ macOS terminal**

![NexTerm](Documentation/poster.webp)

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)
![Universal Binary](https://img.shields.io/badge/Universal-Apple%20Silicon%20%2B%20Intel-black)
![Swift + AppKit](https://img.shields.io/badge/Swift-AppKit-orange)
![Signed updates](https://img.shields.io/badge/Updates-Ed25519%20signed-green)

[Download](https://github.com/pxzeven/NexTerm/releases) ·
[Keyboard shortcuts](#keyboard-shortcuts) ·
[Build from source](#build-from-source) ·
[Changelog](CHANGELOG.md) ·
[Privacy](#privacy)

</div>

---

NexTerm is a small, fast, native macOS terminal written in Swift and
AppKit — no Electron, no web views. It exists for two reasons:
Burmese text should render correctly in a terminal, and local
AI coding-agent sessions should be easy to find and resume without
giving up privacy.

## Highlights

- **Burmese done right.** Myanmar text is shaped as one connected
  phrase at its natural width, so kinzi, medials, vowel signs and
  tone marks land in the right place. Typing with a Myanmar
  keyboard (IME), cursor placement, selection, search and
  copy/paste all work with the shaped text. For example,
  မင်္ဂလာပါ၊ မြန်မာစာ မှန်မှန်ကန်ကန် ပေါ်ပါတယ် — kinzi,
  medials and tone marks included, exactly as written.
- **Native macOS feel.** Real window tabs with the "+" button,
  split panes, source-list sidebar, native settings panel, and
  Apple Terminal's metrics and look (80×24 by default). Only the
  terminal grid itself is custom-drawn.
- **Agent sidebar.** Press Cmd+B to search, filter and resume
  local Codex, Claude Code and Pi sessions from one place,
  with this folder's sessions first. History stays on your
  Mac; nothing is uploaded.
- **Themes.** System, Dark and Light, six premium themes
  (Tokyo Night, Catppuccin Mocha, Dracula, Nord, Rose Pine,
  Gruvbox Dark) and a Matrix hacker theme.
- **Find and links.** Cmd+F searches the whole scrollback,
  Burmese included. Cmd+click opens URLs and file paths;
  OSC 8 hyperlinks are supported.
- **Signed updates.** Every release carries an Ed25519-signed
  manifest. The app verifies the signature and the DMG checksum
  before opening anything, and refuses unsigned or tampered
  releases.
- **Drag in a path.** Drag a file or folder from Finder into a
  pane and its shell-quoted path is inserted at the cursor,
  like Apple Terminal — type `cd `, drop a folder, press Enter.
- **Selection autoscroll.** Drag a selection past the top or
  bottom edge and the view scrolls with you, so long output can
  be selected in one drag.
- **Script files.** `.command`, `.sh`, `.zsh` and `.bash` files
  can open and run in NexTerm tabs. A script without the
  execute bit runs under the shell its shebang or extension
  names, so a `.bash` script gets bash, not zsh.

## Download and install

Download **[NexTerm-MacOS.dmg](https://github.com/pxzeven/NexTerm/releases/latest/download/NexTerm-MacOS.dmg)**
(always the latest release), open it, and drag **NexTerm** into
**Applications**. All versions are on
[GitHub Releases](https://github.com/pxzeven/NexTerm/releases).

**Requirements:** macOS 13 or later. Universal Binary — one app
for Apple Silicon and Intel Macs.

### A note on Gatekeeper

NexTerm is ad-hoc signed and not notarized; the project does not
use the Apple Developer Program for now. macOS may therefore warn
on first launch of a downloaded copy. To open it, right-click
(Control-click) NexTerm.app and choose **Open**, then **Open**
again — or try to open it once, then go to System Settings >
Privacy & Security and click **Open Anyway**.

Only do this for a copy obtained from this project's own GitHub
releases. Never disable Gatekeeper globally. The signed-update
system described below is how NexTerm verifies that a release
really came from the project; it is not a substitute for Apple
notarization, and this README does not claim otherwise.

## Features

- Burmese shaping with CoreText: whole-phrase shaping at natural
  width (flow layout), correct kinzi/medials/tone marks, exact
  cursor placement, Myanmar IME marked text.
- Native tabs (Cmd+T) and windows (Cmd+N), tab drag between
  windows, Cmd+1–9 to jump to a tab.
- Split panes: Cmd+D (right), Cmd+Shift+D (down), draggable
  dividers, Cmd+Option+Arrow to move focus.
- Agent history sidebar (Cmd+B): live search, All / Codex /
  Claude / Pi filter, THIS FOLDER and RECENT sections, agent
  badges, folder paths and relative times.
- Search over 5,000 lines of scrollback, with match highlighting.
- Clickable URLs and file paths (Cmd+click), OSC 8 hyperlinks.
- Finder drag and drop: dropped files/folders insert their
  shell-quoted paths at the cursor (no Enter is sent).
- zsh shell integration: prompt marks, Cmd+A selects the current
  input only, Cmd+Shift+A selects the last command's output,
  `COMBINING_CHARS` set so Burmese typing lines up.
- Truecolor and 256 colours, alternate screen, mouse reporting
  (vim/tmux), bracketed paste, scrollback mouse selection with
  autoscroll.
- Font and Myanmar font pickers, size and opacity controls,
  block/bar cursor with optional blink (Settings, Cmd+,).

## Themes

Settings (Cmd+,) offers System, Dark and Light, plus:

| Theme | Character |
|---|---|
| Tokyo Night | Deep blue, easy at night |
| Catppuccin Mocha | Soft pastel |
| Dracula | The classic purple |
| Nord | Cool arctic blue-grey |
| Rose Pine | Muted rose tones |
| Gruvbox Dark | Warm retro |
| Matrix | Phosphor green on black |

## Keyboard shortcuts

| Key | Action |
|---|---|
| Cmd+N / Cmd+T | New window / new tab |
| Cmd+D / Cmd+Shift+D | Split right / split down |
| Cmd+Option+Arrow | Focus pane |
| Cmd+W / Cmd+Shift+W | Close pane / close tab |
| Cmd+1–9 | Go to tab |
| Cmd+Shift+[ / Cmd+Shift+] | Previous / next tab |
| Cmd+Shift+T | Show or hide tab bar |
| Cmd+B | Agent history sidebar |
| Cmd+, | Settings |
| Cmd+A / Cmd+Shift+A | Select input / select last output |
| Cmd+F | Find in scrollback |
| Cmd+G / Cmd+Shift+G | Next / previous match |
| Cmd+click | Open URL or file path |
| Drag from Finder | Insert file/folder path at cursor |
| Cmd+C / Cmd+V | Copy / paste |
| Cmd+= / Cmd+− / Cmd+0 | Font larger / smaller / reset |
| Shift+PageUp / Shift+PageDown | Scroll back / forward |

In the sidebar: type to search, Up/Down selects, Return resumes,
double-click resumes, / focuses search, R refreshes, Esc returns
to the terminal.

## Privacy

NexTerm is local-first. There is no telemetry, no analytics and
no account. The only network request the app makes is the update
check against this project's GitHub Releases.

The agent sidebar reads session metadata from these local files,
only to list and resume sessions:

- `~/.codex/session_index.jsonl` (Codex)
- `~/.claude/history.jsonl` (Claude Code)
- `~/.pi/agent/sessions/` (Pi)

Nothing from these files is uploaded. Resuming a session runs the
provider's own CLI (`codex resume`, `claude --resume`,
`pi --session`) in a new tab, only when you click.

Shell integration writes small files under `~/.nexterm/zdotdir`
so zsh can report its working directory and prompt marks. Settings
are stored in the standard macOS preferences system.

## Signed updates

NexTerm menu > Check for Updates checks this project's GitHub
Releases. Each release ships three files: the DMG,
`update-manifest.json`, and `update-manifest.json.sig` — an
Ed25519 signature over the manifest, made with the maintainer's
release key (kept in the maintainer's Mac Keychain and in an
encrypted GitHub Actions secret used only by the release
workflow).

Before opening anything, the app verifies the manifest signature
against the trusted public keys embedded in the app (the
manifest names its signing key with a `key_id` fingerprint),
checks the version,
product and download URL, then downloads the DMG and verifies its
size and SHA-256 checksum against the signed manifest. If any
check fails, the update is refused and the installed app is left
untouched. There is no unverified fallback.

This proves a release was authorized by the NexTerm release key.
It does not mean Apple has identified the developer or notarized
the app. Design details: `Documentation/updater-design.md`.

## Using NexTerm instead of Apple Terminal

macOS has no "default terminal" setting, so Apple Terminal
cannot be removed entirely, but NexTerm can take over daily use:

1. **Script files.** In Finder, right-click a `.command` file >
   Get Info > Open with > NexTerm > Change All. Repeat for
   `.sh`, `.zsh` and `.bash`. Double-clicking then runs the
   script in a NexTerm tab.
2. **Dock.** Remove Terminal from the Dock and keep NexTerm in
   its place.
3. Finder's "New Terminal at Folder" still opens Apple Terminal;
   macOS hardcodes that.

## Build from source

Requires Xcode Command Line Tools on macOS 13 or later.

- Double-click `build.command` — compiles, installs to
  `/Applications/NexTerm.app`, and opens it.
- Or from a terminal: `./build-app.sh` builds `NexTerm.app` in
  this folder.

The build produces a Universal Binary (arm64 + x86_64), ad-hoc
signs it, and verifies the signature with
`codesign --verify --deep --strict`. If signing or verification
fails, the build fails and no partial app is installed. Local
builds are ad-hoc signed development builds — not notarized, no
Developer ID.

Run the regression tests with `./Tests/run-tests.sh` — suites
cover update verification, the terminal parser, Burmese
rendering, the PTY layer, agent history and script interpreter
selection. The same suites and the Universal Binary build run
in CI (`.github/workflows/ci.yml`) on every push to `main` and
every pull request; CI builds are ad-hoc signed artifacts, not
releases.

## Known limitations

- No Sixel or Kitty graphics protocol support yet.
- OpenCode and Hermes session history are not read yet (SQLite).
  Pi resume is best-effort.
- Shell integration (prompt marks) is zsh-only; other shells work
  normally without the marks.
- Burmese column counting can differ from a program's own
  `wcwidth` assumptions.
- Unicode Myanmar only — Zawgyi is not supported.

## Source layout

| Path | What it is |
|---|---|
| `Sources/Terminal.swift` | VT engine: parser, grid, OSC 7/8/133, themes |
| `Sources/TerminalView.swift` | Rendering, find, links, IME, input |
| `Sources/MyanmarText.swift` | Burmese phrase grouping and flow layout |
| `Sources/main.swift` | Windows, native tabs, split panes, menus |
| `Sources/ScriptInterpreter.swift` | Script-file interpreter selection |
| `Sources/Sidebar.swift` | Agent history scan and sidebar UI |
| `Sources/Settings.swift` | Settings store and panel |
| `Sources/UpdateChecker.swift` | Signed GitHub Releases update check |
| `Sources/UpdateVerification.swift` | Ed25519 manifest and SHA-256 verification |
| `Sources/pty.c` / `pty.h` | PTY spawn and window size |
| `Scripts/sign-manifest.swift` | Release manifest signer (Keychain or CI secret key) |
| `Tests/` | Standalone regression suites (`./Tests/run-tests.sh`) |
| `Documentation/` | Engineering baseline and updater design |
| `CHANGELOG.md` | Release history (Keep a Changelog format) |

## Releasing (maintainer)

Releases are automated. Bump `nexTermVersion` in
`Sources/main.swift`, update `CHANGELOG.md`, push to `main`,
then push a matching tag (for example `v1.0.2`). The release
workflow (`.github/workflows/release.yml`) runs the test
suites, verifies the tag matches the version in code, builds
the Universal Binary DMG, signs the update manifest with the
`NEXTERM_RELEASE_KEY` Actions secret, and publishes the GitHub
release with the DMG, manifest, and signature. The workflow
can also be started manually from the Actions tab.

A local release is still possible: double-click
`release.command`, which builds and signs with the key in the
Mac Keychain, then upload the three files manually.

## License

Copyright © 2026 pxzeven. All rights reserved.

NexTerm is an independent implementation in native Swift and
AppKit, with Burmese shaping via CoreText. No third-party code.

---

<div align="center">

NexTerm 1.0.3 — a native macOS terminal with correct Burmese rendering

</div>
