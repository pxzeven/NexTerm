import Cocoa

// Standalone test harness for the agent-history scan in
// Sources/Sidebar.swift (AgentHistory). Run on macOS via
// ./Tests/run-tests.sh (compiles Sidebar.swift with this file,
// links Cocoa for the sidebar UI types in the same file).
//
// All fixtures are synthetic JSONL written to a temporary home
// directory; real user history is never read. Covers the bounded
// streaming reader (tail window, oversized-line skip, partial
// first line), provider parsing/dedupe, ID sanitization, resume
// commands, and the session/enumeration caps.

@main
struct AgentHistoryTests {
    static var passed = 0
    static var failed = 0

    static func check(_ name: String, _ condition: Bool) {
        if condition {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
        }
    }

    static let fm = FileManager.default

    /// Fresh temp home with the provider directories created.
    static func makeHome() -> String {
        let home = NSTemporaryDirectory()
            + "nexterm-agent-history-tests-\(UUID().uuidString)"
        for sub in ["/.codex", "/.claude", "/.pi/agent/sessions"] {
            try! fm.createDirectory(atPath: home + sub,
                                    withIntermediateDirectories: true)
        }
        return home
    }

    static func write(_ path: String, _ contents: String) {
        try! contents.write(toFile: path, atomically: true,
                            encoding: .utf8)
    }

    static func append(_ path: String, _ contents: String) {
        let handle = FileHandle(forWritingAtPath: path)!
        handle.seekToEndOfFile()
        handle.write(Data(contents.utf8))
        try! handle.close()
    }

    static func main() {
        smallFixtures()
        readerBounds()
        tailWindow()
        oversizedLine()
        caps()
        piEnumeration()
        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    static func smallFixtures() {
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }

        // Codex: later line for the same id wins; malformed and
        // id-less lines are skipped; unsafe id characters are
        // stripped before the id reaches a shell command.
        write(home + "/.codex/session_index.jsonl", """
        {"id":"codex-1","thread_name":"First title","cwd":"/tmp/proj","updated_at":1000}
        not json at all
        {"thread_name":"no id here"}
        {"id":"codex-1","thread_name":"Latest title","cwd":"/tmp/proj","updated_at":2000}
        {"id":"a/b c;rm","thread_name":"Unsafe id","cwd":"/tmp/o'clock","updated_at":3000}
        """)

        // Claude: the line with the highest timestamp wins for an
        // id, even if an older line appears after it. Millisecond
        // timestamps are converted to seconds.
        write(home + "/.claude/history.jsonl", """
        {"sessionId":"claude-1","display":"Newer prompt","project":"/tmp/proj","timestamp":1700000000000}
        {"sessionId":"claude-1","display":"Older prompt","project":"/tmp/proj","timestamp":4000}
        {"sessionId":"claude-2","display":"","project":"","timestamp":"2026-01-01T00:00:00Z"}
        """)

        // Pi: one .jsonl per session under a project folder.
        try! fm.createDirectory(
            atPath: home + "/.pi/agent/sessions/myproj",
            withIntermediateDirectories: true)
        write(home + "/.pi/agent/sessions/myproj/pi-session.jsonl", "{}\n")
        write(home + "/.pi/agent/sessions/myproj/notes.txt", "ignored\n")

        let sessions = AgentHistory.scan(home: home)
        let byId = Dictionary(uniqueKeysWithValues:
            sessions.map { ($0.provider + "/" + $0.id, $0) })

        check("small fixture: session count", sessions.count == 5)
        check("codex dedupe keeps latest line",
              byId["Codex/codex-1"]?.title == "Latest title"
              && byId["Codex/codex-1"]?.epoch == 2000)
        check("codex resume command",
              byId["Codex/codex-1"]?.resumeCommand
                  == "cd '/tmp/proj' && codex resume codex-1")
        check("unsafe id sanitized, folder shell-quoted",
              byId["Codex/abcrm"]?.resumeCommand
                  == "cd '/tmp/o'\\''clock' && codex resume abcrm")
        check("claude dedupe keeps highest timestamp",
              byId["Claude Code/claude-1"]?.title == "Newer prompt")
        check("claude millisecond timestamp converted",
              byId["Claude Code/claude-1"]?.epoch == 1_700_000_000)
        check("claude empty display falls back to default title",
              byId["Claude Code/claude-2"]?.title == "Claude Code session")
        check("claude ISO8601 timestamp parsed",
              (byId["Claude Code/claude-2"]?.epoch ?? 0) > 1_700_000_000)
        check("claude resume without folder",
              byId["Claude Code/claude-2"]?.resumeCommand
                  == "claude --resume claude-2")
        let pi = sessions.first { $0.provider == "Pi" }
        check("pi session found, non-jsonl ignored",
              pi?.title == "pi-session" && pi?.folder == "myproj"
              && (pi?.resumeCommand.hasPrefix("pi --session '") ?? false))
        check("sessions sorted newest first",
              sessions.map { $0.epoch }
                  == sessions.map { $0.epoch }.sorted(by: >))

        // Missing provider files scan as empty, not an error.
        let emptyHome = NSTemporaryDirectory()
            + "nexterm-agent-history-empty-\(UUID().uuidString)"
        try! fm.createDirectory(atPath: emptyHome,
                                withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: emptyHome) }
        check("missing history files scan empty",
              AgentHistory.scan(home: emptyHome).isEmpty)
    }

    static func readerBounds() {
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }
        let path = home + "/lines.jsonl"

        // Tail window cuts mid-line: the partial first line is
        // discarded, complete lines after it are delivered in
        // order, and a final line without newline is delivered.
        write(path, "aaaa\nbbbb\ncccc\ndddd")
        var lines: [String] = []
        AgentHistory.forEachTailLine(of: path, tailByteLimit: 12,
                                     maxLineBytes: 1024) { lines.append($0) }
        // Last 12 bytes are "bb\ncccc\ndddd": "bb" is partial.
        check("tail window discards partial first line",
              lines == ["cccc", "dddd"])

        // Whole file when it fits the window; empty lines skipped.
        write(path, "one\n\ntwo\n")
        lines = []
        AgentHistory.forEachTailLine(of: path) { lines.append($0) }
        check("small file read whole, empty lines skipped",
              lines == ["one", "two"])

        // A line over the cap is skipped and the reader resyncs
        // at its newline, even when it spans read chunks.
        write(path, "ok1\n" + String(repeating: "x", count: 5000)
              + "\nok2\n")
        lines = []
        AgentHistory.forEachTailLine(of: path,
                                     tailByteLimit: 1024 * 1024,
                                     maxLineBytes: 100) { lines.append($0) }
        check("oversized line skipped, reader resyncs",
              lines == ["ok1", "ok2"])

        // Invalid UTF-8 voids only its own line.
        let badPath = home + "/bad.jsonl"
        fm.createFile(atPath: badPath, contents:
            Data("good1\n".utf8) + Data([0xFF, 0xFE, 0x0A])
            + Data("good2\n".utf8))
        lines = []
        AgentHistory.forEachTailLine(of: badPath) { lines.append($0) }
        check("invalid UTF-8 line skipped, neighbours kept",
              lines == ["good1", "good2"])

        // Missing file delivers nothing.
        lines = []
        AgentHistory.forEachTailLine(of: home + "/nope.jsonl") {
            lines.append($0)
        }
        check("missing file delivers no lines", lines.isEmpty)
    }

    static func tailWindow() {
        // A ~50 MB history: only the last 8 MB is scanned, so the
        // newest session (at the end) is found and the oldest
        // (before the window) is not, without reading it all.
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }
        let path = home + "/.claude/history.jsonl"
        write(path, "{\"sessionId\":\"old-session\",\"display\":\"Old\","
              + "\"project\":\"/tmp\",\"timestamp\":1000}\n")
        let filler = String(repeating: "x", count: 4095) + "\n"
        let fillerChunk = String(repeating: filler, count: 256) // 1 MB
        for _ in 0..<50 { append(path, fillerChunk) }
        append(path, "{\"sessionId\":\"new-session\",\"display\":\"New\","
               + "\"project\":\"/tmp\",\"timestamp\":9000}\n")

        let start = Date()
        let sessions = AgentHistory.scan(home: home)
        let elapsed = Date().timeIntervalSince(start)
        check("50 MB history: newest session found from tail",
              sessions.contains { $0.id == "new-session" })
        check("50 MB history: pre-window session dropped",
              !sessions.contains { $0.id == "old-session" })
        check("50 MB history: scan stays fast (\(elapsed)s)",
              elapsed < 10)
    }

    static func oversizedLine() {
        // A valid JSON session on a line over the 256 KB cap is
        // skipped; the normal session after it is still found.
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }
        let bigTitle = String(repeating: "y",
                              count: AgentHistory.maxLineBytes)
        write(home + "/.codex/session_index.jsonl",
              "{\"id\":\"big\",\"thread_name\":\"\(bigTitle)\","
              + "\"updated_at\":1000}\n"
              + "{\"id\":\"small\",\"thread_name\":\"Small\","
              + "\"updated_at\":2000}\n")
        let sessions = AgentHistory.scan(home: home)
        check("line over 256 KB cap skipped, next session kept",
              sessions.map { $0.id } == ["small"])
    }

    static func caps() {
        // 150 Codex sessions: the 120-session cap keeps the newest.
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }
        var text = ""
        for i in 0..<150 {
            text += "{\"id\":\"s\(i)\",\"thread_name\":\"S\(i)\","
                + "\"updated_at\":\(1000 + i)}\n"
        }
        write(home + "/.codex/session_index.jsonl", text)
        let sessions = AgentHistory.scan(home: home)
        check("120-session cap kept",
              sessions.count == AgentHistory.sessionLimit)
        check("cap keeps newest, drops oldest",
              sessions.first?.id == "s149"
              && !sessions.contains { $0.id == "s0" })
    }

    static func piEnumeration() {
        let home = makeHome()
        defer { try? fm.removeItem(atPath: home) }
        let base = home + "/.pi/agent/sessions/proj"
        try! fm.createDirectory(atPath: base,
                                withIntermediateDirectories: true)
        for i in 0..<45 {
            write(base + "/session-\(i).jsonl", "{}\n")
        }
        let capped = AgentHistory.scanPi(
            base: home + "/.pi/agent/sessions",
            enumerationLimit: AgentHistory.piEnumerationLimit,
            sessionLimit: AgentHistory.piSessionLimit)
        check("pi session cap is 40", capped.count == 40)

        // Enumeration cap bounds entries visited regardless of how
        // many sessions exist beyond it (order-independent bound).
        let bounded = AgentHistory.scanPi(
            base: home + "/.pi/agent/sessions",
            enumerationLimit: 3,
            sessionLimit: AgentHistory.piSessionLimit)
        check("pi enumeration cap bounds visited entries",
              bounded.count <= 3)
    }
}
