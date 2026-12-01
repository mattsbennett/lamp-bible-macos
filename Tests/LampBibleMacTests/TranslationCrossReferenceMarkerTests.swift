import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A translation's cross-references drawn among a verse's words beside its
/// footnotes: a cross-reference's printed letter, or a dagger, raised in
/// italic; at one place footnotes first; the setting that hides them; and
/// what a marker opens.
///
/// These build the verse's text with the reader's own builder
/// (`ReaderVerseText`), lay it out with TextKit 1 and hit-test it as the
/// reader's text view does. The SwiftUI panel under the verse and the
/// Appearance menu's toggle are not run; what the panel shows is read
/// through `ReaderOpenedNote`, which it draws.
@MainActor
struct TranslationCrossReferenceMarkerTests {
    private static let reference = 43_001_001
    private static let english = "In the beginning was the Word"
    private static let figureSpace = "\u{2007}"

    private func apparatus(
        notesAt notes: [Int], crossReferencesAt crosses: [(offset: Int, label: String?)],
        crossReferenceText: String? = nil, translationID: String = "TEST"
    ) -> LampVerseApparatus {
        LampVerseApparatus(
            translationID: translationID, reference: Self.reference,
            footnotes: notes.indices.map { LampVerseFootnote(id: "n\($0)", content: "Note \($0)") },
            footnoteReferences: notes.enumerated().map { LampVerseFootnoteReference(footnoteID: "n\($0.offset)", offset: $0.element) },
            crossReferences: crosses.map {
                LampVerseCrossReference(
                    label: $0.label, offset: $0.offset,
                    references: [LampTranslationPassage(translationID: translationID, startReference: 1_001_001)],
                    text: crossReferenceText
                )
            }
        )
    }

    private func verse(_ text: String = english) -> LampVerse {
        LampVerse(id: Self.reference, number: 1, text: text, beginsParagraph: false)
    }

    private func drawn(
        _ verse: LampVerse, _ apparatus: LampVerseApparatus?, shows: Bool = true, companionID: String? = nil
    ) -> NSAttributedString {
        let builder = ReaderVerseText(
            fontSize: 17, lineSpacing: 5, typeface: .serif, selectedVerse: nil,
            highlights: { _, _ in [] }, apparatus: { _, _ in apparatus }, showsCrossReferences: shows
        )
        let column: ReaderVerseColumn = companionID.map { .companion($0) } ?? .reading
        return builder.verses([verse], column: column).text
    }

    private func url(_ kind: LampVerseLayout.Mark.Kind, _ index: Int) -> URL? {
        ReaderNoteLink(verse: Self.reference, kind: kind, index: index).url
    }

    private func location(of needle: String, in text: NSAttributedString, backwards: Bool = false) -> Int {
        (text.string as NSString).range(of: needle, options: backwards ? [.literal, .backwards] : .literal).location
    }

    // MARK: Drawn

    /// A footnote and a cross-reference at one place: the footnote first, a
    /// figure space between, one link the group shares, each its own note.
    @Test func aFootnoteAndACrossReferenceAtOnePlaceAreOneGroup() throws {
        let end = Self.english.unicodeScalars.count
        let text = drawn(verse(), apparatus(notesAt: [end], crossReferencesAt: [(end, "a")]))
        #expect(text.string == "1 " + Self.english + "1" + Self.figureSpace + "a")
        let one = location(of: "1", in: text, backwards: true)
        let letter = location(of: "a", in: text, backwards: true)
        #expect(letter == one + 2)
        for index in one...letter {
            #expect(text.attribute(.link, at: index, effectiveRange: nil) as? URL == url(.footnote, 0), "the group's link")
            #expect(text.attribute(ReaderTextMarks.apparatus, at: index, effectiveRange: nil) as? Bool == true)
        }
        #expect(text.attribute(ReaderTextMarks.noteLink, at: one, effectiveRange: nil) as? URL == url(.footnote, 0))
        #expect(text.attribute(ReaderTextMarks.noteLink, at: one + 1, effectiveRange: nil) as? URL == url(.footnote, 0),
                "the space is the numeral's")
        #expect(text.attribute(ReaderTextMarks.noteLink, at: letter, effectiveRange: nil) as? URL == url(.crossReference, 0))
        let font = try #require(text.attribute(.font, at: letter, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.italic), "a cross-reference's label in italic")
        #expect(text.attribute(.foregroundColor, at: letter, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    }

    /// A cross-reference with no label of its own shows a dagger; footnotes
    /// are numbered among themselves.
    @Test func aCrossReferenceWithNoLabelShowsADagger() {
        let text = drawn(verse(), apparatus(notesAt: [2, 16], crossReferencesAt: [(6, nil), (11, "")]))
        #expect(text.string == "1 In1 the\u{2020} begi\u{2020}nning2 was the Word")
    }

    /// With the setting off, the verse is drawn exactly as one with only its
    /// footnotes: the cross-references are left out before anything is
    /// placed or grouped, so no figure space or shared link is left.
    @Test func hiddenCrossReferencesDrawTheFootnoteOnlyText() {
        let end = Self.english.unicodeScalars.count
        let both = apparatus(notesAt: [3, end], crossReferencesAt: [(3, "a"), (end, "b"), (16, "c")])
        let footnotesOnly = apparatus(notesAt: [3, end], crossReferencesAt: [])
        let hidden = drawn(verse(), both, shows: false)
        #expect(hidden.isEqual(to: drawn(verse(), footnotesOnly)))
        #expect(!hidden.string.contains(Self.figureSpace))
        #expect(drawn(verse(), both).string != hidden.string)
    }

    /// A cross-reference with neither a passage nor printed words opens
    /// nothing: not drawn, and the others keep their stored indices.
    @Test func aCrossReferenceNamingNothingIsNotDrawn() {
        let empty = LampVerseApparatus(
            translationID: "TEST", reference: Self.reference, footnotes: [], footnoteReferences: [],
            crossReferences: [
                LampVerseCrossReference(label: "a", offset: 2, references: []),
                LampVerseCrossReference(label: "b", offset: 6, references: [], text: "Compare Genesis 1"),
            ]
        )
        let text = drawn(verse(), empty)
        #expect(text.string == "1 In the" + "b" + " beginning was the Word")
        let layout = ReaderVerseLayout(verse: verse(), apparatus: empty)
        #expect(layout.markers == [ReaderVerseLayout.Marker(kind: .crossReference, location: 6, index: 1)])
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .crossReference, index: 0), apparatus: empty, layout: layout) == nil)
    }

    // MARK: What a marker opens

    @Test func eachMarkerOpensItsOwnNote() throws {
        let end = Self.english.unicodeScalars.count
        let data = apparatus(notesAt: [end, 3], crossReferencesAt: [(end, "a")], crossReferenceText: "Gen. 1:1")
        let layout = ReaderVerseLayout(verse: verse(), apparatus: data)
        // Stored second, drawn first: numbered 1.
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .footnote, index: 1), apparatus: data, layout: layout)
            == .footnote(number: 1, data.footnotes[1]))
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .footnote, index: 0), apparatus: data, layout: layout)
            == .footnote(number: 2, data.footnotes[0]))
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .crossReference, index: 0), apparatus: data, layout: layout)
            == .crossReference(label: "a", data.crossReferences[0]))
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .crossReference, index: 1), apparatus: data, layout: layout) == nil)
        // Hidden, a cross-reference opens nothing.
        let hidden = ReaderVerseLayout(verse: verse(), apparatus: data, showsCrossReferences: false)
        #expect(ReaderOpenedNote(ReaderNoteLink(verse: Self.reference, kind: .crossReference, index: 0), apparatus: data, layout: hidden) == nil)
        // A footnote reference naming no note opens nothing.
        let unnamed = LampVerseApparatus(
            translationID: "TEST", reference: Self.reference, footnotes: [],
            footnoteReferences: [LampVerseFootnoteReference(footnoteID: "gone", offset: 3)], crossReferences: []
        )
        #expect(ReaderOpenedNote(
            ReaderNoteLink(verse: Self.reference, kind: .footnote, index: 0), apparatus: unnamed,
            layout: ReaderVerseLayout(verse: verse(), apparatus: unnamed)
        ) == nil)
    }

    /// A marker's link names its kind, verse, stored index and companion, and
    /// reads back; the two kinds' links are told apart.
    @Test func aMarkersLinkReadsBack() throws {
        for kind in [LampVerseLayout.Mark.Kind.footnote, .crossReference] {
            for companion in [nil, "BSB"] as [String?] {
                let link = ReaderNoteLink(verse: Self.reference, kind: kind, index: 3, companionID: companion)
                let url = try #require(link.url)
                #expect(ReaderNoteLink(url: url) == link)
            }
        }
        #expect(url(.footnote, 0) != url(.crossReference, 0))
        #expect(ReaderNoteLink(url: URL(string: "lamp-bible-verse://43001001")!) == nil)
        // A companion's marker names it.
        let end = Self.english.unicodeScalars.count
        let companion = drawn(verse(), apparatus(notesAt: [], crossReferencesAt: [(end, "a")]), companionID: "BSB")
        let letter = location(of: "a", in: companion, backwards: true)
        #expect(companion.attribute(.link, at: letter, effectiveRange: nil) as? URL
            == ReaderNoteLink(verse: Self.reference, kind: .crossReference, index: 0, companionID: "BSB").url)
    }

    /// The hit tester the pointer and a click go through resolves each
    /// marker of a group to its own note.
    @Test func theHitTesterResolvesEachMarkersLink() throws {
        let end = Self.english.unicodeScalars.count
        let text = drawn(verse(), apparatus(notesAt: [end, end], crossReferencesAt: [(end, "a")]))
        let view = NSTextView(usingTextLayoutManager: false)
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        view.textContainer?.size = NSSize(width: 600, height: 10_000)
        view.textStorage?.setAttributedString(text)
        let manager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        manager.ensureLayout(for: container)
        for (needle, expected) in [("1", url(.footnote, 0)), ("2", url(.footnote, 1)), ("a", url(.crossReference, 0))] {
            let character = location(of: needle, in: text, backwards: true)
            let glyph = manager.glyphIndexForCharacter(at: character)
            let origin = manager.location(forGlyphAt: glyph)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = NSPoint(x: origin.x + 2 + view.textContainerOrigin.x, y: line.midY + view.textContainerOrigin.y)
            #expect(ReaderTextLinkHitTester.hit(at: point, in: view)?.link == expected, "hover on \(needle)")
            let shared = try #require(text.attribute(.link, at: character, effectiveRange: nil))
            #expect(ReaderTextMarks.link(clicked: shared, at: character, in: view.textStorage) == expected, "click on \(needle)")
        }
    }

    // MARK: Right to left (record 0107, both kinds)

    // וַיְהִי אִישׁ, pointed, as TAHOT gives 1 Samuel 9:1's first words.
    private let hebrew = "\u{05D5}\u{05B7}\u{05D9}\u{05B0}\u{05D4}\u{05B4}\u{05D9} \u{05D0}\u{05B4}\u{05D9}\u{05E9}\u{05C1}"

    private func xPositions(_ text: NSAttributedString) -> (Int) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 4_000, height: 1_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return { character in
            withExtendedLifetime(storage) { manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: character)).x }
        }
    }

    /// A footnote and a dagger at a Hebrew verse's end: 1 reads first, right
    /// of the dagger, both beside the last word on its left. The dagger is a
    /// neutral to the bidi algorithm and takes the Hebrew's direction.
    @Test func aFootnoteAndADaggerInAHebrewVerseReadRightToLeft() {
        let end = hebrew.unicodeScalars.count
        let text = drawn(verse(hebrew), apparatus(notesAt: [end], crossReferencesAt: [(end, nil)]))
        let x = xPositions(text)
        let one = x(location(of: "1", in: text, backwards: true))
        let dagger = x(location(of: "\u{2020}", in: text))
        let lastWord = x(location(of: "\u{05E9}", in: text))
        #expect(one > dagger, "1 reads first, right of the dagger")
        #expect(one < lastWord && lastWord - one < 25, "beside the last word, on its left")
    }

    /// A Latin letter at a Hebrew verse's end, the plan's open question: the
    /// letter is a strong left-to-right character, which the figure space
    /// does not order. Recorded as found (the record's edges).
    @Test func aLetterLabelInAHebrewVerse() {
        let end = hebrew.unicodeScalars.count
        let text = drawn(verse(hebrew), apparatus(notesAt: [end], crossReferencesAt: [(end, "a")]))
        let x = xPositions(text)
        let one = x(location(of: "1", in: text, backwards: true))
        let letter = x(location(of: "a", in: text, backwards: true))
        let lastWord = x(location(of: "\u{05E9}", in: text))
        let firstWord = x(location(of: "\u{05D5}", in: text))
        #expect(lastWord < firstWord, "the verse runs right to left")
        #expect(one < lastWord && lastWord - one < 25, "1 beside the last word")
        #expect(letter < one, "the letter after 1, to its left")
        #expect(one - letter < 25, "beside 1")
    }

    /// The same under a stacked companion's Latin name, which makes the
    /// paragraph left to right: the letter should stay beside the verse's
    /// last word, and does not. A known edge, recorded rather than fixed
    /// (the owner, 2026-12-01): it needs a right-to-left translation with
    /// lettered cross-references read under a stacked Latin companion, and
    /// none is known. The figure space (record 0107) orders only neutrals
    /// and numbers, not a strong left-to-right letter, and isolates were
    /// rejected for the Mac. A known issue, so this flips if the drawing
    /// ever changes.
    @Test func aLetterLabelInAHebrewVerseUnderALatinName() {
        let end = hebrew.unicodeScalars.count
        let line = NSMutableAttributedString(string: "BSB  ", attributes: [.font: NSFont.systemFont(ofSize: 10)])
        line.append(drawn(verse(hebrew), apparatus(notesAt: [end], crossReferencesAt: [(end, "a")])))
        let x = xPositions(line)
        let one = x(location(of: "1", in: line, backwards: true))
        let letter = x(location(of: "a", in: line, backwards: true))
        let lastWord = x(location(of: "\u{05E9}", in: line))
        #expect(abs(one - lastWord) < 25, "1 beside the last word")
        withKnownIssue("A Latin letter in a Hebrew verse under a Latin name draws apart from its word: the figure space cannot order a strong left-to-right letter (record 0107), and no right-to-left translation with lettered cross-references is known") {
            #expect(abs(letter - lastWord) < 40, "the letter beside it too")
        }
    }
}
