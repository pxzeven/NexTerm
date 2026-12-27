import Foundation

// Standalone test harness for Sources/Terminal.swift (VT parser and
// grid model). Run on macOS via ./Tests/run-tests.sh, which compiles
// Terminal.swift with this file and links Cocoa (Terminal.swift
// imports Cocoa for NSColor/theme types; the parser itself is
// Foundation-level).
//
// Fixtures assert grid contents, cursor, and attributes against
// current behavior, including the flood caps.

@main
struct TerminalParserTests {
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

    static let esc = "\u{1B}"
    static let bel = "\u{07}"

    static func term(cols: Int = 10, rows: Int = 4) -> Terminal {
        Terminal(cols: cols, rows: rows, theme: .dark)
    }

    static func feed(_ t: Terminal, _ s: String) {
        t.feed(Data(s.utf8))
    }

    /// Row text with spacers dropped and trailing blanks trimmed.
    static func rowText(_ t: Terminal, _ y: Int) -> String {
        var text = ""
        for cell in t.grid[y] where !cell.spacer { text += cell.text }
        while text.hasSuffix(" ") { text.removeLast() }
        return text
    }

    static func main() {
        plainTextAndWrap()
        controlCharacters()
        csiCursorAndErase()
        insertDelete()
        sgrAttributes()
        scrollRegion()
        altScreen()
        oscSequences()
        stringSequencesSkipped()
        repeatAndFloodCaps()
        utf8Handling()
        wideAndCombining()
        modesAndReplies()
        resizeAndReset()
        print("\n\(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    static func plainTextAndWrap() {
        let t = term(cols: 5, rows: 3)
        feed(t, "abcdefgh")
        check("wrap: first row full", rowText(t, 0) == "abcde")
        check("wrap: remainder on next row", rowText(t, 1) == "fgh")
        check("wrap: cursor after last char", t.cursorX == 3 && t.cursorY == 1)

        // CR cancels a pending wrap instead of wrapping.
        let t2 = term(cols: 3, rows: 2)
        feed(t2, "abc\rX")
        check("pending wrap cancelled by CR", rowText(t2, 0) == "Xbc"
              && t2.cursorX == 1 && t2.cursorY == 0)

        // LF at the bottom scrolls into scrollback.
        let t3 = term(cols: 10, rows: 2)
        feed(t3, "a\r\nb\r\nc")
        check("scroll: oldest line in scrollback",
              t3.scrollback.count == 1 && t3.scrollback[0][0].text == "a")
        check("scroll: grid holds b/c",
              rowText(t3, 0) == "b" && rowText(t3, 1) == "c")
        check("lineCount includes scrollback", t3.lineCount == 3)
        check("line(at:) spans scrollback and grid",
              t3.line(at: 0)[0].text == "a" && t3.line(at: 2)[0].text == "c")
    }

    static func controlCharacters() {
        let t = term()
        feed(t, "a\tb")
        check("tab stops every 8", t.grid[0][8].text == "b" && t.cursorX == 9)

        let t2 = term()
        feed(t2, "ab\u{08}X")
        check("backspace overwrites", rowText(t2, 0) == "aX")

        let t3 = term()
        feed(t3, "a\(bel)b")
        check("BEL ignored in ground state", rowText(t3, 0) == "ab")

        // ESC D (IND) moves down keeping column; ESC E (NEL) also
        // returns to column 0; ESC M (RI) moves up.
        let t4 = term()
        feed(t4, "ab\(esc)D")
        check("IND keeps column", t4.cursorX == 2 && t4.cursorY == 1)
        feed(t4, "\(esc)E")
        check("NEL returns to column 0", t4.cursorX == 0 && t4.cursorY == 2)
        feed(t4, "\(esc)M")
        check("RI moves up", t4.cursorY == 1)

        // Charset designation and keypad modes are consumed quietly.
        let t5 = term()
        feed(t5, "\(esc)(B\(esc)=\(esc)>x")
        check("charset/keypad sequences skipped", rowText(t5, 0) == "x")
    }

    static func csiCursorAndErase() {
        let t = term(cols: 10, rows: 4)
        feed(t, "\(esc)[2;3H")
        check("CUP positions cursor", t.cursorX == 2 && t.cursorY == 1)
        feed(t, "\(esc)[A\(esc)[2C")
        check("CUU/CUF move cursor", t.cursorX == 4 && t.cursorY == 0)
        feed(t, "\(esc)[99B\(esc)[99D")
        check("cursor moves clamp to grid", t.cursorX == 0 && t.cursorY == 3)
        feed(t, "\(esc)[5G\(esc)[2d")
        check("CHA/VPA set column/row", t.cursorX == 4 && t.cursorY == 1)
        feed(t, "\(esc)[99;99H")
        check("CUP clamps to grid", t.cursorX == 9 && t.cursorY == 3)

        let e = term(cols: 6, rows: 3)
        feed(e, "abcdef\(esc)[1;3H\(esc)[K")
        check("EL 0 erases to end of line", rowText(e, 0) == "ab")
        feed(e, "\(esc)[2K")
        check("EL 2 erases whole line", rowText(e, 0) == "")
        feed(e, "\(esc)[Habcdef\(esc)[1;4H\(esc)[1K")
        check("EL 1 erases to cursor inclusive",
              e.grid[0][3].text == " " && e.grid[0][4].text == "e")

        let j = term(cols: 6, rows: 3)
        feed(j, "aaa\r\nbbb\r\nccc\(esc)[2;2H\(esc)[J")
        check("ED 0 erases cursor to end",
              rowText(j, 0) == "aaa" && rowText(j, 1) == "b" && rowText(j, 2) == "")
        feed(j, "\(esc)[1J")
        check("ED 1 erases start to cursor",
              rowText(j, 0) == "" && j.grid[1][1].text == " ")

        // ED 3 also clears scrollback.
        let j3 = term(cols: 6, rows: 2)
        feed(j3, "a\r\nb\r\nc")
        check("scrollback populated before ED 3", j3.scrollback.count == 1)
        feed(j3, "\(esc)[3J")
        check("ED 3 clears grid and scrollback",
              j3.scrollback.isEmpty && rowText(j3, 0) == "" && rowText(j3, 1) == "")

        // ECH erases n cells at the cursor without moving it.
        let x = term(cols: 6, rows: 2)
        feed(x, "abcdef\(esc)[1;2H\(esc)[2X")
        check("ECH erases in place",
              x.grid[0][1].text == " " && x.grid[0][2].text == " "
              && x.grid[0][3].text == "d" && x.cursorX == 1)

        // Erased cells take the current background (bce).
        let bce = term(cols: 6, rows: 2)
        feed(bce, "\(esc)[41m\(esc)[2K")
        check("EL fills with current bg",
              bce.grid[0][0].bg == Theme.dark.palette[1])
    }

    static func insertDelete() {
        let t = term(cols: 4, rows: 2)
        feed(t, "abcd\(esc)[H\(esc)[2@")
        check("ICH inserts blanks, pushes right off", rowText(t, 0) == "  ab")
        feed(t, "\(esc)[H\(esc)[2P")
        check("DCH deletes, pulls left", rowText(t, 0) == "ab")

        let lines = term(cols: 6, rows: 4)
        feed(lines, "a\r\nb\r\nc\r\nd\(esc)[2;1H\(esc)[L")
        check("IL inserts a blank line in region",
              rowText(lines, 0) == "a" && rowText(lines, 1) == ""
              && rowText(lines, 2) == "b" && rowText(lines, 3) == "c")
        feed(lines, "\(esc)[M")
        check("DL deletes a line in region",
              rowText(lines, 0) == "a" && rowText(lines, 1) == "b"
              && rowText(lines, 2) == "c" && rowText(lines, 3) == "")

        // Insert mode shifts existing text as characters print.
        let ins = term(cols: 4, rows: 2)
        feed(ins, "abcd\(esc)[H\(esc)[4hX\(esc)[4l")
        check("insert mode shifts text", rowText(ins, 0) == "Xabc")
    }

    static func sgrAttributes() {
        let t = term()
        feed(t, "\(esc)[1;3;4;7ma")
        let a = t.grid[0][0]
        check("SGR bold/italic/underline/inverse",
              a.bold && a.italic && a.underline && a.inverse)
        feed(t, "\(esc)[22;23;24;27mb")
        let b = t.grid[0][1]
        check("SGR attribute offs",
              !b.bold && !b.italic && !b.underline && !b.inverse)
        feed(t, "\(esc)[2mc")
        check("SGR dim", t.grid[0][2].dim)

        let c = term()
        feed(c, "\(esc)[31;42ma\(esc)[91;103mb\(esc)[39;49mc")
        check("SGR basic fg/bg from palette",
              c.grid[0][0].fg == Theme.dark.palette[1]
              && c.grid[0][0].bg == Theme.dark.palette[2])
        check("SGR bright fg/bg from palette",
              c.grid[0][1].fg == Theme.dark.palette[9]
              && c.grid[0][1].bg == Theme.dark.palette[11])
        check("SGR 39/49 restore defaults",
              c.grid[0][2].fg == nil && c.grid[0][2].bg == nil)

        let x = term()
        feed(x, "\(esc)[38;5;196ma\(esc)[48;5;240mb\(esc)[38;2;10;20;30mc")
        check("SGR 256-colour fg", x.grid[0][0].fg == RGB(255, 0, 0))
        check("SGR 256-colour bg (grey ramp)", x.grid[0][1].bg == RGB(88, 88, 88))
        check("SGR truecolor fg", x.grid[0][2].fg == RGB(10, 20, 30))

        check("color256 cube/grey/palette",
              color256(196, palette: Theme.dark.palette) == RGB(255, 0, 0)
              && color256(232, palette: Theme.dark.palette) == RGB(8, 8, 8)
              && color256(15, palette: Theme.dark.palette) == Theme.dark.palette[15])

        let r = term()
        feed(r, "\(esc)[1;31ma\(esc)[0mb\(esc)[31mc\(esc)[md")
        check("SGR 0 and bare SGR reset",
              !r.grid[0][1].bold && r.grid[0][1].fg == nil
              && r.grid[0][3].fg == nil)
    }

    static func scrollRegion() {
        let t = term(cols: 6, rows: 5)
        feed(t, "A\r\nB\r\nC\r\nD\r\nE")
        feed(t, "\(esc)[2;4r") // region rows 2-4 (indices 1-3)
        check("DECSTBM homes cursor", t.cursorX == 0 && t.cursorY == 0)
        feed(t, "\(esc)[4;1H\n") // LF on region bottom scrolls region only
        check("region scroll leaves outside rows",
              rowText(t, 0) == "A" && rowText(t, 1) == "C"
              && rowText(t, 2) == "D" && rowText(t, 3) == ""
              && rowText(t, 4) == "E")
        check("region scroll does not feed scrollback", t.scrollback.isEmpty)
        feed(t, "\(esc)[2;1H\(esc)M") // RI on region top scrolls down
        check("region reverse index",
              rowText(t, 0) == "A" && rowText(t, 1) == ""
              && rowText(t, 2) == "C" && rowText(t, 3) == "D"
              && rowText(t, 4) == "E")
        // SU/SD scroll the region explicitly.
        feed(t, "\(esc)[S")
        check("SU scrolls region up",
              rowText(t, 1) == "C" && rowText(t, 3) == "")
        feed(t, "\(esc)[T")
        check("SD scrolls region down",
              rowText(t, 1) == "" && rowText(t, 2) == "C")
    }

    static func altScreen() {
        let t = term(cols: 10, rows: 3)
        feed(t, "hello")
        feed(t, "\(esc)[?1049h")
        check("alt screen starts blank", t.usingAlt && rowText(t, 0) == "")
        feed(t, "alt")
        feed(t, "\(esc)[?1049l")
        check("leaving alt restores grid and cursor",
              !t.usingAlt && rowText(t, 0) == "hello"
              && t.cursorX == 5 && t.cursorY == 0)

        // 47 switches without saving the cursor.
        feed(t, "\(esc)[?47hxyz\(esc)[?47l")
        check("47 alt round trip restores grid",
              !t.usingAlt && rowText(t, 0) == "hello")
    }

    static func oscSequences() {
        var title: String?
        let t = term()
        t.onTitle = { title = $0 }
        feed(t, "\(esc)]2;My Title\(bel)")
        check("OSC 2 title (BEL)", title == "My Title")
        feed(t, "\(esc)]0;Other\(esc)\\")
        check("OSC 0 title (ST)", title == "Other")

        var cwd: String?
        t.onCwd = { cwd = $0 }
        feed(t, "\(esc)]7;file://host/Users/x%20y\(bel)")
        check("OSC 7 cwd percent-decoded",
              cwd == "/Users/x y" && t.cwd == "/Users/x y")

        let link = term(cols: 10, rows: 2)
        feed(link, "\(esc)]8;;https://example.com\(bel)link\(esc)]8;;\(bel)x")
        check("OSC 8 link attached to cells",
              link.grid[0][0].link == "https://example.com"
              && link.grid[0][3].link == "https://example.com"
              && link.grid[0][4].link == nil)

        // OSC 133 prompt marks in absolute (line, col) coordinates.
        let marks = term(cols: 10, rows: 3)
        feed(marks, "ab\(esc)]133;A\(bel)cd\(esc)]133;B\(bel)\r\n")
        feed(marks, "\(esc)]133;C\(bel)out\(esc)]133;D\(bel)")
        check("OSC 133 prompt/input marks",
              marks.promptStart?.line == 0 && marks.promptStart?.col == 2
              && marks.inputStart?.line == 0 && marks.inputStart?.col == 4)
        check("OSC 133 output marks",
              marks.outputStart?.line == 1 && marks.outputStart?.col == 0
              && marks.outputEnd?.line == 1 && marks.outputEnd?.col == 3)
    }

    static func stringSequencesSkipped() {
        // DCS, APC, SOS, PM payloads never reach the grid.
        let t = term(cols: 10, rows: 2)
        feed(t, "\(esc)Pq$;|payload\(esc)\\ok")
        check("DCS skipped to ST", rowText(t, 0) == "ok")
        feed(t, "\(esc)_Gpayload\(bel)!")
        check("APC skipped to BEL", rowText(t, 0) == "ok!")
        feed(t, "\(esc)Xsos\(esc)\\\(esc)^pm\(bel)?")
        check("SOS/PM skipped", rowText(t, 0) == "ok!?")
    }

    static func repeatAndFloodCaps() {
        let t = term(cols: 10, rows: 2)
        feed(t, "a\(esc)[3b")
        check("REP repeats last printed char",
              rowText(t, 0) == "aaaa" && t.cursorX == 4)

        let fresh = term(cols: 10, rows: 2)
        feed(fresh, "\(esc)[5b")
        check("REP with nothing printed is a no-op", rowText(fresh, 0) == "")

        // REP count is capped at 10,000: a huge count fills the
        // grid and scrollback stays bounded instead of hanging.
        let flood = term(cols: 10, rows: 2)
        feed(flood, "x\(esc)[99999b")
        // 1 + 10,000 capped repeats = 10,001 chars: 1,000 full
        // lines of 10 plus one x on the last line.
        check("REP flood capped at 10000 repeats",
              rowText(flood, 0) == "xxxxxxxxxx"
              && rowText(flood, 1) == "x"
              && flood.scrollback.count <= 5500)

        // CSI parameter bytes are capped at 64; an over-long number
        // parses as the default instead of overflowing.
        let csi = term(cols: 10, rows: 2)
        feed(csi, "\(esc)[" + String(repeating: "9", count: 200) + "C")
        check("CSI parameter flood capped", csi.cursorX == 1)

        // OSC payload is capped at 4096 characters.
        var title: String?
        let osc = term()
        osc.onTitle = { title = $0 }
        feed(osc, "\(esc)]2;" + String(repeating: "a", count: 10000) + bel)
        check("OSC payload capped", (title?.count ?? 99999) <= 4096)
    }

    static func utf8Handling() {
        // A multibyte scalar split across feed() calls is held
        // until complete, then printed once.
        let t = term()
        let ka = Array("\u{1000}".utf8) // 3 bytes
        t.feed(Data(ka[0..<1]))
        check("split UTF-8 held, nothing printed", rowText(t, 0) == "")
        t.feed(Data(ka[1..<3]))
        check("split UTF-8 completed",
              t.grid[0][0].text == "\u{1000}" && t.cursorX == 1)

        let emoji = term()
        let bytes = Array("\u{1F600}".utf8) // 4 bytes, wide
        emoji.feed(Data(bytes[0..<2]))
        emoji.feed(Data(bytes[2..<4]))
        check("split wide UTF-8 completed with spacer",
              emoji.grid[0][0].text == "\u{1F600}"
              && emoji.grid[0][1].spacer && emoji.cursorX == 2)

        // Invalid bytes are skipped, following text still prints.
        let bad = term()
        bad.feed(Data([0xFF] + Array("a".utf8)))
        check("invalid UTF-8 byte skipped", rowText(bad, 0) == "a")
    }

    static func wideAndCombining() {
        let t = term(cols: 10, rows: 2)
        feed(t, "\u{4E2D}x") // CJK, width 2
        check("wide char takes cell + spacer",
              t.grid[0][0].text == "\u{4E2D}" && t.grid[0][1].spacer
              && t.grid[0][2].text == "x" && t.cursorX == 3)
        check("charWidth wide/narrow/combining",
              charWidth("\u{4E2D}") == 2 && charWidth("a") == 1
              && charWidth("\u{0301}") == 0)

        // Wide char in the last column: no spacer fits, next
        // character wraps.
        let edge = term(cols: 3, rows: 2)
        feed(edge, "ab\u{4E2D}z")
        check("wide char at last column wraps next char",
              edge.grid[0][2].text == "\u{4E2D}" && rowText(edge, 1) == "z")

        // Combining marks attach to the previous cell.
        let comb = term()
        feed(comb, "e\u{0301}x")
        check("combining mark attaches to previous cell",
              comb.grid[0][0].text == "e\u{0301}"
              && comb.grid[0][1].text == "x" && comb.cursorX == 2)

        // A Burmese syllable cluster (base + medial) lives in one
        // cell so it shapes together.
        let my = term()
        feed(my, "\u{1000}\u{103B}\u{1001}") // ka + medial ya, kha
        check("Myanmar cluster in one cell",
              my.grid[0][0].text == "\u{1000}\u{103B}"
              && my.grid[0][1].text == "\u{1001}" && my.cursorX == 2)
        check("isMyanmar ranges",
              isMyanmar("\u{1000}") && isMyanmar("\u{A9E0}")
              && !isMyanmar("a"))
    }

    static func modesAndReplies() {
        let t = term()
        feed(t, "\(esc)[?25l")
        check("cursor hide", !t.cursorVisible)
        feed(t, "\(esc)[?25h\(esc)[?2004h\(esc)[?1h")
        check("cursor show, bracketed paste, app cursor keys",
              t.cursorVisible && t.bracketedPaste && t.appCursorKeys)
        feed(t, "\(esc)[?1000h\(esc)[?1006h")
        check("mouse modes", t.mouseMode == 1000 && t.sgrMouse)
        feed(t, "\(esc)[?1000l\(esc)[?2004l")
        check("mode resets", t.mouseMode == 0 && !t.bracketedPaste)

        // Autowrap off: printing past the last column overwrites it.
        let wrap = term(cols: 3, rows: 2)
        feed(wrap, "\(esc)[?7labcd")
        check("autowrap off overwrites last column", rowText(wrap, 0) == "abd")

        // Save/restore cursor includes attributes (ESC 7/8 and CSI s/u).
        let save = term()
        feed(save, "\(esc)[31ma\(esc)7\(esc)[0m\(esc)[3;5H\(esc)8b")
        check("save/restore cursor + attrs",
              save.grid[0][1].text == "b"
              && save.grid[0][1].fg == Theme.dark.palette[1]
              && save.cursorX == 2 && save.cursorY == 0)

        var replies: [String] = []
        let reply = term()
        reply.onReply = { replies.append(String(bytes: $0, encoding: .utf8) ?? "?") }
        feed(reply, "\(esc)[c\(esc)[>c\(esc)[2;3H\(esc)[6n\(esc)[5n")
        check("DA/DSR replies",
              replies == ["\(esc)[?62;c", "\(esc)[>0;0;0c",
                          "\(esc)[2;3R", "\(esc)[0n"])
    }

    static func resizeAndReset() {
        let t = term(cols: 10, rows: 3)
        feed(t, "abcdefghij\r\nklm")
        t.resize(cols: 5, rows: 3)
        check("resize narrower truncates lines",
              rowText(t, 0) == "abcde" && t.cols == 5)
        t.resize(cols: 8, rows: 3)
        check("resize wider pads lines",
              t.grid[0].count == 8 && rowText(t, 0) == "abcde")

        // Shrinking rows with the cursor at the bottom pushes the
        // top line into scrollback instead of losing it.
        let shrink = term(cols: 6, rows: 3)
        feed(shrink, "a\r\nb\r\nc")
        shrink.resize(cols: 6, rows: 2)
        check("row shrink pushes top line to scrollback",
              shrink.scrollback.count == 1
              && rowText(shrink, 0) == "b" && rowText(shrink, 1) == "c"
              && shrink.cursorY == 1)

        let reset = term()
        feed(reset, "\(esc)[1;31mhello\(esc)[?1049h\(esc)c")
        check("RIS full reset",
              rowText(reset, 0) == "" && !reset.usingAlt
              && reset.cursorX == 0 && reset.cursorY == 0)
        feed(reset, "x")
        check("RIS clears attributes", !reset.grid[0][0].bold
              && reset.grid[0][0].fg == nil)
    }
}
