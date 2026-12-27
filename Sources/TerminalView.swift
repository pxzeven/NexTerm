import Cocoa

// One terminal pane: owns a PTY + Terminal engine, draws the grid.
//
// Burmese rendering: group a same-style Burmese phrase, shape it as
// one piece with CoreText, and draw it at its natural width — no
// squeezing into the columns it owns. Everything after the phrase on
// the row shifts by the difference, so syllables stay connected and
// the cursor sits right
// after the text. No width cap: capping shrank long phrases.

final class TerminalView: NSView, NSTextInputClient, NSSearchFieldDelegate {
    let terminal: Terminal
    private(set) var pid: pid_t = 0
    private var fd: Int32 = -1
    var onTitle: ((String) -> Void)?
    var onExit: ((TerminalView) -> Void)?
    var onFocus: ((TerminalView) -> Void)?
    var onCwd: ((String) -> Void)?
    var onGridSize: ((Int, Int) -> Void)? // cols, rows after a resize
    var onMetricsChanged: (() -> Void)?   // cell size changed (font)
    private(set) var shellName = "zsh"
    private(set) var cwd: String
    var folderName: String {
        cwd == NSHomeDirectory() ? "~" : (cwd as NSString).lastPathComponent
    }
    var isActivePane = true { didSet { needsDisplay = true } }
    var showPaneBorder = false { didSet { needsDisplay = true } }

    // Tight padding like Apple Terminal.app.
    static let padX: CGFloat = 4
    static let padY: CGFloat = 2
    private let paddingX: CGFloat = TerminalView.padX
    private let paddingY: CGFloat = TerminalView.padY
    private var fontSize: CGFloat
    private var monoFont: NSFont
    private var monoBold: NSFont
    private var monoItalic: NSFont
    private var myanmarFont: CTFont
    private var myanmarBold: CTFont
    private(set) var cellW: CGFloat = 8
    private(set) var cellH: CGFloat = 20
    private var baseline: CGFloat = 15 // from top of cell

    private var scrollOffset = 0        // lines scrolled back from the bottom
    private var markedText = ""
    private var selectionStart: (line: Int, col: Int)?
    private var selectionEnd: (line: Int, col: Int)?
    private var draggingSelection = false
    /// Selection autoscroll: while dragging beyond the top/bottom
    /// edge, a timer scrolls the scrollback and extends the
    /// selection to the edge cell, so text off-screen can be
    /// selected in one drag (like Apple Terminal).
    private var autoscrollTimer: Timer?
    private var lastDragPoint: NSPoint?
    private var wheelRemainder: CGFloat = 0
    /// Native overlay scroller, Apple Terminal style: appears
    /// while scrolling through history, fades out after.
    private var scroller: NSScroller?
    private var scrollerHideTimer: Timer?
    private var attrCache: [String: NSAttributedString] = [:]
    private var phraseWidthCache: [String: CGFloat] = [:]

    private var blinkOn = true
    private var blinkTimer: Timer?
    private var incoming = Data()
    private var feedScheduled = false
    private let writeQueue = DispatchQueue(label: "nexterm.write")
    private var queuedBytes = 0
    private let queuedLock = NSLock()
    private var exited = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, theme: Theme, cwd: String = NSHomeDirectory()) {
        self.cwd = cwd
        fontSize = SettingsStore.shared.fontSize
        monoFont = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: false)
        monoBold = TerminalView.makeMonoFont(size: fontSize, bold: true, italic: false)
        monoItalic = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: true)
        myanmarFont = TerminalView.makeMyanmarFont(size: fontSize, bold: false)
        myanmarBold = TerminalView.makeMyanmarFont(size: fontSize, bold: true)
        terminal = Terminal(cols: 80, rows: 24, theme: theme)
        super.init(frame: frame)
        wantsLayer = true
        updateMetrics()
        terminal.onTitle = { [weak self] t in self?.onTitle?(t) }
        terminal.onReply = { [weak self] bytes in self?.send(bytes) }
        terminal.onCwd = { [weak self] path in
            guard let self = self else { return }
            self.cwd = path
            self.onCwd?(path)
        }
        let sc = NSScroller(frame: .zero)
        sc.scrollerStyle = .overlay
        sc.controlSize = .small
        sc.isHidden = true
        sc.target = self
        sc.action = #selector(scrollerMoved(_:))
        addSubview(sc)
        scroller = sc
        spawnShell()
        startBlinkTimer()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        autoscrollTimer?.invalidate()
        blinkTimer?.invalidate()
        scrollerHideTimer?.invalidate()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopAutoscroll() }
    }

    // MARK: Fonts

    static func makeMonoFont(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let chosen = SettingsStore.shared.fontName
        // Default is SF Mono regular via the system API, explicitly:
        // a name lookup for "SF Mono" can resolve to a heavier face,
        // which made text look bigger/bolder than Apple Terminal's.
        // A family picked in Settings still wins when set.
        var font: NSFont
        if chosen.isEmpty {
            font = NSFont.monospacedSystemFont(
                ofSize: size, weight: bold ? .bold : .regular)
        } else {
            font = NSFont(name: chosen, size: size)
                ?? NSFont.monospacedSystemFont(
                    ofSize: size, weight: bold ? .bold : .regular)
        }
        // Regular weight unless bold was asked for: a chosen family
        // name must never resolve to a semibold/bold face by
        // default — Apple Terminal text is regular weight.
        var traits: NSFontTraitMask = []
        var remove: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        else { remove.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        else { remove.insert(.italicFontMask) }
        if !traits.isEmpty {
            font = NSFontManager.shared.convert(font, toHaveTrait: traits)
        }
        font = NSFontManager.shared.convert(font, toNotHaveTrait: remove)
        return font
    }

    // Myanmar at the same point size as Latin, like Apple Terminal;
    // glyphs are naturally wider and flow layout gives them room.
    static let myanmarSizeFactor: CGFloat = 1.0

    static func makeMyanmarFont(size: CGFloat, bold: Bool) -> CTFont {
        let size = size * myanmarSizeFactor
        let chosen = SettingsStore.shared.myanmarFontName
        if !chosen.isEmpty {
            let font = CTFontCreateWithName(chosen as CFString, size, nil)
            var chars: [UniChar] = [0x1000]
            var glyphs: [CGGlyph] = [0]
            if CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 1) && glyphs[0] != 0 {
                return font
            }
        }
        let names = bold
            ? ["Myanmar MN Bold", "MyanmarMN-Bold", "NotoSansMyanmar-Bold", "Padauk-Bold",
               "Myanmar MN", "Noto Sans Myanmar", "Padauk"]
            : ["Myanmar MN", "MyanmarMN", "Myanmar Sangam MN", "Noto Sans Myanmar",
               "NotoSansMyanmar-Regular", "Padauk", "Pyidaungsu"]
        for name in names {
            let font = CTFontCreateWithName(name as CFString, size, nil)
            var chars: [UniChar] = [0x1000] // U+1000 MYANMAR LETTER KA (font coverage probe)
            var glyphs: [CGGlyph] = [0]
            if CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 1) && glyphs[0] != 0 {
                return font
            }
        }
        return CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// Single source of truth for cell metrics, shared by live panes
    /// and by contentSize() so an 80x24 window really fits 80x24.
    ///
    /// Measured from macOS Terminal.app itself (SF Mono 11pt):
    /// cell advance 7pt, line height 14pt, baseline 11pt from the
    /// cell top. Terminal.app uses integer cell metrics — the
    /// advance is rounded up to whole points, not the font's exact
    /// fractional advance (6.6pt at 11pt). Scaling those measured
    /// values linearly with font size:
    ///   cellW    = ceil(advance)        -> 7pt at 11pt
    ///   cellH    = round(size * 14/11)  -> 14pt at 11pt
    ///   baseline = cellH * 11/14        -> 11pt at 11pt
    /// 80x24 content at 11pt: 80*7+8 = 568 wide, 24*14+4 = 340
    /// tall. (The previous 11.5pt / 1.30x metrics gave 560x363 —
    /// same width, 23pt too tall, which is why NexTerm looked
    /// bigger than Apple Terminal behind it.)
    /// There is no per-row clipping, so tall Burmese marks may
    /// paint slightly into the neighbouring row, which reads fine.
    static func metrics(size: CGFloat, mono: NSFont)
        -> (cellW: CGFloat, cellH: CGFloat, baseline: CGFloat) {
        let w = ("M" as NSString).size(withAttributes: [.font: mono]).width
        let cellW = max(4, ceil(w))
        let cellH = max(8, (size * 14.0 / 11.0).rounded())
        let baseline = cellH * 11.0 / 14.0
        return (cellW, cellH, baseline)
    }

    private func updateMetrics() {
        let m = TerminalView.metrics(size: fontSize, mono: monoFont)
        cellW = m.cellW
        cellH = m.cellH
        baseline = m.baseline
        attrCache.removeAll()
        phraseWidthCache.removeAll()
    }

    /// Pane size that fits exactly `cols` x `rows` cells at the
    /// current font settings — used to open windows at 80x24 like
    /// Apple Terminal.app.
    static func contentSize(cols: Int, rows: Int) -> NSSize {
        let size = SettingsStore.shared.fontSize
        let mono = makeMonoFont(size: size, bold: false, italic: false)
        let m = metrics(size: size, mono: mono)
        return NSSize(width: CGFloat(cols) * m.cellW + padX * 2,
                      height: CGFloat(rows) * m.cellH + padY * 2)
    }

    func setFontSize(_ size: CGFloat) {
        fontSize = min(28, max(9, size))
        SettingsStore.shared.fontSize = fontSize
        monoFont = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: false)
        monoBold = TerminalView.makeMonoFont(size: fontSize, bold: true, italic: false)
        monoItalic = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: true)
        myanmarFont = TerminalView.makeMyanmarFont(size: fontSize, bold: false)
        myanmarBold = TerminalView.makeMyanmarFont(size: fontSize, bold: true)
        updateMetrics()
        layoutGrid()
        onMetricsChanged?()
        needsDisplay = true
    }
    func zoomIn() { setFontSize(fontSize + 0.5) }
    func zoomOut() { setFontSize(fontSize - 0.5) }
    func zoomReset() { setFontSize(11) }

    func applyTheme(_ theme: Theme) {
        terminal.theme = theme
        attrCache.removeAll()
        styleFindBar()
        needsDisplay = true
    }

    /// Re-read every setting (theme, fonts, size) and redraw. Called when
    /// the settings panel changes something, for every open pane.
    func applySettings() {
        terminal.theme = SettingsStore.shared.theme
        fontSize = SettingsStore.shared.fontSize
        monoFont = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: false)
        monoBold = TerminalView.makeMonoFont(size: fontSize, bold: true, italic: false)
        monoItalic = TerminalView.makeMonoFont(size: fontSize, bold: false, italic: true)
        myanmarFont = TerminalView.makeMyanmarFont(size: fontSize, bold: false)
        myanmarBold = TerminalView.makeMyanmarFont(size: fontSize, bold: true)
        updateMetrics()
        layoutGrid()
        onMetricsChanged?()
        styleFindBar()
        needsDisplay = true
    }

    // MARK: PTY

    private func spawnShell() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        shellName = (shell as NSString).lastPathComponent
        let zdotdir = ShellIntegration.zdotdir(forShell: shell) ?? ""
        var childPid: pid_t = 0
        fd = nex_spawn_pty(shell, Int32(terminal.cols), Int32(terminal.rows),
                           cwd, zdotdir, &childPid)
        pid = childPid
        guard fd >= 0 else {
            exited = true
            terminal.feed(Data("NexTerm: could not start shell \(shell)\r\n[process exited — press Enter to close]\r\n".utf8))
            return
        }
        let readFd = fd
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(readFd, &buffer, buffer.count)
                if n <= 0 { break }
                let chunk = Data(buffer[0..<n])
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.incoming.count < 8 * 1024 * 1024 { self.incoming.append(chunk) }
                    if !self.feedScheduled {
                        self.feedScheduled = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) {
                            self.feedScheduled = false
                            let data = self.incoming
                            self.incoming = Data()
                            if !data.isEmpty {
                                self.terminal.feed(data)
                                self.refreshSearchAfterOutput()
                                self.scheduleDisplay()
                            }
                        }
                    }
                }
            }
            close(readFd) // read thread owns the fd; shutdown() must
            // not close it (fd reuse race with write queue)
            DispatchQueue.main.async {
                guard let self = self, !self.exited else { return }
                self.exited = true
                // Keep the pane (and its scrollback) readable; Enter or
                // Cmd+W closes it. Auto-closing made `exit` output and
                // fast-failing shells vanish without explanation.
                self.terminal.feed(Data("\r\n[process exited — press Enter to close]\r\n".utf8))
                self.needsDisplay = true
            }
        }
    }

    /// Any input to the shell clears the selection, so a highlight from
    /// Cmd+A / mouse select never sticks around while typing.
    private func clearSelection() {
        stopAutoscroll()
        if selectionStart != nil || selectionEnd != nil {
            selectionStart = nil
            selectionEnd = nil
            needsDisplay = true
        }
    }

    private var displayScheduled = false
    /// Coalesce redraw requests from output bursts into one per runloop
    /// turn, so `yes`-style floods don't redraw per chunk (flicker).
    private func scheduleDisplay() {
        if displayScheduled { return }
        displayScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.displayScheduled = false
            self.needsDisplay = true
        }
    }

    func send(_ bytes: [UInt8]) {
        guard fd >= 0, !bytes.isEmpty, !exited else { return }
        clearSelection()
        // Cap pending input so a runaway paste/script cannot queue forever.
        queuedLock.lock()
        if queuedBytes + bytes.count > 4 * 1024 * 1024 {
            queuedLock.unlock()
            NSSound.beep()
            return
        }
        queuedBytes += bytes.count
        queuedLock.unlock()
        let writeFd = fd
        writeQueue.async { [weak self] in
            bytes.withUnsafeBufferPointer { ptr in
                var sent = 0
                while sent < bytes.count {
                    let n = write(writeFd, ptr.baseAddress! + sent, bytes.count - sent)
                    if n <= 0 { break }
                    sent += n
                }
            }
            guard let self = self else { return }
            self.queuedLock.lock()
            self.queuedBytes -= bytes.count
            self.queuedLock.unlock()
        }
    }
    func sendText(_ text: String) { send(Array(text.utf8)) }

    private func startBlinkTimer() {
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) {
            [weak self] _ in
            guard let self = self else { return }
            guard SettingsStore.shared.cursorBlink,
                  self.window?.firstResponder === self, self.isActivePane else {
                if !self.blinkOn { self.blinkOn = true; self.needsDisplay = true }
                return
            }
            self.blinkOn.toggle()
            self.needsDisplay = true
        }
    }

    func shutdown() {
        stopAutoscroll()
        draggingSelection = false
        blinkTimer?.invalidate()
        blinkTimer = nil
        scrollerHideTimer?.invalidate()
        scrollerHideTimer = nil
        exited = true // suppress the EOF "[process exited]" path
        if pid > 0 {
            kill(pid, SIGHUP)
            let child = pid
            pid = 0
            // Reap in the background so closing never hangs the UI and
            // no zombie is left behind.
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                waitpid(child, &status, 0)
            }
        }
        // Do not close(fd) here: the read thread owns it and closes
        // on EOF after SIGHUP; closing here risks fd reuse while the
        // write queue still writes. Just stop accepting input.
        fd = -1
    }

    // MARK: Layout / resize

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutGrid()
        layoutFindBar()
        layoutScroller()
    }

    private func layoutScroller() {
        guard let sc = scroller else { return }
        let w = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
        sc.frame = NSRect(x: bounds.width - w, y: 0, width: w,
                          height: bounds.height)
        updateScroller()
    }

    private func updateScroller() {
        guard let sc = scroller else { return }
        let total = terminal.lineCount
        let maxOffset = max(0, total - terminal.rows)
        guard maxOffset > 0 else { sc.isHidden = true; return }
        sc.knobProportion = CGFloat(terminal.rows) / CGFloat(total)
        sc.doubleValue = 1 - Double(scrollOffset) / Double(maxOffset)
    }

    /// Show the overlay scroller briefly, like Apple Terminal.
    private func flashScroller() {
        updateScroller()
        guard let sc = scroller, terminal.lineCount > terminal.rows
        else { return }
        sc.isHidden = false
        sc.alphaValue = 1
        scrollerHideTimer?.invalidate()
        scrollerHideTimer = Timer.scheduledTimer(
            withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            guard let sc = self?.scroller else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                sc.animator().alphaValue = 0
            }, completionHandler: { sc.isHidden = true })
        }
    }

    @objc private func scrollerMoved(_ sender: NSScroller) {
        let maxOffset = max(0, terminal.lineCount - terminal.rows)
        scrollOffset = Int(((1 - sender.doubleValue)
                            * Double(maxOffset)).rounded())
        needsDisplay = true
        flashScroller()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutGrid()
    }

    private func layoutGrid() {
        // +0.01 epsilon: exact-fit sizes (80 * 6.6) can land a hair
        // under the integer in floating point and lose a column/row.
        let cols = max(2, Int((bounds.width - paddingX * 2) / cellW + 0.01))
        let rows = max(1, Int((bounds.height - paddingY * 2) / cellH + 0.01))
        if cols != terminal.cols || rows != terminal.rows {
            terminal.resize(cols: cols, rows: rows)
            if fd >= 0 { nex_set_winsize(fd, Int32(cols), Int32(rows)) }
            needsDisplay = true
            onGridSize?(cols, rows)
        }
    }

    // MARK: Drawing

    private func visibleLines() -> (lines: [[Cell]], firstIndex: Int) {
        // Index into scrollback+grid instead of copying all 5,000 lines
        // on every redraw (fast output made that the hot path).
        let total = terminal.lineCount
        let maxOffset = max(0, total - terminal.rows)
        scrollOffset = min(max(0, scrollOffset), maxOffset)
        let end = total - scrollOffset
        let start = max(0, end - terminal.rows)
        return ((start..<end).map { terminal.line(at: $0) }, start)
    }

    private func resolved(_ cell: Cell) -> (fg: RGB, bg: RGB) {
        var fg = cell.fg ?? terminal.theme.fg
        var bg = cell.bg ?? terminal.theme.bg
        if cell.dim { fg = fg.dimmed() }
        if cell.inverse { swap(&fg, &bg) }
        return (fg, bg)
    }

    private func isSelected(line: Int, col: Int) -> Bool {
        guard let s = selectionStart, let e = selectionEnd else { return false }
        let a = (s.line, s.col) <= (e.line, e.col) ? s : e
        let b = (s.line, s.col) <= (e.line, e.col) ? e : s
        if line < a.line || line > b.line { return false }
        if line == a.line && col < a.col { return false }
        if line == b.line && col > b.col { return false }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)
        let theme = terminal.theme
        theme.bg.nsColor.setFill()
        bounds.fill()

        let (lines, firstIndex) = visibleLines()
        for (row, line) in lines.enumerated() {
            let top = paddingY + CGFloat(row) * cellH
            // Backgrounds (merged runs)
            var col = 0
            while col < line.count {
                let cell = line[col]
                let bg = isSelected(line: firstIndex + row, col: col)
                    ? theme.selection : resolved(cell).bg
                var end = col
                while end + 1 < line.count {
                    let nextBg = isSelected(line: firstIndex + row, col: end + 1)
                        ? theme.selection : resolved(line[end + 1]).bg
                    if nextBg != bg { break }
                    end += 1
                }
                if bg != theme.bg {
                    bg.nsColor.setFill()
                    // Flow layout: Burmese phrases before this run shift it,
                    // and a phrase inside the run widens it.
                    let runX = paddingX + CGFloat(col) * cellW
                        + flowDelta(line, upTo: col)
                    let runW = CGFloat(end - col + 1) * cellW
                        + flowDelta(line, upTo: end + 1) - flowDelta(line, upTo: col)
                    NSRect(x: runX, y: top, width: runW, height: cellH).fill()
                }
                col = end + 1
            }
            drawSearchHighlight(row: row, line: line,
                                firstIndex: firstIndex, top: top)
            drawRowText(line, top: top, ctx: ctx)
            drawHoverUnderline(row: row, line: line,
                               firstIndex: firstIndex, top: top)
        }

        drawCursor(lines: lines, firstIndex: firstIndex, ctx: ctx)
        drawMarkedText(ctx: ctx)

        if showPaneBorder {
            let colour = isActivePane ? theme.accent : theme.selection
            colour.nsColor.withAlphaComponent(isActivePane ? 0.9 : 0.5).setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = isActivePane ? 2 : 1
            path.stroke()
        }
    }

    private func cellIsMyanmar(_ cell: Cell) -> Bool {
        guard !cell.spacer, let first = cell.text.unicodeScalars.first else { return false }
        return isMyanmar(first)
    }

    private func sameStyle(_ a: Cell, _ b: Cell) -> Bool {
        resolved(a).fg == resolved(b).fg && a.bold == b.bold && a.italic == b.italic
            && a.underline == b.underline
    }

    /// End column (exclusive) of the Burmese phrase starting at `start`.
    /// Same-style Burmese cells join; a single space between two Burmese
    /// words joins too, so a sentence flows as one piece.
    private func phraseEnd(_ line: [Cell], from start: Int) -> Int {
        let styleCell = line[start]
        var col = start + 1
        while col < line.count {
            if cellIsMyanmar(line[col]) && sameStyle(line[col], styleCell) {
                col += 1
            } else if col + 1 < line.count && line[col].text == " "
                        && cellIsMyanmar(line[col + 1])
                        && sameStyle(line[col + 1], styleCell) {
                col += 2 // single space joins the phrase
            } else { break }
        }
        return col
    }

    private func phraseText(_ line: [Cell], _ start: Int, _ end: Int) -> String {
        var text = ""
        for c in start..<end { text += line[c].text }
        return text
    }

    /// Natural CoreText width of a Burmese phrase, cached by text+bold.
    private func measureMyanmar(_ text: String, bold: Bool) -> CGFloat {
        let key = "\(bold ? 1 : 0)|\(text)"
        if let cached = phraseWidthCache[key] { return cached }
        let font = bold ? myanmarBold : myanmarFont
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        var width: CGFloat = 0
        if let attrString = CFAttributedStringCreate(
            nil, text as CFString, attrs as CFDictionary) {
            let ctLine = CTLineCreateWithAttributedString(attrString)
            width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        }
        if phraseWidthCache.count > 2000 { phraseWidthCache.removeAll() }
        phraseWidthCache[key] = width
        return width
    }

    /// Width a phrase is actually drawn at: always its natural width.
    /// No cap — capping made the whole phrase shrink once it grew long
    /// enough (or contained a wide syllable), which also threw the
    /// cursor off. Flow layout shifts following text instead.
    private func drawnPhraseWidth(_ text: String, cell: Cell, columns: Int) -> CGFloat {
        let natural = measureMyanmar(text, bold: cell.bold)
        if natural <= 0 { return CGFloat(columns) * cellW }
        return natural
    }

    /// Extra x shift at column `col` caused by Burmese phrases before it
    /// being drawn at natural width instead of columns*cellW.
    private func flowDelta(_ line: [Cell], upTo col: Int) -> CGFloat {
        var delta: CGFloat = 0
        var i = 0
        while i < col && i < line.count {
            if cellIsMyanmar(line[i]) {
                let end = phraseEnd(line, from: i)
                let text = phraseText(line, i, end)
                let drawn = drawnPhraseWidth(text, cell: line[i], columns: end - i)
                if end <= col {
                    delta += drawn - CGFloat(end - i) * cellW
                } else {
                    // Cursor inside the phrase: measure the exact prefix
                    // text so the cursor sits right after its syllable.
                    let prefix = phraseText(line, i, col)
                    let prefixWidth = measureMyanmar(prefix, bold: line[i].bold)
                    delta += prefixWidth - CGFloat(col - i) * cellW
                }
                i = end
            } else {
                i += 1
            }
        }
        return delta
    }

    private func drawRowText(_ line: [Cell], top: CGFloat, ctx: CGContext) {
        // One left-to-right pass with a flow x cursor: Burmese phrases
        // take their natural width, everything else takes its cells.
        var flowX = paddingX
        var col = 0
        while col < line.count {
            let cell = line[col]
            if cellIsMyanmar(cell) {
                let end = phraseEnd(line, from: col)
                let text = phraseText(line, col, end)
                let width = drawnPhraseWidth(text, cell: cell, columns: end - col)
                drawMyanmarPhrase(text, cell: cell, x: flowX,
                                  width: width, top: top, ctx: ctx)
                flowX += width
                col = end
            } else {
                if !cell.spacer && (cell.text != " " || cell.underline) {
                    drawCellText(cell, x: flowX, top: top)
                }
                flowX += cellW // spacer included: wide chars total 2*cellW
                col += 1
            }
        }
    }

    private func drawMyanmarPhrase(_ text: String, cell: Cell, x: CGFloat,
                                   width: CGFloat, top: CGFloat, ctx: CGContext) {
        let fg = resolved(cell).fg
        let font = cell.bold ? myanmarBold : myanmarFont
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: fg.nsColor.cgColor,
        ]
        guard let attrString = CFAttributedStringCreate(
            nil, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrString)
        let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
        // Natural width normally (scale 1); only the safety cap shrinks.
        let scale: CGFloat = natural > 0 ? min(1, width / natural) : 1
        ctx.saveGState()
        // View is flipped: negative y in the text matrix keeps glyphs upright.
        ctx.textMatrix = CGAffineTransform(scaleX: scale, y: -1)
        ctx.textPosition = CGPoint(x: x, y: top + baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        if cell.underline {
            fg.nsColor.setFill()
            NSRect(x: x, y: top + baseline + 2, width: width, height: 1).fill()
        }
    }

    private func attributed(_ cell: Cell) -> NSAttributedString {
        let fg = resolved(cell).fg
        let key = "\(cell.text)|\(fg.r),\(fg.g),\(fg.b)|\(cell.bold)|\(cell.italic)|\(cell.underline)|\(fontSize)"
        if let cached = attrCache[key] { return cached }
        let font = cell.bold ? monoBold : (cell.italic ? monoItalic : monoFont)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fg.nsColor,
        ]
        if cell.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let result = NSAttributedString(string: cell.text, attributes: attrs)
        if attrCache.count > 4000 { attrCache.removeAll() }
        attrCache[key] = result
        return result
    }

    private func drawCellText(_ cell: Cell, x: CGFloat, top: CGFloat) {
        let s = attributed(cell)
        // NSString drawing in a flipped view: draw(at:) takes the top-left
        // of the text box, which is what we want here.
        let y = top + baseline - monoFont.ascender
        s.draw(at: NSPoint(x: x, y: y))
    }

    private func drawCursor(lines: [[Cell]], firstIndex: Int, ctx: CGContext) {
        guard scrollOffset == 0, terminal.cursorVisible else { return }
        if SettingsStore.shared.cursorBlink && !blinkOn
            && window?.firstResponder === self && isActivePane { return }
        let row = terminal.cursorY
        let col = terminal.cursorX
        guard row < lines.count, col < lines[row].count else { return }
        // Flow layout: cursor sits right after the natural-width text.
        let rect = NSRect(x: paddingX + CGFloat(col) * cellW
                              + flowDelta(lines[row], upTo: col),
                          y: paddingY + CGFloat(row) * cellH,
                          width: cellW, height: cellH)
        let focused = window?.firstResponder === self
        let cell = lines[row][col]
        if focused && isActivePane && SettingsStore.shared.cursorStyle == "bar" {
            terminal.theme.cursor.nsColor.setFill()
            NSRect(x: rect.origin.x, y: rect.origin.y,
                   width: 2, height: rect.height).fill()
        } else if focused && isActivePane && cellIsMyanmar(cell) {
            // Block style on a Burmese cell: outline, never cover the glyph.
            terminal.theme.cursor.nsColor.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        } else if focused && isActivePane {
            terminal.theme.cursor.nsColor.withAlphaComponent(0.85).setFill()
            rect.fill()
            if cell.text != " " && !cellIsMyanmar(cell) {
                var inverted = cell
                inverted.fg = terminal.theme.bg
                inverted.bg = terminal.theme.cursor
                inverted.inverse = false
                drawCellText(inverted, x: rect.origin.x, top: rect.origin.y)
            }
        } else {
            terminal.theme.cursor.nsColor.withAlphaComponent(0.7).setStroke()
            NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    /// Flow-adjusted x of the cursor cell (for cursor, marked text, IME).
    private func cursorFlowX() -> CGFloat {
        var x = paddingX + CGFloat(terminal.cursorX) * cellW
        if scrollOffset == 0 {
            let (lines, _) = visibleLines()
            if terminal.cursorY < lines.count {
                x += flowDelta(lines[terminal.cursorY], upTo: terminal.cursorX)
            }
        }
        return x
    }

    private func drawMarkedText(ctx: CGContext) {
        guard !markedText.isEmpty, scrollOffset == 0 else { return }
        let x = cursorFlowX()
        let top = paddingY + CGFloat(terminal.cursorY) * cellH
        var cell = Cell()
        cell.text = markedText
        cell.underline = true
        // Columns = base characters only; combining marks add no width.
        let columns = max(1, markedText.unicodeScalars.filter { !isCombining($0) }.count)
        if markedText.unicodeScalars.first.map(isMyanmar) ?? false {
            let width = drawnPhraseWidth(markedText, cell: cell, columns: columns)
            drawMyanmarPhrase(markedText, cell: cell, x: x,
                              width: width, top: top, ctx: ctx)
        } else {
            drawCellText(cell, x: x, top: top)
        }
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        onFocus?(self)
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    // MARK: Mouse

    private func cellAt(_ point: NSPoint) -> (line: Int, col: Int, row: Int) {
        let (lines, firstIndex) = visibleLines()
        let row = min(terminal.rows - 1, max(0, Int((point.y - paddingY) / cellH)))
        // Inverse flow layout: walk segments at their drawn widths.
        var col = min(terminal.cols - 1, max(0, Int((point.x - paddingX) / cellW)))
        if row < lines.count {
            let line = lines[row]
            var x = paddingX
            var c = 0
            col = max(0, line.count - 1)
            while c < line.count {
                let segEnd: Int
                let segW: CGFloat
                if cellIsMyanmar(line[c]) {
                    segEnd = phraseEnd(line, from: c)
                    segW = drawnPhraseWidth(phraseText(line, c, segEnd),
                                            cell: line[c], columns: segEnd - c)
                } else {
                    segEnd = c + 1
                    segW = cellW
                }
                if point.x < x + segW {
                    let share = segW > 0 ? (point.x - x) / segW : 0
                    col = c + min(segEnd - c - 1,
                                  max(0, Int(share * CGFloat(segEnd - c))))
                    break
                }
                x += segW
                c = segEnd
            }
            col = min(terminal.cols - 1, max(0, col))
        }
        return (firstIndex + row, col, row)
    }

    private func sendMouse(button: Int, pressed: Bool, col: Int, row: Int) {
        if terminal.sgrMouse {
            sendText("\u{1B}[<\(button);\(col + 1);\(row + 1)\(pressed ? "M" : "m")")
        }
    }

    // MARK: Selection autoscroll

    private func stopAutoscroll() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
        lastDragPoint = nil
    }

    /// Flipped coordinates: y grows downward, so above the pane is
    /// y < 0 and below it is y > bounds.height. While the drag point
    /// is outside, keep a timer running that scrolls the scrollback
    /// toward the drag and extends the selection to the edge cell;
    /// stop as soon as the mouse comes back inside.
    private func updateAutoscroll(for point: NSPoint) {
        lastDragPoint = point
        guard draggingSelection,
              point.y < 0 || point.y > bounds.height else {
            autoscrollTimer?.invalidate()
            autoscrollTimer = nil
            return
        }
        guard autoscrollTimer == nil else { return }
        flashScroller()
        autoscrollTimer = Timer.scheduledTimer(
            withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            self?.autoscrollTick()
        }
    }

    private func autoscrollTick() {
        guard draggingSelection, let point = lastDragPoint,
              window != nil else {
            stopAutoscroll()
            return
        }
        let above = point.y < 0
        let below = point.y > bounds.height
        guard above || below else {
            autoscrollTimer?.invalidate()
            autoscrollTimer = nil
            return
        }
        // 1-3 lines per tick, faster the further outside the mouse is.
        let distance = above ? -point.y : point.y - bounds.height
        let lines = min(3, 1 + Int(distance / max(cellH * 2, 1)))
        let maxOffset = max(0, terminal.lineCount - terminal.rows)
        // scrollOffset counts lines back from the live bottom:
        // dragging up scrolls into history, down returns toward live.
        let newOffset = min(maxOffset,
                            max(0, scrollOffset + (above ? lines : -lines)))
        // Extend to the edge cell at the mouse's x, flow-aware.
        let edgeY = above ? paddingY + 1 : bounds.height - paddingY - 1
        let edgePoint = NSPoint(
            x: min(max(point.x, paddingX), bounds.width - paddingX),
            y: edgeY)
        let cell = cellAt(edgePoint)
        if newOffset == scrollOffset
            && selectionEnd?.line == cell.line
            && selectionEnd?.col == cell.col {
            return // already at the limit; nothing more to reveal
        }
        scrollOffset = newOffset
        // Recompute after scrolling so the end lands on the newly
        // revealed edge row, not the row that was there before.
        let revealed = cellAt(edgePoint)
        selectionEnd = (revealed.line, revealed.col)
        updateScroller()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        stopAutoscroll()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let cell = cellAt(point)
        // Cmd+click opens links; plain clicks keep selection / app mouse.
        if event.modifierFlags.contains(.command),
           let link = detectLink(line: cell.line, col: cell.col) {
            openLink(link)
            return
        }
        if terminal.mouseMode > 0 && !event.modifierFlags.contains(.option) {
            sendMouse(button: 0, pressed: true, col: cell.col, row: cell.row)
            return
        }
        selectionStart = (cell.line, cell.col)
        selectionEnd = (cell.line, cell.col)
        draggingSelection = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let cell = cellAt(point)
        // An active selection drag (started with Option in a
        // mouse-reporting app, or plain) keeps selecting even if
        // the modifier is released mid-drag; app mouse reporting
        // only captures drags that did not start as a selection.
        if !draggingSelection, terminal.mouseMode >= 1002,
           !event.modifierFlags.contains(.option) {
            sendMouse(button: 32, pressed: true, col: cell.col, row: cell.row)
            return
        }
        guard draggingSelection else { return }
        selectionEnd = (cell.line, cell.col)
        needsDisplay = true
        updateAutoscroll(for: point)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let cell = cellAt(point)
        if !draggingSelection, terminal.mouseMode > 0,
           !event.modifierFlags.contains(.option) {
            sendMouse(button: 0, pressed: false, col: cell.col, row: cell.row)
            return
        }
        stopAutoscroll()
        if draggingSelection {
            // Land the end on the release cell (clamped to the edge
            // row when released outside after autoscrolling).
            selectionEnd = (cell.line, cell.col)
        }
        draggingSelection = false
        if selectionStart?.line == selectionEnd?.line && selectionStart?.col == selectionEnd?.col {
            selectionStart = nil; selectionEnd = nil
        }
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        if terminal.mouseMode > 0 && !event.modifierFlags.contains(.option) {
            let point = convert(event.locationInWindow, from: nil)
            let cell = cellAt(point)
            let button = event.scrollingDeltaY > 0 ? 64 : 65
            sendMouse(button: button, pressed: true, col: cell.col, row: cell.row)
            return
        }
        wheelRemainder += event.scrollingDeltaY
        let lines = Int(wheelRemainder.rounded())
        if lines != 0 {
            wheelRemainder -= CGFloat(lines)
            scrollOffset += lines
            needsDisplay = true
            flashScroller()
        }
    }

    // MARK: Copy / paste

    @objc func copy(_ sender: Any?) {
        guard let s = selectionStart, let e = selectionEnd else { return }
        let a = (s.line, s.col) <= (e.line, e.col) ? s : e
        let b = (s.line, s.col) <= (e.line, e.col) ? e : s
        let all = terminal.allLines
        var out: [String] = []
        for lineIdx in a.line...b.line where lineIdx >= 0 && lineIdx < all.count {
            let line = all[lineIdx]
            let from = lineIdx == a.line ? a.col : 0
            let to = lineIdx == b.line ? b.col : line.count - 1
            var text = ""
            if from <= to {
                for c in from...min(to, line.count - 1) where !line[c].spacer {
                    text += line[c].text
                }
            }
            while text.hasSuffix(" ") { text.removeLast() }
            out.append(text)
        }
        let joined = out.joined(separator: "\n")
        if !joined.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(joined, forType: .string)
        }
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        if text.utf8.count > 1024 * 1024 {
            NSSound.beep() // refuse pastes over 1 MB
            return
        }
        // Strip control characters (except newline/tab) so a paste cannot
        // press keys or break out of bracketed-paste markers.
        let clean = String(text.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\n" || $0 == "\t"
        }.map { Character($0) })
        scrollOffset = 0
        if terminal.bracketedPaste {
            sendText("\u{1B}[200~" + clean + "\u{1B}[201~")
        } else {
            sendText(clean.replacingOccurrences(of: "\n", with: "\r"))
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        selectionStart = (0, 0)
        selectionEnd = (max(0, terminal.lineCount - 1), terminal.cols - 1)
        needsDisplay = true
    }

    /// Cmd+A: select the editable input (OSC 133 B mark to cursor) when
    /// shell integration marks exist, otherwise select everything.
    @objc func selectInputOrAll(_ sender: Any?) {
        if let start = terminal.inputStart {
            selectionStart = start
            selectionEnd = terminal.cursorAbsolute
            scrollOffset = 0
            needsDisplay = true
        } else {
            selectAll(sender)
        }
    }

    /// Cmd+Shift+A: select the last command's output (OSC 133 C..D).
    @objc func selectOutput(_ sender: Any?) {
        guard let start = terminal.outputStart else { NSSound.beep(); return }
        selectionStart = start
        selectionEnd = terminal.outputEnd ?? terminal.cursorAbsolute
        needsDisplay = true
    }


    // MARK: Find (Cmd+F) + clickable links

    struct SearchMatch: Equatable {
        var line: Int
        var startCol: Int
        var endCol: Int // inclusive
    }

    enum LinkKind { case url, path }
    struct DetectedLink: Equatable {
        var line: Int
        var startCol: Int
        var endCol: Int // inclusive
        var kind: LinkKind
        var target: String
    }

    private var findBar: NSView?
    private var findField: NSSearchField?
    private var findCountLabel: NSTextField?
    private var findButtons: [NSButton] = []
    private var searchMatches: [SearchMatch] = []
    private var currentMatchIndex: Int?
    private var hoverLink: DetectedLink?
    private var lastSearchRefresh = Date.distantPast

    private var findBarVisible: Bool {
        if let bar = findBar { return !bar.isHidden }
        return false
    }

    @objc func showFind(_ sender: Any?) {
        buildFindBarIfNeeded()
        findBar?.isHidden = false
        layoutFindBar()
        styleFindBar()
        if let field = findField {
            window?.makeFirstResponder(field)
            field.selectText(nil)
        }
        if let field = findField, !field.stringValue.isEmpty {
            runSearch(preserveIndex: true, scroll: false)
        }
        needsDisplay = true
    }

    @objc func findNext(_ sender: Any?) { stepSearch(1) }
    @objc func findPrevious(_ sender: Any?) { stepSearch(-1) }

    private func stepSearch(_ delta: Int) {
        if !findBarVisible {
            // Cmd+G with no bar: reopen with the last query, or just open.
            showFind(nil)
            if searchMatches.isEmpty { return }
        }
        guard !searchMatches.isEmpty else { NSSound.beep(); return }
        let n = searchMatches.count
        let cur = currentMatchIndex ?? (delta > 0 ? -1 : 0)
        currentMatchIndex = ((cur + delta) % n + n) % n
        updateFindCount()
        scrollToCurrentMatch()
        needsDisplay = true
    }

    private func closeFind() {
        findBar?.isHidden = true
        searchMatches = []
        currentMatchIndex = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func buildFindBarIfNeeded() {
        guard findBar == nil else { return }
        // Native popover material + NSSearchField: the standard
        // macOS find look, no custom colours.
        let bar = NSVisualEffectView(frame: NSRect(x: 0, y: 8, width: 340, height: 34))
        bar.material = .popover
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 8
        bar.layer?.masksToBounds = true
        bar.shadow = NSShadow()
        bar.shadow?.shadowOffset = NSSize(width: 0, height: -2)
        bar.shadow?.shadowBlurRadius = 6
        bar.shadow?.shadowColor = NSColor.black.withAlphaComponent(0.35)

        let field = NSSearchField(frame: NSRect(x: 8, y: 6, width: 176, height: 22))
        field.placeholderString = "Find"
        field.font = NSFont.systemFont(ofSize: 12)
        field.focusRingType = .none
        field.delegate = self
        bar.addSubview(field)

        let count = NSTextField(labelWithString: "0/0")
        count.frame = NSRect(x: 188, y: 9, width: 52, height: 16)
        count.alignment = .right
        count.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        bar.addSubview(count)

        func button(_ symbol: String, _ x: CGFloat, _ action: Selector) -> NSButton {
            let b = NSButton(
                image: NSImage(systemSymbolName: symbol,
                               accessibilityDescription: nil)!,
                target: self, action: action)
            b.frame = NSRect(x: x, y: 5, width: 26, height: 24)
            b.bezelStyle = .inline
            b.isBordered = false
            bar.addSubview(b)
            return b
        }
        findButtons = [button("chevron.up", 244, #selector(findPreviousClicked)),
                       button("chevron.down", 272, #selector(findNextClicked)),
                       button("xmark", 304, #selector(findCloseClicked))]

        addSubview(bar)
        findBar = bar
        findField = field
        findCountLabel = count
    }

    @objc private func findNextClicked() { stepSearch(1) }
    @objc private func findPreviousClicked() { stepSearch(-1) }
    @objc private func findCloseClicked() { closeFind() }

    private func layoutFindBar() {
        guard let bar = findBar else { return }
        let w = min(340, max(220, bounds.width - 16))
        bar.frame = NSRect(x: bounds.width - w - 8, y: 8, width: w, height: 34)
        // Shrink the field first in narrow panes; buttons stay right-aligned.
        findField?.frame = NSRect(x: 8, y: 6, width: max(70, w - 164), height: 22)
        findCountLabel?.frame = NSRect(x: w - 152, y: 9, width: 52, height: 16)
        for (i, b) in findButtons.enumerated() {
            b.frame.origin.x = w - 96 + CGFloat(i) * 28 + (i == 2 ? 4 : 0)
        }
    }

    private func styleFindBar() {
        // Native popover material + system colours only; nothing
        // theme-derived to restyle.
        findCountLabel?.textColor = .secondaryLabelColor
        updateFindCount()
    }

    private func updateFindCount() {
        guard let label = findCountLabel else { return }
        if searchMatches.isEmpty {
            label.stringValue = "0/0"
        } else {
            label.stringValue = "\((currentMatchIndex ?? 0) + 1)/\(searchMatches.count)"
        }
        // Reddish field text when the query finds nothing.
        if let field = findField {
            let noMatch = !field.stringValue.isEmpty && searchMatches.isEmpty
            field.textColor = noMatch ? NSColor.systemRed : nil
        }
    }

    /// Line text plus, for each Character, the column it came from.
    /// Burmese syllables live in one cell as a multi-scalar Character,
    /// so searching the concatenated text finds them naturally.
    private func lineTextMap(_ line: [Cell]) -> (text: String, cols: [Int]) {
        var text = ""
        var cols: [Int] = []
        for (c, cell) in line.enumerated() where !cell.spacer {
            for _ in cell.text { cols.append(c) }
            text += cell.text
        }
        return (text, cols)
    }

    private func runSearch(preserveIndex: Bool, scroll: Bool) {
        guard let field = findField else { return }
        let query = field.stringValue
        let oldIndex = currentMatchIndex
        searchMatches = []
        currentMatchIndex = nil
        guard !query.isEmpty else {
            updateFindCount()
            needsDisplay = true
            return
        }
        let total = terminal.lineCount
        for lineIdx in 0..<total {
            let line = terminal.line(at: lineIdx)
            let (text, cols) = lineTextMap(line)
            var searchFrom = text.startIndex
            while let range = text.range(of: query, options: [.caseInsensitive],
                                          range: searchFrom..<text.endIndex) {
                let startChar = text.distance(from: text.startIndex,
                                              to: range.lowerBound)
                let endChar = text.distance(from: text.startIndex,
                                            to: range.upperBound) - 1
                if startChar < cols.count && endChar >= startChar {
                    searchMatches.append(SearchMatch(
                        line: lineIdx,
                        startCol: cols[startChar],
                        endCol: cols[min(endChar, cols.count - 1)]))
                    if searchMatches.count >= 5000 { break }
                }
                searchFrom = range.upperBound
                if searchFrom >= text.endIndex { break }
            }
            if searchMatches.count >= 5000 { break }
        }
        if !searchMatches.isEmpty {
            if preserveIndex, let old = oldIndex, old < searchMatches.count {
                currentMatchIndex = old
            } else {
                // First match at or after the visible top, else wrap to first.
                let (_, firstIndex) = visibleLines()
                currentMatchIndex = searchMatches.firstIndex {
                    $0.line >= firstIndex
                } ?? 0
            }
            if scroll { scrollToCurrentMatch() }
        }
        updateFindCount()
        needsDisplay = true
    }

    /// Output arriving while the find bar is open shifts line indices;
    /// recompute quietly without moving the view.
    private func refreshSearchAfterOutput() {
        guard findBarVisible, let field = findField,
              !field.stringValue.isEmpty else { return }
        // Throttle: output floods must not re-search 5,000 lines per chunk.
        guard Date().timeIntervalSince(lastSearchRefresh) > 0.5 else { return }
        lastSearchRefresh = Date()
        runSearch(preserveIndex: true, scroll: false)
    }

    private func scrollToCurrentMatch() {
        guard let idx = currentMatchIndex,
              idx < searchMatches.count else { return }
        let match = searchMatches[idx]
        let total = terminal.lineCount
        let (_, firstIndex) = visibleLines()
        if match.line >= firstIndex && match.line < firstIndex + terminal.rows {
            return // already visible
        }
        // Put the match a third of the way down the pane.
        let desiredFirst = max(0, match.line - terminal.rows / 3)
        scrollOffset = max(0, total - terminal.rows - desiredFirst)
        needsDisplay = true
    }

    // NSTextFieldDelegate (find field)
    func controlTextDidChange(_ obj: Notification) {
        runSearch(preserveIndex: false, scroll: true)
    }

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            closeFind()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            stepSearch(shift ? -1 : 1)
            return true
        default:
            return false
        }
    }

    /// Search highlight for one visible row, flow-offset like selection.
    private func drawSearchHighlight(row: Int, line: [Cell],
                                     firstIndex: Int, top: CGFloat) {
        guard findBarVisible, !searchMatches.isEmpty else { return }
        let lineIdx = firstIndex + row
        for (i, match) in searchMatches.enumerated() {
            if match.line > lineIdx { break } // matches are line-sorted
            guard match.line == lineIdx else { continue }
            let x = paddingX + CGFloat(match.startCol) * cellW
                + flowDelta(line, upTo: match.startCol)
            let w = CGFloat(match.endCol - match.startCol + 1) * cellW
                + flowDelta(line, upTo: match.endCol + 1)
                - flowDelta(line, upTo: match.startCol)
            let colour = i == currentMatchIndex
                ? terminal.theme.cursor.nsColor.withAlphaComponent(0.55)
                : terminal.theme.accent.nsColor.withAlphaComponent(0.30)
            colour.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: top + 1,
                                             width: max(w, 2),
                                             height: cellH - 2),
                         xRadius: 3, yRadius: 3).fill()
        }
    }

    // MARK: Link detection / opening

    private func detectLink(line lineIdx: Int, col rawCol: Int) -> DetectedLink? {
        guard lineIdx >= 0, lineIdx < terminal.lineCount else { return nil }
        let line = terminal.line(at: lineIdx)
        guard !line.isEmpty else { return nil }
        var col = min(max(0, rawCol), line.count - 1)
        if line[col].spacer && col > 0 { col -= 1 }

        // OSC 8 hyperlink cells win over text detection.
        if let target = line[col].link, !target.isEmpty {
            var start = col, end = col
            while start > 0 && line[start - 1].link == target { start -= 1 }
            while end + 1 < line.count && line[end + 1].link == target { end += 1 }
            let isPath = target.hasPrefix("file://") || target.hasPrefix("/")
                || target.hasPrefix("~/")
            return DetectedLink(line: lineIdx, startCol: start, endCol: end,
                                kind: isPath ? .path : .url, target: target)
        }

        let (text, cols) = lineTextMap(line)
        let chars = Array(text)
        guard let charIdx = cols.firstIndex(of: col), charIdx < chars.count
        else { return nil }
        // Word = run of non-whitespace, non-quote/bracket characters.
        let stops: Set<Character> = [" ", "\t", "<", ">", "\"", "'", "`", "|"]
        var start = charIdx, end = charIdx
        while start > 0 && !stops.contains(chars[start - 1]) { start -= 1 }
        while end + 1 < chars.count && !stops.contains(chars[end + 1]) { end += 1 }
        // Trim wrapping punctuation: (https://x), [see ~/a.txt].
        let leading: Set<Character> = ["(", "[", "{", "\"", "'"]
        let trailing: Set<Character> = [")", "]", "}", ".", ",", ";", ":", "!", "?"]
        while start <= end && leading.contains(chars[start]) { start += 1 }
        while end >= start && trailing.contains(chars[end]) { end -= 1 }
        guard start <= end, start < cols.count, end < cols.count else { return nil }
        var word = String(chars[start...end])
        let lower = word.lowercased()

        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard word.count > (lower.hasPrefix("https://") ? 8 : 7) else { return nil }
            return DetectedLink(line: lineIdx, startCol: cols[start],
                                endCol: cols[end], kind: .url, target: word)
        }
        if lower.hasPrefix("www.") && word.dropFirst(4).contains(".") {
            return DetectedLink(line: lineIdx, startCol: cols[start],
                                endCol: cols[end], kind: .url,
                                target: "https://" + word)
        }
        if word.hasPrefix("~/") || word.hasPrefix("/Users/") {
            // Strip compiler-style :line:col suffixes.
            if let colon = word.range(of: ":[0-9]+(:[0-9]+)?$",
                                        options: .regularExpression) {
                word = String(word[..<colon.lowerBound])
            }
            return DetectedLink(line: lineIdx, startCol: cols[start],
                                endCol: cols[end], kind: .path, target: word)
        }
        return nil
    }

    private func openLink(_ link: DetectedLink) {
        switch link.kind {
        case .url:
            var url = URL(string: link.target)
            if url == nil {
                let encoded = link.target.addingPercentEncoding(
                    withAllowedCharacters: .urlQueryAllowed)
                url = encoded.flatMap { URL(string: $0) }
            }
            if let url = url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            } else {
                NSSound.beep()
            }
        case .path:
            var path = link.target
            if path.hasPrefix("file://"), let url = URL(string: path) {
                path = url.path
            } else if path.hasPrefix("~/") {
                path = NSHomeDirectory() + String(path.dropFirst(1))
            }
            if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: path)])
            } else {
                NSSound.beep()
            }
        }
    }

    private func updateHover(point: NSPoint, modifiers: NSEvent.ModifierFlags) {
        var link: DetectedLink? = nil
        if modifiers.contains(.command) {
            let cell = cellAt(point)
            link = detectLink(line: cell.line, col: cell.col)
        }
        if link != hoverLink {
            hoverLink = link
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                      .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            let cell = cellAt(point)
            if detectLink(line: cell.line, col: cell.col) != nil {
                NSCursor.pointingHand.set()
                return
            }
        }
        NSCursor.iBeam.set()
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(point: convert(event.locationInWindow, from: nil),
                    modifiers: event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        if hoverLink != nil { hoverLink = nil; needsDisplay = true }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if let window = window {
            let point = convert(window.mouseLocationOutsideOfEventStream,
                                from: nil)
            updateHover(point: point, modifiers: event.modifierFlags)
            if event.modifierFlags.contains(.command), hoverLink != nil {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.iBeam.set()
            }
        }
    }

    /// Accent underline under the Cmd-hovered link, flow-offset.
    private func drawHoverUnderline(row: Int, line: [Cell],
                                    firstIndex: Int, top: CGFloat) {
        guard let link = hoverLink, link.line == firstIndex + row else { return }
        let x = paddingX + CGFloat(link.startCol) * cellW
            + flowDelta(line, upTo: link.startCol)
        let w = CGFloat(link.endCol - link.startCol + 1) * cellW
            + flowDelta(line, upTo: link.endCol + 1)
            - flowDelta(line, upTo: link.startCol)
        terminal.theme.accent.nsColor.setFill()
        NSRect(x: x, y: top + baseline + 3, width: max(w, 2), height: 1.5).fill()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        if exited {
            // Dead pane: Enter / Esc / Space closes it, other keys ignored
            // (Cmd combos still go to menus).
            if event.modifierFlags.contains(.command) {
                super.keyDown(with: event)
            } else if [36, 76, 53, 49].contains(event.keyCode) {
                onExit?(self)
            }
            return
        }
        let mods = event.modifierFlags
        if mods.contains(.command) {
            super.keyDown(with: event) // menus handle Cmd combos
            return
        }
        if findBarVisible && event.keyCode == 53 { // Esc
            closeFind()
            return
        }
        scrollOffset = 0
        // Function keys
        let fkeys: [UInt16: String] = [
            122: "\u{1B}OP", 120: "\u{1B}OQ", 99: "\u{1B}OR", 118: "\u{1B}OS",
            96: "\u{1B}[15~", 97: "\u{1B}[17~", 98: "\u{1B}[18~", 100: "\u{1B}[19~",
            101: "\u{1B}[20~", 109: "\u{1B}[21~", 103: "\u{1B}[23~", 111: "\u{1B}[24~",
        ]
        if let seq = fkeys[event.keyCode] {
            sendText(seq)
            return
        }
        // Ctrl combos via physical key, so a Burmese layout still gives Ctrl+C.
        if mods.contains(.control) {
            let letters: [UInt16: UInt8] = [
                0: 1, 11: 2, 8: 3, 2: 4, 14: 5, 3: 6, 5: 7, 4: 8, 34: 9, 38: 10,
                40: 11, 37: 12, 46: 13, 45: 14, 31: 15, 35: 16, 12: 17, 15: 18,
                1: 19, 17: 20, 32: 21, 9: 22, 13: 23, 7: 24, 16: 25, 6: 26,
            ]
            if let byte = letters[event.keyCode] { send([byte]); return }
            if event.keyCode == 33 { send([0x1B]); return }  // Ctrl+[
            if event.keyCode == 30 { send([0x1D]); return }  // Ctrl+]
            if event.keyCode == 49 { send([0x00]); return }  // Ctrl+Space
        }
        // Shift+PageUp/Down scrolls the history instead of going to the shell.
        if mods.contains(.shift) && (event.keyCode == 116 || event.keyCode == 121) {
            scrollOffset += event.keyCode == 116 ? terminal.rows : -terminal.rows
            needsDisplay = true
            return
        }
        // Option = Meta (ESC prefix) for plain ASCII
        if mods.contains(.option), !hasMarkedText(),
           let chars = event.characters, chars.count == 1,
           let first = chars.unicodeScalars.first, first.value < 0x80 {
            sendText("\u{1B}" + chars)
            return
        }
        interpretKeyEvents([event])
    }

    private func arrow(_ letter: String) {
        sendText(terminal.appCursorKeys ? "\u{1B}O\(letter)" : "\u{1B}[\(letter)")
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        if let s = string as? String { text = s }
        else if let s = string as? NSAttributedString { text = s.string }
        else { return }
        markedText = ""
        scrollOffset = 0
        sendText(text)
        needsDisplay = true
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): arrow("A")
        case #selector(NSResponder.moveDown(_:)): arrow("B")
        case #selector(NSResponder.moveRight(_:)): arrow("C")
        case #selector(NSResponder.moveLeft(_:)): arrow("D")
        case #selector(NSResponder.moveToBeginningOfLine(_:)): sendText("\u{1B}[H")
        case #selector(NSResponder.moveToEndOfLine(_:)): sendText("\u{1B}[F")
        case #selector(NSResponder.scrollPageUp(_:)): sendText("\u{1B}[5~")
        case #selector(NSResponder.scrollPageDown(_:)): sendText("\u{1B}[6~")
        case #selector(NSResponder.deleteBackward(_:)):
            // While IME composing, backspace edits the marked text,
            // never the shell.
            if !hasMarkedText() { send([0x7F]) }
        case #selector(NSResponder.deleteForward(_:)):
            if !hasMarkedText() { sendText("\u{1B}[3~") }
        case #selector(NSResponder.insertNewline(_:)): sendText("\r")
        case #selector(NSResponder.insertTab(_:)): sendText("\t")
        case #selector(NSResponder.insertBacktab(_:)): sendText("\u{1B}[Z")
        case #selector(NSResponder.cancelOperation(_:)): send([0x1B])
        case #selector(NSResponder.moveUpAndModifySelection(_:)): arrow("A")
        case #selector(NSResponder.moveDownAndModifySelection(_:)): arrow("B")
        case #selector(NSResponder.moveRightAndModifySelection(_:)): arrow("C")
        case #selector(NSResponder.moveLeftAndModifySelection(_:)): arrow("D")
        case #selector(NSResponder.moveWordLeft(_:)): sendText("\u{1B}b")
        case #selector(NSResponder.moveWordRight(_:)): sendText("\u{1B}f")
        default: break
        }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? String { markedText = s }
        else if let s = string as? NSAttributedString { markedText = s.string }
        needsDisplay = true
    }

    func unmarkText() {
        markedText = ""
        needsDisplay = true
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

    func markedRange() -> NSRange {
        markedText.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: 0, length: markedText.utf16.count)
    }

    func hasMarkedText() -> Bool { !markedText.isEmpty }

    func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = NSRect(x: cursorFlowX(),
                          y: paddingY + CGFloat(terminal.cursorY) * cellH,
                          width: cellW, height: cellH)
        let inWindow = convert(rect, to: nil)
        return window?.convertToScreen(inWindow) ?? inWindow
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }
}

// MARK: - zsh shell integration (OSC 133 prompt marks + OSC 7 cwd)
//
// We point ZDOTDIR at ~/.nexterm/zdotdir, whose startup files first source
// the user's real ones, then add precmd/preexec hooks. Everything is
// guarded; if writing fails we return nil and the shell starts normally.

enum ShellIntegration {
    static func zdotdir(forShell shell: String) -> String? {
        guard (shell as NSString).lastPathComponent == "zsh" else { return nil }
        let fm = FileManager.default
        let dir = NSHomeDirectory() + "/.nexterm/zdotdir"
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try writeIfChanged(dir + "/.zshenv", """
                # NexTerm: pass through to the user's own .zshenv
                [[ -f "$HOME/.zshenv" ]] && source "$HOME/.zshenv"
                """)
            try writeIfChanged(dir + "/.zprofile", """
                # NexTerm: pass through to the user's own .zprofile
                [[ -f "$HOME/.zprofile" ]] && source "$HOME/.zprofile"
                """)
            try writeIfChanged(dir + "/.zshrc", zshrc)
        } catch {
            return nil
        }
        return dir
    }

    private static func writeIfChanged(_ path: String, _ content: String) throws {
        let text = content + "\n"
        if let existing = try? String(contentsOfFile: path, encoding: .utf8),
           existing == text {
            return
        }
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static let zshrc = """
        # NexTerm shell integration. Your own .zshrc runs first, untouched.
        [[ -f "$HOME/.zshrc" ]] && source "$HOME/.zshrc"

        if [[ -o interactive ]] && [[ -z "$__NEXTERM_INTEGRATION" ]]; then
          typeset -g __NEXTERM_INTEGRATION=1
          # Critical for Burmese: without this, zsh counts combining marks
          # (medials, vowel signs, asat) as width-1 characters and its line
          # editor redraws with gaps between syllables.
          setopt COMBINING_CHARS
          autoload -Uz add-zsh-hook 2>/dev/null

          __nexterm_precmd() {
            local __nex_status=$?
            # D = previous command done, A = prompt starts, 7 = cwd report
            printf '\\033]133;D;%s\\007\\033]133;A\\007' "$__nex_status"
            local __nex_pwd=${PWD//\\%/%25}
            __nex_pwd=${__nex_pwd// /%20}
            printf '\\033]7;file://%s%s\\007' "${HOST:-localhost}" "$__nex_pwd"
            # B = input starts, emitted at the end of the prompt itself
            if [[ "$PROMPT" != *'133;B'* ]]; then
              PROMPT+=$'%{\\033]133;B\\007%}'
            fi
          }
          __nexterm_preexec() {
            printf '\\033]133;C\\007'
          }
          if (( $+functions[add-zsh-hook] )); then
            add-zsh-hook precmd __nexterm_precmd
            add-zsh-hook preexec __nexterm_preexec
          fi
        fi
        """
}
