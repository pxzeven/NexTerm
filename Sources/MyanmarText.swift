import Cocoa

// Pure Burmese phrase grouping and flow-layout arithmetic, extracted
// from TerminalView so it can be unit-tested without a window
// (Tests/MyanmarRenderingTests.swift). TerminalView owns fonts, the
// width cache, and all drawing; it delegates the decisions below.
//
// Behavior is exactly what TerminalView did inline before the move:
// group a same-style Burmese phrase (a single space between two
// Burmese words joins too), draw it at its natural CoreText width
// with no cap, and shift everything after it by the difference
// between natural width and the columns it owns.

enum MyanmarText {
    /// Foreground/background a cell actually draws with, after dim
    /// and inverse. Style comparison uses the resolved foreground,
    /// so e.g. a dim cell does not join a non-dim phrase.
    static func resolved(_ cell: Cell, theme: Theme) -> (fg: RGB, bg: RGB) {
        var fg = cell.fg ?? theme.fg
        var bg = cell.bg ?? theme.bg
        if cell.dim { fg = fg.dimmed() }
        if cell.inverse { swap(&fg, &bg) }
        return (fg, bg)
    }

    static func cellIsMyanmar(_ cell: Cell) -> Bool {
        guard !cell.spacer, let first = cell.text.unicodeScalars.first else { return false }
        return isMyanmar(first)
    }

    /// Same drawn style for phrase grouping. Background is
    /// deliberately not compared: a background change inside a
    /// phrase does not split it (the background run is widened by
    /// flow layout instead).
    static func sameStyle(_ a: Cell, _ b: Cell, theme: Theme) -> Bool {
        resolved(a, theme: theme).fg == resolved(b, theme: theme).fg
            && a.bold == b.bold && a.italic == b.italic
            && a.underline == b.underline
    }

    /// End column (exclusive) of the Burmese phrase starting at
    /// `start`. Same-style Burmese cells join; a single space
    /// between two Burmese words joins too, so a sentence flows as
    /// one piece. A double space, a trailing space, or a style
    /// change ends the phrase.
    static func phraseEnd(_ line: [Cell], from start: Int, theme: Theme) -> Int {
        let styleCell = line[start]
        var col = start + 1
        while col < line.count {
            if cellIsMyanmar(line[col]) && sameStyle(line[col], styleCell, theme: theme) {
                col += 1
            } else if col + 1 < line.count && line[col].text == " "
                        && cellIsMyanmar(line[col + 1])
                        && sameStyle(line[col + 1], styleCell, theme: theme) {
                col += 2 // single space joins the phrase
            } else { break }
        }
        return col
    }

    static func phraseText(_ line: [Cell], _ start: Int, _ end: Int) -> String {
        var text = ""
        for c in start..<end { text += line[c].text }
        return text
    }

    /// Natural CoreText width of a phrase in `font`. No caching
    /// here; TerminalView caches by text+bold.
    static func naturalWidth(_ text: String, font: CTFont) -> CGFloat {
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        guard let attrString = CFAttributedStringCreate(
            nil, text as CFString, attrs as CFDictionary) else { return 0 }
        let ctLine = CTLineCreateWithAttributedString(attrString)
        return CTLineGetTypographicBounds(ctLine, nil, nil, nil)
    }

    /// Width a phrase is actually drawn at: always its natural
    /// width. No cap -- capping made the whole phrase shrink once
    /// it grew long enough (or contained a wide syllable), which
    /// also threw the cursor off. Flow layout shifts following
    /// text instead. A zero natural width (measurement failure)
    /// falls back to the columns the phrase owns.
    static func drawnWidth(natural: CGFloat, columns: Int, cellW: CGFloat) -> CGFloat {
        if natural <= 0 { return CGFloat(columns) * cellW }
        return natural
    }

    /// Extra x shift at column `col` caused by Burmese phrases
    /// before it being drawn at natural width instead of
    /// columns*cellW. `measure` supplies the natural width of a
    /// text in the given weight (TerminalView passes its cached
    /// CoreText measurement; tests pass a deterministic fake).
    /// When `col` falls inside a phrase (the cursor case), the
    /// exact prefix text is measured so the cursor sits right
    /// after its syllable.
    static func flowDelta(_ line: [Cell], upTo col: Int, theme: Theme,
                          cellW: CGFloat,
                          measure: (String, Bool) -> CGFloat) -> CGFloat {
        var delta: CGFloat = 0
        var i = 0
        while i < col && i < line.count {
            if cellIsMyanmar(line[i]) {
                let end = phraseEnd(line, from: i, theme: theme)
                let text = phraseText(line, i, end)
                let drawn = drawnWidth(natural: measure(text, line[i].bold),
                                       columns: end - i, cellW: cellW)
                if end <= col {
                    delta += drawn - CGFloat(end - i) * cellW
                } else {
                    // Cursor inside the phrase: measure the exact
                    // prefix text so the cursor sits right after
                    // its syllable.
                    let prefix = phraseText(line, i, col)
                    let prefixWidth = measure(prefix, line[i].bold)
                    delta += prefixWidth - CGFloat(col - i) * cellW
                }
                i = end
            } else {
                i += 1
            }
        }
        return delta
    }
}
