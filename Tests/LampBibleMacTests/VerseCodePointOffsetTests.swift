import AppKit
import Foundation
import LampModuleKit
import Testing
@testable import LampBibleMacSupport
import LampCore

/// A translation verse's stored offsets count code points. Placed by
/// `Character`, as the reader used to, a note in a verse with a combining
/// mark before it lands short of its word, or past the verse's end and is
/// dropped. These verses are the ones where the units part company.
///
/// Where each note goes is core's, and tested there
/// (`LampCoreTests.LampReaderVerseLayoutTests`); these are what this app
/// draws into AppKit text: the break before a line, and the space that sets
/// two numerals at one place apart.
struct VerseCodePointOffsetTests {
    /// A verse cut where a note belongs: the words up to the marker, and the
    /// words after it.
    struct Fixture: CustomTestStringConvertible, Sendable {
        let name: String
        let before: String
        let after: String
        var text: String { before + after }
        /// Where the note is stored: code points before the marker.
        var offset: Int { before.unicodeScalars.count }
        var testDescription: String { name }
    }

    static let fixtures: [Fixture] = [
        // Pointed Hebrew: בְּרֵאשִׁית is eleven code points and six Characters.
        Fixture(name: "pointed Hebrew", before: "בְּרֵאשִׁית בָּרָא", after: " אֱלֹהִים אֵת הַשָּׁמַיִם"),
        // Greek with its accents and breathings written as separate marks.
        Fixture(
            name: "decomposed Greek",
            before: "Ἐν ἀρχῇ".decomposedStringWithCanonicalMapping,
            after: " ἦν ὁ λόγος, καὶ ὁ λόγος ἦν πρὸς τὸν θεόν.".decomposedStringWithCanonicalMapping
        ),
        // A family: five code points, eight UTF-16 units, one Character.
        Fixture(
            name: "emoji ZWJ sequence",
            before: "A \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} family",
            after: " came to the \u{1F44D}\u{1F3FD} feast."
        ),
        Fixture(name: "decomposed e-acute", before: "The cafe\u{301}", after: " was open, and the cafe\u{301} full."),
    ]

    /// The verse with a "·" put in at each insertion, as the reader puts in
    /// a note's letter.
    private func marked(_ text: String, _ insertions: [LampReaderFootnoteMarks.Insertion]) -> String {
        let result = NSMutableAttributedString(string: text)
        for insertion in insertions {
            result.insert(NSAttributedString(string: "·"), at: insertion.location)
        }
        return result.string
    }

    /// Where the reader puts a verse's note markers, by core's layout
    /// (`ReaderVerseLayout`), furthest first, each numbered by the order
    /// drawn.
    private func placed(_ text: String, markedAt offsets: [Int]) -> [LampReaderFootnoteMarks.Insertion] {
        placed(LampVerseOffsets(text), markedAt: offsets)
    }

    private func placed(_ verse: LampVerseOffsets, markedAt offsets: [Int]) -> [LampReaderFootnoteMarks.Insertion] {
        ReaderVerseLayout(offsets: verse, poetry: nil, footnoteOffsets: offsets).insertions()
    }

    /// A verse laid out by `lines`.
    private func laidOut(_ text: String, lines: [LampVerseLine], markedAt offsets: [Int]) -> ReaderVerseLayout {
        ReaderVerseLayout(
            offsets: LampVerseOffsets(text), poetry: LampVersePoetry(indent: 1, lines: lines), footnoteOffsets: offsets
        )
    }

    /// Compared code point by code point: `String`'s own `==` is canonical
    /// equivalence, which would let a precomposed and a decomposed spelling
    /// pass for each other.
    private func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

    /// Core's rule (record 0090), which amends 0098's: a note at a line's
    /// start belongs to the line before, drawn at the end of its words,
    /// ahead of the space the break is drawn on; so does one stored after
    /// that space. The reader's old runs gave it to the line after.
    @Test(arguments: fixtures)
    func aNoteAtALinesStartIsDrawnAtTheEndOfTheLineBefore(_ fixture: Fixture) throws {
        // The second line is the words after the note; the space before them
        // parts the lines.
        #expect(fixture.after.hasPrefix(" "))
        let lineStart = fixture.offset + 1
        let lines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: lineStart, indent: 1)]
        for stored in [lineStart, fixture.offset] {
            let layout = laidOut(fixture.text, lines: lines, markedAt: [stored])
            let insertions = layout.insertions()
            #expect(insertions.map(\.location) == [fixture.before.utf16.count], "stored at \(stored)")
            #expect(scalars(marked(fixture.text, insertions)) == scalars(fixture.before + "·" + fixture.after))
            // Drawn: the numeral, then the break, then the next line.
            let drawn = NSMutableAttributedString(string: fixture.text)
            layout.draw(into: drawn, base: NSParagraphStyle.default)
            #expect(scalars(marked(drawn.string, insertions))
                == scalars(fixture.before + "·\n" + fixture.after.dropFirst()))
        }
    }



    // MARK: A Bible imported while core counted Characters (record 0090)

    /// בְּרֵאשִׁית בָּרָא אֱלֹהִים, tagged on its second and third words, with a
    /// note after the second, offsets counted in Characters or code points.
    private func hebrewVerse(countingCharacters: Bool) -> (
        text: String, annotations: [LampVerseAnnotation], note: Int, before: String, after: String
    ) {
        let before = "בְּרֵאשִׁית בָּרָא"
        let after = " אֱלֹהִים"
        let text = before + after
        let first = "בְּרֵאשִׁית "
        let second = "בָּרָא"
        let third = "אֱלֹהִים"
        func count(_ piece: String) -> Int { countingCharacters ? piece.count : piece.unicodeScalars.count }
        let secondStart = count(first)
        let thirdStart = count(before) + 1
        let annotations = [
            LampVerseAnnotation(
                kind: "strongs", startOffset: secondStart, endOffset: secondStart + count(second),
                text: second, strongs: "H1254"
            ),
            LampVerseAnnotation(
                kind: "strongs", startOffset: thirdStart, endOffset: thirdStart + count(third),
                text: third, strongs: "H430"
            ),
        ]
        return (text, annotations, count(before), before, after)
    }

    // MARK: Codex round 1

    /// The verse with each note's numeral put in where the reader puts it.
    private func numbered(_ text: String, _ insertions: [LampReaderFootnoteMarks.Insertion]) -> String {
        let result = NSMutableAttributedString(string: text)
        for insertion in insertions {
            result.insert(NSAttributedString(string: insertion.label), at: insertion.location)
        }
        return result.string
    }

    // MARK: Codex round 2

    /// Notes at one place are set apart by a figure space after each numeral
    /// another follows, taking that numeral's attributes; no kern. Each
    /// numeral, and the space after it, its own link.
    @Test func numeralsAtOnePlaceAreSetApartByAFigureSpace() throws {
        let verse = "In the beginning God created."
        let end = verse.unicodeScalars.count
        let insertions = placed(verse, markedAt: [3, end, end, end, end])
        let text = NSMutableAttributedString(string: verse)
        LampReaderFootnoteMarks.insert(insertions, into: text) { insertion, followed in
            LampReaderFootnoteMarks.label(
                insertion.label,
                attributes: [.link: URL(string: "lamp-bible-footnote://1/\(insertion.index)")!],
                gap: followed ? 4 : nil
            )
        }
        let space = LampReaderFootnoteMarks.separator
        #expect(space == "\u{2007}")
        #expect(text.string == "In 1the beginning God created.2" + space + "3" + space + "4" + space + "5")

        func link(at location: Int) -> String? {
            (text.attribute(.link, at: location, effectiveRange: nil) as? URL)?.lastPathComponent
        }
        let start = (verse as NSString).length + 1  // past "1" put in at 3
        for (place, number) in (2...5).enumerated() {
            let location = start + place * 2
            #expect(text.attributedSubstring(from: NSRange(location: location, length: 1)).string == String(number))
            #expect(link(at: location) == String(number - 1), "each numeral its own link")
            if number < 5 {
                #expect(link(at: location + 1) == String(number - 1), "the space after \(number) is its")
            }
        }
        // The lone note at a word has nothing after it at its place.
        #expect(text.attributedSubstring(from: NSRange(location: 4, length: 1)).string == "t")
        var kerned = false
        text.enumerateAttribute(.kern, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { kerned = true }
        }
        #expect(!kerned)
    }

    // MARK: Codex round 3

    /// A numeral of two digits is followed by the space after its last digit
    /// only: 10 11 at one place, never 1 0 11. A space only where another
    /// numeral follows at the same place: after 1 to 8, not after 9.
    @Test func aTwoDigitNumeralIsSpacedAfterItsLastDigit() {
        let verse = "In the beginning God created."
        let end = verse.unicodeScalars.count
        let insertions = placed(verse, markedAt: Array(repeating: 3, count: 9) + [end, end])
        let text = NSMutableAttributedString(string: verse)
        LampReaderFootnoteMarks.insert(insertions, into: text) { insertion, followed in
            LampReaderFootnoteMarks.label(
                insertion.label,
                attributes: [.link: URL(string: "lamp-bible-footnote://1/\(insertion.index)")!],
                gap: followed ? 4 : nil
            )
        }
        let space = LampReaderFootnoteMarks.separator
        let nine = (1...9).map(String.init).joined(separator: space)
        #expect(text.string == "In " + nine + "the beginning God created.10" + space + "11")
        func link(at location: Int) -> String? {
            (text.attribute(.link, at: location, effectiveRange: nil) as? URL)?.lastPathComponent
        }
        let ten = text.length - 5
        #expect((0..<5).map { link(at: ten + $0) } == ["9", "9", "9", "10", "10"])
    }

}

