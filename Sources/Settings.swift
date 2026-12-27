import Cocoa

// Persistent settings + the Cmd+, settings panel.

final class SettingsStore {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    private init() {
        // v2.2: text was too small. One-time bump to 14pt for anyone
        // still on the old 13pt default (or smaller).
        if !defaults.bool(forKey: "NexTermV22SizeBump") {
            defaults.set(true, forKey: "NexTermV22SizeBump")
            if fontSize <= 13 { fontSize = 14 }
        }
        // v2.4: default look now matches Apple Terminal.app (dark
        // background, SF Mono, white block cursor). One-time
        // migration; anything changed afterwards in Settings persists.
        if !defaults.bool(forKey: "NexTermV24NativeLook") {
            defaults.set(true, forKey: "NexTermV24NativeLook")
            themeName = "Dark"
            fontSize = 11
            cursorStyle = "block"
            cursorBlink = true
            fontName = "" // auto = SF Mono
            opacity = 1.0
        }
        // v2.4.1: exact Apple Basic metrics — SF Mono 11pt. One-time;
        // Cmd+= enlarges afterwards and that choice sticks.
        if !defaults.bool(forKey: "NexTermV241Metrics") {
            defaults.set(true, forKey: "NexTermV241Metrics")
            fontSize = 11
        }
        // v2.5: themes are System / Dark / Light only. One-time:
        // any older saved theme name becomes System.
        if !defaults.bool(forKey: "NexTermV25Themes") {
            defaults.set(true, forKey: "NexTermV25Themes")
            if !["System", "Dark", "Light"].contains(themeName) {
                themeName = "System"
            }
        }
        // v2.5.3: window shape still differed from Apple Terminal
        // (narrower + taller at the same 80x24). Saved-size restore
        // is gone entirely — every window opens at the exact 80x24
        // fit — and the font is forced back to 11pt SF Mono regular
        // once, whatever was saved before. Settings choices made
        // after this migration persist as usual.
        if !defaults.bool(forKey: "NexTermV253Metrics") {
            defaults.set(true, forKey: "NexTermV253Metrics")
            fontSize = 11
            fontName = "" // auto = SF Mono regular
            defaults.removeObject(forKey: "NexTermWindowContentSize")
            defaults.removeObject(forKey: "NexTermV252WindowSize")
        }
        // v2.5.4: side-by-side with Apple Terminal, NexTerm at
        // 11pt / 1.22x was ~4.5% narrower and visibly shorter at
        // the same 80x24 — too small. Apple-implied metrics are
        // cellW ~6.9 / cellH ~15, i.e. 11.5pt SF Mono with 1.30x
        // line height. Force once; later Settings choices persist.
        if !defaults.bool(forKey: "NexTermV254Metrics") {
            defaults.set(true, forKey: "NexTermV254Metrics")
            fontSize = 11.5
            fontName = "" // auto = SF Mono regular
        }
        // v2.7: measured Terminal.app cell metrics (SF Mono 11pt:
        // 7pt advance, 14pt line height, baseline 11pt) replace
        // the 11.5pt guess, which made the window ~23pt taller
        // than Apple's at the same 80x24. Force 11pt once; later
        // Settings choices persist.
        if !defaults.bool(forKey: "NexTermV270Metrics") {
            defaults.set(true, forKey: "NexTermV270Metrics")
            fontSize = 11
            fontName = "" // auto = SF Mono regular
        }
    }

    /// "System" (default, follows macOS Dark Mode), "Dark", "Light",
    /// or a premium theme name (see Theme.premium).
    var themeName: String {
        get { defaults.string(forKey: "NexTermTheme") ?? "System" }
        set { defaults.set(newValue, forKey: "NexTermTheme") }
    }
    /// The palette actually in use right now.
    var theme: Theme { resolvedTheme() }
    func resolvedTheme() -> Theme {
        switch themeName {
        case "Dark": return Theme.dark
        case "Light": return Theme.light
        default:
            // Premium themes ignore system appearance; anything
            // else (incl. "System") follows macOS Dark Mode.
            if let premium = Theme.premium[themeName] { return premium }
            return systemIsDark ? Theme.dark : Theme.light
        }
    }
    var systemIsDark: Bool {
        NSApplication.shared.effectiveAppearance
            .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
    /// Window/panel appearance for the chosen theme: System follows
    /// macOS (nil), Dark/Light pin it, premium themes are all dark.
    var windowAppearance: NSAppearance? {
        switch themeName {
        case "Light": return NSAppearance(named: .aqua)
        case "System": return nil
        default: return NSAppearance(named: .darkAqua) // Dark + premium
        }
    }
    var fontName: String {
        get { defaults.string(forKey: "NexTermFontName") ?? "" } // "" = auto
        set { defaults.set(newValue, forKey: "NexTermFontName") }
    }
    var myanmarFontName: String {
        get { defaults.string(forKey: "NexTermMyanmarFontName") ?? "" } // "" = auto
        set { defaults.set(newValue, forKey: "NexTermMyanmarFontName") }
    }
    var fontSize: CGFloat {
        get {
            let v = defaults.double(forKey: "NexTermFontSize")
            return v > 0 ? CGFloat(v) : 11
        }
        set { defaults.set(Double(newValue), forKey: "NexTermFontSize") }
    }
    var opacity: Double {
        get {
            let v = defaults.double(forKey: "NexTermOpacity")
            return v > 0 ? v : 1.0
        }
        set { defaults.set(newValue, forKey: "NexTermOpacity") }
    }
    var cursorStyle: String { // "block" or "bar"
        get { defaults.string(forKey: "NexTermCursorStyle") ?? "block" }
        set { defaults.set(newValue, forKey: "NexTermCursorStyle") }
    }
    var cursorBlink: Bool {
        get {
            if defaults.object(forKey: "NexTermCursorBlink") == nil { return true }
            return defaults.bool(forKey: "NexTermCursorBlink")
        }
        set { defaults.set(newValue, forKey: "NexTermCursorBlink") }
    }
    var autoCheckUpdates: Bool {
        get {
            if defaults.object(forKey: "NexTermAutoCheckUpdates") == nil { return true }
            return defaults.bool(forKey: "NexTermAutoCheckUpdates")
        }
        set { defaults.set(newValue, forKey: "NexTermAutoCheckUpdates") }
    }
}

// MARK: - Font discovery

enum FontDiscovery {
    /// Installed monospaced font families, common choices first.
    static func monoFamilies() -> [String] {
        var found: [String] = []
        for family in NSFontManager.shared.availableFontFamilies {
            guard let font = NSFont(name: family, size: 13) else { continue }
            if font.fontDescriptor.symbolicTraits.contains(.monoSpace) {
                found.append(family)
            }
        }
        let preferred = ["SF Mono", "Menlo", "JetBrains Mono", "Fira Code",
                         "Hack", "Source Code Pro", "Monaco"]
        var ordered = preferred.filter { found.contains($0) }
        ordered.append(contentsOf: found.filter { !preferred.contains($0) }.sorted())
        return ordered
    }

    static let myanmarCandidates = ["Myanmar MN", "Myanmar Sangam MN",
                                    "Noto Sans Myanmar", "Padauk", "Pyidaungsu"]

    static func myanmarFamilies() -> [String] {
        myanmarCandidates.filter { name in
            let font = CTFontCreateWithName(name as CFString, 13, nil)
            var chars: [UniChar] = [0x1000] // U+1000 MYANMAR LETTER KA (font coverage probe)
            var glyphs: [CGGlyph] = [0]
            return CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 1) && glyphs[0] != 0
        }
    }
}

// MARK: - Settings panel

final class SettingsPanelController: NSObject {
    var onChange: (() -> Void)?
    private var panel: NSPanel?
    private var themePopup: NSPopUpButton!
    private var fontPopup: NSPopUpButton!
    private var myanmarPopup: NSPopUpButton!
    private var sizeSlider: NSSlider!
    private var sizeLabel: NSTextField!
    private var opacitySlider: NSSlider!
    private var opacityLabel: NSTextField!
    private var cursorPopup: NSPopUpButton!
    private var blinkCheck: NSButton!
    private var updateCheck: NSButton!

    func show() {
        if panel == nil { buildPanel() }
        refreshAppearance()
        syncControls()
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func label(_ text: String) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.alignment = .right
        f.font = NSFont.systemFont(ofSize: 12)
        f.textColor = .secondaryLabelColor
        return f
    }

    /// "11.5 pt" / "12 pt" — half-point sizes show their .5.
    static func sizeText(_ size: CGFloat) -> String {
        size == size.rounded() ? "\(Int(size)) pt" : "\(size) pt"
    }

    private func buildPanel() {
        let store = SettingsStore.shared
        themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        themePopup.addItems(withTitles: ["System", "Dark", "Light"])
        themePopup.menu?.addItem(.separator())
        themePopup.addItems(withTitles: ["Tokyo Night", "Catppuccin Mocha",
                                         "Dracula", "Nord", "Rose Pine",
                                         "Gruvbox Dark", "Matrix"])
        themePopup.target = self
        themePopup.action = #selector(themeChanged)

        fontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        fontPopup.addItem(withTitle: "Auto (SF Mono / Menlo)")
        fontPopup.addItems(withTitles: FontDiscovery.monoFamilies())
        fontPopup.target = self
        fontPopup.action = #selector(fontChanged)

        myanmarPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        myanmarPopup.addItem(withTitle: "Auto")
        myanmarPopup.addItems(withTitles: FontDiscovery.myanmarFamilies())
        myanmarPopup.target = self
        myanmarPopup.action = #selector(myanmarChanged)

        sizeSlider = NSSlider(value: Double(store.fontSize), minValue: 9, maxValue: 28,
                              target: self, action: #selector(sizeChanged))
        sizeSlider.numberOfTickMarks = 39 // 9...28 in 0.5 steps
        sizeSlider.allowsTickMarkValuesOnly = true
        sizeLabel = NSTextField(labelWithString: "")
        sizeLabel.font = NSFont.systemFont(ofSize: 12)

        opacitySlider = NSSlider(value: store.opacity, minValue: 0.5, maxValue: 1.0,
                                 target: self, action: #selector(opacityChanged))
        opacityLabel = NSTextField(labelWithString: "")
        opacityLabel.font = NSFont.systemFont(ofSize: 12)

        cursorPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        cursorPopup.addItems(withTitles: ["Block", "Bar"])
        cursorPopup.target = self
        cursorPopup.action = #selector(cursorChanged)

        blinkCheck = NSButton(checkboxWithTitle: "Blink cursor", target: self,
                              action: #selector(blinkChanged))
        updateCheck = NSButton(checkboxWithTitle: "Automatically check for updates",
                               target: self, action: #selector(updateCheckChanged))

        let grid = NSGridView(views: [
            [label("Theme:"), themePopup],
            [label("Terminal font:"), fontPopup],
            [label("Myanmar font:"), myanmarPopup],
            [label("Font size:"), sizeSlider, sizeLabel],
            [label("Window opacity:"), opacitySlider, opacityLabel],
            [label("Cursor:"), cursorPopup, blinkCheck],
            [label("Updates:"), updateCheck],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false

        // Native grouped-box look, system Settings style; every
        // control inside is a standard AppKit control already.
        let box = NSBox()
        box.boxType = .primary
        box.titlePosition = .noTitle
        box.translatesAutoresizingMaskIntoConstraints = false
        box.contentView = grid
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 340))
        content.addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            box.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            box.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -14),
            grid.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
        ])
        grid.column(at: 0).width = 130
        sizeSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        opacitySlider.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let p = NSPanel(contentRect: content.frame,
                        styleMask: [.titled, .closable, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "NexTerm Settings"
        p.contentView = content
        p.isReleasedWhenClosed = false
        panel = p
    }

    private func syncControls() {
        let store = SettingsStore.shared
        themePopup.selectItem(withTitle: store.themeName)
        if store.fontName.isEmpty {
            fontPopup.selectItem(at: 0)
        } else {
            fontPopup.selectItem(withTitle: store.fontName)
        }
        if store.myanmarFontName.isEmpty {
            myanmarPopup.selectItem(at: 0)
        } else {
            myanmarPopup.selectItem(withTitle: store.myanmarFontName)
        }
        sizeSlider.doubleValue = Double(store.fontSize)
        sizeLabel.stringValue = SettingsPanelController.sizeText(store.fontSize)
        opacitySlider.doubleValue = store.opacity
        opacityLabel.stringValue = "\(Int((store.opacity * 100).rounded()))%"
        cursorPopup.selectItem(withTitle: store.cursorStyle == "bar" ? "Bar" : "Block")
        blinkCheck.state = store.cursorBlink ? .on : .off
        updateCheck.state = store.autoCheckUpdates ? .on : .off
    }

    func refreshAppearance() {
        panel?.appearance = SettingsStore.shared.windowAppearance
    }

    @objc private func themeChanged() {
        if let title = themePopup.titleOfSelectedItem {
            SettingsStore.shared.themeName = title
        }
        refreshAppearance()
        onChange?()
    }
    @objc private func fontChanged() {
        SettingsStore.shared.fontName =
            fontPopup.indexOfSelectedItem <= 0 ? "" : (fontPopup.titleOfSelectedItem ?? "")
        onChange?()
    }
    @objc private func myanmarChanged() {
        SettingsStore.shared.myanmarFontName =
            myanmarPopup.indexOfSelectedItem <= 0 ? "" : (myanmarPopup.titleOfSelectedItem ?? "")
        onChange?()
    }
    @objc private func sizeChanged() {
        let snapped = (sizeSlider.doubleValue * 2).rounded() / 2
        SettingsStore.shared.fontSize = CGFloat(snapped)
        sizeLabel.stringValue = SettingsPanelController.sizeText(CGFloat(snapped))
        onChange?()
    }
    @objc private func opacityChanged() {
        SettingsStore.shared.opacity = opacitySlider.doubleValue
        opacityLabel.stringValue = "\(Int((opacitySlider.doubleValue * 100).rounded()))%"
        onChange?()
    }
    @objc private func cursorChanged() {
        SettingsStore.shared.cursorStyle =
            cursorPopup.titleOfSelectedItem == "Bar" ? "bar" : "block"
        onChange?()
    }
    @objc private func updateCheckChanged() {
        SettingsStore.shared.autoCheckUpdates = updateCheck.state == .on
    }
    @objc private func blinkChanged() {
        SettingsStore.shared.cursorBlink = blinkCheck.state == .on
        onChange?()
    }
}
