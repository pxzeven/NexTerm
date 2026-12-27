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

func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// MARK: - Scanning

enum AgentHistory {
    static func scan() -> [AgentSession] {
        var out: [AgentSession] = []
        out.append(contentsOf: scanCodex())
        out.append(contentsOf: scanClaude())
        out.append(contentsOf: scanPi())
        out.sort { $0.epoch > $1.epoch }
        return Array(out.prefix(120))
    }

    private static func lines(of path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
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

    private static func scanCodex() -> [AgentSession] {
        let home = NSHomeDirectory()
        var byId: [String: AgentSession] = [:]
        for line in lines(of: home + "/.codex/session_index.jsonl") {
            guard let d = json(line) else { continue }
            let id = safeId((d["id"] as? String) ?? (d["session_id"] as? String) ?? "")
            guard !id.isEmpty else { continue }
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

    private static func scanClaude() -> [AgentSession] {
        let home = NSHomeDirectory()
        var byId: [String: AgentSession] = [:]
        for line in lines(of: home + "/.claude/history.jsonl") {
            guard let d = json(line) else { continue }
            let id = safeId((d["sessionId"] as? String) ?? (d["session_id"] as? String) ?? "")
            guard !id.isEmpty else { continue }
            let title = (d["display"] as? String) ?? "Claude Code session"
            let folder = (d["project"] as? String) ?? (d["cwd"] as? String) ?? ""
            let ep = epoch(from: d["timestamp"])
            if let existing = byId[id], existing.epoch > ep { continue }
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
    private static func scanPi() -> [AgentSession] {
        let base = NSHomeDirectory() + "/.pi/agent/sessions"
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: base) else { return [] }
        var out: [AgentSession] = []
        for case let rel as String in walker {
            guard rel.hasSuffix(".jsonl") else { continue }
            let full = base + "/" + rel
            let attrs = try? fm.attributesOfItem(atPath: full)
            let modified = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let folder = ((rel as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let name = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension
            out.append(AgentSession(
                provider: "Pi", id: full, title: name, folder: folder, epoch: modified,
                resumeCommand: "pi --session \(shellQuoted(full))"))
            if out.count >= 40 { break }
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

    func refresh() {
        sessions = AgentHistory.scan()
        rebuildRows()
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
