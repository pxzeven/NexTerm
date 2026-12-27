import Cocoa

// NexTerm — a small native macOS terminal with proper Burmese shaping,
// split panes, tabs, settings, and a local agent-session history sidebar.

let nexTermVersion = "1.0.0"

final class NexWindow: NSWindow {
    var onTabKey: ((Int) -> Void)?       // Cmd+1..9
    var onCycleTab: ((Bool) -> Void)?    // Cmd+Shift+[ ]
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags
        if mods.contains(.command), let chars = event.charactersIgnoringModifiers {
            if let digit = Int(chars), digit >= 1, digit <= 9, !mods.contains(.shift) {
                onTabKey?(digit - 1)
                return true
            }
            if mods.contains(.shift) && chars == "[" { onCycleTab?(false); return true }
            if mods.contains(.shift) && chars == "]" { onCycleTab?(true); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - One window = one native tab (own panes + sidebar)

final class WindowController: NSObject, NSWindowDelegate, NSSplitViewDelegate {
    let window: NexWindow
    var onClose: ((WindowController) -> Void)?
    /// Sidebar resume asks the app delegate for a new native tab
    /// (a new window in this window's tab group) running a command.
    var onNewTabRequest: ((WindowController, String?) -> Void)?
    private var mainSplit: NSSplitView!
    private var sidebar = SidebarController()
    private var paneArea: NSView!
    private var paneContainer = NSView()
    private var panes: [TerminalView] = []
    /// KVO on window.contentLayoutRect (the unobscured content
    /// area; KVO-compliant per WWDC16). The native tab bar steals
    /// space from the content area — the window frame stays the
    /// same size and the content shrinks by the tab bar height.
    /// Observing contentLayoutRect lets us measure that exact
    /// delta when the tab bar appears/disappears and grow/shrink
    /// the frame by the measured amount, preserving the pane
    /// size (grid stays 80x24). No hardcoded tab bar height.
    private var layoutObservation: NSKeyValueObservation?
    private var lastTabBarVisible = false
    private var adjustingFrameForTabBar = false
    private(set) var activePane: TerminalView?
    private var sidebarVisible = false
    private var closing = false
    private var didFitInitialGrid = false

    init(cascadeFrom: NSPoint?, command: String? = nil, cwd: String? = nil) {
        // Instantiate the settings store first so its one-time
        // migrations (font size, stale keys) land before any pane
        // reads the settings.
        _ = SettingsStore.shared
        // Every window opens at the exact 80x24 fit, always. There
        // is deliberately no saved-size restore: restoring a size
        // saved under older metrics (or after a manual resize) put
        // the 80x24 grid in a wrong-shaped frame, narrower and
        // taller than Apple Terminal's. Manual resizing still
        // works during the session; it just isn't remembered.
        let startSize = TerminalView.contentSize(cols: 80, rows: 24)
        window = NexWindow(contentRect: NSRect(origin: .zero, size: startSize),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        super.init()
        window.title = "\(NSUserName()) — -zsh — 80×24"
        if let point = cascadeFrom {
            window.setFrameOrigin(NSPoint(x: point.x + 28, y: point.y - 28))
        } else {
            window.center()
        }
        // AppKit frame restoration stays off so it can't fight the
        // exact 80x24 fit.
        window.isRestorable = false
        // Programmatically created windows default to
        // releasedWhenClosed = true: AppKit would release the
        // window on close while the controller (and tab group)
        // still reference it — over-release crash in AppKit's
        // display cycle. The controller owns the window; it is
        // freed only when the controller is.
        window.isReleasedWhenClosed = false
        // Native macOS window tabs: every NexTerm window shares a
        // tabbing identifier, so Cmd+T (addTabbedWindow) gives the
        // system rounded browser-style tab bar, exactly like Apple
        // Terminal. No custom tab strip any more.
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "NexTermMain"
        window.delegate = self
        window.onTabKey = { [weak self] idx in self?.selectTab(idx) }
        window.onCycleTab = { [weak self] forward in
            self?.cycleTab(forward: forward)
        }

        let content = window.contentView!
        paneArea = NSView()
        paneContainer.autoresizingMask = [.width, .height]
        paneArea.addSubview(paneContainer)
        mainSplit = NSSplitView()
        mainSplit.isVertical = true
        mainSplit.dividerStyle = .thin
        mainSplit.delegate = self
        mainSplit.translatesAutoresizingMaskIntoConstraints = false
        mainSplit.addArrangedSubview(sidebar.view)
        mainSplit.addArrangedSubview(paneArea)
        content.addSubview(mainSplit)

        NSLayoutConstraint.activate([
            mainSplit.topAnchor.constraint(equalTo: content.topAnchor),
            mainSplit.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        sidebar.view.isHidden = true
        sidebar.onResume = { [weak self] session in
            guard let self = self else { return }
            self.onNewTabRequest?(self, session.resumeCommand)
        }
        sidebar.onEscape = { [weak self] in
            guard let self = self, let pane = self.activePane else { return }
            self.window.makeFirstResponder(pane)
        }

        window.titlebarAppearsTransparent = false
        applyWindowChrome()
        applyOpacity()
        let pane = makePane(cwd: cwd ?? NSHomeDirectory())
        panes = [pane]
        pane.frame = paneContainer.bounds
        pane.autoresizingMask = [.width, .height]
        paneContainer.addSubview(pane)
        setActivePane(pane)
        updateResizeIncrements()
        if let command = command {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                pane.sendText(command + "\n")
            }
        }
        startObservingContentLayout()
    }

    deinit {
        layoutObservation?.invalidate()
    }

    private var tabBarVisibleNow: Bool {
        guard let group = window.tabGroup else { return false }
        return group.windows.count > 1 || group.isTabBarVisible
    }

    private func startObservingContentLayout() {
        lastTabBarVisible = tabBarVisibleNow
        layoutObservation = window.observe(\.contentLayoutRect,
                                           options: [.old, .new]) {
            [weak self] _, change in
            guard let self = self,
                  let old = change.oldValue,
                  let new = change.newValue else { return }
            self.contentLayoutChanged(from: old, to: new)
        }
    }

    /// contentLayoutRect changed. It changes on every user resize
    /// too, so only compensate when the tab bar's visibility
    /// actually flipped; then the measured height delta is the
    /// tab bar height (tab transitions don't coincide with drags).
    /// Only the tab group's selected window adjusts the shared
    /// frame; other windows just sync their visibility flag.
    private func contentLayoutChanged(from old: NSRect, to new: NSRect) {
        let visible = tabBarVisibleNow
        guard visible != lastTabBarVisible else { return }
        lastTabBarVisible = visible
        guard !adjustingFrameForTabBar, !closing else { return }
        if let group = window.tabGroup,
           group.selectedWindow !== window { return }
        let delta = new.height - old.height
        guard abs(delta) > 0.5 else { return }
        // Content shrank (tab bar appeared): grow the frame by
        // the same amount. Content grew (tab bar hid): shrink.
        // Top edge fixed, width never touched, cell-snapped resize
        // increments off during the programmatic setFrame so it
        // lands on the exact height.
        adjustingFrameForTabBar = true
        defer { adjustingFrameForTabBar = false }
        let increments = window.contentResizeIncrements
        window.contentResizeIncrements = NSSize(width: 1, height: 1)
        var frame = window.frame
        frame.origin.y += delta
        frame.size.height -= delta
        window.setFrame(frame, display: true)
        window.contentResizeIncrements = increments
    }

    /// Snap live resizing to whole cells, like Apple Terminal:
    /// dragging changes the content size by whole-cell increments,
    /// so starting from an exact grid size (80x24 content is
    /// 568x340pt at 11pt: width 80*7+8, height 24*14+4)
    /// every reachable size stays an exact cols x rows grid with
    /// no partial-cell slack. The minimum is also padding + whole
    /// cells (20x6). Programmatic sizing (the initial fit) is not
    /// constrained by increments. Called on launch and whenever
    /// the font size changes the cell metrics.
    func updateResizeIncrements() {
        guard let pane = activePane else { return }
        window.contentResizeIncrements = NSSize(width: pane.cellW,
                                                height: pane.cellH)
        window.contentMinSize = NSSize(
            width: TerminalView.padX * 2 + pane.cellW * 20,
            height: TerminalView.padY * 2 + pane.cellH * 6)
    }

    var allPanes: [TerminalView] { panes }

    func show(fit: Bool = true) {
        window.makeKeyAndOrderFront(nil)
        // A new tab inherits the tab group's frame; fitting it to
        // 80x24 would resize every tab in the group, so tabs skip
        // the fit and only standalone windows do it.
        if fit { fitInitialGridOnce() }
        updateWindowTitle() // now visible: native tab title can be set
        if let pane = activePane { window.makeFirstResponder(pane) }
    }

    func selectTab(_ idx: Int) {
        guard let windows = window.tabGroup?.windows,
              windows.indices.contains(idx) else { return }
        windows[idx].makeKeyAndOrderFront(nil)
    }

    func cycleTab(forward: Bool) {
        guard let windows = window.tabGroup?.windows, windows.count > 1,
              let idx = windows.firstIndex(of: window) else { return }
        let n = windows.count
        selectTab((idx + (forward ? 1 : n - 1)) % n)
    }

    /// The native tab bar only shows its "+" button at the right
    /// end (like Apple Terminal) when something in the responder
    /// chain implements newWindowForTab(_:). The window delegate
    /// is in the key window's responder chain, so implementing it
    /// here makes AppKit draw the button and call this on click.
    /// Same behaviour as Cmd+T: new tab, same folder.
    @objc func newWindowForTab(_ sender: Any?) {
        onNewTabRequest?(self, nil)
    }

    /// Open at exactly 80x24 like Apple Terminal. The initial content
    /// rect alone was not enough (hidden sidebar / split divider ate
    /// space, giving e.g. 74x17), so after layout we measure the real
    /// pane and grow/shrink the window content by the exact delta.
    /// Runs once; user resizes afterwards are never fought.
    private func fitInitialGridOnce() {
        // Always fits: every new window opens at exactly 80x24.
        // No saved-size path exists to skip this.
        guard !didFitInitialGrid else { return }
        didFitInitialGrid = true
        fitToGrid80x24()
        // One deferred re-check: split-view divider placement can
        // settle a runloop turn after the window is shown, which is
        // how a window could end up off-grid despite the first fit.
        // Runs once, immediately; later user resizes are untouched.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let pane = self.activePane else { return }
            // If a tab bar appeared meanwhile (quick Cmd+T), the
            // group frame is shared; fitting this window to
            // single-window content size would fight it.
            if let group = self.window.tabGroup,
               group.windows.count > 1 || group.isTabBarVisible {
                return
            }
            let needed = TerminalView.contentSize(cols: 80, rows: 24)
            let content = self.window
                .contentRect(forFrameRect: self.window.frame).size
            guard pane.terminal.cols != 80 || pane.terminal.rows != 24
                || abs(content.width - needed.width) > 0.5
                || abs(content.height - needed.height) > 0.5
                || abs(pane.bounds.width - needed.width) > 0.5
                || abs(pane.bounds.height - needed.height) > 0.5
            else { return }
            self.fitToGrid80x24()
        }
    }

    private func fitToGrid80x24() {
        guard let pane = activePane, panes.count == 1,
              !sidebarVisible else { return }
        let needed = TerminalView.contentSize(cols: 80, rows: 24)
        for _ in 0..<4 {
            // Force the whole chain to real frames before measuring:
            // a stale pane frame (e.g. its 800x500 birth size, before
            // autoresizing caught up) makes the delta math nonsense.
            mainSplit.adjustSubviews()
            window.contentView?.layoutSubtreeIfNeeded()
            paneContainer.frame = paneArea.bounds
            pane.frame = paneContainer.bounds
            pane.setFrameSize(pane.frame.size) // recompute grid now
            let have = pane.bounds.size
            let dw = needed.width - have.width
            let dh = needed.height - have.height
            // Done only when the grid is 80x24 AND the pane is the
            // exact computed size — grid alone can be right inside
            // a wrong-shaped frame with partial-cell slack.
            if pane.terminal.cols == 80 && pane.terminal.rows == 24
                && abs(dw) < 0.5 && abs(dh) < 0.5 { break }
            if abs(dw) < 0.5 && abs(dh) < 0.5 { break }
            let content = window.contentRect(forFrameRect: window.frame).size
            window.setContentSize(NSSize(width: content.width + dw,
                                         height: content.height + dh))
        }
        updateWindowTitle()
    }

    /// Standard native chrome like Apple Terminal.app: the window
    /// appearance follows the theme (dark theme = dark titlebar and
    /// native tab bar).
    func applyWindowChrome() {
        let theme = SettingsStore.shared.theme
        window.backgroundColor = theme.bg.nsColor
        let luminance = 0.299 * Double(theme.bg.r) + 0.587 * Double(theme.bg.g)
            + 0.114 * Double(theme.bg.b)
        let dark = luminance <= 140
        window.appearance = SettingsStore.shared.windowAppearance
        _ = dark // native tab bar colours itself from the appearance
    }

    private var themeIsDark: Bool {
        let bg = SettingsStore.shared.theme.bg
        return 0.299 * Double(bg.r) + 0.587 * Double(bg.g)
            + 0.114 * Double(bg.b) <= 140
    }

    /// Apple Terminal-style title: "zn — -zsh — 80×24".
    func updateWindowTitle() {
        guard let pane = activePane else { return }
        window.title = "\(NSUserName()) — -\(pane.shellName) — "
            + "\(pane.terminal.cols)×\(pane.terminal.rows)"
        // Apple-style proxy folder icon in the titlebar, following
        // the focused pane's cwd (home at launch, OSC 7 after).
        window.representedURL = URL(fileURLWithPath: pane.cwd,
                                    isDirectory: true)
        // Native tab label, Apple-style short: "~ — -zsh". The full
        // title stays in the titlebar above the tab bar.
        // Only once the window is on screen / in a tab group:
        // touching tab state during init (before the window is
        // shown) registers it with AppKit tab machinery early.
        if window.isVisible {
            window.tab.title = "\(pane.folderName) — -\(pane.shellName)"
        }
    }

    func applyOpacity() {
        let value = SettingsStore.shared.opacity
        window.alphaValue = CGFloat(value)
        window.isOpaque = value >= 1.0
    }

    func applySettingsToPanes() {
        allPanes.forEach { $0.applySettings() }
        updateResizeIncrements()
        applyWindowChrome()
        applyOpacity()
    }

    // MARK: Panes

    private func makePane(cwd: String) -> TerminalView {
        let pane = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500),
                                theme: SettingsStore.shared.theme, cwd: cwd)
        // Window title stays Apple-style (user — -shell — cols×rows);
        // OSC titles from programs don't replace it.
        pane.onGridSize = { [weak self, weak pane] _, _ in
            guard let self = self, let pane = pane,
                  pane === self.activePane else { return }
            self.updateWindowTitle()
        }
        pane.onCwd = { [weak self, weak pane] _ in
            guard let self = self, let pane = pane,
                  pane === self.activePane else { return }
            self.updateWindowTitle() // title + native tab label
        }
        pane.onMetricsChanged = { [weak self] in
            self?.updateResizeIncrements()
        }
        pane.onExit = { [weak self] p in self?.closePane(p) }
        pane.onFocus = { [weak self] p in self?.setActivePane(p) }
        return pane
    }

    private func setActivePane(_ pane: TerminalView) {
        activePane = pane
        for p in panes {
            p.isActivePane = (p === pane)
            p.showPaneBorder = panes.count > 1
        }
        updateWindowTitle()
    }

    func splitActive(vertical: Bool) {
        guard let pane = activePane,
              let parent = pane.superview else { return }
        let newPane = makePane(cwd: pane.cwd)
        let split = NSSplitView()
        split.isVertical = vertical
        split.dividerStyle = .thin
        split.delegate = self // minimum pane size, below
        split.autoresizingMask = [.width, .height]

        if let parentSplit = parent as? NSSplitView,
           let idx = parentSplit.arrangedSubviews.firstIndex(of: pane) {
            split.frame = pane.frame
            parentSplit.removeArrangedSubview(pane)
            pane.removeFromSuperview()
            split.addArrangedSubview(pane)
            split.addArrangedSubview(newPane)
            parentSplit.insertArrangedSubview(split, at: idx)
        } else {
            split.frame = pane.frame
            pane.removeFromSuperview()
            split.addArrangedSubview(pane)
            split.addArrangedSubview(newPane)
            parent.addSubview(split)
        }
        panes.append(newPane)
        DispatchQueue.main.async {
            let half = vertical ? split.bounds.width / 2 : split.bounds.height / 2
            split.setPosition(half, ofDividerAt: 0)
            self.setActivePane(newPane)
            self.window.makeFirstResponder(newPane)
        }
    }

    enum Direction { case left, right, up, down }

    /// Cmd+Option+Arrow: focus the nearest pane in that direction,
    /// judged by on-screen geometry.
    func focusPane(direction: Direction) {
        guard let current = activePane, panes.count > 1 else { return }
        func centre(_ pane: TerminalView) -> NSPoint {
            let r = pane.convert(pane.bounds, to: nil)
            return NSPoint(x: r.midX, y: r.midY)
        }
        let from = centre(current)
        var best: TerminalView?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for pane in panes where pane !== current {
            let c = centre(pane)
            let dx = c.x - from.x
            let dy = c.y - from.y // window coords: y grows upward
            let primary: CGFloat
            let secondary: CGFloat
            switch direction {
            case .left:  primary = -dx; secondary = abs(dy)
            case .right: primary = dx;  secondary = abs(dy)
            case .up:    primary = dy;  secondary = abs(dx)
            case .down:  primary = -dy; secondary = abs(dx)
            }
            guard primary > 4 else { continue }
            let score = primary + secondary * 2
            if score < bestScore {
                bestScore = score
                best = pane
            }
        }
        if let best = best {
            setActivePane(best)
            window.makeFirstResponder(best)
        }
    }

    func closePane(_ pane: TerminalView) {
        if closing { return }
        guard panes.contains(pane) else { return }
        pane.shutdown()
        // Resign first responder before the view leaves the
        // hierarchy: a deallocated responder left in the chain
        // crashes AppKit's TouchBar/display-cycle bookkeeping.
        if window.firstResponder === pane {
            window.makeFirstResponder(nil)
        }
        panes.removeAll { $0 === pane }
        if panes.isEmpty {
            pane.removeFromSuperview()
            // Close next runloop turn, after this event/display
            // cycle settles, so the tab group never sees a window
            // vanish mid-update.
            DispatchQueue.main.async { [weak self] in
                self?.window.close()
            }
            return
        }
        if let split = pane.superview as? NSSplitView {
            let siblings = split.arrangedSubviews.filter { $0 !== pane }
            pane.removeFromSuperview()
            if siblings.count == 1, let survivor = siblings.first,
               let parent = split.superview {
                survivor.removeFromSuperview()
                if let parentSplit = parent as? NSSplitView,
                   let idx = parentSplit.arrangedSubviews.firstIndex(of: split) {
                    split.removeFromSuperview()
                    survivor.autoresizingMask = [.width, .height]
                    parentSplit.insertArrangedSubview(survivor, at: idx)
                } else {
                    survivor.frame = split.frame
                    survivor.autoresizingMask = [.width, .height]
                    split.removeFromSuperview()
                    parent.addSubview(survivor)
                }
            }
        } else {
            pane.removeFromSuperview()
        }
        if let next = panes.first {
            setActivePane(next)
            window.makeFirstResponder(next)
        }
    }

    func closeActivePane() {
        if let pane = activePane { closePane(pane) }
    }

    // MARK: Sidebar

    func toggleSidebar() {
        sidebarVisible.toggle()
        sidebar.view.isHidden = !sidebarVisible
        if sidebarVisible {
            sidebar.currentFolder = activePane?.cwd ?? NSHomeDirectory()
            sidebar.refresh()
            DispatchQueue.main.async {
                self.mainSplit.setPosition(280, ofDividerAt: 0)
                self.sidebar.focusTable()
            }
        } else if let pane = activePane {
            window.makeFirstResponder(pane)
        }
        mainSplit.adjustSubviews()
    }

    // NSSplitViewDelegate: sidebar a sane width; panes never crush
    // below a usable size while dragging a divider.
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        // The hidden sidebar must take exactly 0 width, divider included.
        splitView === mainSplit && subview === sidebar.view
    }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMin: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === mainSplit { return sidebarVisible ? 200 : 0 }
        return max(proposedMin, splitView.isVertical ? 180 : 110)
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMax: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === mainSplit { return sidebarVisible ? 440 : 0 }
        let limit = splitView.isVertical
            ? splitView.bounds.width - 180
            : splitView.bounds.height - 110
        return min(proposedMax, max(limit, proposedMax - 1))
    }

    // NSWindowDelegate
    // Window size is deliberately not remembered; every standalone
    // window opens at the exact 80x24 fit.
    func windowWillClose(_ notification: Notification) {
        if closing { return }
        closing = true
        layoutObservation?.invalidate()
        layoutObservation = nil
        if window.firstResponder != nil {
            window.makeFirstResponder(nil)
        }
        allPanes.forEach { $0.shutdown() }
        onClose?(self)
    }
}

// MARK: - App delegate (menus + window list)

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [WindowController] = []
    private let settingsPanel = SettingsPanelController()
    private var helpPanel: NSPanel?
    private var themeObserver: NSObjectProtocol?
    private var newsPanel: NSPanel?
    /// Script files Finder asked us to open before launch finished
    /// (double-clicking a .command file launches the app and the
    /// open request can arrive before applicationDidFinishLaunching).
    /// Queued here and flushed at the end of launch, so opening a
    /// script doesn't also leave an empty home-folder window behind.
    private var pendingScriptPaths: [String] = []
    private var didFinishLaunching = false

    private var current: WindowController? {
        controllers.first { $0.window.isKeyWindow } ?? controllers.first
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Settings first, before menus/panes/windows read anything:
        // one-time migrations (font size/name) must land before the
        // first TerminalView is created, or panes are born with
        // stale metrics and the exact 80x24 fit computes wrong.
        _ = SettingsStore.shared
        // Live-switch System theme when macOS Dark Mode toggles.
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main) { [weak self] _ in
            // effectiveAppearance can lag the notification slightly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.controllers.forEach { $0.applySettingsToPanes() }
                self?.settingsPanel.refreshAppearance()
            }
        }
        buildMenus()
        settingsPanel.onChange = { [weak self] in
            self?.controllers.forEach { $0.applySettingsToPanes() }
        }
        didFinishLaunching = true
        if pendingScriptPaths.isEmpty {
            newWindow()
        } else {
            // Launched by opening script file(s): those tabs/windows
            // are the launch UI, no extra empty window.
            let paths = pendingScriptPaths
            pendingScriptPaths = []
            openScripts(paths)
        }
        NSApp.activate(ignoringOtherApps: true)
        showWhatsNewIfNeeded()
        UpdateChecker.checkOnLaunchIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Standalone new window (Cmd+N / launch). A .preferred window
    /// created while another NexTerm window is key can auto-join
    /// its tab group, which is wrong for Cmd+N, so tabbing is
    /// disallowed while it is ordered front, then restored to
    /// .preferred so Cmd+T / drag-to-tab still work from it.
    @discardableResult
    func newWindow(cwd: String? = nil,
                   command: String? = nil) -> WindowController {
        let origin = current?.window.frame.origin
        let controller = makeController(cascadeFrom: origin,
                                        command: command, cwd: cwd)
        controller.window.tabbingMode = .disallowed
        controller.show()
        DispatchQueue.main.async {
            controller.window.tabbingMode = .preferred
        }
        return controller
    }

    /// New native tab (Cmd+T / sidebar resume): a fresh window
    /// added to the current window's tab group, inheriting the
    /// active pane's folder. The group frame is shared; when the
    /// tab bar appears it steals content height, and the KVO
    /// observer on contentLayoutRect grows the frame by the
    /// measured amount so the grid stays 80x24.
    @discardableResult
    func newTab(from host: WindowController,
                command: String? = nil,
                cwd: String? = nil) -> WindowController {
        let controller = makeController(
            cascadeFrom: nil, command: command,
            cwd: cwd ?? host.activePane?.cwd)
        host.window.addTabbedWindow(controller.window, ordered: .above)
        controller.show(fit: false)
        return controller
    }

    private func makeController(cascadeFrom: NSPoint?,
                                command: String? = nil,
                                cwd: String? = nil) -> WindowController {
        let controller = WindowController(cascadeFrom: cascadeFrom,
                                          command: command, cwd: cwd)
        controller.onClose = { [weak self] c in
            // Release the controller (and its window) next runloop
            // turn, not synchronously inside windowWillClose:
            // AppKit's tab group / display cycle still references
            // the window while the close is being processed, and
            // freeing it mid-close is an over-release crash.
            DispatchQueue.main.async { [weak self] in
                self?.controllers.removeAll { $0 === c }
            }
        }
        controller.onNewTabRequest = { [weak self] host, command in
            self?.newTab(from: host, command: command)
        }
        controllers.append(controller)
        return controller
    }

    // MARK: Opening script files (.command/.sh/.zsh/.bash)
    //
    // macOS has no "default terminal" setting, so the way to take
    // Apple Terminal's place for scripts is file association:
    // Info.plist registers NexTerm as an Alternate handler for
    // shell scripts, and the user picks it once via Finder
    // Get Info > Open with > Change All. From then on,
    // double-clicking a .command/.sh file lands here.
    //
    // Security model is Terminal.app's: a script runs only when
    // the user explicitly opens that file in Finder (or drops it
    // on the app icon). Nothing remote can trigger this — there
    // is no URL scheme, no AppleScript, no IPC entry point.
    //
    // AppKit calls exactly one of openURLs / openFiles / openFile
    // per open event (openURLs wins when implemented); all three
    // are implemented so every launch path is covered.

    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter { $0.isFileURL }.map { $0.path }
        handleOpenScripts(paths)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        handleOpenScripts(filenames)
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        guard Self.isScriptPath(filename) else { return false }
        handleOpenScripts([filename])
        return true
    }

    /// Only the extensions registered in Info.plist, and only
    /// regular files (not folders — folder open/drop is out of
    /// scope, and running a directory would be nonsense).
    private static func isScriptPath(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["command", "sh", "zsh", "bash"].contains(ext) else {
            return false
        }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            && !isDir.boolValue
    }

    private func handleOpenScripts(_ paths: [String]) {
        let scripts = paths.filter { Self.isScriptPath($0) }
        guard !scripts.isEmpty else { return }
        if !didFinishLaunching {
            pendingScriptPaths.append(contentsOf: scripts)
            return
        }
        openScripts(scripts)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// One tab per script in the frontmost window's tab group;
    /// with no window open, the first script gets a new window
    /// and the rest tab into it. The pane starts in the script's
    /// folder and the command is typed into the interactive
    /// shell (same mechanism as sidebar resume), so when the
    /// script finishes the prompt returns and the pane — with
    /// all output readable — stays open.
    private func openScripts(_ paths: [String]) {
        var host = current
        for path in paths {
            let dir = (path as NSString).deletingLastPathComponent
            let command = Self.scriptCommand(for: path)
            if let host = host {
                _ = newTab(from: host, command: command, cwd: dir)
            } else {
                host = newWindow(cwd: dir, command: command)
            }
        }
    }

    /// `cd '<dir>' && '<script>'` for an executable script (its
    /// shebang decides the interpreter, like Terminal.app), or
    /// `cd '<dir>' && /bin/zsh '<script>'` when the file has no
    /// execute bit. Every path is single-quote shell-escaped
    /// (shellQuoted, Sidebar.swift), so spaces/quotes/$() in a
    /// file name can't break out into extra commands.
    private static func scriptCommand(for path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        let run = FileManager.default.isExecutableFile(atPath: path)
            ? shellQuoted(path)
            : "/bin/zsh " + shellQuoted(path)
        return "cd \(shellQuoted(dir)) && \(run)"
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector, _ key: String,
                      _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        let responderActions: [Selector] = [
            #selector(NSApplication.terminate(_:)),
            #selector(NSWindow.performMiniaturize(_:)),
            #selector(NSWindow.performZoom(_:)),
            #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            #selector(NSWindow.toggleTabBar(_:)),
        ]
        i.target = responderActions.contains(action) ? nil : self
        return i
    }

    private func buildMenus() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(item("About NexTerm",
                             #selector(menuAbout), ""))
        appMenu.addItem(item("Check for Updates…", #selector(menuCheckUpdates), ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(menuSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit NexTerm", #selector(NSApplication.terminate(_:)), "q"))
        let appItem = NSMenuItem(); appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("New Window", #selector(menuNewWindow), "n"))
        fileMenu.addItem(item("New Tab", #selector(menuNewTab), "t"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Split Right", #selector(menuSplitRight), "d"))
        fileMenu.addItem(item("Split Down", #selector(menuSplitDown), "d", [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Close Pane", #selector(menuClosePane), "w"))
        fileMenu.addItem(item("Close Tab", #selector(menuCloseTab), "w", [.command, .shift]))
        let fileItem = NSMenuItem(); fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editMenu = NSMenu(title: "Edit")
        // Target nil: the focused TerminalView receives these.
        let copy = NSMenuItem(title: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        let paste = NSMenuItem(title: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        let selectInput = NSMenuItem(title: "Select Input",
                                     action: #selector(TerminalView.selectInputOrAll(_:)),
                                     keyEquivalent: "a")
        let selectOutput = NSMenuItem(title: "Select Last Output",
                                      action: #selector(TerminalView.selectOutput(_:)),
                                      keyEquivalent: "a")
        selectOutput.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(copy); editMenu.addItem(paste)
        editMenu.addItem(.separator())
        editMenu.addItem(selectInput); editMenu.addItem(selectOutput)
        editMenu.addItem(.separator())
        editMenu.addItem(item("Find…", #selector(menuFind), "f"))
        editMenu.addItem(item("Find Next", #selector(menuFindNext), "g"))
        editMenu.addItem(item("Find Previous", #selector(menuFindPrevious),
                              "g", [.command, .shift]))
        let editItem = NSMenuItem(); editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(item("Bigger Text", #selector(menuZoomIn), "="))
        viewMenu.addItem(item("Smaller Text", #selector(menuZoomOut), "-"))
        viewMenu.addItem(item("Actual Size", #selector(menuZoomReset), "0"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)),
                              "t", [.command, .shift]))
        viewMenu.addItem(item("Show Previous Tab", #selector(menuPrevTab),
                              "[", [.command, .shift]))
        viewMenu.addItem(item("Show Next Tab", #selector(menuNextTab),
                              "]", [.command, .shift]))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Agent History Sidebar", #selector(menuToggleSidebar), "b"))
        let sidebarAlt = item("Agent History Sidebar", #selector(menuToggleSidebar), "h",
                              [.command, .shift])
        sidebarAlt.isHidden = true // alternate shortcut, not a second menu row
        viewMenu.addItem(sidebarAlt)
        viewMenu.addItem(.separator())
        let arrow = { (code: Int) in String(UnicodeScalar(code)!) }
        viewMenu.addItem(item("Focus Pane Left", #selector(menuFocusLeft),
                              arrow(NSLeftArrowFunctionKey), [.command, .option]))
        viewMenu.addItem(item("Focus Pane Right", #selector(menuFocusRight),
                              arrow(NSRightArrowFunctionKey), [.command, .option]))
        viewMenu.addItem(item("Focus Pane Up", #selector(menuFocusUp),
                              arrow(NSUpArrowFunctionKey), [.command, .option]))
        viewMenu.addItem(item("Focus Pane Down", #selector(menuFocusDown),
                              arrow(NSDownArrowFunctionKey), [.command, .option]))
        let viewItem = NSMenuItem(); viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windowMenu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        let windowItem = NSMenuItem(); windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(item("Keyboard Shortcuts", #selector(menuShortcuts), ""))
        helpMenu.addItem(item("What's New in NexTerm \(nexTermVersion)",
                              #selector(menuWhatsNew), ""))
        let helpItem = NSMenuItem(); helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    @objc func menuNewWindow() { newWindow() }
    @objc func menuNewTab() {
        if let host = current { newTab(from: host) } else { newWindow() }
    }

    /// Also implement newWindowForTab(_:) on the app delegate
    /// (end of the responder chain) as a safety net, so the
    /// native tab bar's "+" button appears and works even if
    /// AppKit looks past the window delegate. In practice the
    /// WindowController (window delegate) is found first.
    @objc func newWindowForTab(_ sender: Any?) {
        menuNewTab()
    }
    @objc func menuPrevTab() { current?.cycleTab(forward: false) }
    @objc func menuNextTab() { current?.cycleTab(forward: true) }
    @objc func menuSplitRight() { current?.splitActive(vertical: true) }
    @objc func menuSplitDown() { current?.splitActive(vertical: false) }
    @objc func menuClosePane() { current?.closeActivePane() }
    @objc func menuCloseTab() { current?.window.close() }
    @objc func menuToggleSidebar() { current?.toggleSidebar() }
    @objc func menuFind() { current?.activePane?.showFind(nil) }
    @objc func menuFindNext() { current?.activePane?.findNext(nil) }
    @objc func menuFindPrevious() { current?.activePane?.findPrevious(nil) }
    /// Standard native About panel. The copyright line comes
    /// from NSHumanReadableCopyright in Info.plist (set in
    /// build-app.sh); the credits carry a clickable link to
    /// the project repository.
    @objc func menuAbout() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]
        let credits = NSMutableAttributedString(
            string: "A native macOS terminal with correct Burmese rendering.\n\n",
            attributes: base)
        let linkText = "github.com/pxzeven/NexTerm"
        var linkAttrs = base
        linkAttrs[.link] = URL(string: "https://github.com/pxzeven/NexTerm")
        linkAttrs[.foregroundColor] = NSColor.linkColor
        linkAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        credits.append(NSAttributedString(string: linkText,
                                          attributes: linkAttrs))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "NexTerm",
            .applicationVersion: nexTermVersion,
            .credits: credits,
        ])
    }
    @objc func menuSettings() { settingsPanel.show() }
    @objc func menuCheckUpdates() { UpdateChecker.check(manual: true) }
    @objc func menuFocusLeft() { current?.focusPane(direction: .left) }
    @objc func menuFocusRight() { current?.focusPane(direction: .right) }
    @objc func menuFocusUp() { current?.focusPane(direction: .up) }
    @objc func menuFocusDown() { current?.focusPane(direction: .down) }
    @objc func menuZoomIn() {
        controllers.flatMap { $0.allPanes }.forEach { $0.zoomIn() }
    }
    @objc func menuZoomOut() {
        controllers.flatMap { $0.allPanes }.forEach { $0.zoomOut() }
    }
    @objc func menuZoomReset() {
        controllers.flatMap { $0.allPanes }.forEach { $0.zoomReset() }
    }

    // MARK: Help / What's New panels

    private func textPanel(title: String, body: String) -> NSPanel {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = body
        text.textContainerInset = NSSize(width: 14, height: 14)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        let panel = NSPanel(contentRect: scroll.frame,
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = title
        panel.contentView = scroll
        panel.isReleasedWhenClosed = false
        return panel
    }

    @objc func menuShortcuts() {
        if helpPanel == nil {
            helpPanel = textPanel(title: "NexTerm Keyboard Shortcuts", body: shortcutsText)
        }
        helpPanel?.center()
        helpPanel?.makeKeyAndOrderFront(nil)
    }

    @objc func menuWhatsNew() {
        if newsPanel == nil {
            newsPanel = textPanel(title: "What's New in NexTerm \(nexTermVersion)",
                                  body: whatsNewText)
        }
        newsPanel?.center()
        newsPanel?.makeKeyAndOrderFront(nil)
    }

    private func showWhatsNewIfNeeded() {
        let key = "NexTermLastSeenVersion"
        if UserDefaults.standard.string(forKey: key) != nexTermVersion {
            UserDefaults.standard.set(nexTermVersion, forKey: key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.menuWhatsNew()
            }
        }
    }

    private var shortcutsText: String {
        """
        NexTerm Keyboard Shortcuts

        Windows & tabs
          Cmd+N            New window
          Cmd+T            New tab, native macOS tab bar (same folder)
          Cmd+W            Close pane (then tab, then window)
          Cmd+Shift+W      Close tab
          Cmd+1..9         Go to tab
          Cmd+Shift+[ ]    Previous / next tab
          Cmd+Shift+T      Show / hide tab bar

        Panes
          Cmd+D            Split right
          Cmd+Shift+D      Split down
          Cmd+Option+Arrow Focus pane left/right/up/down

        Sidebar (agent history)
          Cmd+B            Toggle sidebar (also Cmd+Shift+H)
          Return / click   Resume session in a new tab
          R                Refresh
          F                This folder only on/off
          G                Group by folder / by agent
          Esc              Back to terminal

        Text
          Cmd+C / Cmd+V    Copy / paste (paste over 1 MB is refused)
          Cmd+A            Select current input (shell marks)
          Cmd+Shift+A      Select last command output
          Cmd+F            Find in scrollback (Enter next, Esc close)
          Cmd+G / Cmd+Shift+G  Find next / previous
          Cmd+click        Open link / file path under cursor
          Cmd+= / Cmd+-    Bigger / smaller text
          Cmd+0            Actual size
          Shift+PageUp/Dn  Scroll history

        App
          Cmd+,            Settings (theme, fonts, size, opacity, cursor)
        """
    }

    private var whatsNewText: String {
        """
        NexTerm \(nexTermVersion) — first public release

        A native macOS terminal built for Burmese developers
        and AI coding agents.

        - Burmese done right: Myanmar text shapes as one
          connected phrase at its natural width — kinzi,
          medials and tone marks in place, cursor right after
          the text, typing and search included.
        - Native macOS feel: real window tabs with the "+"
          button, split panes (Cmd+D / Cmd+Shift+D), Apple
          Terminal metrics and look, 80x24 by default.
        - Themes: System / Dark / Light, six premium themes
          (Tokyo Night, Catppuccin Mocha, Dracula, Nord,
          Rose Pine, Gruvbox Dark) and the Matrix hacker
          theme — Settings with Cmd+,.
        - Agent sidebar (Cmd+B): resume local Codex, Claude
          Code and Pi sessions from one place. History stays
          on your Mac.
        - Find in scrollback (Cmd+F), Cmd+click links and
          file paths, script files (.command/.sh/.zsh/.bash)
          open in NexTerm.
        - Selection autoscroll: drag beyond the top or bottom
          edge and the view scrolls with you, so long output
          selects in one drag.
        - Signed updates: Check for Updates verifies an
          Ed25519 signature and the DMG checksum before
          opening anything. Unsigned or tampered releases
          are refused.
        - Universal: Apple Silicon and Intel, macOS 13+.
        """
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
