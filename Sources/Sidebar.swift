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
        case 125: key = "down"
        case 126: key = "up"
        default: key = (event.charactersIgnoringModifiers ?? "").lowercased()
        }
        if onKey?(key) == true { return }
        super.keyDown(with: event)
    }
}

/// Coloured circle with the agent's initials, as in the
/// approved sidebar design (Claude orange, Codex green,
/// Pi purple). Drawn, not an image asset, so it stays crisp
/// at any scale and needs no bundled files.
final class AgentBadgeView: NSView {
    private let initials: String
    private let fill: NSColor

    init(provider: String) {
        switch provider {
        case "Claude Code":
            initials = "Cl"
            fill = NSColor(calibratedRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case "Codex":
            initials = "C"
            fill = NSColor(calibratedRed: 0.07, green: 0.65, blue: 0.45, alpha: 1)
        case "Pi":
            initials = "Pi"
            fill = NSColor(calibratedRed: 0.55, green: 0.45, blue: 0.95, alpha: 1)
        default:
            initials = String(provider.prefix(1))
            fill = .systemGray
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(provider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 0.5, dy: 0.5)
        fill.setFill()
        NSBezierPath(ovalIn: circle).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 11),
            .foregroundColor: NSColor.white,
        ]
        let text = initials as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2,
                              y: bounds.midY - size.height / 2),
                  withAttributes: attrs)
    }
}

/// One session row: badge, title over folder path, relative
/// time at the trailing edge. Text colours follow the table's
/// selection background so the selected row stays readable.
final class SessionCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")

    init(session: AgentSession) {
        super.init(frame: .zero)
        let badge = AgentBadgeView(provider: session.provider)
        addSubview(badge)

        titleLabel.stringValue = session.title.isEmpty
            ? "\(session.provider) session" : session.title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        folderLabel.stringValue = Self.displayFolder(session.folder)
        folderLabel.font = NSFont.systemFont(ofSize: 11)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.maximumNumberOfLines = 1
        folderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(folderLabel)

        timeLabel.stringValue = relativeTime(session.epoch)
        timeLabel.font = NSFont.systemFont(ofSize: 11)
        timeLabel.alignment = .right
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(timeLabel)

        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 30),
            badge.heightAnchor.constraint(equalToConstant: 30),
            titleLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),
            folderLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            folderLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            folderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            timeLabel.topAnchor.constraint(equalTo: titleLabel.topAnchor, constant: 1),
        ])
        toolTip = "\(session.provider) — \(session.title)\n\(session.folder)"
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        if backgroundStyle == .emphasized {
            titleLabel.textColor = .white
            folderLabel.textColor = NSColor.white.withAlphaComponent(0.85)
            timeLabel.textColor = NSColor.white.withAlphaComponent(0.9)
        } else {
            titleLabel.textColor = .labelColor
            folderLabel.textColor = .secondaryLabelColor
            timeLabel.textColor = .secondaryLabelColor
        }
    }

    private static func displayFolder(_ folder: String) -> String {
        if folder.isEmpty { return "No folder" }
        let home = NSHomeDirectory()
        if folder == home { return "~" }
        if folder.hasPrefix(home + "/") {
            return "~" + folder.dropFirst(home.count)
        }
        return folder
    }
}

final class SidebarController: NSObject, NSTableViewDataSource,
                               NSTableViewDelegate, NSSearchFieldDelegate {
    /// Native sidebar material (translucent, follows the window
    /// appearance) instead of a flat custom-coloured view.
    let view = NSVisualEffectView()
    var onResume: ((AgentSession) -> Void)?
    var onEscape: (() -> Void)?
    var currentFolder: String = NSHomeDirectory() {
        didSet { if !sessions.isEmpty { rebuildRows() } }
    }

    private var table: SidebarTableView!
    private var countLabel: NSTextField!
    private var searchField: NSSearchField!
    private var filterControl: NSSegmentedControl!
    private var sessions: [AgentSession] = []
    private enum Row {
        case header(String)
        case session(AgentSession)
        case note(String)
    }
    private var rows: [Row] = []
    private var isLoading = false

    /// Provider filter; nil means All. Index matches the
    /// segmented control: All / Codex / Claude / Pi.
    private var providerFilter: String? {
        switch filterControl.selectedSegment {
        case 1: return "Codex"
        case 2: return "Claude Code"
        case 3: return "Pi"
        default: return nil
        }
    }

    override init() {
        super.init()
        buildView()
    }

    private func buildView() {
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active

        let title = NSTextField(labelWithString: "Agent Sessions")
        title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = NSFont.systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(countLabel)

        let refresh = NSButton(
            image: NSImage(systemSymbolName: "arrow.clockwise",
                           accessibilityDescription: "Refresh")!,
            target: self, action: #selector(refreshClicked))
        refresh.bezelStyle = .accessoryBar
        refresh.toolTip = "Refresh (R)"
        refresh.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(refresh)

        searchField = NSSearchField()
        searchField.placeholderString = "Search sessions"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)

        filterControl = NSSegmentedControl(
            labels: ["All", "Codex", "Claude", "Pi"],
            trackingMode: .selectOne,
            target: self, action: #selector(filterChanged))
        filterControl.selectedSegment = 0
        filterControl.segmentDistribution = .fillEqually
        filterControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filterControl)

        table = SidebarTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
        column.title = "Sessions"
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList // native Finder-style sidebar list
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 52
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked) // double-click resumes
        table.onKey = { [weak self] key in self?.handleKey(key) ?? false }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false // let the sidebar material show
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let footer = NSTextField(
            labelWithString: "Up/Down select   Return resume   Esc close")
        footer.font = NSFont.systemFont(ofSize: 10)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            countLabel.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            countLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            refresh.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            refresh.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -6),
            searchField.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            filterControl.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            filterControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            filterControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
    }

    func focusTable() {
        view.window?.makeFirstResponder(table)
    }

    @objc private func refreshClicked() { refresh() }
    @objc private func filterChanged() { rebuildRows() }

    // Live search: filter as the user types.
    func controlTextDidChange(_ obj: Notification) {
        rebuildRows()
    }

    // While typing in search, Up/Down move the selection,
    // Return resumes, Esc closes — no need to leave the field.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            resumeSelected()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onEscape?()
            return true
        default:
            return false
        }
    }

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
            isLoading = true
            rebuildRows()
        }
        scanQueue.async { [weak self] in
            let found = AgentHistory.scan()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.scanInFlight = false
                self.isLoading = false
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
        if let selected = selected {
            for (index, row) in rows.enumerated() {
                if case .session(let s) = row,
                   s.provider == selected.provider, s.id == selected.id {
                    table.selectRowIndexes(IndexSet(integer: index),
                                           byExtendingSelection: false)
                    return
                }
            }
        }
        selectFirstSession()
    }

    private func selectFirstSession() {
        for (index, row) in rows.enumerated() {
            if case .session = row {
                table.selectRowIndexes(IndexSet(integer: index),
                                       byExtendingSelection: false)
                return
            }
        }
    }

    private func isCurrentFolder(_ session: AgentSession) -> Bool {
        if session.folder.isEmpty { return false }
        if session.folder == currentFolder { return true }
        // Pi records only the project directory name, so fall
        // back to comparing the last path component.
        return (session.folder as NSString).lastPathComponent
            == (currentFolder as NSString).lastPathComponent
    }

    private func rebuildRows() {
        let query = searchField.stringValue
            .trimmingCharacters(in: .whitespaces).lowercased()
        let visible = sessions.filter { s in
            if let provider = providerFilter, s.provider != provider {
                return false
            }
            if query.isEmpty { return true }
            return s.title.lowercased().contains(query)
                || s.folder.lowercased().contains(query)
                || s.provider.lowercased().contains(query)
        }
        rows = []
        if isLoading && sessions.isEmpty {
            rows.append(.note("Loading sessions..."))
        } else if visible.isEmpty {
            if sessions.isEmpty {
                rows.append(.note("No agent sessions found.\nCodex, Claude Code and Pi sessions will appear here."))
            } else {
                rows.append(.note("No sessions match your search."))
            }
        } else {
            let here = visible.filter { isCurrentFolder($0) }
            let recent = visible.filter { !isCurrentFolder($0) }
            if !here.isEmpty {
                rows.append(.header("THIS FOLDER"))
                rows.append(contentsOf: here.map { Row.session($0) })
            }
            if !recent.isEmpty {
                rows.append(.header("RECENT"))
                rows.append(contentsOf: recent.map { Row.session($0) })
            }
        }
        countLabel.stringValue = "\(visible.count)"
        table.reloadData()
        // Keep a session selected so Return and the arrow keys
        // always have somewhere to act, unless the current
        // selection is still a session row.
        if selectedSession() == nil {
            selectFirstSession()
        }
    }

    private func moveSelection(by delta: Int) {
        let sessionRows = rows.indices.filter {
            if case .session = rows[$0] { return true }
            return false
        }
        guard !sessionRows.isEmpty else { return }
        let current = table.selectedRow
        let target: Int
        if delta > 0 {
            target = sessionRows.first { $0 > current } ?? sessionRows[sessionRows.count - 1]
        } else {
            target = sessionRows.last { $0 < current } ?? sessionRows[0]
        }
        table.selectRowIndexes(IndexSet(integer: target),
                               byExtendingSelection: false)
        table.scrollRowToVisible(target)
    }

    private func handleKey(_ key: String) -> Bool {
        switch key {
        case "return":
            resumeSelected()
            return true
        case "escape":
            onEscape?()
            return true
        case "down":
            moveSelection(by: 1)
            return true
        case "up":
            moveSelection(by: -1)
            return true
        case "r":
            refresh()
            return true
        case "/":
            view.window?.makeFirstResponder(searchField)
            return true
        default:
            return false
        }
    }

    @objc private func rowDoubleClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .session(let s) = rows[row] else { return }
        onResume?(s)
    }

    private func resumeSelected() {
        guard let s = selectedSession() else { return }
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
        guard rows.indices.contains(row) else { return 52 }
        switch rows[row] {
        case .header: return 26
        case .note: return 52
        case .session: return 52
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .header(let title):
            let field = NSTextField(labelWithString: title)
            field.font = NSFont.boldSystemFont(ofSize: 10)
            field.textColor = .secondaryLabelColor
            return field
        case .note(let text):
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = NSFont.systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            field.maximumNumberOfLines = 3
            return field
        case .session(let s):
            return SessionCellView(session: s)
        }
    }
}
