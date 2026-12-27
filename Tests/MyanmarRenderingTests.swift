import Cocoa

// Standalone test harness for Sources/MyanmarText.swift, the pure
// phrase-grouping / flow-layout unit extracted from TerminalView.
// Run on macOS via ./Tests/run-tests.sh (compiles Terminal.swift +
// MyanmarText.swift with this file, links Cocoa).
//
// Burmese fixtures are written as Unicode escapes so the exact
// scalar sequence is unambiguous. Cells are built the way the
// parser builds them: one base scalar per cell, combining marks
// (medials, vowel signs, virama, asat) attached to that cell.
//
// Flow arithmetic is tested with a deterministic fake measure
// (10pt per scalar) so expectations do not depend on font
// versions; a small CoreText section asserts relative properties
// only (positive, monotonic) when a Myanmar font is present.

@main
struct MyanmarRenderingTests {
    static var passed = 0
    static var failed = 0
    static let theme = Theme.dark
    static let cellW: CGFloat = 7

    static func check(_ name: String, _ condition: Bool) {
        if condition {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
        }
    }

    // Scalar shorthands (Myanmar block).
    static let ka = "\u{1000}"    // KA
    static let kha = "\u{1001}"   // KHA
    static let ga = "\u{1002}"    // GA
    static let nga = "\u{1004}"   // NGA
    static let ma = "\u{1019}"    // MA
    static let la = "\u{101C}"    // LA
    static let asat = "\u{103A}"  // sign asat
    static let virama = "\u{1039}" // sign virama (stacking)

    static func cell(_ text: String, bold: Bool = false,
                     italic: Bool = false, underline: Bool = false,
                     dim: Bool = false, inverse: Bool = false,
                     fg: RGB? = nil, bg: RGB? = nil,
                     spacer: Bool = false) -> Cell {
        var c = Cell()
        c.text = text
        c.bold = bold
        c.italic = italic
        c.underline = underline
        c.dim = dim
        c.inverse = inverse
        c.fg = fg
        c.bg = bg
        c.spacer = spacer
        return c
    }

    /// A grid row: given cells plus blank padding, like a real line.
    static func line(_ cells: [Cell], cols: Int = 20) -> [Cell] {
        cells + Array(repeating: Cell.blank,
                      count: max(0, cols - cells.count))
    }

    static func phraseEnd(_ cells: [Cell], from start: Int = 0) -> Int {
        MyanmarText.phraseEnd(line(cells), from: start, theme: theme)
    }

    /// Deterministic fake natural width: 10pt per scalar.
    static func fakeMeasure(_ text: String, _ bold: Bool) -> CGFloat {
        CGFloat(text.unicodeScalars.count) * 10
    }

    static func flowDelta(_ cells: [Cell], upTo col: Int,
                          measure: ((String, Bool) -> CGFloat)? = nil)
        -> CGFloat {
        MyanmarText.flowDelta(line(cells), upTo: col, theme: theme,
                              cellW: cellW, measure: measure ?? fakeMeasure)
    }

    static func main() {
        clusterGrouping()
        spaceJoin()
        styleSplit()
        flowArithmetic()
        cursorPrefix()
        longPhraseNoShrink()
        parserIntegration()
        coreTextProperties()
        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    static func clusterGrouping() {
        // Kinzi: ma + nga-asat-virama + ga + la-aa vowel sign.
        // The kinzi cluster (nga + asat + virama) is one cell.
        let kinzi = [cell(ma), cell(nga + asat + virama), cell(ga),
                     cell(la + "\u{102C}")]
        check("kinzi phrase groups as one",
              phraseEnd(kinzi) == 4
              && MyanmarText.phraseText(line(kinzi), 0, 4)
                  == ma + nga + asat + virama + ga + la + "\u{102C}")

        // Medials: ya pin (103B), ya yit (103C), wa (103D),
        // ha (103E) each attach to their base cell and join.
        let medials = [cell(ka + "\u{103B}"), cell(ka + "\u{103C}"),
                       cell(ka + "\u{103D}"), cell(ka + "\u{103E}")]
        check("medial clusters group as one phrase",
              phraseEnd(medials) == 4)

        // Stacked consonant: ka-virama cell + ka cell.
        let stacked = [cell(ka + virama), cell(ka), cell(kha)]
        check("stacked consonant groups as one phrase",
              phraseEnd(stacked) == 3)

        // Vowel signs: aa, i, ii, u, uu, e, ai, o (102C-1032,
        // 1036 anusvara) attached to base cells.
        let vowels = ["\u{102C}", "\u{102D}", "\u{102E}", "\u{102F}",
                      "\u{1030}", "\u{1031}", "\u{1032}", "\u{1036}"]
            .map { cell(ka + $0) }
        check("vowel-sign clusters group as one phrase",
              phraseEnd(vowels) == vowels.count)

        // A Latin cell ends the phrase; a spacer cell is never
        // Myanmar even if its text were.
        check("Latin cell ends phrase",
              phraseEnd([cell(ka), cell(kha), cell("x"), cell(ga)]) == 2)
        check("spacer cell is not Myanmar",
              !MyanmarText.cellIsMyanmar(cell(ka, spacer: true))
              && MyanmarText.cellIsMyanmar(cell(ka))
              && !MyanmarText.cellIsMyanmar(cell("a"))
              && !MyanmarText.cellIsMyanmar(Cell.blank))

        // Phrase can start mid-line.
        check("phrase starting mid-line",
              phraseEnd([cell("a"), cell("b"), cell(ka), cell(kha)],
                        from: 2) == 4)
    }

    static func spaceJoin() {
        // Single space between two Burmese words joins the phrase.
        let joined = [cell(ka), cell(kha), cell(" "), cell(ga), cell(nga)]
        check("single space joins phrase", phraseEnd(joined) == 5)
        check("joined phrase text keeps the space",
              MyanmarText.phraseText(line(joined), 0, 5)
                  == ka + kha + " " + ga + nga)

        // Double space does not join.
        let double = [cell(ka), cell(" "), cell(" "), cell(kha)]
        check("double space ends phrase", phraseEnd(double) == 1)

        // Trailing space (then blanks) is not swallowed.
        let trailing = [cell(ka), cell(kha), cell(" ")]
        check("trailing space not included", phraseEnd(trailing) == 2)

        // Space before Latin does not join.
        let latin = [cell(ka), cell(" "), cell("x")]
        check("space before Latin ends phrase", phraseEnd(latin) == 1)
    }

    static func styleSplit() {
        check("bold change splits phrase",
              phraseEnd([cell(ka), cell(kha, bold: true)]) == 1)
        check("italic change splits phrase",
              phraseEnd([cell(ka), cell(kha, italic: true)]) == 1)
        check("underline change splits phrase",
              phraseEnd([cell(ka), cell(kha, underline: true)]) == 1)
        check("foreground change splits phrase",
              phraseEnd([cell(ka, fg: RGB(255, 0, 0)),
                         cell(kha, fg: RGB(0, 255, 0))]) == 1)
        // Dim changes the resolved foreground, so it splits too.
        check("dim change splits phrase (resolved fg)",
              phraseEnd([cell(ka), cell(kha, dim: true)]) == 1)
        // Background is not part of phrase style: no split.
        check("background change does not split phrase",
              phraseEnd([cell(ka, bg: RGB(255, 0, 0)),
                         cell(kha, bg: RGB(0, 0, 255))]) == 2)
        // The space-join also requires the next word to match style.
        check("space join respects style of next word",
              phraseEnd([cell(ka), cell(" "),
                         cell(kha, bold: true)]) == 1)
        // Same explicit style throughout joins, bold included.
        check("uniform bold phrase joins",
              phraseEnd([cell(ka, bold: true),
                         cell(kha, bold: true)]) == 2)
    }

    static func flowArithmetic() {
        let phrase = [cell(ka), cell(kha), cell(ga)] // natural 30, owns 21
        check("flow delta before phrase is zero",
              flowDelta(phrase, upTo: 0) == 0)
        check("flow delta after phrase is natural minus columns",
              flowDelta(phrase, upTo: 3) == 30 - 3 * cellW)
        check("flow delta stays constant after phrase",
              flowDelta(phrase, upTo: 10) == 30 - 3 * cellW)

        // Latin text before a phrase contributes no delta.
        let mixed = [cell("a"), cell("b"), cell(ka), cell(kha)]
        check("Latin prefix adds no delta",
              flowDelta(mixed, upTo: 2) == 0
              && flowDelta(mixed, upTo: 4) == 20 - 2 * cellW)

        // Two phrases separated by Latin accumulate.
        let two = [cell(ka), cell(kha), cell("x"), cell(ga), cell(nga)]
        check("two phrases accumulate delta",
              flowDelta(two, upTo: 5) == 2 * (20 - 2 * cellW))

        // A style split measures each piece separately: with a
        // per-call surcharge in the measure, split != joined.
        let surcharge: (String, Bool) -> CGFloat = { text, _ in
            CGFloat(text.unicodeScalars.count) * 10 + 5
        }
        let joinedCells = [cell(ka), cell(kha)]
        let splitCells = [cell(ka), cell(kha, bold: true)]
        check("joined phrase measured once",
              flowDelta(joinedCells, upTo: 2, measure: surcharge)
                  == 25 - 2 * cellW)
        check("style-split phrases measured separately",
              flowDelta(splitCells, upTo: 2, measure: surcharge)
                  == 2 * (15 - cellW))

        // Measurement failure (zero width) falls back to columns:
        // no shift, no shrink.
        check("zero natural width falls back to columns",
              flowDelta(phrase, upTo: 3) { _, _ in 0 } == 0
              && MyanmarText.drawnWidth(natural: 0, columns: 3,
                                        cellW: cellW) == 3 * cellW)
    }

    static func cursorPrefix() {
        // Cursor inside a phrase: delta comes from measuring the
        // exact prefix text, so offsets grow syllable by syllable.
        let phrase = [cell(ka), cell(kha), cell(ga)]
        let d0 = flowDelta(phrase, upTo: 0)
        let d1 = flowDelta(phrase, upTo: 1) // prefix ka: 10 - 7
        let d2 = flowDelta(phrase, upTo: 2) // prefix ka kha: 20 - 14
        let d3 = flowDelta(phrase, upTo: 3) // whole phrase: 30 - 21
        check("cursor prefix deltas are exact",
              d0 == 0 && d1 == 3 && d2 == 6 && d3 == 9)
        check("cursor prefix offsets are monotonic",
              d0 < d1 && d1 < d2 && d2 < d3)

        // Cursor inside a space-joined phrase, just after the space.
        let joined = [cell(ka), cell(" "), cell(kha)]
        check("cursor after joined space uses prefix width",
              flowDelta(joined, upTo: 2) == 20 - 2 * cellW
              && flowDelta(joined, upTo: 3) == 30 - 3 * cellW)

        // A multi-scalar cluster cell counts its whole prefix text.
        let cluster = [cell(ka + "\u{103B}"), cell(kha)]
        check("cursor after cluster cell measures cluster text",
              flowDelta(cluster, upTo: 1) == 20 - cellW)
    }

    static func longPhraseNoShrink() {
        // No width cap: a long phrase draws at full natural width
        // and shifts following text by the whole difference.
        let long = Array(repeating: cell(ka), count: 40)
        let wideMeasure: (String, Bool) -> CGFloat = { text, _ in
            CGFloat(text.unicodeScalars.count) * 25
        }
        check("long phrase drawn at natural width, never shrunk",
              MyanmarText.drawnWidth(natural: 1000, columns: 40,
                                     cellW: cellW) == 1000
              && flowDelta(long, upTo: 40, measure: wideMeasure)
                  == 1000 - 40 * cellW)
        check("drawn width above column width is kept verbatim",
              MyanmarText.drawnWidth(natural: 3 * cellW + 1, columns: 3,
                                     cellW: cellW) == 3 * cellW + 1)
    }

    static func parserIntegration() {
        // End to end: feed Burmese text through the real parser,
        // then group the resulting grid row. The kinzi word plus a
        // space plus a second word forms one phrase; the Latin
        // after it does not.
        let word1 = ma + nga + asat + virama + ga + la + "\u{102C}"
        let word2 = ka + "\u{103B}" + kha // medial cluster + kha
        let t = Terminal(cols: 30, rows: 2, theme: theme)
        t.feed(Data((word1 + " " + word2 + "x").utf8))
        let row = t.grid[0]
        let end = MyanmarText.phraseEnd(row, from: 0, theme: theme)
        check("parser + grouping: sentence is one phrase",
              MyanmarText.phraseText(row, 0, end) == word1 + " " + word2)
        check("parser + grouping: Latin after phrase excluded",
              row[end].text == "x")
    }

    static func coreTextProperties() {
        // Relative properties with a real Myanmar font, when the
        // system has one. Skipped (not failed) without coverage:
        // width values vary by font, monotonicity must not.
        let font = CTFontCreateWithName("Myanmar MN" as CFString, 11, nil)
        var chars: [UniChar] = [0x1000]
        var glyphs: [CGGlyph] = [0]
        guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 1),
              glyphs[0] != 0 else {
            print("SKIP  CoreText Myanmar properties (no Myanmar MN font)")
            return
        }
        let word = ma + nga + asat + virama + ga + la + "\u{102C}"
        let one = MyanmarText.naturalWidth(ka, font: font)
        let wordWidth = MyanmarText.naturalWidth(word, font: font)
        let longer = MyanmarText.naturalWidth(word + " " + word, font: font)
        let prefix = MyanmarText.naturalWidth(ma + nga + asat + virama,
                                              font: font)
        check("CoreText natural widths positive",
              one > 0 && wordWidth > 0)
        check("CoreText longer phrase is wider",
              longer > wordWidth && wordWidth > one)
        check("CoreText prefix no wider than whole word",
              prefix > 0 && prefix <= wordWidth + 0.5)
    }
}
