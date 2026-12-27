import Cocoa

// Agent session history: scan local Codex / Claude Code / Pi session files,
// group them in a sidebar, click (or Return) to resume in a new tab.

struct AgentSession {
    var provider: String   // "Codex", "Claude Code", "Pi"
    var id: String
    var title: String
    var folder: String
    var epoch: Double      // seconds, for sorting
    var resumeCommand: String
}

func relativeTime(_ epoch: Double) -> String {
    guard epoch > 0 else { return "" }
    let diff = Date().timeIntervalSince1970 - epoch
    if diff < 60 { return "Just now" }
    if diff < 3600 { return "\(Int(diff / 60))m" }
    if diff < 86400 { return "\(Int(diff / 3600))h" }
    if diff < 86400 * 30 { return "\(Int(diff / 86400))d" }
    let fmt = DateFormatter()
    fmt.dateFormat = "MMM d"
    return fmt.string(from: Date(timeIntervalSince1970: epoch))
}

// MARK: - Scanning

enum AgentHistory {
    /// Bounds for the history scan. History files are append-only
    /// and grow for months, so only the tail of each JSONL file is
    /// read (newest entries live at the end; a session whose only
    /// record is older than the window drops off, as it already
    /// would past the 120-session cap). Lines past the line cap
    /// are skipped, and Pi directory enumeration stops after the
    /// entry cap even if few sessions were found.
    static let tailByteLimit = 8 * 1024 * 1024   // per JSONL file
    static let maxLineBytes = 256 * 1024          // longer lines skipped
    static let piEnumerationLimit = 2000          // entries visited
    static let piSessionLimit = 40
    static let sessionLimit = 120

    /// Scan all providers. Pure file IO, no UI: safe (and meant)
    /// to run off the main thread; SidebarController does that.
    /// `home` is injectable for synthetic-fixture tests.
    static func scan(home: String = NSHomeDirectory()) -> [AgentSession] {
        var out: [AgentSession] = []
        out.append(contentsOf: scanCodex(home: home))
        out.append(contentsOf: scanClaude(home: home))
        out.append(contentsOf: scanPi(
            base: home + "/.pi/agent/sessions",
            enumerationLimit: piEnumerationLimit,
            sessionLimit: piSessionLimit))
        out.sort { $0.epoch > $1.epoch }
        return Array(out.prefix(sessionLimit))
    }

    /// Stream the lines of a JSONL file from its last
    /// `tailByteLimit` bytes, in file order, without ever holding
    /// the whole file (or a whole oversized line) in memory.
    /// Chunked FileHandle reads with incremental splitting:
    /// - a partial first line (the tail window cut mid-line) is
    ///   discarded;
    /// - a line longer than `maxLineBytes` is skipped, resyncing
    ///   at its newline;
    /// - a final line without a trailing newline is delivered;
    /// - empty lines and lines that are not valid UTF-8 are
    ///   skipped (previously one bad byte voided the whole file).
    /// Internal (not private) so tests can drive it with small
    /// limits; production callers use the defaults.
    static func forEachTailLine(
        of path: String,
        tailByteLimit: Int = AgentHistory.tailByteLimit,
        maxLineBytes: Int = AgentHistory.maxLineBytes,
        _ body: (String) -> Void
    ) {
        let tailByteLimit = max(0, tailByteLimit)
        let maxLineBytes = max(0, maxLineBytes)
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let size: UInt64
        do {
            size = try handle.seekToEnd()
        } catch {
            return
        }
        var discardPartialFirstLine = false
        if size > UInt64(tailByteLimit) {
            do {
                try handle.seek(toOffset: size - UInt64(tailByteLimit))
            } catch {
                return
            }
            discardPartialFirstLine = true
        } else {
            do {
                try handle.seek(toOffset: 0)
            } catch {
                return
            }
        }

        var pending = Data()       // bytes of the current line so far
        var skippingLine = false   // current line exceeded the cap

        func emit(_ lineData: Data) {
            if lineData.isEmpty { return }
            guard let line = String(data: lineData, encoding: .utf8) else { return }
            body(line)
        }

        while true {
            let chunk: Data
            do {
                guard let data = try handle.read(upToCount: 64 * 1024),
                      !data.isEmpty else { break }
                chunk = data
            } catch {
                break
            }
            var rest = chunk[...]
            while let newline = rest.firstIndex(of: 0x0A) {
                let segment = rest[..<newline]
                rest = rest[(newline + 1)...]
                if discardPartialFirstLine {
                    discardPartialFirstLine = false
                    pending.removeAll()
                    skippingLine = false
                    continue
                }
                if skippingLine {
                    skippingLine = false
                    pending.removeAll()
                    continue
                }
                if pending.count + segment.count > maxLineBytes {
                    pending.removeAll()
                    continue // oversized line: skip it
                }
                pending.append(segment)
                emit(pending)
                pending.removeAll()
            }
            if !rest.isEmpty {
                if discardPartialFirstLine {
                    // Still inside the partial first line; drop
                    // bytes until its newline shows up above.
                } else if skippingLine {
                    // Still inside an oversized line; drop bytes.
                } else if pending.count + rest.count > maxLineBytes {
                    skippingLine = true
                    pending.removeAll()
                } else {
                    pending.append(rest)
                }
            }
        }
        // Final line without a trailing newline.
        if !discardPartialFirstLine && !skippingLine {
            emit(pending)
        }
    }

    private static func json(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    private static func epoch(from value: Any?) -> Double {
        if let n = value as? NSNumber {
            let v = n.doubleValue
            return v > 10_000_000_000 ? v / 1000 : v // milliseconds?
        }
        if let s = value as? String {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = fmt.date(from: s) { return d.timeIntervalSince1970 }
            fmt.formatOptions = [.withInternetDateTime]
            if let d = fmt.date(from: s) { return d.timeIntervalSince1970 }
        }
        return 0
    }

    private static func safeId(_ id: String) -> String {
        id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func scanCodex(home: String) -> [AgentSession] {
        var byId: [String: AgentSession] = [:]
        forEachTailLine(of: home + "/.codex/session_index.jsonl") { line in
            guard let d = json(line) else { return }
            let id = safeId((d["id"] as? String) ?? (d["session_id"] as? String) ?? "")
            guard !id.isEmpty else { return }
            let title = (d["thread_name"] as? String) ?? (d["title"] as? String)
                ?? (d["name"] as? String) ?? "Codex session"
            let folder = (d["cwd"] as? String) ?? (d["folder"] as? String) ?? ""
            let ep = epoch(from: d["updated_at"] ?? d["timestamp"] ?? d["created_at"])
            var cmd = folder.isEmpty ? "" : "cd \(shellQuoted(folder)) && "
            cmd += "codex resume \(id)"
            byId[id] = AgentSession(provider: "Codex", id: id, title: title,
                                    folder: folder, epoch: ep, resumeCommand: cmd)
        }
        return Array(byId.values)
    }

    private static func scanClaude(home: String) -> [AgentSession] {
        var byId: [String: AgentSession] = [:]
        forEachTailLine(of: home + "/.claude/history.jsonl") { line in
            guard let d = json(line) else { return }
            let id = safeId((d["sessionId"] as? String) ?? (d["session_id"] as? String) ?? "")
            guard !id.isEmpty else { return }
            let title = (d["display"] as? String) ?? "Claude Code session"
            let folder = (d["project"] as? String) ?? (d["cwd"] as? String) ?? ""
            let ep = epoch(from: d["timestamp"])
            if let existing = byId[id], existing.epoch > ep { return }
            var cmd = folder.isEmpty ? "" : "cd \(shellQuoted(folder)) && "
            cmd += "claude --resume \(id)"
            byId[id] = AgentSession(provider: "Claude Code", id: id,
                                    title: title.isEmpty ? "Claude Code session" : title,
                                    folder: folder, epoch: ep, resumeCommand: cmd)
        }
        return Array(byId.values)
    }

    // Pi keeps one .jsonl per session under ~/.pi/agent/sessions/<project>/.
    // The resume flag is a best-effort guess; the row is labelled Pi so a
    // wrong guess is obvious and harmless (the command just fails in-shell).
    // Internal with injectable limits for tests; production values are
    // piEnumerationLimit / piSessionLimit above.
    static func scanPi(base: String, enumerationLimit: Int,
                       sessionLimit: Int) -> [AgentSession] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: base) else { return [] }
        var out: [AgentSession] = []
        var visited = 0
        for case let rel as String in walker {
            visited += 1
            if visited > enumerationLimit { break }
            guard rel.hasSuffix(".jsonl") else { continue }
            let full = base + "/" + rel
            let attrs = try? fm.attributesOfItem(atPath: full)
            let modified = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let folder = ((rel as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let name = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension
            out.append(AgentSession(
                provider: "Pi", id: full, title: name, folder: folder, epoch: modified,
                resumeCommand: "pi --session \(shellQuoted(full))"))
            if out.count >= sessionLimit { break }
        }
        return out
    }
}

// MARK: - Sidebar UI

final class SidebarTableView: NSTableView {
    var onKey: ((String) -> Bool)? // return true if handled
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        let key: String
        switch event.keyCode {
        case 36, 76: key = "return"
        case 53: key = "escape"
        default: key = (event.charactersIgnoringModifiers ?? "").lowercased()
        }
        if onKey?(key) == true { return }
        super.keyDown(with: event)
    }
}

final class SidebarController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Native sidebar material (translucent, follows the window
    /// appearance) instead of a flat custom-coloured view.
    let view = NSVisualEffectView()
    var onResume: ((AgentSession) -> Void)?
    var onEscape: (() -> Void)?
    var currentFolder: String = NSHomeDirectory()

    private var table: SidebarTableView!
    private var statusLabel: NSTextField!
    private var sessions: [AgentSession] = []
    private enum Row {
        case header(String)
        case session(AgentSession)
        case note(String)
    }
    private var rows: [Row] = []
    private var groupByFolder = true
    private var filterThisFolder = false

    override init() {
        super.init()
        buildView()
    }

    private func buildView() {
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        let label = NSTextField(labelWithString: "Agent History")
        label.font = NSFont.boldSystemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        let refresh = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise",
                           accessibilityDescription: "Refresh")!,
            target: self, action: #selector(refreshClicked))
        refresh.bezelStyle = .accessoryBar
        refresh.toolTip = "Refresh"
        refresh.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(refresh)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        table = SidebarTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
        column.title = "Sessions"
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList // native Finder-style sidebar list
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 44
        table.target = self
        table.action = #selector(rowClicked) // single click resumes
        table.onKey = { [weak self] key in self?.handleKey(key) ?? false }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false // let the sidebar material show
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            refresh.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            refresh.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            statusLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        view.frame = NSRect(x: 0, y: 0, width: 280, height: 600)
    }

    func focusTable() {
        view.window?.makeFirstResponder(table)
    }

    @objc private func refreshClicked() { refresh() }

    // Async scan state. All three are touched on the main thread
    // only: refresh() is called from UI actions, and scan results
    // are delivered back on main. Overlapping refreshes coalesce
    // into at most one extra scan, and the generation counter
    // drops a result that a newer refresh has superseded.
    private let scanQueue = DispatchQueue(
        label: "nexterm.sidebar.scan", qos: .userInitiated)
    private var scanInFlight = false
    private var scanPending = false
    private var scanGeneration = 0

    /// Rescan agent history off the main thread. Existing rows
    /// stay on screen until results land; selection is preserved
    /// by provider+id where the session still exists. Rapid
    /// repeated refresh (button mashing, R key) never stacks
    /// scans: it queues a single follow-up scan instead.
    func refresh() {
        if scanInFlight {
            scanPending = true
            return
        }
        scanInFlight = true
        scanGeneration += 1
        let generation = scanGeneration
        if sessions.isEmpty {
            statusLabel.stringValue = "Loading sessions..."
        }
        scanQueue.async { [weak self] in
            let found = AgentHistory.scan()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.scanInFlight = false
                if generation == self.scanGeneration {
                    let selected = self.selectedSession()
                    self.sessions = found
                    self.rebuildRows()
                    self.restoreSelection(selected)
                }
                if self.scanPending {
                    self.scanPending = false
                    self.refresh()
                }
            }
        }
    }

    private func selectedSession() -> AgentSession? {
        let row = table.selectedRow
        guard rows.indices.contains(row),
              case .session(let s) = rows[row] else { return nil }
        return s
    }

    private func restoreSelection(_ selected: AgentSession?) {
        guard let selected = selected else { return }
        for (index, row) in rows.enumerated() {
            if case .session(let s) = row,
               s.provider == selected.provider, s.id == selected.id {
                table.selectRowIndexes(IndexSet(integer: index),
                                       byExtendingSelection: false)
                return
            }
        }
    }

    private func rebuildRows() {
        var visible = sessions
        if filterThisFolder {
            visible = visible.filter {
                $0.folder == currentFolder
                    || ($0.folder as NSString).lastPathComponent
                        == (currentFolder as NSString).lastPathComponent
            }
        }
        rows = []
        if visible.isEmpty {
            rows.append(.note(filterThisFolder
                ? "No sessions in this folder. Press F to show all."
                : "No agent sessions found."))
        } else {
            let groups = Dictionary(grouping: visible) { s -> String in
                if groupByFolder {
                    return s.folder.isEmpty ? "(no folder)"
                        : (s.folder as NSString).lastPathComponent
                }
                return s.provider
            }
            let orderedKeys = groups.keys.sorted { a, b in
                let ea = groups[a]?.map { $0.epoch }.max() ?? 0
                let eb = groups[b]?.map { $0.epoch }.max() ?? 0
                return ea > eb
            }
            for key in orderedKeys {
                rows.append(.header(key))
                for s in (groups[key] ?? []).sorted(by: { $0.epoch > $1.epoch }) {
                    rows.append(.session(s))
                }
            }
        }
        rows.append(.note("OpenCode / Hermes history is not read yet (SQLite)."))
        rows.append(.note("Keys: Return resume · R refresh · F this folder · G group · Esc back"))
        let mode = groupByFolder ? "by folder" : "by agent"
        let filter = filterThisFolder ? " · this folder only" : ""
        statusLabel.stringValue = "\(visible.count) sessions · grouped \(mode)\(filter)"
        table.reloadData()
    }

    private func handleKey(_ key: String) -> Bool {
        switch key {
        case "return":
            resumeSelected()
            return true
        case "escape":
            onEscape?()
            return true
        case "r":
            refresh()
            return true
        case "f":
            filterThisFolder.toggle()
            rebuildRows()
            return true
        case "g":
            groupByFolder.toggle()
            rebuildRows()
            return true
        default:
            return false
        }
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .session(let s) = rows[row] else { return }
        onResume?(s)
    }

    private func resumeSelected() {
        let row = table.selectedRow
        guard rows.indices.contains(row), case .session(let s) = rows[row] else { return }
        onResume?(s)
    }

    // NSTableViewDataSource / Delegate
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .session = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 44 }
        switch rows[row] {
        case .header: return 22
        case .note: return 30
        case .session: return 44
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .header(let title):
            let field = NSTextField(labelWithString: title.uppercased())
            field.font = NSFont.boldSystemFont(ofSize: 10)
            field.textColor = .secondaryLabelColor
            return field
        case .note(let text):
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = NSFont.systemFont(ofSize: 10)
            field.textColor = .secondaryLabelColor
            field.maximumNumberOfLines = 2
            return field
        case .session(let s):
            let folderName = (s.folder as NSString).lastPathComponent
            let when = relativeTime(s.epoch)
            let field = NSTextField(wrappingLabelWithString:
                "\(s.title)\n\(s.provider) · \(folderName) · \(when)")
            field.font = NSFont.systemFont(ofSize: 11)
            field.maximumNumberOfLines = 2
            field.lineBreakMode = .byTruncatingTail
            return field
        }
    }
}
