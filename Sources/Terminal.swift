import Cocoa

// MARK: - Colours & theme

struct RGB: Equatable {
    var r: UInt8, g: UInt8, b: UInt8
    init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = UInt8(clamping: r); self.g = UInt8(clamping: g); self.b = UInt8(clamping: b)
    }
    var nsColor: NSColor {
        NSColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }
    func dimmed() -> RGB { RGB(Int(r) * 2 / 3, Int(g) * 2 / 3, Int(b) * 2 / 3) }
}

struct Theme {
    var name: String
    var bg: RGB, fg: RGB, cursor: RGB, selection: RGB, accent: RGB
    var palette: [RGB] // 16 ANSI colours

    /// Dark: Apple Terminal.app's dark profile — grey-black
    /// background, white text, white block cursor, classic ANSI.
    static let dark = Theme(
        name: "Dark",
        bg: RGB(0x1e, 0x1e, 0x1e), fg: RGB(0xf2, 0xf2, 0xf2),
        cursor: RGB(0xff, 0xff, 0xff), selection: RGB(0x4a, 0x4a, 0x4a),
        accent: RGB(0x0a, 0x84, 0xff),
        palette: [
            RGB(0x00,0x00,0x00), RGB(0xc2,0x36,0x21), RGB(0x25,0xbc,0x24), RGB(0xad,0xad,0x27),
            RGB(0x49,0x2e,0xe1), RGB(0xd3,0x38,0xd3), RGB(0x33,0xbb,0xc8), RGB(0xcb,0xcc,0xcd),
            RGB(0x81,0x83,0x83), RGB(0xfc,0x39,0x1f), RGB(0x31,0xe7,0x22), RGB(0xea,0xec,0x23),
            RGB(0x58,0x33,0xff), RGB(0xf9,0x35,0xf8), RGB(0x14,0xf0,0xf0), RGB(0xe9,0xeb,0xeb),
        ])
    /// Light: Apple Terminal.app's Basic profile — white background,
    /// black text, black block cursor, ANSI darkened for white.
    static let light = Theme(
        name: "Light",
        bg: RGB(0xff, 0xff, 0xff), fg: RGB(0x00, 0x00, 0x00),
        cursor: RGB(0x00, 0x00, 0x00), selection: RGB(0xa8, 0xc8, 0xec),
        accent: RGB(0x00, 0x64, 0xd2),
        palette: [
            RGB(0x00,0x00,0x00), RGB(0xc2,0x36,0x21), RGB(0x1a,0x8a,0x18), RGB(0x8a,0x8a,0x00),
            RGB(0x00,0x00,0xc2), RGB(0xb2,0x18,0xb2), RGB(0x18,0x8a,0x99), RGB(0xbf,0xbf,0xbf),
            RGB(0x66,0x66,0x66), RGB(0xe0,0x2a,0x12), RGB(0x1f,0xb5,0x1c), RGB(0xa8,0xa8,0x00),
            RGB(0x2a,0x2a,0xe0), RGB(0xd0,0x22,0xd0), RGB(0x14,0xa8,0xb8), RGB(0xe5,0xe5,0xe5),
        ])
    // Premium themes (official palettes). All dark; window
    // chrome pins darkAqua for these (see SettingsStore).
    static let tokyoNight = Theme(
        name: "Tokyo Night",
        bg: RGB(0x1a,0x1b,0x26), fg: RGB(0xc0,0xca,0xf5),
        cursor: RGB(0xc0,0xca,0xf5), selection: RGB(0x28,0x34,0x57),
        accent: RGB(0x7a,0xa2,0xf7),
        palette: [
            RGB(0x15,0x16,0x1e), RGB(0xf7,0x76,0x8e), RGB(0x9e,0xce,0x6a), RGB(0xe0,0xaf,0x68),
            RGB(0x7a,0xa2,0xf7), RGB(0xbb,0x9a,0xf7), RGB(0x7d,0xcf,0xff), RGB(0xa9,0xb1,0xd6),
            RGB(0x41,0x48,0x68), RGB(0xf7,0x76,0x8e), RGB(0x9e,0xce,0x6a), RGB(0xe0,0xaf,0x68),
            RGB(0x7a,0xa2,0xf7), RGB(0xbb,0x9a,0xf7), RGB(0x7d,0xcf,0xff), RGB(0xc0,0xca,0xf5),
        ])
    static let catppuccinMocha = Theme(
        name: "Catppuccin Mocha",
        bg: RGB(0x1e,0x1e,0x2e), fg: RGB(0xcd,0xd6,0xf4),
        cursor: RGB(0xf5,0xe0,0xdc), selection: RGB(0x58,0x5b,0x70),
        accent: RGB(0x89,0xb4,0xfa),
        palette: [
            RGB(0x45,0x47,0x5a), RGB(0xf3,0x8b,0xa8), RGB(0xa6,0xe3,0xa1), RGB(0xf9,0xe2,0xaf),
            RGB(0x89,0xb4,0xfa), RGB(0xf5,0xc2,0xe7), RGB(0x94,0xe2,0xd5), RGB(0xba,0xc2,0xde),
            RGB(0x58,0x5b,0x70), RGB(0xf3,0x8b,0xa8), RGB(0xa6,0xe3,0xa1), RGB(0xf9,0xe2,0xaf),
            RGB(0x89,0xb4,0xfa), RGB(0xf5,0xc2,0xe7), RGB(0x94,0xe2,0xd5), RGB(0xa6,0xad,0xc8),
        ])
    static let dracula = Theme(
        name: "Dracula",
        bg: RGB(0x28,0x2a,0x36), fg: RGB(0xf8,0xf8,0xf2),
        cursor: RGB(0xf8,0xf8,0xf2), selection: RGB(0x44,0x47,0x5a),
        accent: RGB(0xbd,0x93,0xf9),
        palette: [
            RGB(0x21,0x22,0x2c), RGB(0xff,0x55,0x55), RGB(0x50,0xfa,0x7b), RGB(0xf1,0xfa,0x8c),
            RGB(0xbd,0x93,0xf9), RGB(0xff,0x79,0xc6), RGB(0x8b,0xe9,0xfd), RGB(0xf8,0xf8,0xf2),
            RGB(0x62,0x72,0xa4), RGB(0xff,0x6e,0x6e), RGB(0x69,0xff,0x94), RGB(0xff,0xff,0xa5),
            RGB(0xd6,0xac,0xff), RGB(0xff,0x92,0xdf), RGB(0xa4,0xff,0xff), RGB(0xff,0xff,0xff),
        ])
    static let nord = Theme(
        name: "Nord",
        bg: RGB(0x2e,0x34,0x40), fg: RGB(0xd8,0xde,0xe9),
        cursor: RGB(0xd8,0xde,0xe9), selection: RGB(0x43,0x4c,0x5e),
        accent: RGB(0x88,0xc0,0xd0),
        palette: [
            RGB(0x3b,0x42,0x52), RGB(0xbf,0x61,0x6a), RGB(0xa3,0xbe,0x8c), RGB(0xeb,0xcb,0x8b),
            RGB(0x81,0xa1,0xc1), RGB(0xb4,0x8e,0xad), RGB(0x88,0xc0,0xd0), RGB(0xe5,0xe9,0xf0),
            RGB(0x4c,0x56,0x6a), RGB(0xbf,0x61,0x6a), RGB(0xa3,0xbe,0x8c), RGB(0xeb,0xcb,0x8b),
            RGB(0x81,0xa1,0xc1), RGB(0xb4,0x8e,0xad), RGB(0x8f,0xbc,0xbb), RGB(0xec,0xef,0xf4),
        ])
    static let rosePine = Theme(
        name: "Rose Pine",
        bg: RGB(0x19,0x17,0x24), fg: RGB(0xe0,0xde,0xf4),
        cursor: RGB(0xe0,0xde,0xf4), selection: RGB(0x40,0x3d,0x52),
        accent: RGB(0x9c,0xcf,0xd8),
        palette: [
            RGB(0x26,0x23,0x3a), RGB(0xeb,0x6f,0x92), RGB(0x31,0x74,0x8f), RGB(0xf6,0xc1,0x77),
            RGB(0x9c,0xcf,0xd8), RGB(0xc4,0xa7,0xe7), RGB(0xeb,0xbc,0xba), RGB(0xe0,0xde,0xf4),
            RGB(0x6e,0x6a,0x86), RGB(0xeb,0x6f,0x92), RGB(0x31,0x74,0x8f), RGB(0xf6,0xc1,0x77),
            RGB(0x9c,0xcf,0xd8), RGB(0xc4,0xa7,0xe7), RGB(0xeb,0xbc,0xba), RGB(0xe0,0xde,0xf4),
        ])
    static let gruvboxDark = Theme(
        name: "Gruvbox Dark",
        bg: RGB(0x28,0x28,0x28), fg: RGB(0xeb,0xdb,0xb2),
        cursor: RGB(0xeb,0xdb,0xb2), selection: RGB(0x50,0x49,0x45),
        accent: RGB(0x83,0xa5,0x98),
        palette: [
            RGB(0x28,0x28,0x28), RGB(0xcc,0x24,0x1d), RGB(0x98,0x97,0x1a), RGB(0xd7,0x99,0x21),
            RGB(0x45,0x85,0x88), RGB(0xb1,0x62,0x86), RGB(0x68,0x9d,0x6a), RGB(0xa8,0x99,0x84),
            RGB(0x92,0x83,0x74), RGB(0xfb,0x49,0x34), RGB(0xb8,0xbb,0x26), RGB(0xfa,0xbd,0x2f),
            RGB(0x83,0xa5,0x98), RGB(0xd3,0x86,0x9b), RGB(0x8e,0xc0,0x7c), RGB(0xeb,0xdb,0xb2),
        ])
    /// Matrix: phosphor-green CRT for coders — near-black green
    /// background, glowing green text, green block cursor.
    static let matrix = Theme(
        name: "Matrix",
        bg: RGB(0x00,0x08,0x00), fg: RGB(0x00,0xff,0x41),
        cursor: RGB(0x00,0xff,0x41), selection: RGB(0x00,0x3b,0x00),
        accent: RGB(0x00,0xff,0x41),
        palette: [
            RGB(0x00,0x1a,0x00), RGB(0xff,0x3b,0x3b), RGB(0x00,0xff,0x41), RGB(0xb4,0xff,0x00),
            RGB(0x00,0xc8,0x53), RGB(0x00,0xe6,0x76), RGB(0x00,0xff,0xcc), RGB(0xcc,0xff,0xcc),
            RGB(0x00,0x4d,0x00), RGB(0xff,0x6b,0x6b), RGB(0x69,0xff,0x8a), RGB(0xd4,0xff,0x4d),
            RGB(0x00,0xe6,0x76), RGB(0x69,0xf0,0xae), RGB(0x64,0xff,0xda), RGB(0xe8,0xff,0xe8),
        ])

    /// Premium themes by their Settings picker name.
    static let premium: [String: Theme] = [
        "Tokyo Night": .tokyoNight,
        "Catppuccin Mocha": .catppuccinMocha,
        "Dracula": .dracula,
        "Nord": .nord,
        "Rose Pine": .rosePine,
        "Gruvbox Dark": .gruvboxDark,
        "Matrix": .matrix,
    ]
}

func color256(_ n: Int, palette: [RGB]) -> RGB {
    if n < 16 { return palette[max(0, n)] }
    if n < 232 {
        let i = n - 16
        func level(_ v: Int) -> Int { v == 0 ? 0 : 55 + 40 * v }
        return RGB(level(i / 36), level((i / 6) % 6), level(i % 6))
    }
    let v = 8 + 10 * (min(n, 255) - 232)
    return RGB(v, v, v)
}

// MARK: - Cell

struct Cell: Equatable {
    var text: String = " "
    var fg: RGB? = nil          // nil = theme default
    var bg: RGB? = nil
    var bold = false, italic = false, underline = false, dim = false, inverse = false
    var spacer = false          // second half of a wide character
    var link: String? = nil     // OSC 8 hyperlink target, if any
    static let blank = Cell()
}

// MARK: - Character width

func isCombining(_ s: Unicode.Scalar) -> Bool {
    switch s.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark: return true
    default: return s.value == 0x200D || (0xFE00...0xFE0F).contains(s.value)
    }
}

func charWidth(_ s: Unicode.Scalar) -> Int {
    if isCombining(s) { return 0 }
    let v = s.value
    let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
        0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD,
        0x2600...0x27BF,
    ]
    return wide.contains { $0.contains(v) } ? 2 : 1
}

func isMyanmar(_ s: Unicode.Scalar) -> Bool {
    (0x1000...0x109F).contains(s.value)
        || (0xA9E0...0xA9FF).contains(s.value)
        || (0xAA60...0xAA7F).contains(s.value)
}

// MARK: - Terminal engine

final class Terminal {
    var cols: Int, rows: Int
    var theme: Theme
    private(set) var grid: [[Cell]]
    private(set) var scrollback: [[Cell]] = []
    private var altGrid: [[Cell]] = []
    private(set) var usingAlt = false
    private(set) var cursorX = 0, cursorY = 0
    private(set) var cursorVisible = true
    var appCursorKeys = false
    var bracketedPaste = false
    var mouseMode = 0            // 0 off, 1000/1002/1003
    var sgrMouse = false
    var onTitle: ((String) -> Void)?
    var onReply: (([UInt8]) -> Void)?
    var onCwd: ((String) -> Void)?
    private(set) var cwd: String?
    // OSC 133 prompt marks, as absolute (line, col) in allLines coordinates.
    private(set) var promptStart: (line: Int, col: Int)?
    private(set) var inputStart: (line: Int, col: Int)?
    private(set) var outputStart: (line: Int, col: Int)?
    private(set) var outputEnd: (line: Int, col: Int)?
    var cursorAbsolute: (line: Int, col: Int) {
        (usingAlt ? cursorY : scrollback.count + cursorY, cursorX)
    }

    private var scrollTop = 0, scrollBottom: Int
    private var insertMode = false
    private var autowrap = true
    private var pendingWrap = false
    private var lastPrinted: String?

    // Current SGR attributes
    private var attrFg: RGB?, attrBg: RGB?
    private var attrBold = false, attrItalic = false, attrUnderline = false
    private var attrDim = false, attrInverse = false
    private var currentLink: String? = nil // active OSC 8 hyperlink

    private struct SavedCursor {
        var x = 0, y = 0, fg: RGB?, bg: RGB?
        var bold = false, italic = false, underline = false, dim = false, inverse = false
    }
    private var saved = SavedCursor()

    private enum State { case ground, esc, csi, osc, oscEsc, skipString, skipStringEsc, charset }
    private var state: State = .ground
    private var csiParams = ""
    private var csiPrivate = false
    private var oscText = ""
    private var pending: [UInt8] = []

    init(cols: Int, rows: Int, theme: Theme) {
        self.cols = max(cols, 2); self.rows = max(rows, 1); self.theme = theme
        self.grid = Terminal.blankGrid(cols: self.cols, rows: self.rows)
        self.scrollBottom = self.rows - 1
    }

    static func blankGrid(cols: Int, rows: Int) -> [[Cell]] {
        Array(repeating: Array(repeating: Cell.blank, count: cols), count: rows)
    }
    /// Blank line in the current background colour (bce: erased /
    /// scrolled-in cells take the rendition's bg, like xterm).
    private func blankLine() -> [Cell] {
        Array(repeating: blankCell(), count: cols)
    }

    private func blankCell() -> Cell {
        var c = Cell.blank
        c.bg = attrBg
        return c
    }

    var allLines: [[Cell]] { usingAlt ? grid : scrollback + grid }

    /// Total lines without copying scrollback (draw path uses this).
    var lineCount: Int { usingAlt ? grid.count : scrollback.count + grid.count }

    func line(at index: Int) -> [Cell] {
        if usingAlt { return grid[index] }
        return index < scrollback.count ? scrollback[index]
                                        : grid[index - scrollback.count]
    }

    // MARK: Resize

    func resize(cols newCols: Int, rows newRows: Int) {
        let nc = max(newCols, 2), nr = max(newRows, 1)
        if nc == cols && nr == rows { return }
        func fit(_ g: [[Cell]]) -> [[Cell]] {
            var out = g.map { line -> [Cell] in
                if line.count > nc { return Array(line.prefix(nc)) }
                return line + Array(repeating: Cell.blank, count: nc - line.count)
            }
            if out.count > nr { out = Array(out.suffix(nr)) }
            while out.count < nr { out.append(Array(repeating: Cell.blank, count: nc)) }
            return out
        }
        if !usingAlt && nr < rows {
            // Push lines that fall off the top into scrollback.
            let drop = min(rows - nr, cursorY)
            if drop > 0 {
                scrollback.append(contentsOf: grid.prefix(drop))
                trimScrollback()
                cursorY -= drop
            }
        }
        grid = fit(grid)
        if !altGrid.isEmpty { altGrid = fit(altGrid) }
        cols = nc; rows = nr
        scrollTop = 0; scrollBottom = rows - 1
        cursorX = min(cursorX, cols - 1); cursorY = min(cursorY, rows - 1)
        pendingWrap = false
    }

    private func trimScrollback() {
        // Trim in chunks: removing a few lines at a time from a 5,000-line
        // array on every scrolled line is O(n) per line under fast output
        // (e.g. `yes`). Let it grow to 5,500, then cut back to 5,000.
        if scrollback.count > 5500 {
            let drop = scrollback.count - 5000
            scrollback.removeFirst(drop)
            func shift(_ mark: (line: Int, col: Int)?) -> (line: Int, col: Int)? {
                guard let m = mark else { return nil }
                return m.line >= drop ? (m.line - drop, m.col) : nil
            }
            promptStart = shift(promptStart)
            inputStart = shift(inputStart)
            outputStart = shift(outputStart)
            outputEnd = shift(outputEnd)
        }
    }

    // MARK: Input parsing

    func feed(_ data: Data) {
        pending.append(contentsOf: data)
        var i = 0
        while i < pending.count {
            let b = pending[i]
            if state == .ground && b >= 0x80 {
                // UTF-8 multibyte sequence
                let len: Int
                switch b {
                case 0xC0...0xDF: len = 2
                case 0xE0...0xEF: len = 3
                case 0xF0...0xF7: len = 4
                default: len = 1
                }
                if i + len > pending.count { break } // wait for the rest
                let chunk = Array(pending[i..<(i + len)])
                if let s = String(bytes: chunk, encoding: .utf8), let scalar = s.unicodeScalars.first {
                    printScalar(scalar)
                    i += len
                } else {
                    i += 1
                }
                continue
            }
            i += 1
            step(b)
        }
        pending.removeFirst(i)
    }

    private func step(_ b: UInt8) {
        switch state {
        case .ground:
            switch b {
            case 0x1B: state = .esc
            case 0x0D: cursorX = 0; pendingWrap = false
            case 0x0A, 0x0B, 0x0C: lineFeed()
            case 0x08: cursorX = max(0, cursorX - 1); pendingWrap = false
            case 0x09:
                cursorX = min(cols - 1, ((cursorX / 8) + 1) * 8); pendingWrap = false
            case 0x07, 0x0E, 0x0F, 0x00: break
            default:
                if b >= 0x20 && b != 0x7F { printScalar(Unicode.Scalar(b)) }
            }
        case .esc:
            switch b {
            case UInt8(ascii: "["): state = .csi; csiParams = ""; csiPrivate = false
            case UInt8(ascii: "]"): state = .osc; oscText = ""
            case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"):
                state = .skipString
            case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"):
                state = .charset
            case UInt8(ascii: "7"): saveCursor(); state = .ground
            case UInt8(ascii: "8"): restoreCursor(); state = .ground
            case UInt8(ascii: "D"): lineFeed(); state = .ground
            case UInt8(ascii: "E"): cursorX = 0; lineFeed(); state = .ground
            case UInt8(ascii: "M"): reverseIndex(); state = .ground
            case UInt8(ascii: "c"): fullReset(); state = .ground
            case UInt8(ascii: "="), UInt8(ascii: ">"): state = .ground
            default: state = .ground
            }
        case .charset:
            state = .ground
        case .csi:
            if b == 0x3F { // '?'
                csiPrivate = true
            } else if (0x30...0x3E).contains(b) {
                if csiParams.count < 64 { csiParams.append(Character(Unicode.Scalar(b))) }
            } else if (0x20...0x2F).contains(b) {
                // intermediate bytes: ignore (e.g. space in "CSI 2 q")
            } else if (0x40...0x7E).contains(b) {
                handleCSI(final: Character(Unicode.Scalar(b)))
                state = .ground
            } else if b == 0x1B {
                state = .esc
            }
        case .osc:
            if b == 0x07 { handleOSC(); state = .ground }
            else if b == 0x1B { state = .oscEsc }
            else if oscText.count < 4096 { oscText.append(Character(Unicode.Scalar(b))) }
        case .oscEsc:
            if b == UInt8(ascii: "\\") { handleOSC() }
            state = .ground
        case .skipString: // DCS / APC / SOS / PM: swallow until ST or BEL
            if b == 0x07 { state = .ground }
            else if b == 0x1B { state = .skipStringEsc }
        case .skipStringEsc:
            state = .ground
        }
    }

    private func params(default d: Int = 0) -> [Int] {
        if csiParams.isEmpty { return [] }
        return csiParams.split(separator: ";", omittingEmptySubsequences: false)
            .map { Int($0) ?? d }
    }
    private func p(_ idx: Int, _ d: Int) -> Int {
        let ps = params()
        if idx < ps.count && ps[idx] != 0 { return ps[idx] }
        return d
    }

    private func handleCSI(final: Character) {
        let ps = params()
        switch final {
        case "A": cursorY = max(scrollTop, cursorY - p(0, 1)); pendingWrap = false
        case "B": cursorY = min(scrollBottom, cursorY + p(0, 1)); pendingWrap = false
        case "C": cursorX = min(cols - 1, cursorX + p(0, 1)); pendingWrap = false
        case "D": cursorX = max(0, cursorX - p(0, 1)); pendingWrap = false
        case "E": cursorX = 0; cursorY = min(scrollBottom, cursorY + p(0, 1)); pendingWrap = false
        case "F": cursorX = 0; cursorY = max(scrollTop, cursorY - p(0, 1)); pendingWrap = false
        case "G", "`": cursorX = min(cols - 1, p(0, 1) - 1); pendingWrap = false
        case "d": cursorY = min(rows - 1, p(0, 1) - 1); pendingWrap = false
        case "H", "f":
            cursorY = min(rows - 1, p(0, 1) - 1)
            cursorX = min(cols - 1, p(1, 1) - 1)
            pendingWrap = false
        case "J":
            switch ps.first ?? 0 {
            case 0:
                eraseInLine(from: cursorX, to: cols - 1)
                for y in (cursorY + 1)..<rows { grid[y] = blankLine() }
            case 1:
                eraseInLine(from: 0, to: cursorX)
                for y in 0..<cursorY { grid[y] = blankLine() }
            default:
                grid = (0..<rows).map { _ in blankLine() }
                if (ps.first ?? 0) == 3 { scrollback.removeAll() }
            }
        case "K":
            switch ps.first ?? 0 {
            case 0: eraseInLine(from: cursorX, to: cols - 1)
            case 1: eraseInLine(from: 0, to: cursorX)
            default: grid[cursorY] = blankLine()
            }
        case "L": insertLines(p(0, 1))
        case "M": deleteLines(p(0, 1))
        case "P": deleteChars(p(0, 1))
        case "@": insertChars(p(0, 1))
        case "X": eraseInLine(from: cursorX, to: min(cols - 1, cursorX + p(0, 1) - 1))
        case "S": scrollUpRegion(min(p(0, 1), rows))
        case "T": scrollDownRegion(min(p(0, 1), rows))
        case "b":
            if let last = lastPrinted {
                for _ in 0..<min(p(0, 1), 10000) {
                    for s in last.unicodeScalars { printScalar(s) }
                }
            }
        case "m": handleSGR(ps)
        case "r":
            scrollTop = min(rows - 1, p(0, 1) - 1)
            scrollBottom = min(rows - 1, max(scrollTop, p(1, rows) - 1))
            cursorX = 0; cursorY = 0; pendingWrap = false
        case "s": saveCursor()
        case "u": if ps.isEmpty { restoreCursor() }
        case "h", "l": handleMode(final == "h", ps)
        case "c":
            if csiParams.hasPrefix(">") {
                onReply?(Array("\u{1B}[>0;0;0c".utf8))
            } else {
                onReply?(Array("\u{1B}[?62;c".utf8))
            }
        case "n":
            if (ps.first ?? 0) == 6 {
                onReply?(Array("\u{1B}[\(cursorY + 1);\(cursorX + 1)R".utf8))
            } else if (ps.first ?? 0) == 5 {
                onReply?(Array("\u{1B}[0n".utf8))
            }
        default: break
        }
    }

    private func handleMode(_ set: Bool, _ ps: [Int]) {
        for mode in ps {
            if csiPrivate {
                switch mode {
                case 25: cursorVisible = set
                case 47, 1047: setAltScreen(set, clear: false)
                case 1048: if set { saveCursor() } else { restoreCursor() }
                case 1049:
                    if set { saveCursor(); setAltScreen(true, clear: true) }
                    else { setAltScreen(false, clear: false); restoreCursor() }
                case 2004: bracketedPaste = set
                case 1: appCursorKeys = set
                case 7: autowrap = set
                case 1000, 1002, 1003: mouseMode = set ? mode : 0
                case 1006: sgrMouse = set
                default: break
                }
            } else if mode == 4 {
                insertMode = set
            }
        }
    }

    private func setAltScreen(_ on: Bool, clear: Bool) {
        if on == usingAlt {
            if on && clear { grid = Terminal.blankGrid(cols: cols, rows: rows) }
            return
        }
        if on {
            altGrid = grid
            grid = Terminal.blankGrid(cols: cols, rows: rows)
        } else {
            grid = altGrid.isEmpty ? Terminal.blankGrid(cols: cols, rows: rows) : altGrid
            altGrid = []
        }
        usingAlt = on
        cursorX = 0; cursorY = 0; pendingWrap = false
        scrollTop = 0; scrollBottom = rows - 1
    }

    private func handleSGR(_ raw: [Int]) {
        let ps = raw.isEmpty ? [0] : raw
        var i = 0
        while i < ps.count {
            let code = ps[i]
            switch code {
            case 0:
                attrFg = nil; attrBg = nil
                attrBold = false; attrItalic = false; attrUnderline = false
                attrDim = false; attrInverse = false
            case 1: attrBold = true
            case 2: attrDim = true
            case 3: attrItalic = true
            case 4: attrUnderline = true
            case 7: attrInverse = true
            case 22: attrBold = false; attrDim = false
            case 23: attrItalic = false
            case 24: attrUnderline = false
            case 27: attrInverse = false
            case 30...37: attrFg = theme.palette[code - 30]
            case 38, 48:
                var colour: RGB?
                if i + 2 < ps.count && ps[i + 1] == 5 {
                    colour = color256(ps[i + 2], palette: theme.palette); i += 2
                } else if i + 4 < ps.count && ps[i + 1] == 2 {
                    colour = RGB(ps[i + 2], ps[i + 3], ps[i + 4]); i += 4
                }
                if code == 38 { attrFg = colour } else { attrBg = colour }
            case 39: attrFg = nil
            case 40...47: attrBg = theme.palette[code - 40]
            case 49: attrBg = nil
            case 90...97: attrFg = theme.palette[code - 90 + 8]
            case 100...107: attrBg = theme.palette[code - 100 + 8]
            default: break
            }
            i += 1
        }
    }

    private func handleOSC() {
        let parts = oscText.split(separator: ";", maxSplits: 1)
        guard parts.count == 2, let code = Int(parts[0]) else { return }
        // Payload may arrive as raw UTF-8 bytes mapped 1:1 through Latin-1
        // scalars; re-decode so Burmese text and paths survive.
        let bytes = Array(String(parts[1]).unicodeScalars.map { UInt8(clamping: $0.value) })
        let payload = String(bytes: bytes, encoding: .utf8) ?? String(parts[1])
        switch code {
        case 0, 2:
            onTitle?(payload)
        case 8:
            // OSC 8 hyperlink: 8;params;uri  (empty uri ends the link).
            // payload here is "params;uri" (first ';' was the split).
            var rest = payload
            if let idx = rest.firstIndex(of: ";") {
                rest = String(rest[rest.index(after: idx)...])
            }
            currentLink = rest.isEmpty ? nil : rest
        case 7:
            // OSC 7: file://host/path  (path percent-encoded)
            if let url = URL(string: payload), url.scheme == "file" {
                cwd = url.path
                onCwd?(url.path)
            }
        case 133:
            // OSC 133 prompt marks: A prompt, B input, C output, D done.
            let kind = payload.first
            let here = cursorAbsolute
            switch kind {
            case "A":
                if outputStart != nil && outputEnd == nil { outputEnd = here }
                promptStart = here
                inputStart = nil
            case "B":
                inputStart = here
            case "C":
                outputStart = here
                outputEnd = nil
            case "D":
                if outputStart != nil { outputEnd = here }
            default: break
            }
        default:
            break
        }
    }

    // MARK: Printing

    private func printScalar(_ s: Unicode.Scalar) {
        let w = charWidth(s)
        if w == 0 {
            // Combining mark: attach to the previous printed cell so the
            // whole syllable cluster lives in one cell and shapes together.
            var x = pendingWrap ? cols - 1 : cursorX - 1
            var y = cursorY
            if x < 0 { x = cols - 1; y = max(0, y - 1) }
            while x > 0 && grid[y][x].spacer { x -= 1 }
            if grid[y][x].text != " " || isMyanmar(s) {
                grid[y][x].text.append(Character(s))
            }
            return
        }
        if pendingWrap {
            cursorX = 0
            lineFeed()
            pendingWrap = false
        }
        if insertMode { insertChars(w) }
        var cell = Cell()
        cell.text = String(Character(s))
        cell.fg = attrFg; cell.bg = attrBg
        cell.bold = attrBold; cell.italic = attrItalic; cell.underline = attrUnderline
        cell.dim = attrDim; cell.inverse = attrInverse
        cell.link = currentLink
        grid[cursorY][cursorX] = cell
        lastPrinted = cell.text
        if w == 2 && cursorX + 1 < cols {
            var sp = Cell.blank
            sp.spacer = true; sp.bg = attrBg; sp.link = currentLink
            grid[cursorY][cursorX + 1] = sp
        }
        cursorX += w
        if cursorX >= cols {
            cursorX = cols - 1
            if autowrap { pendingWrap = true }
        }
    }

    private func lineFeed() {
        pendingWrap = false
        if cursorY == scrollBottom {
            scrollUpRegion(1)
        } else if cursorY < rows - 1 {
            cursorY += 1
        }
    }

    private func reverseIndex() {
        if cursorY == scrollTop {
            scrollDownRegion(1)
        } else if cursorY > 0 {
            cursorY -= 1
        }
    }

    private func scrollUpRegion(_ n: Int) {
        for _ in 0..<n {
            let removed = grid.remove(at: scrollTop)
            if scrollTop == 0 && !usingAlt {
                scrollback.append(removed)
                trimScrollback()
            }
            grid.insert(blankLine(), at: scrollBottom)
        }
    }

    private func scrollDownRegion(_ n: Int) {
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(blankLine(), at: scrollTop)
        }
    }

    private func insertLines(_ n: Int) {
        guard cursorY >= scrollTop && cursorY <= scrollBottom else { return }
        for _ in 0..<min(n, scrollBottom - cursorY + 1) {
            grid.remove(at: scrollBottom)
            grid.insert(blankLine(), at: cursorY)
        }
    }

    private func deleteLines(_ n: Int) {
        guard cursorY >= scrollTop && cursorY <= scrollBottom else { return }
        for _ in 0..<min(n, scrollBottom - cursorY + 1) {
            grid.remove(at: cursorY)
            grid.insert(blankLine(), at: scrollBottom)
        }
    }

    private func insertChars(_ n: Int) {
        for _ in 0..<min(n, cols - cursorX) {
            grid[cursorY].insert(blankCell(), at: cursorX)
            grid[cursorY].removeLast()
        }
    }

    private func deleteChars(_ n: Int) {
        for _ in 0..<min(n, cols - cursorX) {
            grid[cursorY].remove(at: cursorX)
            grid[cursorY].append(blankCell())
        }
    }

    private func eraseInLine(from: Int, to: Int) {
        guard from <= to else { return }
        for x in max(0, from)...min(cols - 1, to) {
            grid[cursorY][x] = blankCell()
        }
    }

    private func saveCursor() {
        saved = SavedCursor(x: cursorX, y: cursorY, fg: attrFg, bg: attrBg,
                            bold: attrBold, italic: attrItalic, underline: attrUnderline,
                            dim: attrDim, inverse: attrInverse)
    }

    private func restoreCursor() {
        cursorX = min(saved.x, cols - 1); cursorY = min(saved.y, rows - 1)
        attrFg = saved.fg; attrBg = saved.bg
        attrBold = saved.bold; attrItalic = saved.italic; attrUnderline = saved.underline
        attrDim = saved.dim; attrInverse = saved.inverse
        pendingWrap = false
    }

    private func fullReset() {
        grid = Terminal.blankGrid(cols: cols, rows: rows)
        scrollback.removeAll()
        cursorX = 0; cursorY = 0
        scrollTop = 0; scrollBottom = rows - 1
        insertMode = false; autowrap = true; pendingWrap = false
        appCursorKeys = false; bracketedPaste = false; cursorVisible = true
        attrFg = nil; attrBg = nil
        attrBold = false; attrItalic = false; attrUnderline = false
        attrDim = false; attrInverse = false
        usingAlt = false; altGrid = []
    }
}
