import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Continuous Paragraph Flow carrying a verse's lines on, as the phone does
/// (the owner's decision 2b): a verse whose first words come before its
/// first line carries on the paragraph before, and one whose last line is
/// set flush carries on into the prose after it. Scripture previews share
/// the planner and draw no lines, so they keep each poetry verse a paragraph
/// of its own.
///
/// These run the planner and the reader's text builder (`ReaderVerseText`)
/// for a paragraph; the SwiftUI rows are not run.
@MainActor
struct TranslationParagraphFlowTests {
    private static let book = LampTranslationBook(id: 1, osisID: "Gen", name: "Genesis", testament: "OT", chapterCount: 50)

    /// Genesis 49:1-3 as a study Bible sets them: Jacob's words introduced in
    /// prose, then poetry; verse 2 begins in prose ("And he said,") before its
    /// lines, and ends in a flush line; verse 4 is poetry to its end.
    private static let lead = "Then Jacob called his sons and said, "
    private static let verse2 = "Gather together, hear, O sons of Jacob, and he went on in prose."
    private static let line2 = "Gather together, hear, O sons of Jacob, ".unicodeScalars.count

    private static func verse(_ number: Int, _ text: String, paragraph: Bool = false, poetry: LampVersePoetry? = nil) -> LampVerse {
        LampVerse(id: 1_049_000 + number, number: number, text: text, beginsParagraph: paragraph, poetry: poetry)
    }

    /// Verse 1 prose; 2 a lead-in before its first line, a poetry line, and
    /// a flush line closing it; 3 prose; 4 a verse of two poetry lines; 5
    /// prose after it.
    private static let chapter = LampChapter(
        translationID: "TEST", book: book, number: 49,
        verses: [
            verse(1, "Then Jacob called his sons.", paragraph: true),
            // Indent 0: its first words start no line, and carry on the one
            // before (core's LampVerseLayout).
            verse(2, "And he said, " + verse2, poetry: LampVersePoetry(indent: 0, lines: [
                LampVerseLine(offset: "And he said, ".unicodeScalars.count, indent: 1),
                LampVerseLine(offset: "And he said, ".unicodeScalars.count + line2, indent: 0),
            ])),
            verse(3, "So they gathered."),
            verse(4, "Reuben, you are my firstborn, my might.", poetry: LampVersePoetry(indent: 1, lines: [
                LampVerseLine(offset: 0, indent: 1),
                LampVerseLine(offset: "Reuben, you are my firstborn, ".unicodeScalars.count, indent: 2),
            ])),
            verse(5, "And he blessed them."),
        ],
        headings: []
    )

    @Test func aLeadInAndAFlushLineCarryTheParagraphOn() {
        let paragraphs = ReaderParagraphPlanner.paragraphs(in: Self.chapter, carriesOnLines: true)
        #expect(paragraphs.map { $0.verses.map(\.number) } == [[1, 2, 3], [4], [5]])
    }

    /// The reader's own paragraphs, as its anchor store plans and keeps
    /// them, are carried on.
    @Test func theReadersParagraphsAreCarriedOn() {
        let store = ReaderParagraphAnchorStore()
        #expect(store.paragraphs(in: Self.chapter).map { $0.verses.map(\.number) } == [[1, 2, 3], [4], [5]])
    }

    /// The previews keep the rule they had: each poetry verse its own.
    @Test func previewsKeepEachPoetryVerseAParagraph() {
        let paragraphs = ReaderParagraphPlanner.paragraphs(in: Self.chapter)
        #expect(paragraphs.map { $0.verses.map(\.number) } == [[1], [2], [3], [4], [5]])
    }

    /// A verse with no lines of its own is as it was: its own paragraph if
    /// it is poetry, and prose runs on.
    @Test func versesWithoutLinesFlowAsBefore() {
        let chapter = LampChapter(
            translationID: "TEST", book: Self.book, number: 49,
            verses: [
                Self.verse(1, "Then Jacob called his sons.", paragraph: true),
                Self.verse(2, "And he said,"),
                Self.verse(3, "Gather together.", poetry: LampVersePoetry(indent: 1)),
                Self.verse(4, "So they gathered."),
                Self.verse(5, "Hear, O sons.", poetry: LampVersePoetry(indent: 1, stanzaBreak: true)),
                Self.verse(6, "And he blessed them.", paragraph: true),
                Self.verse(7, "Each by his blessing."),
            ],
            headings: [LampHeading(id: 1, beforeVerse: 7, level: 1, text: "The Blessing")]
        )
        let carried = ReaderParagraphPlanner.paragraphs(in: chapter, carriesOnLines: true).map { $0.verses.map(\.number) }
        #expect(carried == [[1, 2], [3], [4], [5], [6], [7]])
        #expect(carried == ReaderParagraphPlanner.paragraphs(in: chapter).map { $0.verses.map(\.number) })
    }

    /// The carried paragraph as drawn: the lead-in on the prose line, the
    /// poetry line set in, the flush line and the prose after it flush, in
    /// one text view; the prose verse before it untouched.
    @Test func aCarriedParagraphIsDrawnInOneTextView() {
        let text = ReaderVerseText(
            fontSize: 17, lineSpacing: 5, typeface: .serif, selectedVerse: nil,
            highlights: { _, _ in [] }, apparatus: { _, _ in nil }
        )
        let paragraph = ReaderParagraphPlanner.paragraphs(in: Self.chapter, carriesOnLines: true)[0]
        let drawn = text.verses(paragraph.verses).text
        #expect(drawn.string == "1 Then Jacob called his sons. 2 And he said,\nGather together, hear, O sons of Jacob,\nand he went on in prose. 3 So they gathered.")
        let storage = NSTextStorage(attributedString: drawn)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 2_000, height: 10_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        func x(_ needle: String) -> CGFloat {
            let character = (drawn.string as NSString).range(of: needle).location
            guard character != NSNotFound else {
                Issue.record("\(needle) is not drawn")
                return -1
            }
            let glyph = manager.glyphIndexForCharacter(at: character)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + manager.location(forGlyphAt: glyph).x
        }
        #expect(x("1 Then") < 0.5, "the prose before, flush")
        #expect(abs(x("Gather") - ReaderVerseLayout.indentStep) < 0.5, "the poetry line set in")
        #expect(x("and he went") < 0.5, "the flush line flush")
        let soThey = (drawn.string as NSString).range(of: "So they").location
        let andHe = (drawn.string as NSString).range(of: "and he went").location
        guard soThey != NSNotFound, andHe != NSNotFound else { return }
        #expect(manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: soThey), effectiveRange: nil).minY
            == manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: andHe), effectiveRange: nil).minY,
            "the prose after carries on the flush line")
    }

    /// A paragraph of prose verses is drawn as it always was: no line
    /// breaks, and the body's own paragraph style throughout.
    @Test func aProseParagraphIsUnchanged() {
        let text = ReaderVerseText(
            fontSize: 17, lineSpacing: 5, typeface: .serif, selectedVerse: nil,
            highlights: { _, _ in [] }, apparatus: { _, _ in nil }
        )
        let verses = [Self.verse(1, "Then Jacob called his sons."), Self.verse(3, "So they gathered."), Self.verse(5, "And he blessed them.")]
        let drawn = text.verses(verses).text
        #expect(drawn.string == "1 Then Jacob called his sons. 3 So they gathered. 5 And he blessed them.")
        let body = text.bodyTextAttributes()[.paragraphStyle] as? NSParagraphStyle
        var styles: Set<NSParagraphStyle> = []
        drawn.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: drawn.length)) { value, _, _ in
            if let style = value as? NSParagraphStyle { styles.insert(style) }
        }
        #expect(styles.count == 1 && styles.first == body)
    }
}
