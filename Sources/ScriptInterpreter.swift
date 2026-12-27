import Foundation

// Script-file command construction, extracted from main.swift so the
// interpreter-selection table can be unit-tested without a window
// (Tests/ScriptInterpreterTests.swift). Behavior is exactly what
// AppDelegate did inline before the move; main.swift only calls
// ScriptInterpreter.command(for:).
//
// shellQuoted lives here too (moved from Sidebar.swift, unchanged):
// both the sidebar resume commands and script commands depend on
// it, and keeping it in this Foundation-only file lets the
// script-interpreter suite compile standalone.

/// Single-quote shell escaping: wrap in '…', with each embedded
/// quote written as '\''. Spaces, quotes, $() and friends in a
/// path can never break out into extra commands.
func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Text inserted when files/folders are dragged from Finder into a
/// pane, matching Terminal.app's drop-a-path behavior: every path
/// is shell-quoted, multiple paths are space-separated, and one
/// trailing space leaves the cursor ready for the next argument.
/// No newline is included, so dropping never runs a command.
func draggedPathInsertion(_ paths: [String]) -> String? {
    let paths = paths.filter { !$0.isEmpty }
    guard !paths.isEmpty else { return nil }
    return paths.map(shellQuoted).joined(separator: " ") + " "
}

enum ScriptInterpreter {
    /// Command typed into a new pane to run the script at `path`,
    /// resolving the execute bit and login shell from the live
    /// system. This is the entry point main.swift uses.
    static func command(for path: String) -> String {
        command(for: path,
                isExecutable: FileManager.default
                    .isExecutableFile(atPath: path),
                loginShell: loginShell())
    }

    /// `cd '<dir>' && '<script>'` for an executable script (its
    /// shebang decides the interpreter, like Terminal.app). A
    /// script without the execute bit is run through an explicit
    /// interpreter chosen by `interpreter(forNonExecutable:)`.
    /// Every path is single-quote shell-escaped (shellQuoted
    /// above), so spaces/quotes/$() in a file name can't break
    /// out into extra commands. `isExecutable` and `loginShell`
    /// are injectable for the fixture-table tests; the live entry
    /// point above passes the real values.
    static func command(for path: String, isExecutable: Bool,
                        loginShell: String?) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        let run = isExecutable
            ? shellQuoted(path)
            : shellQuoted(interpreter(forNonExecutable: path,
                                      loginShell: loginShell))
                + " " + shellQuoted(path)
        return "cd \(shellQuoted(dir)) && \(run)"
    }

    /// Interpreter for a non-executable script, in order:
    /// 1. An allowlisted shell named by the shebang line
    ///    (`#!/bin/bash`, `#!/usr/bin/env bash`, …).
    /// 2. The extension map: .bash/.zsh/.sh to the matching
    ///    /bin shell, .command to the user's login shell
    ///    (Terminal.app behavior).
    /// 3. /bin/zsh when the mapped interpreter is missing.
    /// Always returns a usable interpreter path.
    static func interpreter(forNonExecutable path: String,
                            loginShell: String?) -> String {
        if let shebang = shebangInterpreter(for: path) {
            return shebang
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let mapped: String?
        switch ext {
        case "bash": mapped = "/bin/bash"
        case "zsh": mapped = "/bin/zsh"
        case "sh": mapped = "/bin/sh"
        case "command": mapped = loginShell
        default: mapped = nil
        }
        if let mapped = mapped,
           FileManager.default.isExecutableFile(atPath: mapped) {
            return mapped
        }
        return "/bin/zsh"
    }

    /// The user's login shell from $SHELL (same source the PTY
    /// spawn uses), or nil when it is not an absolute path to an
    /// executable file. `environment` is injectable for tests.
    static func loginShell(
        environment: [String: String] =
            ProcessInfo.processInfo.environment
    ) -> String? {
        guard let shell = environment["SHELL"],
              shell.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: shell) else {
            return nil
        }
        return shell
    }

    /// Shells a shebang may name for a non-executable script.
    /// Anything else (python, node, an arbitrary binary, …) is
    /// ignored and resolution falls through to the extension
    /// map, so a script cannot smuggle an arbitrary interpreter
    /// past the file-type association the user approved.
    /// Shebang arguments (e.g. `#!/bin/bash -e`) are likewise
    /// ignored rather than passed through.
    private static let shebangShells: Set<String> =
        ["sh", "bash", "zsh", "dash", "ksh"]

    /// Parse the shebang line, if any, from a bounded read of
    /// the first line (at most 256 bytes, no execution).
    /// Accepts a direct absolute path (`#!/bin/bash`, honored
    /// as written when that file is executable) and the env
    /// form (`#!/usr/bin/env bash`, `#!/usr/bin/env -S bash`,
    /// resolved to /bin/<shell>). Returns nil for a missing,
    /// unparseable, or non-allowlisted shebang.
    private static func shebangInterpreter(for path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 256),
              !head.isEmpty else {
            return nil
        }
        let firstLine = head.split(separator: 0x0A, // \n
                                   maxSplits: 1,
                                   omittingEmptySubsequences: false)[0]
        guard let line = String(bytes: firstLine, encoding: .utf8),
              line.hasPrefix("#!") else {
            return nil
        }
        let tokens = line.dropFirst(2)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            .map(String.init)
        guard let first = tokens.first else { return nil }
        let firstName = (first as NSString).lastPathComponent
        if firstName == "env" {
            // Skip env options (-S, -i, …) and VAR=value
            // assignments; the next token names the shell.
            for token in tokens.dropFirst() {
                if token.hasPrefix("-") || token.contains("=") {
                    continue
                }
                let name = (token as NSString).lastPathComponent
                guard shebangShells.contains(name) else { return nil }
                let resolved = "/bin/\(name)"
                return FileManager.default
                    .isExecutableFile(atPath: resolved) ? resolved : nil
            }
            return nil
        }
        guard first.hasPrefix("/"),
              shebangShells.contains(firstName),
              FileManager.default.isExecutableFile(atPath: first) else {
            return nil
        }
        return first
    }
}
