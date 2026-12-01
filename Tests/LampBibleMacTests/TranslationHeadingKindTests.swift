import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A translation's headings set by their kind (`ReaderHeadingStyle`), as the
/// phone sets them (the owner's decision 5): a section as the Mac set every
/// heading, by level; a division larger, centred, in small capitals; a
/// psalm's title italic at the text's size; an acrostic letter in semibold
/// small capitals; a speaker in smaller small capitals; an editors' note
/// small. A title, a speaker and a note sit closer to their verse. Every
/// kind is drawn in the book name's grey by the reader's `readerHeadings`,
/// which these do not run: they run the kind-to-style function and the
/// grouping the reader draws from.
struct TranslationHeadingKindTests {
    private static let fontSize: CGFloat = 17

    private func heading(_ kind: String?, level: Int = 2, id: Int = 1, before verse: Int = 1, text: String = "Heading") -> LampHeading {
        LampHeading(id: id, beforeVerse: verse, level: level, text: text, rawKind: kind)
    }

    private func style(_ kind: String?, level: Int = 2) -> ReaderHeadingStyle {
        ReaderHeadingStyle.style(for: heading(kind, level: level), fontSize: Self.fontSize)
    }

    /// A section is set as every heading was before kinds: by its level.
    @Test func aSectionIsSetAsBefore() {
        #expect(style(nil, level: 1) == ReaderHeadingStyle(size: max(Self.fontSize * 1.1, 17), weight: .bold, spaceAbove: 34))
        #expect(style(nil, level: 2) == ReaderHeadingStyle(size: max(Self.fontSize * 0.9, 15), weight: .semibold, spaceAbove: 28))
        #expect(style("section", level: 2) == style(nil, level: 2))
    }

    @Test func eachKindIsSetAsThePhoneSetsIt() {
        let section = style(nil, level: 1)
        let division = style("division", level: 1)
        #expect(division.centred && division.smallCaps && !division.italic)
        #expect(division.size > section.size && division.spaceAbove > section.spaceAbove)
        #expect(division.spaceBelow > ReaderTextInset.belowHeading)

        let title = style("superscription")
        #expect(title.italic && !title.smallCaps && !title.centred)
        #expect(title.size == Self.fontSize && title.weight == .regular)

        let acrostic = style("acrostic")
        #expect(acrostic.smallCaps && acrostic.weight == .semibold && !acrostic.italic)

        let speaker = style("speaker")
        #expect(speaker.smallCaps && speaker.weight == .regular && speaker.size < Self.fontSize)

        let note = style("note")
        #expect(!note.smallCaps && !note.italic && note.size < speaker.size)

        // What belongs to the verse below sits closer to it than a section.
        for close in [title, speaker, note] {
            #expect(close.spaceAbove < style(nil, level: 2).spaceAbove)
        }
    }

    /// A kind this build does not know is a section.
    @Test func anUnknownKindIsASection() {
        #expect(style("psalm-book", level: 1) == style(nil, level: 1))
        #expect(style("psalm-book", level: 2) == style(nil, level: 2))
    }

    /// Headings before one verse keep the order the chapter gives them,
    /// whatever their kinds.
    @Test func headingsBeforeAVerseKeepTheirOrder() {
        let headings = [
            heading("division", level: 1, id: 1, before: 1, text: "Book Five"),
            heading("superscription", level: 2, id: 2, before: 1, text: "Of David."),
            heading("acrostic", level: 2, id: 3, before: 1, text: "ALEPH"),
            heading(nil, level: 1, id: 4, before: 9, text: "BETH"),
            heading("note", level: 2, id: 5, before: 9, text: "Some manuscripts"),
        ]
        let grouped = ReaderHeadingStyle.byVerse(headings)
        #expect(grouped[1]?.map(\.text) == ["Book Five", "Of David.", "ALEPH"])
        #expect(grouped[9]?.map(\.text) == ["BETH", "Some manuscripts"])
    }
}
