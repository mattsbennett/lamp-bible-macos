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
        ReaderVerseLayout(offsets: verse, poetry: nil, footnoteOffsets: offsets).footnoteInsertions()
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

    @Test(arguments: fixtures)
    func aNoteAfterCombiningMarksLandsAfterItsWord(_ fixture: Fixture) {
        #expect(fixture.offset > fixture.before.count, "a fixture whose two counts differ")
        let found = placed(fixture.text, markedAt: [fixture.offset])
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
        let found = placed(fixture.text, markedAt: [fixture.offset, second])
        #expect(found.map(\.index) == [1, 0])
        #expect(scalars(marked(fixture.text, found)) == scalars(fixture.before + "·" + secondWord + "·" + rest))
    }

    /// A note after the verse's last word, one past its last code point, as
    /// the BSB marks many: placed by Character it is past the end and dropped.
    @Test(arguments: fixtures)
    func aNoteAfterTheLastWordIsKept(_ fixture: Fixture) {
        let found = placed(fixture.before, markedAt: [fixture.offset])
        #expect(scalars(marked(fixture.before, found)) == scalars(fixture.before + "·"))
    }

    /// A verse drawn in two lines, the second after its first word: the
    /// note's offset a code point, it lands after its word in the second
    /// line, and the drawn verse breaks at the space between the lines.
    @Test(arguments: fixtures)
    func aNoteInALaterLineLandsAfterItsWord(_ fixture: Fixture) throws {
        let firstSpace = try #require(fixture.before.firstIndex(of: " "))
        let secondLine = fixture.before[...firstSpace].unicodeScalars.count
        let lines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: secondLine, indent: 2)]
        let layout = laidOut(fixture.text, lines: lines, markedAt: [fixture.offset])
        let space = fixture.before[..<firstSpace].utf16.count
        #expect(layout.lines == [ReaderVerseLayout.Line(start: space + 1, replacesJoiningSpace: true, indent: 2, stanzaBreak: false)])
        #expect(scalars(marked(fixture.text, layout.footnoteInsertions()))
            == scalars(fixture.before + "·" + fixture.after))
    }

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
            let insertions = layout.footnoteInsertions()
            #expect(insertions.map(\.location) == [fixture.before.utf16.count], "stored at \(stored)")
            #expect(scalars(marked(fixture.text, insertions)) == scalars(fixture.before + "·" + fixture.after))
            // Drawn: the numeral, then the break, then the next line.
            let drawn = NSMutableAttributedString(string: fixture.text)
            layout.draw(into: drawn, base: NSParagraphStyle.default)
            #expect(scalars(marked(drawn.string, insertions))
                == scalars(fixture.before + "·\n" + fixture.after.dropFirst()))
        }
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
                #expect(offsets.characterEnd(atOrAfterScalar: start + into) == start + inside.unicodeScalars.count)

                let found = placed(text, markedAt: [start + into])
                #expect(scalars(marked(text, found)) == scalars(before + inside + "·" + after), "\(inside)")
            }
        }
    }

    /// Inside the last Character of a line, the note is put at that
    /// Character's end, which stays on the line, ahead of the break; inside
    /// the verse's last Character, at the verse's end.
    @Test func aNoteInsideALinesLastCharacterStaysOnThatLine() {
        // תֹהוּ וָבֹהוּ: each word ends in a vav and its dagesh, one Character.
        let firstWord = "\u{05EA}\u{05B9}\u{05D4}\u{05D5}\u{05BC}"
        let rest = " \u{05D5}\u{05B8}\u{05D1}\u{05B9}\u{05D4}\u{05D5}\u{05BC}"
        let text = firstWord + rest
        let inside = firstWord.unicodeScalars.count - 1  // between ו and its dagesh
        #expect(!LampVerseOffsets(text).isCharacterBoundary(scalar: inside))
        let lines = [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: firstWord.unicodeScalars.count + 1, indent: 2)]
        let layout = laidOut(text, lines: lines, markedAt: [inside])
        #expect(layout.footnoteInsertions().map(\.location) == [firstWord.utf16.count])
        #expect(scalars(marked(text, layout.footnoteInsertions())) == scalars(firstWord + "·" + rest))

        // Inside the verse's last Character: after it, at the verse's end.
        let lastInside = text.unicodeScalars.count - 1
        let whole = laidOut(text, lines: lines, markedAt: [lastInside]).footnoteInsertions()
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

    @Test func anOldImportsVerseIsReadByCharacters() throws {
        let verse = hebrewVerse(countingCharacters: true)
        let offsets = LampVerseOffsets(verse.text)
        #expect(LampVerseOffsetUnits.countsCharacters(verse.annotations, in: offsets))

        let moved = LampVerseOffsetUnits.inCodePoints(verse.annotations, in: offsets)
        let words = try moved.map { try #require(offsets.substring(fromScalar: $0.startOffset, to: $0.endOffset)) }
        #expect(words == ["בָּרָא", "אֱלֹהִים"])
        #expect(moved.map(\.strongs) == ["H1254", "H430"])

        let marks = LampVerseOffsetUnits.footnoteOffsets([verse.note], taggedBy: verse.annotations, in: offsets)
        #expect(marks == [verse.before.unicodeScalars.count])
        let found = placed(offsets, markedAt: marks)
        #expect(scalars(marked(verse.text, found)) == scalars(verse.before + "·" + verse.after))
    }

    @Test func aNewImportsVerseIsReadByCodePoints() throws {
        let verse = hebrewVerse(countingCharacters: false)
        let offsets = LampVerseOffsets(verse.text)
        #expect(!LampVerseOffsetUnits.countsCharacters(verse.annotations, in: offsets))
        #expect(LampVerseOffsetUnits.inCodePoints(verse.annotations, in: offsets) == verse.annotations)

        let marks = LampVerseOffsetUnits.footnoteOffsets([verse.note], taggedBy: verse.annotations, in: offsets)
        #expect(marks == [verse.note])
        let found = placed(offsets, markedAt: marks)
        #expect(scalars(marked(verse.text, found)) == scalars(verse.before + "·" + verse.after))
    }

    /// Where the tags cannot tell, the verse is read as written.
    @Test func aVerseItsTagsCannotPlaceIsReadAsWritten() {
        let old = hebrewVerse(countingCharacters: true)
        let offsets = LampVerseOffsets(old.text)
        // No tag carries its words: a verse with notes and no tags.
        let wordless = old.annotations.map {
            LampVerseAnnotation(kind: $0.kind, startOffset: $0.startOffset, endOffset: $0.endOffset, strongs: $0.strongs)
        }
        #expect(!LampVerseOffsetUnits.countsCharacters(wordless, in: offsets))
        #expect(!LampVerseOffsetUnits.countsCharacters([], in: offsets))
        #expect(LampVerseOffsetUnits.footnoteOffsets([old.note], taggedBy: [], in: offsets) == [old.note])

        // Every Character one code point: the two counts are one.
        let plain = "In the beginning God created"
        let tag = LampVerseAnnotation(kind: "strongs", startOffset: 3, endOffset: 6, text: "the", strongs: "H1")
        #expect(!LampVerseOffsetUnits.countsCharacters([tag], in: LampVerseOffsets(plain)))

        // A tag before the first combining mark reads both ways.
        let cafe = "The cafe\u{301} was"
        let early = LampVerseAnnotation(kind: "added", startOffset: 0, endOffset: 3, text: "The")
        #expect(!LampVerseOffsetUnits.countsCharacters([early], in: LampVerseOffsets(cafe)))

        // One tag reads by Characters, another by neither.
        let mixed = [
            old.annotations[0],
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 2, text: "אֱלֹהִים", strongs: "H430"),
        ]
        #expect(!LampVerseOffsetUnits.countsCharacters(mixed, in: offsets))
    }

    /// Decomposed Greek imported in Characters, as the phone's case.
    @Test func anOldImportsDecomposedGreekIsReadByCharacters() throws {
        let text = "Ἐν ἀρχῇ ἦν ὁ λόγος".decomposedStringWithCanonicalMapping
        let word = "λόγος".decomposedStringWithCanonicalMapping
        let characterStart = text.count - word.count
        let tag = LampVerseAnnotation(
            kind: "strongs", startOffset: characterStart, endOffset: text.count, text: word, strongs: "G3056"
        )
        let offsets = LampVerseOffsets(text)
        #expect(LampVerseOffsetUnits.countsCharacters([tag], in: offsets))
        let moved = try #require(LampVerseOffsetUnits.inCodePoints([tag], in: offsets).first)
        #expect(offsets.substring(fromScalar: moved.startOffset, to: moved.endOffset).map(scalars) == scalars(word))
        #expect(moved.endOffset == offsets.scalarCount)
    }

    // MARK: Codex round 1

    /// The verse with each note's numeral put in where the reader puts it.
    private func numbered(_ text: String, _ insertions: [LampReaderFootnoteMarks.Insertion]) -> String {
        let result = NSMutableAttributedString(string: text)
        for insertion in insertions {
            result.insert(NSAttributedString(string: String(insertion.index + 1)), at: insertion.location)
        }
        return result.string
    }

    /// Notes at one place read in their order, 1 2 3 4, as the KJV's four
    /// unmarked notes at the end of Genesis 1:20 are given one place.
    @Test func notesAtOnePlaceKeepTheirOrder() {
        let verse = "In the beginning God created."
        let atAWord = placed(verse, markedAt: [3, 3, 3, 3])
        #expect(numbered(verse, atAWord) == "In 1234the beginning God created.")

        let end = verse.unicodeScalars.count
        let atTheEnd = placed(verse, markedAt: [end, end, end, end])
        #expect(numbered(verse, atTheEnd) == verse + "1234")

        // One inside é and one after it: drawn at one place, in order.
        let cafe = "The cafe\u{301} was"
        let snapped = placed(cafe, markedAt: [8, 9])
        #expect(scalars(numbered(cafe, snapped)) == scalars("The cafe\u{301}12 was"))
    }

    /// Two Strong's tags that widen onto one word are one lookup with both
    /// keys.
    @Test func strongsTagsWideningOntoOneWordAreOneGroup() {
        let text = "e\u{301}x y"
        let offsets = LampVerseOffsets(text)
        let groups = offsets.strongsSegments([
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 1, strongs: "G1"),
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 2, strongs: "G2"),
            LampVerseAnnotation(kind: "strongs", startOffset: 3, endOffset: 4, strongs: "G3"),
            LampVerseAnnotation(kind: "added", startOffset: 3, endOffset: 4),
            LampVerseAnnotation(kind: "strongs", startOffset: 4, endOffset: 9, strongs: "G4"),
        ])
        #expect(groups.map(\.scalars) == [0..<2, 3..<4])
        #expect(groups.map { $0.annotations.compactMap(\.strongs) } == [["G1", "G2"], ["G3"]])
        #expect(groups.map(\.word) == [0..<2, 3..<4])
    }

    /// Two spans meeting inside a letter overlap once widened; the line
    /// marks them as one, every Character either covers.
    @Test func spansMeetingInsideALetterAreMarkedAsOne() {
        let offsets = LampVerseOffsets("e\u{301}x z")
        #expect(offsets.wholeCharacterSpans([0..<1, 1..<3]) == [0..<3])
        // Touching only at a boundary, two marks side by side.
        #expect(offsets.wholeCharacterSpans([0..<2, 2..<3]) == [0..<2, 2..<3])
        #expect(offsets.wholeCharacterSpans([4..<5, 0..<1, 1..<3]) == [0..<3, 4..<5])
    }

    /// In a verse counted in Characters, a mark outside the text is left out
    /// rather than clamped beside the wrong words; core's mark at the
    /// code-point length, given a note no mark names, stays.
    @Test func anOldImportsMarkOutsideTheTextIsLeftOut() {
        let verse = hebrewVerse(countingCharacters: true)
        let offsets = LampVerseOffsets(verse.text)
        #expect(LampVerseOffsetUnits.countsCharacters(verse.annotations, in: offsets))
        let stored = [-1, verse.note, offsets.characterCount + 1, offsets.scalarCount]
        #expect(offsets.characterCount + 1 < offsets.scalarCount)
        let marks = LampVerseOffsetUnits.footnoteOffsets(stored, taggedBy: verse.annotations, in: offsets)
        #expect(marks == [-1, verse.before.unicodeScalars.count, -1, offsets.scalarCount])

        let found = placed(offsets, markedAt: marks)
        // Neither drawn nor numbered, as core places them (0090) and the
        // phone numbers them: the two drawn are 1 and 2.
        #expect(found.map(\.index) == [1, 0])
        #expect(scalars(numbered(verse.text, found)) == scalars(verse.before + "1" + verse.after + "2"))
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
                String(insertion.index + 1),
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

    /// Two Strong's tags meeting inside a letter: the Character they share is
    /// looked up by both keys, what the second covers alone by its own.
    @Test func strongsTagsSharingACharacterLookUpBothThere() {
        let offsets = LampVerseOffsets("e\u{301}x")
        let segments = offsets.strongsSegments([
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 1, strongs: "G1"),
            LampVerseAnnotation(kind: "strongs", startOffset: 1, endOffset: 3, strongs: "G2"),
        ])
        #expect(segments.map(\.scalars) == [0..<2, 2..<3])
        #expect(segments.map { $0.annotations.compactMap(\.strongs) } == [["G1", "G2"], ["G2"]])
        #expect(segments.map(\.word) == [0..<3, 0..<3])
    }

    /// Numbered by where each mark is drawn, then, at one place, as stored:
    /// two notes snapped onto one place keep their stored order. A mark no
    /// text holds is not drawn, and not numbered.
    @Test func notesAreNumberedByWhereTheyAreDrawnThenAsStored() {
        func drawnOrder(_ text: String, _ marks: [Int]) -> [Int] {
            ReaderVerseLayout(offsets: LampVerseOffsets(text), poetry: nil, footnoteOffsets: marks).footnotes.map(\.index)
        }
        #expect(drawnOrder("e\u{301}", [2, 1]) == [0, 1])
        #expect(drawnOrder("abcdef", [5, 3, 3]) == [1, 2, 0])
        #expect(drawnOrder("abcdef", [-1, 2]) == [1], "one no text holds is left out")
    }

    /// In a verse read by Characters, a tag with a bound outside the text is
    /// left out, not clamped onto the first letter.
    @Test func anOldImportsTagOutsideTheTextIsLeftOut() {
        let verse = hebrewVerse(countingCharacters: true)
        let offsets = LampVerseOffsets(verse.text)
        let stray = LampVerseAnnotation(kind: "added", startOffset: -1, endOffset: 1)
        let past = LampVerseAnnotation(kind: "added", startOffset: 2, endOffset: offsets.characterCount + 1)
        let moved = LampVerseOffsetUnits.inCodePoints(verse.annotations + [stray, past], in: offsets)
        #expect(moved.count == verse.annotations.count)
        #expect(!moved.contains { $0.kind == "added" })
    }

    /// The edge 0090 accepts: an old import's verse with no tag carrying its
    /// words is read as written, in code points, so a note after a
    /// decomposed accent stands one Character early per extra code point
    /// before it — here before the r, not after it — until it is imported
    /// again.
    @Test func anUntaggedOldImportIsReadAsWritten() {
        let text = "Cafe\u{301} noir"
        let offsets = LampVerseOffsets(text)
        let stored = text.count  // the old import's end of the verse, in Characters
        let marks = LampVerseOffsetUnits.footnoteOffsets([stored], taggedBy: [], in: offsets)
        #expect(marks == [stored])
        let found = placed(offsets, markedAt: marks)
        #expect(scalars(numbered(text, found)) == scalars("Cafe\u{301} noi1r"))
    }

    /// Record 0098's first edge: core fills a tag's missing `text` from the
    /// verse by its offsets as code points, so that text always fits code
    /// points. In an old import's verse with combining marks, one tag
    /// storing words that fit Characters and one storing none, only the
    /// stored words count, and the verse is read by Characters.
    @Test func onlyStoredWordsDecideAnOldImport() throws {
        let verse = hebrewVerse(countingCharacters: true)
        let offsets = LampVerseOffsets(verse.text)
        let stored = verse.annotations[0]
        let bare = verse.annotations[1]
        // As core's verseAnnotations gives a tag with no stored words: cut
        // by code points at offsets that count Characters.
        let filled = try #require(offsets.substring(fromScalar: bare.startOffset, to: bare.endOffset))
        #expect(filled != bare.text, "the cut misses the word, as in an old import")
        let cut = LampVerseAnnotation(
            kind: bare.kind, startOffset: bare.startOffset, endOffset: bare.endOffset,
            text: filled, strongs: bare.strongs, textIsStored: false
        )
        #expect(stored.textIsStored && !cut.textIsStored)
        let annotations = [stored, cut]
        #expect(LampVerseOffsetUnits.countsCharacters(annotations, in: offsets))

        let marks = LampVerseOffsetUnits.footnoteOffsets([verse.note], taggedBy: annotations, in: offsets)
        #expect(marks == [verse.before.unicodeScalars.count])
        let moved = LampVerseOffsetUnits.inCodePoints(annotations, in: offsets)
        let words = try moved.map { try #require(offsets.substring(fromScalar: $0.startOffset, to: $0.endOffset)) }
        #expect(words == ["בָּרָא", "אֱלֹהִים"])
        #expect(moved.map(\.textIsStored) == [true, false], "moved, each keeps whether its words are stored")

        // Only cut words: nothing stored to judge by, so read as written.
        #expect(!LampVerseOffsetUnits.countsCharacters([cut], in: offsets))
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
                String(insertion.index + 1),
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

    /// A tag whose only key the reader suppresses (H853) takes no part in a
    /// lookup, and cannot widen another key's word.
    @Test func aSuppressedKeyDoesNotWidenAnotherKeysWord() {
        let offsets = LampVerseOffsets("e\u{301}x")
        let segments = offsets.strongsSegments([
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 1, strongs: "G1"),
            LampVerseAnnotation(kind: "strongs", startOffset: 1, endOffset: 3, strongs: "H853"),
        ])
        #expect(segments.map(\.scalars) == [0..<2])
        #expect(segments.map(\.word) == [0..<2])
        #expect(segments.map { $0.annotations.compactMap(\.strongs) } == [["G1"]])
    }
}

