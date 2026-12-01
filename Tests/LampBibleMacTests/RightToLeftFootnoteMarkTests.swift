import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport
@testable import LampBibleMac

/// Notes at one place in a right-to-left verse (the bundled TAHOT, 1 Samuel
/// 9:1) laid out as one left-to-right run of digits, so 2 stood right of 1
/// and was read first (record 0098's second edge). Two numerals at one place
/// are now set apart by a FIGURE SPACE (U+2007): whitespace to the bidi
/// algorithm, so each numeral is a number of its own, ordered by the words
/// before it, and no line break. TextKit lays out the order; the reader
/// adds no direction marks and decides no direction.
@MainActor
struct RightToLeftFootnoteMarkTests {
    private static let figureSpace = "\u{2007}"
    private let gap = Self.figureSpace
    private let link = NSAttributedString.Key.link
    /// The numeral's size, and the gap two at one place stand apart by.
    private static let size: CGFloat = 12
    private static let gapWidth = size * 0.35

    // וַיְהִי אִישׁ, pointed, as TAHOT gives 1 Samuel 9:1's first words.
    private let hebrew = "\u{05D5}\u{05B7}\u{05D9}\u{05B0}\u{05D4}\u{05B4}\u{05D9} \u{05D0}\u{05B4}\u{05D9}\u{05E9}\u{05C1}"

    private func url(_ index: Int, verse: Int = 9_009_001) -> URL {
        URL(string: "lamp-bible-footnote://\(verse)/\(index)")!
    }

    /// A numeral's attributes, as the reader gives them: its own link, or,
    /// one of several at its place, the first one's link and its own named.
    private func attributes(_ index: Int, verse: Int, lead: Int? = nil) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: Self.size, weight: .bold),
            .baselineOffset: 6,
            link: url(lead ?? index, verse: verse),
            ReaderTextMarks.apparatus: true,
        ]
        if lead != nil { attributes[ReaderTextMarks.noteLink] = url(index, verse: verse) }
        return attributes
    }

    /// The reader's numeral for one insertion: set apart from another at its
    /// place after it.
    private func numeral(
        _ insertion: LampReaderFootnoteMarks.Insertion, followed: Bool, verse: Int, lead: Int?
    ) -> NSAttributedString {
        LampReaderFootnoteMarks.label(
            String(insertion.index + 1), attributes: attributes(insertion.index, verse: verse, lead: lead),
            gap: followed ? Self.gapWidth : nil
        )
    }

    /// The verse with its notes marked as the reader marks them.
    private func marked(_ verse: String, at offsets: [Int], reference: Int = 9_009_001) -> NSMutableAttributedString {
        let words = LampVerseOffsets(verse)
        let insertions = placed(words, markedAt: offsets)
        let leads = LampReaderFootnoteMarks.groupLeads(insertions)
        let text = NSMutableAttributedString(string: verse, attributes: [.font: NSFont.systemFont(ofSize: 20)])
        LampReaderFootnoteMarks.insert(insertions, into: text) { insertion, followed in
            numeral(insertion, followed: followed, verse: reference, lead: leads[insertion.index])
        }
        return text
    }

    /// Where the reader puts a verse's note markers (`ReaderVerseLayout`).
    private func placed(_ verse: LampVerseOffsets, markedAt offsets: [Int]) -> [LampReaderFootnoteMarks.Insertion] {
        ReaderVerseLayout(offsets: verse, poetry: nil, footnoteOffsets: offsets).footnoteInsertions()
    }

    /// A verse's words as the reader draws them: its notes marked, each
    /// character carrying the verse and where its words begin.
    private func body(_ verse: String, reference: Int = 9_009_001, notesAt offsets: [Int]) -> NSAttributedString {
        let body = marked(verse, at: offsets, reference: reference)
        let whole = NSRange(location: 0, length: body.length)
        body.addAttribute(ReaderTextMarks.verse, value: NSNumber(value: reference), range: whole)
        body.addAttribute(ReaderHighlightMarks.offset, value: NSNumber(value: 0), range: whole)
        return body
    }

    /// A verse's number as the reader draws it before its words.
    private func number(_ number: Int, reference: Int) -> NSAttributedString {
        let text = NSMutableAttributedString(string: String(number), attributes: [
            .font: NSFont.systemFont(ofSize: 12), ReaderTextMarks.apparatus: true,
            ReaderTextMarks.verse: NSNumber(value: reference),
            link: URL(string: "lamp-bible-verse://\(reference)")!,
        ])
        text.append(NSAttributedString(string: " ", attributes: [
            .font: NSFont.systemFont(ofSize: 20), ReaderTextMarks.verse: NSNumber(value: reference),
        ]))
        return text
    }

    /// Plain words in the verse font.
    private func words(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: 20)])
    }

    private func end(_ verse: String) -> Int { verse.unicodeScalars.count }

    /// Where each character's glyph is drawn, laid out by TextKit 1 at
    /// `width`. The closure holds the storage, which its layout manager
    /// holds only weakly.
    private func layout(_ text: NSAttributedString, width: CGFloat = 4000)
        -> (x: (Int) -> CGFloat, line: (Int) -> CGFloat) {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: 100_000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return (
            { character in
                withExtendedLifetime(storage) {
                    layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: character)).x
                }
            },
            { character in
                withExtendedLifetime(storage) {
                    layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
                }
            }
        )
    }

    private func location(of needle: String, in text: NSAttributedString, backwards: Bool = false) -> Int {
        (text.string as NSString).range(of: needle, options: backwards ? [.literal, .backwards] : .literal).location
    }

    /// Two notes at the end of a Hebrew verse stand beside its last word, on
    /// its left, 1 right of 2.
    private func expectBesideTheLastWord(_ text: NSAttributedString, _ comment: Comment) {
        let x = layout(text).x
        let one = x(location(of: "1", in: text, backwards: true))
        let two = x(location(of: "2", in: text, backwards: true))
        let lastWord = x(location(of: "\u{05E9}", in: text))
        let firstWord = x(location(of: "\u{05D5}", in: text))
        #expect(one > two, "1 reads first, to the right of 2: \(comment)")
        #expect(one < lastWord, "left of the last word: \(comment)")
        #expect(lastWord - one < 25, "beside it: \(comment)")
        #expect(lastWord < firstWord, "the verse runs right to left: \(comment)")
    }

    // MARK: Order

    @Test func notesAtOnePlaceInAHebrewVerseReadRightToLeft() {
        let space = location(of: " ", in: NSAttributedString(string: hebrew))
        let text = marked(hebrew, at: [space, space])
        let before = (hebrew as NSString).substring(to: space)
        let after = (hebrew as NSString).substring(from: space)
        #expect(text.string == before + "1" + gap + "2" + after)
        let x = layout(text).x
        let one = x(space)
        let two = x(space + 2)
        let wordBefore = x(space - 1)
        #expect(one > two, "1 reads first, to the right of 2")
        #expect(one < wordBefore && two < wordBefore, "both after the word before, on its left")
    }

    @Test func notesAtAHebrewVersesEndStandBesideItsLastWord() {
        let text = marked(hebrew, at: [end(hebrew), end(hebrew)])
        #expect(text.string == hebrew + "1" + gap + "2")
        expectBesideTheLastWord(text, "alone")
        let three = marked(hebrew, at: [end(hebrew), end(hebrew), end(hebrew)])
        let x = layout(three).x
        #expect(x(location(of: "1", in: three)) > x(location(of: "2", in: three)))
        #expect(x(location(of: "2", in: three)) > x(location(of: "3", in: three)), "1, 2, 3 right to left")
    }

    /// Codex round 1's case: a stacked companion's Latin name before a Hebrew
    /// verse makes the paragraph left to right.
    @Test func aStackedCompanionsNameLeavesTheNotesBesideTheLastWord() {
        let line = NSMutableAttributedString(string: "BSB  ", attributes: [.font: NSFont.systemFont(ofSize: 10)])
        line.append(number(7, reference: 9_009_001))
        line.append(body(hebrew, notesAt: [end(hebrew), end(hebrew)]))
        expectBesideTheLastWord(line, "stacked")
        let x = layout(line).x
        #expect(x(location(of: "1", in: line, backwards: true)) < x(location(of: "\u{05D5}", in: line)),
                "left of the verse's first letter")
    }

    /// Codex rounds 2 and 3: a Hebrew verse between Latin ones in one
    /// paragraph (Continuous Paragraph Flow), and after a Latin verse that
    /// ends in a line break.
    @Test func aHebrewVerseAmongLatinOnesKeepsItsNotesBesideItsLastWord() {
        let paragraph = NSMutableAttributedString()
        paragraph.append(number(1, reference: 9_009_001))
        paragraph.append(body("And there was a man", reference: 9_009_001, notesAt: []))
        paragraph.append(words(" "))
        paragraph.append(number(2, reference: 9_009_002))
        paragraph.append(body(hebrew, reference: 9_009_002, notesAt: [end(hebrew), end(hebrew)]))
        paragraph.append(words(" "))
        paragraph.append(number(3, reference: 9_009_003))
        paragraph.append(body("of Benjamin", reference: 9_009_003, notesAt: []))
        expectBesideTheLastWord(paragraph, "Latin, Hebrew, Latin")

        let broken = NSMutableAttributedString()
        broken.append(number(1, reference: 9_009_001))
        broken.append(body("And there was a man\n", reference: 9_009_001, notesAt: []))
        broken.append(number(2, reference: 9_009_002))
        broken.append(body(hebrew, reference: 9_009_002, notesAt: [end(hebrew), end(hebrew)]))
        expectBesideTheLastWord(broken, "after a Latin verse's line break")
    }

    /// After a Latin word in a Hebrew verse, the notes read with the word:
    /// 1 left of 2, right of it.
    @Test func notesAfterALatinWordInAHebrewVerseReadWithIt() {
        let verse = "\u{05E9}\u{05DC}\u{05D5}\u{05DD} LORD \u{05E2}\u{05D5}\u{05DC}\u{05DD}"
        let place = location(of: "LORD", in: NSAttributedString(string: verse)) + 4
        let text = marked(verse, at: [place, place])
        #expect(text.string == "\u{05E9}\u{05DC}\u{05D5}\u{05DD} LORD1" + gap + "2 \u{05E2}\u{05D5}\u{05DC}\u{05DD}")
        let x = layout(text).x
        #expect(x(place) > x(location(of: "D", in: text)), "1 follows LORD, to its right")
        #expect(x(place + 2) > x(place), "2 follows 1")
    }

    /// An English verse reads 1 then 2 left to right, and draws where the
    /// kerned numerals drew: every glyph but the space within half a point.
    @Test func anEnglishVerseDrawsAsTheKernedOneDid() {
        let verse = "In the beginning God created the heavens."
        let text = marked(verse, at: [3, 3, end(verse)])
        #expect(text.string == "In 1" + gap + "2the beginning God created the heavens.3")

        // As main drew it: the numerals with a kern after the first.
        let kerned = NSMutableAttributedString(string: verse, attributes: [.font: NSFont.systemFont(ofSize: 20)])
        kerned.insert(NSAttributedString(string: "3", attributes: attributes(2, verse: 9_009_001)), at: kerned.length)
        let two = NSAttributedString(string: "2", attributes: attributes(1, verse: 9_009_001))
        var oneAttributes = attributes(0, verse: 9_009_001)
        oneAttributes[.kern] = Self.gapWidth
        kerned.insert(two, at: 3)
        kerned.insert(NSAttributedString(string: "1", attributes: oneAttributes), at: 3)

        let new = layout(text).x
        let old = layout(kerned).x
        #expect(new(3) < new(5), "1 left of 2")
        for index in 0..<kerned.length {
            let drawn = index < 4 ? index : index + 1
            #expect(abs(new(drawn) - old(index)) < 0.5, "glyph \(index) where the kerned verse drew it")
        }
    }

    /// 10 and 11 at one place: each its digits in order, 10 right of 11 in a
    /// Hebrew verse; a space only where another numeral follows at one
    /// place, so none after 9, whose next stands elsewhere.
    @Test func twoDigitNumeralsKeepTheirDigitsAndOrder() {
        let space = location(of: " ", in: NSAttributedString(string: hebrew))
        let text = marked(hebrew, at: Array(repeating: space, count: 9) + [end(hebrew), end(hebrew)])
        let before = (hebrew as NSString).substring(to: space)
        let after = (hebrew as NSString).substring(from: space)
        let nine = (1...9).map(String.init).joined(separator: gap)
        #expect(text.string == before + nine + after + "10" + gap + "11")
        let x = layout(text).x
        let ten = location(of: "10", in: text)
        let eleven = location(of: "11", in: text)
        #expect(x(ten) < x(ten + 1), "1 then 0, left to right")
        #expect(x(eleven) < x(eleven + 1))
        #expect(x(ten) > x(eleven), "10 reads first, to the right of 11")
    }

    /// A Hebrew verse in two lines, two notes at its second line's start:
    /// drawn at the end of the first line, ahead of the break, 1 right of 2
    /// beside the first line's last word, one group sharing one link; the
    /// second line its own paragraph below.
    @Test func notesAtALinesStartInAHebrewVerseStandAtTheLineBefore() throws {
        let second = "\u{05D1}\u{05B8}\u{05BC}\u{05E8}\u{05B8}\u{05D0}"  // בָּרָא
        let verse = hebrew + " " + second
        let lineStart = (hebrew + " ").unicodeScalars.count
        let verseLayout = ReaderVerseLayout(
            offsets: LampVerseOffsets(verse),
            poetry: LampVersePoetry(indent: 1, lines: [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: lineStart, indent: 2)]),
            footnoteOffsets: [lineStart, lineStart]
        )
        let insertions = verseLayout.footnoteInsertions()
        let leads = LampReaderFootnoteMarks.groupLeads(insertions)
        let text = NSMutableAttributedString(string: verse, attributes: [.font: NSFont.systemFont(ofSize: 20)])
        verseLayout.draw(into: text, base: NSParagraphStyle.default)
        LampReaderFootnoteMarks.insert(insertions, into: text) { insertion, followed in
            numeral(insertion, followed: followed, verse: 9_009_001, lead: leads[insertion.index])
        }
        ReaderVerseLayout.settleParagraphs(in: text)
        #expect(text.string == hebrew + "1" + gap + "2\n" + second)
        let first = NSMutableAttributedString(attributedString: text.attributedSubstring(
            from: NSRange(location: 0, length: location(of: "\n", in: text))
        ))
        expectBesideTheLastWord(first, "a line's end")
        let geometry = layout(text)
        let one = location(of: "1", in: text)
        #expect(geometry.line(one) < geometry.line(location(of: "\n", in: text) + 1), "the next line below")
        #expect(text.attribute(link, at: one + 2, effectiveRange: nil) as? URL == url(0), "one link for the group")
        #expect(text.attribute(ReaderTextMarks.noteLink, at: one + 2, effectiveRange: nil) as? URL == url(1))
    }

    // MARK: What the text holds

    /// The verse with each numeral and one figure space put in, and nothing
    /// else: no direction mark, isolate, embedding, attachment, or kern.
    @Test func theTextHoldsOnlyTheNumeralsAndTheSpace() throws {
        let line = NSMutableAttributedString(string: "BSB  ", attributes: [.font: NSFont.systemFont(ofSize: 10)])
        line.append(number(7, reference: 9_009_001))
        line.append(body(hebrew, notesAt: [3, 3, end(hebrew), end(hebrew)]))
        let forbidden: [ClosedRange<UInt32>] = [0x2066...0x2069, 0x200E...0x200F, 0x202A...0x202E, 0xFFFC...0xFFFC]
        #expect(!line.string.unicodeScalars.contains { scalar in forbidden.contains { $0.contains(scalar.value) } })
        var kerned = false
        line.enumerateAttribute(.kern, in: NSRange(location: 0, length: line.length)) { value, _, _ in
            if value != nil { kerned = true }
        }
        #expect(!kerned, "no kern")
        // The space is the numeral's: its link and apparatus mark.
        let space = location(of: gap, in: line)
        try #require(space != NSNotFound, "a figure space between the numerals")
        #expect(line.attribute(ReaderTextMarks.apparatus, at: space, effectiveRange: nil) as? Bool == true)
        #expect(line.attribute(link, at: space, effectiveRange: nil) as? URL == url(0), "the group's link")
        #expect(line.attribute(ReaderTextMarks.noteLink, at: space, effectiveRange: nil) as? URL == url(0), "1's own")
        // A lone note keeps its own link and names nothing more.
        let wordEnd = location(of: " ", in: NSAttributedString(string: hebrew))
        let lone = marked(hebrew, at: [wordEnd])
        #expect(lone.attribute(link, at: wordEnd, effectiveRange: nil) as? URL == url(0))
        #expect(lone.attribute(ReaderTextMarks.noteLink, at: wordEnd, effectiveRange: nil) == nil)
        let width = NSAttributedString(string: gap, attributes: line.attributes(at: space, effectiveRange: nil)).size().width
        #expect(abs(width - Self.gapWidth) < 0.05, "0.35 of the numeral's size")
    }

    // MARK: Offsets (core-56)

    /// Selecting across two notes at one place in a Hebrew verse gives the
    /// highlight, the note's place and the passage of the same words with
    /// no notes: the space, like the numerals, is passed over.
    @Test func aSelectionAcrossTwoNotesCountsOnlyTheVersesWords() throws {
        let space = location(of: " ", in: NSAttributedString(string: hebrew))
        let noted = NSMutableAttributedString(attributedString: number(1, reference: 9_009_001))
        noted.append(body(hebrew, notesAt: [space, space]))
        let plain = NSMutableAttributedString(attributedString: number(1, reference: 9_009_001))
        plain.append(body(hebrew, notesAt: []))

        let notedWords = NSRange(location: 2, length: noted.length - 2)
        let plainWords = NSRange(location: 2, length: plain.length - 2)
        #expect(ReaderHighlightMarks.spans(in: noted, range: notedWords)
            == ReaderHighlightMarks.spans(in: plain, range: plainWords))
        // From inside the pair, at the space, to the end: the words after.
        let atSpace = location(of: gap, in: noted)
        try #require(atSpace != NSNotFound, "a figure space between the numerals")
        #expect(ReaderHighlightMarks.spans(in: noted, range: NSRange(location: atSpace, length: noted.length - atSpace))
            == ReaderHighlightMarks.spans(in: plain, range: NSRange(location: 2 + space, length: plain.length - 2 - space)))
        // The first letter after the pair is the same Character of the verse.
        let after = atSpace + 2
        #expect(ReaderHighlightMarks.position(in: noted, at: after)?.offset
            == ReaderHighlightMarks.position(in: plain, at: 2 + space)?.offset)
        #expect(ReaderTextMarks.passage(in: noted, range: notedWords)?.text
            == ReaderTextMarks.passage(in: plain, range: plainWords)?.text)
    }

    // MARK: Clicking and wrapping

    /// Each numeral's glyph, clicked, opens its own note.
    @Test func eachNumeralOpensItsOwnNote() throws {
        let text = marked(hebrew, at: [end(hebrew), end(hebrew), end(hebrew)])
        let view = NSTextView(usingTextLayoutManager: false)
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        view.textContainer?.size = NSSize(width: 600, height: 10_000)
        view.textStorage?.setAttributedString(text)
        let layoutManager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        layoutManager.ensureLayout(for: container)
        for (index, digit) in ["1", "2", "3"].enumerated() {
            let character = location(of: digit, in: text, backwards: true)
            // Inside the digit's own glyph: its origin and a little in. A
            // reordered glyph's bounding rect spans its neighbours.
            let glyph = layoutManager.glyphIndexForCharacter(at: character)
            let origin = layoutManager.location(forGlyphAt: glyph)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = NSPoint(x: origin.x + 3 + view.textContainerOrigin.x, y: line.midY + view.textContainerOrigin.y)
            #expect(ReaderTextLinkHitTester.hit(at: point, in: view)?.link == url(index), "hover on numeral \(digit)")
            // A click: AppKit hands the group's shared link and the character.
            let shared = try #require(text.attribute(link, at: character, effectiveRange: nil))
            #expect(shared as? URL == url(0), "one link for the group")
            #expect(ReaderTextMarks.link(clicked: shared, at: character, in: view.textStorage) == url(index),
                    "click on numeral \(digit)")
        }
        // Activated with no character of its own (the keyboard, VoiceOver):
        // the group's first note.
        #expect(ReaderTextMarks.link(clicked: url(0), at: NSNotFound, in: view.textStorage) == url(0))
    }

    /// The two numerals never part at a line's end once the word and its
    /// numerals fit on a line.
    @Test func twoNumeralsAtOnePlaceNeverPartAtALineEnd() {
        let verse = "In the beginning God created the heavens and the earth."
        let place = location(of: "beginning", in: NSAttributedString(string: verse)) + "beginning".count
        let text = marked(verse, at: [place, place])
        let group = NSRange(location: location(of: "beginning", in: text), length: "beginning".count + 3)
        let fits = ceil(text.attributedSubstring(from: group).size().width) + 1
        var parted: [Int] = []
        for width in stride(from: Int(fits), through: 420, by: 1) {
            let line = layout(text, width: CGFloat(width)).line
            if line(place) != line(place + 2) { parted.append(width) }
        }
        #expect(parted.isEmpty, "parted at widths \(parted)")
    }
}
