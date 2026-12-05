import Foundation
import Testing
@testable import LampBibleMacSupport

struct MarkdownEditingTests {
    @Test func wrappingASelectionKeepsItSelected() {
        let result = MarkdownEditor.toggleWrap(
            "**",
            in: "In the beginning",
            selection: NSRange(location: 7, length: 9)
        )

        #expect(result.text == "In the **beginning**")
        #expect(result.selection == NSRange(location: 7, length: 13))
    }

    @Test func wrappingTwiceUndoesItself() {
        let once = MarkdownEditor.toggleWrap(
            "**",
            in: "In the beginning",
            selection: NSRange(location: 7, length: 9)
        )
        let twice = MarkdownEditor.toggleWrap("**", in: once.text, selection: once.selection)

        #expect(twice.text == "In the beginning")
        #expect(twice.selection == NSRange(location: 7, length: 9))
    }

    @Test func unwrappingWorksFromInsideTheMarkers() {
        // Caret placed around the word itself, with the markers just outside it.
        let result = MarkdownEditor.toggleWrap(
            "**",
            in: "In the **beginning**",
            selection: NSRange(location: 9, length: 9)
        )

        #expect(result.text == "In the beginning")
        #expect(result.selection == NSRange(location: 7, length: 9))
    }

    @Test func wrappingAnEmptySelectionLeavesTheCaretBetweenTheMarkers() {
        let result = MarkdownEditor.toggleWrap(
            "_",
            in: "Write here",
            selection: NSRange(location: 6, length: 0)
        )

        #expect(result.text == "Write __here")
        #expect(result.selection == NSRange(location: 7, length: 0))
    }

    /// Underline's marks differ at each end, `<u>` and `</u>`, and still
    /// undo themselves on a second press, from the selection or around it.
    @Test func wrappingInTwoDifferentMarksUndoesItself() {
        let once = MarkdownEditor.toggleWrap(
            opening: "<u>", closing: "</u>",
            in: "In the beginning",
            selection: NSRange(location: 7, length: 9)
        )
        #expect(once.text == "In the <u>beginning</u>")
        #expect(once.selection == NSRange(location: 7, length: 16))
        let twice = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: once.text, selection: once.selection)
        #expect(twice.text == "In the beginning")
        #expect(twice.selection == NSRange(location: 7, length: 9))
        let inside = MarkdownEditor.toggleWrap(
            opening: "<u>", closing: "</u>",
            in: "In the <u>beginning</u>",
            selection: NSRange(location: 10, length: 9)
        )
        #expect(inside.text == "In the beginning")
        let empty = MarkdownEditor.toggleWrap(
            opening: "<u>", closing: "</u>", in: "Write here", selection: NSRange(location: 6, length: 0)
        )
        #expect(empty.text == "Write <u></u>here")
        #expect(empty.selection == NSRange(location: 9, length: 0))
    }

    /// A space selected at an edge stays outside: `~~two ~~` is not a
    /// strikethrough, and is shown as its tildes.
    @Test func spacesAtTheEdgesStayOutsideTheMarks() {
        let result = MarkdownEditor.toggleWrap("~~", in: "One two three", selection: NSRange(location: 3, length: 5))
        #expect(result.text == "One ~~two~~ three")
        #expect(result.selection == NSRange(location: 4, length: 7))
    }

    /// Marks can't reach across a paragraph, so each line is wrapped on
    /// its own, after its list or heading marker, and a second press takes
    /// them all off.
    @Test func aSelectionAcrossLinesWrapsEachLine() {
        let text = "One two\n\n- three\n## four\n"
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let once = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: text, selection: whole)
        #expect(once.text == "<u>One two</u>\n\n- <u>three</u>\n## <u>four</u>\n")
        #expect(once.selection == NSRange(location: 0, length: (once.text as NSString).length - 1))
        let twice = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: once.text, selection: once.selection)
        #expect(twice.text == text)
        // Begun partway through a line, it is wrapped from there.
        let partway = MarkdownEditor.toggleWrap("**", in: "- one two\n- three", selection: NSRange(location: 6, length: 11))
        #expect(partway.text == "- one **two**\n- **three**")
    }

    /// After ⌘U the underlined word is selected with its tags; ⇧⌘X then
    /// strikes inside them, as the visual editor writes it and reads it
    /// (`~~<u>word</u>~~s` it reads as no strikethrough), and takes the
    /// strike off again from there.
    @Test func aMarkPutOnAnUnderlinedSelectionGoesInsideItsTags() {
        let text = "One words."
        let underlined = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: text, selection: NSRange(location: 4, length: 4))
        #expect(underlined.text == "One <u>word</u>s.")
        let struck = MarkdownEditor.toggleWrap("~~", in: underlined.text, selection: underlined.selection)
        #expect(struck.text == "One <u>~~word~~</u>s.")
        #expect(struck.selection == NSRange(location: 4, length: 15))
        let unstruck = MarkdownEditor.toggleWrap("~~", in: struck.text, selection: struck.selection)
        #expect(unstruck.text == "One <u>word</u>s.")
        // Underline itself still comes off around the strike.
        let plain = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: struck.text, selection: struck.selection)
        #expect(plain.text == "One ~~word~~s.")
        // On each line of a selection across lines too.
        let lines = "<u>one</u>\n<u>two</u>"
        let both = MarkdownEditor.toggleWrap("**", in: lines, selection: NSRange(location: 0, length: (lines as NSString).length))
        #expect(both.text == "<u>**one**</u>\n<u>**two**</u>")
    }

    /// A heading's marker stays before the marks when the whole line is
    /// selected, and a table's rows are left alone: marks around the bars
    /// break the table. A cell's words are still marked.
    @Test func aHeadingsMarkerAndATablesRowsAreSkipped() {
        let heading = MarkdownEditor.toggleWrap("**", in: "## Title", selection: NSRange(location: 0, length: 8))
        #expect(heading.text == "## **Title**")
        #expect(heading.selection == NSRange(location: 3, length: 9))
        let table = "Before\n| a | b |\n|---|---|\n| c | d |\nAfter"
        let all = MarkdownEditor.toggleWrap("~~", in: table, selection: NSRange(location: 0, length: (table as NSString).length))
        #expect(all.text == "~~Before~~\n| a | b |\n|---|---|\n| c | d |\n~~After~~")
        let row = MarkdownEditor.toggleWrap("~~", in: table, selection: NSRange(location: 7, length: 9))
        #expect(row.text == table)
        let cell = MarkdownEditor.toggleWrap("~~", in: table, selection: NSRange(location: 9, length: 1))
        #expect(cell.text == "Before\n| ~~a~~ | b |\n|---|---|\n| c | d |\nAfter")
    }

    /// A selection over two marked spans is marked as one, each span's own
    /// marks taken out, so neither pairs with the other's; a second press
    /// takes the one pair off.
    @Test func aSelectionOverTwoSpansTouchesOnlyTheirOwnMarks() {
        let bold = "**a** and **b**"
        let once = MarkdownEditor.toggleWrap("**", in: bold, selection: NSRange(location: 0, length: 15))
        #expect(once.text == "**a and b**")
        let twice = MarkdownEditor.toggleWrap("**", in: once.text, selection: once.selection)
        #expect(twice.text == "a and b")
        let under = "<u>a</u> and <u>b</u>"
        let joined = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: under, selection: NSRange(location: 0, length: 21))
        #expect(joined.text == "<u>a and b</u>")
        let inner = MarkdownEditor.toggleWrap("~~", in: "x ~~a~~ y", selection: NSRange(location: 0, length: 9))
        #expect(inner.text == "~~x a y~~")
        // Only marks of exactly the mark's length: `**` in a bold isn't
        // italic's, and `_` inside a word is no mark.
        let slant = MarkdownEditor.toggleWrap("_", in: "a snake_case_name", selection: NSRange(location: 0, length: 17))
        #expect(slant.text == "_a snake_case_name_")
        let strongly = MarkdownEditor.toggleWrap("_", in: "__a__ and __b__", selection: NSRange(location: 0, length: 15))
        #expect(strongly.text == "___a__ and __b___")
    }

    /// Marks in a code span, or escaped, are the writer's text: a selection
    /// over them is marked around them, and none of them is taken out.
    @Test func marksInCodeOrEscapedAreText() {
        let code = "Show `<u>sample</u>` here"
        let under = MarkdownEditor.toggleWrap(opening: "<u>", closing: "</u>", in: code, selection: NSRange(location: 0, length: 25))
        #expect(under.text == "<u>Show `<u>sample</u>` here</u>")
        let escaped = #"a \~~b\~~ c"#
        let struck = MarkdownEditor.toggleWrap("~~", in: escaped, selection: NSRange(location: 0, length: (escaped as NSString).length))
        #expect(struck.text == #"~~a \~~b\~~ c~~"#)
        let fenced = "x ``a `**` b`` y **z**"
        let bold = MarkdownEditor.toggleWrap("**", in: fenced, selection: NSRange(location: 0, length: (fenced as NSString).length))
        #expect(bold.text == "**x ``a `**` b`` y z**")
    }

    /// Many lines are wrapped, and unwrapped, each as one line is.
    @Test func manyLinesAreEachWrapped() {
        let lines = (1...2_000).map { "- line \($0)" }.joined(separator: "\n")
        let whole = NSRange(location: 0, length: (lines as NSString).length)
        let once = MarkdownEditor.toggleWrap("~~", in: lines, selection: whole)
        #expect(once.text == (1...2_000).map { "- ~~line \($0)~~" }.joined(separator: "\n"))
        #expect(once.selection == NSRange(location: 0, length: (once.text as NSString).length))
        let twice = MarkdownEditor.toggleWrap("~~", in: once.text, selection: once.selection)
        #expect(twice.text == lines)
    }

    @Test func prefixingAppliesToEveryLineTheSelectionTouches() {
        let text = "First line\nSecond line\nThird line"
        // Selection starts inside line one and ends inside line two.
        let result = MarkdownEditor.togglePrefix(
            "> ",
            in: text,
            selection: NSRange(location: 3, length: 12)
        )

        #expect(result.text == "> First line\n> Second line\nThird line")
    }

    @Test func prefixingTwiceRemovesIt() {
        let text = "First line\nSecond line"
        let once = MarkdownEditor.togglePrefix("- ", in: text, selection: NSRange(location: 0, length: 22))
        let twice = MarkdownEditor.togglePrefix("- ", in: once.text, selection: once.selection)

        #expect(once.text == "- First line\n- Second line")
        #expect(twice.text == text)
    }

    @Test func prefixingSkipsBlankLinesAndStillTogglesOff() {
        let text = "One\n\nTwo"
        let once = MarkdownEditor.togglePrefix("## ", in: text, selection: NSRange(location: 0, length: 8))

        // The blank line stays blank rather than becoming a stray empty heading.
        #expect(once.text == "## One\n\n## Two")

        let twice = MarkdownEditor.togglePrefix("## ", in: once.text, selection: once.selection)
        #expect(twice.text == text)
    }

    @Test func insertingOnItsOwnLineAddsOnlyTheBreaksItNeeds() {
        let midParagraph = MarkdownEditor.insert(
            "![photo](lamp-media://x/y.png)",
            in: "Before after",
            selection: NSRange(location: 6, length: 0),
            onOwnLine: true
        )
        #expect(midParagraph.text == "Before\n![photo](lamp-media://x/y.png)\n after")

        // Already at the start of a line: no leading break is added.
        let atLineStart = MarkdownEditor.insert(
            "![photo](x)",
            in: "Before\nafter",
            selection: NSRange(location: 7, length: 0),
            onOwnLine: true
        )
        #expect(atLineStart.text == "Before\n![photo](x)\nafter")
    }

    @Test func insertingReplacesTheSelectionAndLeavesTheCaretAfterIt() {
        let result = MarkdownEditor.insert(
            "[John 3:16](lampbible://read?reference=43003016)",
            in: "See here for more",
            selection: NSRange(location: 4, length: 4),
            onOwnLine: false
        )

        #expect(result.text == "See [John 3:16](lampbible://read?reference=43003016) for more")
        // Caret lands just past the inserted link, before " for more".
        #expect(result.selection == NSRange(location: 52, length: 0))
    }

    @Test func commandsOnAnOutOfRangeSelectionChangeNothing() {
        let text = "Short"
        let selection = NSRange(location: 40, length: 5)

        #expect(MarkdownEditor.toggleWrap("**", in: text, selection: selection).text == text)
        #expect(MarkdownEditor.togglePrefix("- ", in: text, selection: selection).text == text)
        #expect(MarkdownEditor.insert("x", in: text, selection: selection).text == text)
    }
}
