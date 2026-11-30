import Foundation
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// A translation verse's stored offsets count code points. Placed by
/// `Character`, as the reader used to, a note in a verse with a combining
/// mark before it lands short of its word, or past the verse's end and is
/// dropped. These verses are the ones where the units part company.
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

    /// Compared code point by code point: `String`'s own `==` is canonical
    /// equivalence, which would let a precomposed and a decomposed spelling
    /// pass for each other.
    private func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

    @Test(arguments: fixtures)
    func aNoteAfterCombiningMarksLandsAfterItsWord(_ fixture: Fixture) {
        #expect(fixture.offset > fixture.before.count, "a fixture whose two counts differ")
        let found = LampReaderFootnoteMarks.insertions(
            in: fixture.text,
            fromCharacter: 0, toCharacter: fixture.text.count,
            markedAt: [fixture.offset]
        )
        #expect(found.count == 1, "not dropped")
        #expect(scalars(marked(fixture.text, found)) == scalars(fixture.before + "·" + fixture.after))
    }

    /// Two notes, the second after the first word of the rest, so both the
    /// insertion order and the second's position are counted past marks.
    @Test(arguments: fixtures)
    func twoNotesEachLandAfterTheirWords(_ fixture: Fixture) throws {
        let space = try #require(fixture.after.dropFirst().firstIndex(of: " "))
        let secondWord = String(fixture.after[..<space])
        let rest = String(fixture.after[space...])
        let second = fixture.offset + secondWord.unicodeScalars.count
        let found = LampReaderFootnoteMarks.insertions(
            in: fixture.text,
            fromCharacter: 0, toCharacter: fixture.text.count,
            markedAt: [fixture.offset, second]
        )
        #expect(found.map(\.index) == [1, 0])
        #expect(scalars(marked(fixture.text, found)) == scalars(fixture.before + "·" + secondWord + "·" + rest))
    }

    /// A note after the verse's last word, one past its last code point, as
    /// the BSB marks many: placed by Character it is past the end and dropped.
    @Test(arguments: fixtures)
    func aNoteAfterTheLastWordIsKept(_ fixture: Fixture) {
        let found = LampReaderFootnoteMarks.insertions(
            in: fixture.before,
            fromCharacter: 0, toCharacter: fixture.before.count,
            markedAt: [fixture.offset]
        )
        #expect(scalars(marked(fixture.before, found)) == scalars(fixture.before + "·"))
    }

    /// A verse drawn as poetry: the run bounds are the reader's Characters,
    /// the note's offset a code point, and it lands in the second run, after
    /// its word there.
    @Test(arguments: fixtures)
    func aNoteInALaterRunIsCountedFromThatRun(_ fixture: Fixture) throws {
        // The first run is the verse's first word; the second, the rest.
        let firstSpace = try #require(fixture.before.firstIndex(of: " "))
        let split = fixture.before.distance(from: fixture.before.startIndex, to: firstSpace)
        let opening = LampReaderFootnoteMarks.insertions(
            in: fixture.text, fromCharacter: 0, toCharacter: split, markedAt: [fixture.offset]
        )
        let closing = LampReaderFootnoteMarks.insertions(
            in: fixture.text, fromCharacter: split, toCharacter: fixture.text.count,
            markedAt: [fixture.offset]
        )
        #expect(opening.isEmpty)
        let closingText = String(fixture.text[firstSpace...])
        #expect(
            scalars(marked(closingText, closing))
                == scalars(String(fixture.before[firstSpace...]) + "·" + fixture.after)
        )

        // A run ending where the note is, short of the verse's end, leaves it
        // to the run after.
        let atItsEnd = LampReaderFootnoteMarks.insertions(
            in: fixture.text, fromCharacter: 0, toCharacter: fixture.before.count,
            markedAt: [fixture.offset]
        )
        #expect(atItsEnd.isEmpty)
    }

    // MARK: An offset inside a Character

    /// A note stored between a letter and its marks — which core's collector
    /// never writes, but a converter or a hand-made module can — goes after
    /// the whole Character, never between ב and its dagesh.
    @Test func aNoteInsideACharacterGoesAfterIt() {
        let cases: [(before: String, inside: String, after: String)] = [
            ("בְּרֵאשִׁית ", "בָּ", "רָא"),
            ("Ἐν ".decomposedStringWithCanonicalMapping, "ἀ".decomposedStringWithCanonicalMapping,
             "ρχῇ".decomposedStringWithCanonicalMapping),
            ("A ", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", " family"),
            ("The caf", "e\u{301}", " was open"),
        ]
        for (before, inside, after) in cases {
            let text = before + inside + after
            let start = before.unicodeScalars.count
            for into in 1..<inside.unicodeScalars.count {
                let offsets = LampVerseOffsets(text)
                #expect(!offsets.isCharacterBoundary(scalar: start + into))
                #expect(offsets.markerScalar(at: start + into) == start + inside.unicodeScalars.count)

                let found = LampReaderFootnoteMarks.insertions(
                    in: text, fromCharacter: 0, toCharacter: text.count, markedAt: [start + into]
                )
                #expect(scalars(marked(text, found)) == scalars(before + inside + "·" + after), "\(inside)")
            }
        }
    }

    /// Inside the last Character of a run, the note is put at that run's end,
    /// which belongs to the run after it — or, at the verse's end, to the run
    /// the verse ends in.
    @Test func aNoteInsideARunsLastCharacterGoesToTheNextRun() {
        // תֹהוּ וָבֹהוּ: each word ends in a vav and its dagesh, one Character.
        let firstWord = "\u{05EA}\u{05B9}\u{05D4}\u{05D5}\u{05BC}"
        let text = firstWord + " \u{05D5}\u{05B8}\u{05D1}\u{05B9}\u{05D4}\u{05D5}\u{05BC}"
        let inside = firstWord.unicodeScalars.count - 1  // between ו and its dagesh
        let split = firstWord.count
        #expect(!LampVerseOffsets(text).isCharacterBoundary(scalar: inside))
        let opening = LampReaderFootnoteMarks.insertions(
            in: text, fromCharacter: 0, toCharacter: split, markedAt: [inside]
        )
        let closing = LampReaderFootnoteMarks.insertions(
            in: text, fromCharacter: split, toCharacter: text.count, markedAt: [inside]
        )
        #expect(opening.isEmpty)
        #expect(closing.map(\.location) == [0])

        // Inside the verse's last Character: after it, at the verse's end.
        let lastInside = text.unicodeScalars.count - 1
        let whole = LampReaderFootnoteMarks.insertions(
            in: text, fromCharacter: 0, toCharacter: text.count, markedAt: [lastInside]
        )
        #expect(scalars(marked(text, whole)) == scalars(text + "·"))
    }

    // MARK: Ranges: tags, the words of Jesus, Strong's words

    @Test(arguments: fixtures)
    func aTagAfterCombiningMarksCoversItsWord(_ fixture: Fixture) throws {
        // The word after the note: the tag a Strong's number or a red letter
        // would put on it.
        let space = try #require(fixture.after.dropFirst().firstIndex(of: " "))
        let word = String(fixture.after[fixture.after.index(after: fixture.after.startIndex)..<space])
        let start = fixture.offset + 1
        let end = start + word.unicodeScalars.count
        let offsets = LampVerseOffsets(fixture.text)

        let range = try #require(offsets.utf16Range(fromScalar: start, to: end))
        #expect(scalars((fixture.text as NSString).substring(with: range)) == scalars(word))
        #expect(offsets.wholeCharacters(fromScalar: start, to: end) == start..<end)
        #expect(offsets.substring(fromScalar: start, to: end).map(scalars) == scalars(word))
    }

    /// A tag whose ends fall inside Characters covers every Character it
    /// touches: its start back, its end on.
    @Test func aTagInsideCharactersCoversThemWhole() throws {
        let text = "בְּרֵאשִׁית בָּרָא אֱלֹהִים"
        let offsets = LampVerseOffsets(text)
        // בָּרָא is code points 12..<18: בָּ 12..<15, רָ 15..<17, א 17. A tag
        // from 13 (inside בָּ) to 16 (between ר and its qamats) covers
        // בָּרָ whole.
        #expect(!offsets.isCharacterBoundary(scalar: 13) && !offsets.isCharacterBoundary(scalar: 16))
        #expect(offsets.wholeCharacters(fromScalar: 13, to: 16) == 12..<17)
        let range = try #require(offsets.utf16Range(fromScalar: 13, to: 16))
        #expect(
            scalars((text as NSString).substring(with: range))
                == Array(text.unicodeScalars)[12..<17].map { $0 }
        )
        #expect(offsets.wholeCharacters(fromScalar: 12, to: 18) == 12..<18)

        let cafe = "The cafe\u{301} was"
        let cafeOffsets = LampVerseOffsets(cafe)
        // "cafe" without its accent: 4..<8 ends between e and U+0301.
        let cafeRange = try #require(cafeOffsets.utf16Range(fromScalar: 4, to: 8))
        #expect(scalars((cafe as NSString).substring(with: cafeRange)) == scalars("cafe\u{301}"))

        let family = "A \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} family"
        let familyOffsets = LampVerseOffsets(family)
        // Just the woman, in the middle of the family.
        let familyRange = try #require(familyOffsets.utf16Range(fromScalar: 4, to: 5))
        #expect((family as NSString).substring(with: familyRange) == "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")

        #expect(offsets.utf16Range(fromScalar: -1, to: 3) == nil)
        #expect(offsets.utf16Range(fromScalar: 0, to: offsets.scalarCount + 1) == nil)
        #expect(offsets.utf16Range(fromScalar: 5, to: 4) == nil)
    }

    /// The reader's own ranges — a highlight, a poetry run — are Characters,
    /// and reach the text view through the same counts.
    @Test func aCharacterRangeIsTheCharactersItNames() throws {
        let text = "בְּרֵאשִׁית בָּרָא אֱלֹהִים"
        let offsets = LampVerseOffsets(text)
        // בָּרָא is Characters 7..<10.
        let range = try #require(offsets.utf16Range(fromCharacter: 7, to: 10))
        #expect((text as NSString).substring(with: range) == "בָּרָא")
        #expect(offsets.utf16Range(fromCharacter: 0, to: text.count + 1) == nil)
    }

    /// A line marking Strong's words (the Septuagint section's Greek): spans
    /// in code points, widened, in order, without overlaps.
    @Test func aMarkedLinesSpansAreWholeCharacters() {
        let greek = "Ἐν ἀρχῇ ἦν ὁ λόγος".decomposedStringWithCanonicalMapping
        let offsets = LampVerseOffsets(greek)
        func span(_ word: String) -> Range<Int> {
            let decomposed = word.decomposedStringWithCanonicalMapping
            let scalarsOfGreek = Array(greek.unicodeScalars)
            let scalarsOfWord = Array(decomposed.unicodeScalars)
            let start = (0...(scalarsOfGreek.count - scalarsOfWord.count)).first {
                Array(scalarsOfGreek[$0..<($0 + scalarsOfWord.count)]) == scalarsOfWord
            }!
            return start..<(start + scalarsOfWord.count)
        }
        let logos = span("λόγος")
        let arche = span("ἀρχῇ")
        // λόγος tagged exactly; ἀρχῇ tagged from inside its first Character
        // to inside its last; one past the end; one overlapping λόγος.
        let found = offsets.wholeCharacterSpans([
            logos,
            (arche.lowerBound + 1)..<(arche.upperBound - 1),
            0..<(offsets.scalarCount + 1),
            (logos.lowerBound + 1)..<logos.upperBound,
        ])
        #expect(found == [arche, logos])
        let words = found.map { offsets.substring(fromScalar: $0.lowerBound, to: $0.upperBound)! }
        #expect(words.map(scalars) == ["ἀρχῇ", "λόγος"].map { scalars($0.decomposedStringWithCanonicalMapping) })
    }
}
