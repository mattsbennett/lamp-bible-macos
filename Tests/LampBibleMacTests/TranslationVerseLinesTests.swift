import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A translation verse's poetry lines as the reader draws them in one text
/// view (`ReaderVerseLayout`): each later line a paragraph, its joining space
/// drawn as a line break, unit for unit, set in by a paragraph style of its
/// own; the verse's notes where core places them.
///
/// These build the verse's text as `TranslationReaderView.verseBodyText`
/// and `verseLines` build it — the layout drawn into the styled words, the
/// numerals put in, the words tagged, the number before them, the
/// paragraphs settled — and lay it out with TextKit 1, as the reader's text
/// view does. The SwiftUI rows around the text are not run.
@MainActor
struct TranslationVerseLinesTests {
    private static let fontSize: CGFloat = 17
    private static let font = NSFont.systemFont(ofSize: fontSize)
    private static let base: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        return style
    }()
    private static let reference = 19_002_001

    /// Psalm 2:1 in two lines, the second at indent 2.
    private static let psalm = "Why do the nations rage and the peoples plot in vain?"
    private static let secondLine = "Why do the nations rage ".unicodeScalars.count
    private static let psalmLines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: secondLine, indent: 2)]

    private func verse(_ text: String, lines: [LampVerseLine]?, indent: Int = 1, stanzaBreak: Bool = false) -> LampVerse {
        LampVerse(
            id: Self.reference, number: 1, text: text, beginsParagraph: false,
            poetry: LampVersePoetry(indent: indent, stanzaBreak: stanzaBreak, lines: lines)
        )
    }

    private func apparatus(notesAt offsets: [Int]) -> LampVerseApparatus {
        LampVerseApparatus(
            translationID: "TEST", reference: Self.reference,
            footnotes: offsets.indices.map { LampVerseFootnote(id: "n\($0)", content: "Note \($0)") },
            footnoteReferences: offsets.enumerated().map { LampVerseFootnoteReference(footnoteID: "n\($0.offset)", offset: $0.element) },
            crossReferences: []
        )
    }

    /// The verse's words as the reader draws them, with or without its
    /// number before them.
    private func drawn(
        _ verse: LampVerse, notesAt offsets: [Int] = [], numbered: Bool = true, prefix: String = "", ground: NSRange? = nil
    ) -> NSMutableAttributedString {
        let body = NSMutableAttributedString(string: verse.text, attributes: [
            .font: Self.font, .paragraphStyle: Self.base,
        ])
        if let ground { body.addAttribute(.backgroundColor, value: NSColor.yellow, range: ground) }
        let layout = ReaderVerseLayout(verse: verse, apparatus: offsets.isEmpty ? nil : apparatus(notesAt: offsets))
        layout.draw(into: body, base: Self.base)
        LampReaderFootnoteMarks.insert(layout.footnoteInsertions(), into: body) { insertion, followed in
            LampReaderFootnoteMarks.label(String(insertion.index + 1), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                .paragraphStyle: Self.base, ReaderTextMarks.apparatus: true,
                .link: URL(string: "lamp-bible-footnote://\(Self.reference)/\(insertion.index)")!,
            ], gap: followed ? 4 : nil)
        }
        let whole = NSRange(location: 0, length: body.length)
        body.addAttribute(ReaderTextMarks.verse, value: NSNumber(value: Self.reference), range: whole)
        body.addAttribute(ReaderHighlightMarks.offset, value: NSNumber(value: 0), range: whole)
        let result = NSMutableAttributedString(string: prefix, attributes: [.font: Self.font, .paragraphStyle: Self.base])
        if numbered {
            result.append(NSAttributedString(string: "1", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .paragraphStyle: Self.base,
                ReaderTextMarks.apparatus: true, ReaderTextMarks.verse: NSNumber(value: Self.reference),
            ]))
            result.append(NSAttributedString(string: " ", attributes: [
                .font: Self.font, .paragraphStyle: Self.base, ReaderTextMarks.verse: NSNumber(value: Self.reference),
            ]))
        }
        result.append(body)
        ReaderVerseLayout.settleParagraphs(in: result)
        return result
    }

    /// Where each character is drawn, by TextKit 1 at `width`.
    private func layout(_ text: NSAttributedString, width: CGFloat = 2_000)
        -> (x: (Int) -> CGFloat, line: (Int) -> CGRect) {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: 100_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return (
            { character in
                withExtendedLifetime(storage) {
                    let glyph = manager.glyphIndexForCharacter(at: character)
                    return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX
                        + manager.location(forGlyphAt: glyph).x
                }
            },
            { character in
                withExtendedLifetime(storage) {
                    manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: character), effectiveRange: nil)
                }
            }
        )
    }

    private func location(of needle: String, in text: NSAttributedString) -> Int {
        (text.string as NSString).range(of: needle, options: .literal).location
    }

    // MARK: The drawn text

    /// The verse as drawn differs from its text only where a line breaks:
    /// one unit for one, so every count into it holds.
    @Test func theDrawnVerseDiffersFromItsTextOnlyAtBreaks() throws {
        let verse = verse(Self.psalm, lines: Self.psalmLines)
        let text = drawn(verse, numbered: false)
        #expect(text.length == (Self.psalm as NSString).length)
        let stored = Array(Self.psalm.utf16)
        let shown = Array(text.string.utf16)
        let differing = stored.indices.filter { stored[$0] != shown[$0] }
        #expect(differing == [Self.secondLine - 1])
        #expect(shown[Self.secondLine - 1] == 0x0A)
        #expect(text.attribute(ReaderTextMarks.lineBreak, at: Self.secondLine - 1, effectiveRange: nil) as? Bool == true)
        #expect(Self.psalm.count == text.string.count, "as many Characters")
    }

    /// A line with no space before it carries on the line before: there is
    /// no character to draw as the break.
    @Test func aLineWithNoSpaceBeforeItCarriesOn() {
        let text = "Selah—Why do the nations rage"
        let at = "Selah—".unicodeScalars.count
        let layout = ReaderVerseLayout(
            offsets: LampVerseOffsets(text),
            poetry: LampVersePoetry(indent: 1, lines: [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: at, indent: 2)])
        )
        #expect(layout.lines.isEmpty)
        #expect(layout.beginsLine && layout.indent == 1)
    }

    /// A joining unit that is "\n" already is left, as is "\r\n"; so is a
    /// space after "\r", which drawn as "\n" would join it into one
    /// Character "\r\n" and change every count after it.
    @Test func aBreakAlreadyThereIsLeftAsItIs() {
        for joint in ["\n", "\r\n", "\r "] {
            let text = "Why do the nations rage" + joint + "and the peoples plot"
            let at = ("Why do the nations rage" + joint).unicodeScalars.count
            let layout = ReaderVerseLayout(
                offsets: LampVerseOffsets(text),
                poetry: LampVersePoetry(indent: 1, lines: [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: at, indent: 2)])
            )
            #expect(layout.lines.map(\.replacesJoiningSpace) == [false], "\(joint.debugDescription)")
            let body = NSMutableAttributedString(string: text)
            layout.draw(into: body, base: Self.base)
            #expect(body.string == text)
            #expect(body.string.count == text.count)
        }
    }

    /// A pointed Hebrew verse in two lines: the break on the space between
    /// them, every Character kept, the note after its word.
    @Test func aPointedHebrewVerseInLines() throws {
        let first = "בְּרֵאשִׁית בָּרָא"
        let second = "אֱלֹהִים אֵת הַשָּׁמַיִם"
        let text = first + " " + second
        let lines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: (first + " ").unicodeScalars.count, indent: 2)]
        let verse = verse(text, lines: lines)
        let note = first.unicodeScalars.count
        let drawn = drawn(verse, notesAt: [note], numbered: false)
        #expect(drawn.string == first + "1\n" + second)
        #expect(drawn.string.count == text.count + 1)
        let layout = ReaderVerseLayout(verse: verse, apparatus: apparatus(notesAt: [note]))
        #expect(layout.lines.map(\.start) == [(first + " ").utf16.count])
        #expect(layout.footnotes == [ReaderVerseLayout.Marker(location: first.utf16.count, index: 0)])
    }

    // MARK: What the reader reads back

    /// A highlight made across a break, and a click on either side of it,
    /// count the same Characters as in the verse drawn in one line.
    @Test func highlightsAndPositionsAcrossABreakAreTheUnbrokenVerses() throws {
        let broken = drawn(verse(Self.psalm, lines: Self.psalmLines), notesAt: [3])
        let whole = drawn(verse(Self.psalm, lines: nil, indent: 0), notesAt: [3])
        #expect(broken.string != whole.string)
        #expect(broken.length == whole.length)
        // Drawn the same but for the break, so one range selects the same
        // words in both.
        for range in [NSRange(location: 2, length: broken.length - 2), NSRange(location: 2 + Self.secondLine - 6, length: 12)] {
            #expect(ReaderHighlightMarks.spans(in: broken, range: range) == ReaderHighlightMarks.spans(in: whole, range: range))
        }
        #expect(ReaderHighlightMarks.spans(in: broken, range: NSRange(location: 2, length: broken.length - 2)).first?.end
            == Self.psalm.count)
        for index in 0..<broken.length {
            #expect(ReaderHighlightMarks.position(in: broken, at: index)?.offset
                == ReaderHighlightMarks.position(in: whole, at: index)?.offset, "at \(index)")
        }
        let atBreak = location(of: "\n", in: broken)
        #expect(ReaderHighlightMarks.position(in: broken, at: atBreak)?.offset == Self.secondLine - 1, "the break is the space")
        let span = ReaderHighlightMarks.Span(reference: Self.reference, start: Self.secondLine - 3, end: Self.secondLine + 3)
        #expect(ReaderHighlightMarks.drawnRange(of: span, in: broken) == ReaderHighlightMarks.drawnRange(of: span, in: whole))
    }

    /// A selection across a break quotes the stored words, its break read as
    /// the space it was stored as.
    @Test func aPassageAcrossABreakIsTheStoredWords() {
        let text = drawn(verse(Self.psalm, lines: Self.psalmLines), notesAt: [Self.secondLine])
        let passage = ReaderTextMarks.passage(in: text, range: NSRange(location: 0, length: text.length))
        #expect(passage?.text == Self.psalm)
        #expect(passage?.firstReference == Self.reference)
    }

    /// A highlight's ground stops at the break: the newline carries none,
    /// so TextKit does not paint it out to the line's end.
    @Test func aHighlightsGroundSkipsTheBreak() {
        let ground = NSRange(location: 4, length: 30)
        let text = drawn(verse(Self.psalm, lines: Self.psalmLines), numbered: false, ground: ground)
        let atBreak = location(of: "\n", in: text)
        #expect(text.attribute(.backgroundColor, at: atBreak - 1, effectiveRange: nil) != nil)
        #expect(text.attribute(.backgroundColor, at: atBreak, effectiveRange: nil) == nil)
        #expect(text.attribute(.backgroundColor, at: atBreak + 1, effectiveRange: nil) != nil)
    }

    // MARK: How it is set

    /// Each line set in by its indent, its number with it; a line too long
    /// wraps a step further in.
    @Test func eachLineIsSetInByItsIndentAndWrapsAStepFurther() {
        let text = drawn(verse(Self.psalm, lines: Self.psalmLines))
        let geometry = layout(text)
        let step = ReaderVerseLayout.indentStep
        #expect(abs(geometry.x(0) - step) < 0.5, "the number, on the first line, at indent 1")
        let second = location(of: "and", in: text)
        #expect(abs(geometry.x(second) - 2 * step) < 0.5, "the second line at indent 2")

        // Narrow: the second line wraps, its rest at indent 3.
        let narrow = layout(text, width: 200)
        let lastWord = location(of: "vain", in: text)
        #expect(narrow.line(lastWord).minY > narrow.line(second).minY, "wrapped")
        let wrappedStart = (second..<text.length).first { narrow.line($0).minY > narrow.line(second).minY }!
        #expect(abs(narrow.x(wrappedStart) - 3 * step) < 0.5, "a step further in")
    }

    /// A verse of poetry without lines is one line at its indent, and wraps
    /// a step further, as its lines would: before, it wrapped flush.
    @Test func aWholeVerseOfPoetryWrapsAStepFurther() {
        let text = drawn(verse(Self.psalm, lines: nil, indent: 1))
        let narrow = layout(text, width: 200)
        let step = ReaderVerseLayout.indentStep
        #expect(abs(narrow.x(0) - step) < 0.5)
        let wrappedStart = (0..<text.length).first { narrow.line($0).minY > narrow.line(0).minY }!
        #expect(abs(narrow.x(wrappedStart) - 2 * step) < 0.5)
    }

    /// Indent is drawn no deeper than four steps, its wrap no further.
    @Test func indentIsCappedAtFourSteps() {
        let style = ReaderVerseLayout.paragraphStyle(indent: 9, stanzaBreak: false, base: Self.base)
        #expect(style.firstLineHeadIndent == 4 * ReaderVerseLayout.indentStep)
        #expect(style.headIndent == 4 * ReaderVerseLayout.indentStep)
        let flush = ReaderVerseLayout.paragraphStyle(indent: 0, stanzaBreak: false, base: Self.base)
        #expect(flush.firstLineHeadIndent == 0 && flush.headIndent == 0)
        #expect(flush.lineSpacing == Self.base.lineSpacing, "the body's line spacing kept")
    }

    /// A stanza starting inside the verse leaves room above its line.
    @Test func aStanzaInsideTheVerseLeavesRoomAboveIt() {
        let stanza = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: Self.secondLine, indent: 1, stanzaBreak: true)]
        let plain = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: Self.secondLine, indent: 1)]
        let withGap = layout(drawn(verse(Self.psalm, lines: stanza)))
        let without = layout(drawn(verse(Self.psalm, lines: plain)))
        let second = 2 + Self.secondLine
        // TextKit 1 sets the space before a paragraph inside its first line
        // fragment, so the line's foot moves down by it.
        let gap = withGap.line(second).maxY - without.line(second).maxY
        #expect(abs(gap - ReaderVerseLayout.stanzaGap) < 0.5, "gap \(gap)")
    }

    /// Under a stacked companion's name, the name and the number go with the
    /// verse's first line, set in as it is.
    @Test func aCompanionsNameIsSetWithTheFirstLine() {
        let text = drawn(verse(Self.psalm, lines: Self.psalmLines), prefix: "BSB  ")
        let geometry = layout(text)
        #expect(abs(geometry.x(0) - ReaderVerseLayout.indentStep) < 0.5)
        #expect(abs(geometry.x(location(of: "and", in: text)) - 2 * ReaderVerseLayout.indentStep) < 0.5)
    }

    /// Prose is drawn as it always was: a paragraph with no line's style is
    /// left untouched, so a run of prose verses is the same text as before.
    @Test func proseIsLeftAsItWas() {
        let paragraph = NSMutableAttributedString()
        for number in 1...3 {
            paragraph.append(drawn(LampVerse(
                id: Self.reference + number, number: number, text: "And there was a man", beginsParagraph: false
            )))
            paragraph.append(NSAttributedString(string: " ", attributes: [.font: Self.font, .paragraphStyle: Self.base]))
        }
        let before = NSAttributedString(attributedString: paragraph)
        ReaderVerseLayout.settleParagraphs(in: paragraph)
        #expect(paragraph.isEqual(to: before))
        #expect(!paragraph.string.contains("\n"))
        var styled = false
        paragraph.enumerateAttribute(ReaderTextMarks.lineStyle, in: NSRange(location: 0, length: paragraph.length)) { value, _, _ in
            if value != nil { styled = true }
        }
        #expect(!styled)
    }

    // MARK: The guess

    /// A quotation the reader guesses is poetry is drawn through the same
    /// lines: the words before it flush, the quotation at the verse's
    /// indent, the words after it flush, in one text view.
    @Test func aGuessedQuotationIsDrawnAsLines() {
        let text = "And David said, \u{201C}The LORD is my rock and my fortress,\u{201D} and he sang."
        let verse = verse(text, lines: nil, indent: 1)
        let guessed = ReaderVerseLayout(verse: verse, apparatus: nil)
        #expect(guessed.beginsLine && guessed.indent == 0)
        let quote = ("And David said, " as NSString).length
        let after = (("And David said, \u{201C}The LORD is my rock and my fortress,\u{201D} ") as NSString).length
        #expect(guessed.lines == [
            ReaderVerseLayout.Line(start: quote, replacesJoiningSpace: true, indent: 1, stanzaBreak: false),
            ReaderVerseLayout.Line(start: after, replacesJoiningSpace: true, indent: 0, stanzaBreak: false),
        ])
        let drawn = drawn(verse)
        #expect(drawn.string == "1 And David said,\n\u{201C}The LORD is my rock and my fortress,\u{201D}\nand he sang.")
        let geometry = layout(drawn)
        #expect(geometry.x(0) < 0.5, "the words before it flush")
        #expect(abs(geometry.x(location(of: "\u{201C}", in: drawn)) - ReaderVerseLayout.indentStep) < 0.5)
        #expect(geometry.x(location(of: "and he", in: drawn)) < 0.5, "the words after it flush")
    }

    /// Where the verse has lines, they win over the guess.
    @Test func linesWinOverTheGuess() {
        let text = "And David said, \u{201C}The LORD is my rock.\u{201D}"
        let lines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: "And David ".unicodeScalars.count, indent: 2)]
        let layout = ReaderVerseLayout(verse: verse(text, lines: lines), apparatus: nil)
        #expect(layout.lines.map(\.start) == ["And David ".utf16.count])
        #expect(layout.indent == 1)
    }
}
