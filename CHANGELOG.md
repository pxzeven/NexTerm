# Changelog

All notable changes to NexTerm are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.3] - 2026-12-28

### Changed

- Agent sidebar redesigned: "Agent Sessions" header with a
  session count, live search over title/folder/agent, an
  All / Codex / Claude / Pi filter, and THIS FOLDER / RECENT
  sections. Rows show a coloured agent badge (Claude orange,
  Codex green, Pi purple), title, folder path and relative
  time, with a native selected-row highlight.
- Sidebar keyboard flow: Up/Down moves between sessions
  (skipping section headers), Return resumes, Esc closes,
  / focuses search, R refreshes. Single click selects,
  double-click resumes. Empty and no-match states are shown
  in place. History scanning remains asynchronous and
  bounded, and resume commands are unchanged.

## [1.0.2] - 2026-12-28

Drag-and-drop paths plus the engineering hardening originally
prepared as 1.0.1 (never released separately). No change to
Burmese rendering behavior.

### Added

- Drag files and folders from Finder into a terminal pane to
  insert their shell-quoted paths at the cursor, like Apple
  Terminal: type `cd `, drop a folder, and the quoted path
  appears with a trailing space. Multiple items are inserted
  space-separated, the dropped-on pane takes focus, and no
  newline is sent, so a drop never runs a command.
- Automated releases: pushing a `v*` tag runs the release
  workflow, which tests, builds the DMG, signs the update
  manifest with the `NEXTERM_RELEASE_KEY` Actions secret, and
  publishes the GitHub release. Local signed releases via
  `release.command` remain supported.

- Regression test suites for the terminal parser, Burmese
  rendering, the PTY layer, agent-history scanning, and script
  interpreter selection, alongside the existing
  update-verification suite. `./Tests/run-tests.sh` runs all of
  them; any failure exits nonzero.
- Continuous integration (`.github/workflows/ci.yml`): on push to
  `main` and on pull requests, a macOS runner runs the test
  suites, builds the Universal Binary, asserts both the arm64
  and x86_64 slices are present, verifies the ad-hoc signature,
  and uploads the app as a build artifact. The workflow uses no
  secrets and read-only permissions; release signing stays on
  the maintainer's Mac.
- Signing-key rotation readiness: the signed update manifest
  now carries a `key_id` fingerprint naming the signing key,
  and the app verifies against an ordered trust list of
  embedded public keys (one key today). Manifests without
  `key_id` still verify, an unknown `key_id` is rejected, and
  the current release key is unchanged — no rotation has been
  performed.
- This changelog.

### Changed

- Updater download size limits are enforced during transfer,
  not after it: an over-cap declared length is refused when the
  response arrives, and the transfer is cancelled the moment
  cumulative bytes exceed the cap (manifest and signature) or
  the exact signed artifact size (DMG). A hostile or broken
  server can no longer stream unbounded data into memory or
  fill the disk before verification runs.
- Agent-history scanning moved off the main thread, with
  overlapping refreshes coalesced and stale results dropped.
  History files are read as a bounded tail window with
  streaming, capped lines instead of whole-file reads, and Pi
  directory enumeration is capped, so months of agent history
  no longer freeze the sidebar.
- Burmese phrase grouping/flow arithmetic and script
  interpreter selection were extracted into
  `Sources/MyanmarText.swift` and
  `Sources/ScriptInterpreter.swift` with behavior unchanged,
  so both are covered by the new test suites.

### Fixed

- Non-executable script files now run under the right shell:
  an allowlisted shell named by the shebang line
  (`#!/bin/bash`, `#!/usr/bin/env bash`, …) wins, otherwise
  `.bash`/`.zsh`/`.sh` map to the matching `/bin` shell and
  `.command` uses the login shell. Previously every
  non-executable script ran under `/bin/zsh`, so a `.bash`
  script using bash features silently ran under the wrong
  shell. Foreign shebangs are ignored rather than honored, and
  executable scripts are unchanged (direct execution, shebang
  decides, like Terminal.app).

## [1.0.0]

Initial public release.

### Added

- Correct Burmese rendering: Myanmar text shaped as one
  connected phrase at its natural width via CoreText — kinzi,
  medials, vowel signs and tone marks in place, exact cursor
  placement, Myanmar IME marked text, and search/copy/paste
  over the shaped text. Unicode Myanmar only; Zawgyi is not
  supported.
- Native macOS interface in Swift and AppKit: real window tabs
  with the "+" button, split panes, Apple Terminal metrics and
  look, 80×24 by default. Only the terminal grid is
  custom-drawn.
- Themes: System, Dark and Light, six premium themes (Tokyo
  Night, Catppuccin Mocha, Dracula, Nord, Rose Pine, Gruvbox
  Dark) and a Matrix hacker theme, with font, size, opacity
  and cursor settings.
- Agent sidebar (Cmd+B): browse and resume local Codex, Claude
  Code and Pi sessions from one place. History stays on the
  Mac; nothing is uploaded.
- Find in scrollback (Cmd+F), Cmd+click URLs and file paths,
  OSC 8 hyperlinks, selection autoscroll, truecolor and
  256-colour support, alternate screen, mouse reporting and
  bracketed paste.
- Script files (`.command`, `.sh`, `.zsh`, `.bash`) open and
  run in NexTerm tabs.
- Signed updates: an Ed25519-signed manifest is verified
  against the public key embedded in the app, and the DMG's
  exact size and SHA-256 are verified before anything is
  opened. Unsigned or tampered releases are refused with no
  fallback.
- Universal Binary for Apple Silicon and Intel, macOS 13 or
  later. Ad-hoc signed and not notarized; the README documents
  the Gatekeeper right-click > Open path.
