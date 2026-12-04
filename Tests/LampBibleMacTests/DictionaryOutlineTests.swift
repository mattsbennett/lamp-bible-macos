import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// A lexicon entry drawn as its outline: the source's own labels, indented
/// by depth, and every passage of a printed list reachable from its label.
struct DictionaryOutlineTests {
    private func entry(_ senses: [LampDictionarySense]) -> LampDictionaryResult {
        LampDictionaryResult(
            entryID: "e", moduleID: "lexicon", moduleName: "Lexicon",
            key: "H1", lemma: "א", senses: senses
        )
    }

    @Test func aLabelledOutlineShowsItsOwnLabelsAndNoNumbers() {
        let result = entry([
            LampDictionarySense(definition: "head"),
            LampDictionarySense(label: "Qal", children: [
                LampDictionarySense(label: "1.", definition: "go", children: [
                    LampDictionarySense(label: "a.", definition: "walk"),
                ]),
                LampDictionarySense(label: " ", definition: "unmarked"),
            ]),
        ])
        let marks = DictionaryOutlineMarks.marks(for: result)
        #expect(result.outline.map(\.depth) == [0, 0, 1, 2, 1])
        #expect(marks.map { $0?.text } == [nil, "Qal", "1.", "a.", nil])
        #expect(marks.allSatisfy { $0?.isNumber != true })
    }

    @Test func anUnlabelledLexiconIsNumberedAsBefore() {
        let several = entry([
            LampDictionarySense(definition: "one"),
            LampDictionarySense(definition: "two"),
        ])
        #expect(DictionaryOutlineMarks.marks(for: several) == [
            .init(text: "1", isNumber: true), .init(text: "2", isNumber: true),
        ])
        #expect(DictionaryOutlineMarks.marks(for: entry([LampDictionarySense(definition: "one")])) == [nil])
        #expect(DictionaryOutlineMarks.popoverHeading(for: several, at: 1) == "Sense 2")
    }

    @Test func aPopoverHeadsItsTopLevelSensesByTheirLabels() {
        let result = entry([
            LampDictionarySense(label: "Qal", definition: "go"),
            LampDictionarySense(label: "Niph.", definition: "be gone"),
        ])
        #expect(DictionaryOutlineMarks.popoverHeading(for: result, at: 1) == "Niph.")
        #expect(DictionaryOutlineMarks.popoverHeading(for: result, at: 2) == nil)
    }

    @Test func deepLevelsStillSitInFromTheirParentsByLess() {
        #expect(DictionaryOutlineMarks.indent(forDepth: 0) == 0)
        #expect(DictionaryOutlineMarks.indent(forDepth: 2) == 50)
        #expect(DictionaryOutlineMarks.indent(forDepth: 4) == 100)
        #expect(DictionaryOutlineMarks.indent(forDepth: 5) == 110)
        #expect(DictionaryOutlineMarks.indent(forDepth: 8) == 140)
    }

    @Test func everyPassageOfAPrintedListIsReachableFromItsLabel() throws {
        let text = "as in 7:21, 28 and elsewhere"
        let first = LampScriptureLink(text: "7:21, 28", startReference: 27_007_021)
        let second = LampScriptureLink(text: "7:21, 28", startReference: 27_007_028, endReference: 27_007_029)
        let placed = ScriptureLinkPlacement.place([first, second], in: text)
        #expect(placed.count == 1)
        #expect(placed.first?.links == [first, second])
        #expect(placed.first.map { String(text[$0.range]) } == "7:21, 28")

        let url = try #require(LampScriptureLink.inlineURL(listing: [first, second]))
        #expect(url.host == LampScriptureLink.passageListHost)
        let passages = LampScriptureLink.passages(fromListURL: url)
        #expect(passages.map(\.startReference) == [27_007_021, 27_007_028])
        #expect(passages.map(\.endReference) == [nil, 27_007_029])
    }

    @Test func citationsWrittenAlikeEachKeepTheirOwnPlace() {
        // A verse written "1,5", as some lexicons do, is one passage: two
        // such citations link each where it stands, as they always did.
        let text = "Gn 1,5; Ex 1,5"
        let genesis = LampScriptureLink(text: "1,5", startReference: 1_001_005)
        let exodus = LampScriptureLink(text: "1,5", startReference: 2_001_005)
        let placed = ScriptureLinkPlacement.place([genesis, exodus], in: text)
        #expect(placed.map(\.links) == [[genesis], [exodus]])
        #expect(placed.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [3, 11])
    }

    @Test func aLabelPrintedTwiceStillLinksEachPlaceToItsOwnPassage() {
        let text = "v. 5 here, and v. 5 there"
        let first = LampScriptureLink(text: "v. 5", startReference: 1_001_005)
        let second = LampScriptureLink(text: "v. 5", startReference: 1_002_005)
        let placed = ScriptureLinkPlacement.place([first, second], in: text)
        #expect(placed.map(\.links) == [[first], [second]])
        #expect(LampScriptureLink.inlineURL(listing: [first]) == first.inlineURL)
    }

    @Test func linksPrintedApartAreOneEntryForEachLabel() {
        let a = LampScriptureLink(text: "7:21, 28", startReference: 27_007_021)
        let b = LampScriptureLink(text: "8:1", startReference: 27_008_001)
        let c = LampScriptureLink(text: "7:21, 28", startReference: 27_007_028)
        #expect(ScriptureLinkPlacement.groupedByLabel([a, b, c]) == [[a, c], [b]])
    }

    @Test func aListURLReadsNothingFromAnotherURL() throws {
        let single = try #require(LampScriptureLink(startReference: 1_001_001).inlineURL)
        #expect(LampScriptureLink.passages(fromListURL: single).isEmpty)
        let bad = try #require(URL(string: "lampbible://passages?passage=1-2-3&passage=x&passage=5"))
        #expect(LampScriptureLink.passages(fromListURL: bad).map(\.startReference) == [5])
    }

    // A lexicon's links, placed by the words core says each marks.

    @Test func anAnnotationGoesOnItsOwnWordsNotTheFirstThatMatch() {
        // WSD's H53: the second "10" (1 Kgs 15:10) landed inside "9(10)".
        let text = "1 Kgs 15:9(10), and 10 again"
        let start = text.unicodeScalars.count - " again".unicodeScalars.count - 2
        let link = LampScriptureLink(
            text: "10", startReference: 11_015_010,
            annotation: 1, field: .definition, range: start..<(start + 2)
        )
        let placed = ScriptureLinkPlacement.place([link], in: text, field: .definition)
        #expect(placed.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [start])
    }

    @Test func twoAnnotationsPrintedAlikeEachOpenTheirOwnPassages() {
        let text = "Dn 7:21, 28; so Mt 7:21, 28"
        func list(_ annotation: Int, _ book: Int, at start: Int) -> [LampScriptureLink] {
            [21, 28].map {
                LampScriptureLink(
                    text: "7:21, 28", startReference: book * 1_000_000 + 7_000 + $0,
                    annotation: annotation, field: .definition, range: start..<(start + 8)
                )
            }
        }
        let daniel = list(0, 27, at: 3), matthew = list(1, 40, at: 19)
        let placed = ScriptureLinkPlacement.place(daniel + matthew, in: text, field: .definition)
        #expect(placed.map(\.links) == [daniel, matthew])
        #expect(placed.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [3, 19])
    }

    @Test func aLinkInAnotherFieldIsLeftToThatField() {
        let link = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .usage, range: 0..<4)
        #expect(ScriptureLinkPlacement.place([link], in: "3:16", field: .definition).isEmpty)
        #expect(ScriptureLinkPlacement.place([link], in: "3:16", field: .usage).map(\.links) == [[link]])
    }

    @Test func aLabelBeforeTheFieldMovesItsRangeAlong() {
        let text = "Usage: see 3:16"
        let link = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .usage, range: 4..<8)
        let placed = ScriptureLinkPlacement.place([link], in: text, field: .usage, offset: "Usage: ".unicodeScalars.count)
        #expect(placed.map { String(text[$0.range]) } == ["3:16"])
    }

    @Test func anAnnotationWithoutARangeIsFoundByItsWordsAndJoinsNoOther() {
        let text = "see 3:16"
        let first = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .definition)
        let second = LampScriptureLink(text: "3:16", startReference: 62_003_016, annotation: 1, field: .definition)
        let placed = ScriptureLinkPlacement.place([first, second], in: text, field: .definition)
        #expect(placed.map(\.links) == [[first]])
        let past = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .definition, range: 4..<40)
        #expect(ScriptureLinkPlacement.place([past], in: text, field: .definition).map(\.links) == [[past]])
    }

    @Test func linksPrintedApartAreOneEntryForEachAnnotation() {
        let a = LampScriptureLink(text: "7:21", startReference: 27_007_021, annotation: 0)
        let b = LampScriptureLink(text: "7:21", startReference: 40_007_021, annotation: 1)
        let c = LampScriptureLink(text: "7:28", startReference: 27_007_028, annotation: 0)
        #expect(ScriptureLinkPlacement.groupedByLabel([a, b, c]) == [[a, c], [b]])
    }

    @Test func anAnnotationWhosePlaceIsTakenIsNotMovedToOtherWords() {
        let text = "Jn 3:16 and later Jn 3:16"
        let short = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .definition, range: 3..<7)
        let long = LampScriptureLink(text: "Jn 3:16", startReference: 43_003_017, annotation: 1, field: .definition, range: 0..<7)
        let placed = ScriptureLinkPlacement.place([short, long], in: text, field: .definition)
        #expect(placed.map(\.links) == [[short]])
    }

    @Test func aLinkNoFieldTakesIsPrintedAfterTheSense() {
        // A usage annotation with no place, whose words stand only in the
        // definition, was hidden: the words were there, so it wasn't listed.
        let usage = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .usage)
        let placedOne = LampScriptureLink(text: "1:1", startReference: 43_001_001, annotation: 1, field: .definition, range: 4..<7)
        let reference = LampScriptureLink(startReference: 1_001_001)
        let drawn: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] = [
            (.definition, "see 1:1 and 3:16", 0), (.usage, "Usage: often", 7),
        ]
        let left = ScriptureLinkPlacement.layout([usage, placedOne, reference], drawing: drawn).unplaced
        #expect(left.map(\.startReference) == [43_003_016, 1_001_001])
    }

    @Test func aRangeEndingInsideACharacterIsFoundByItsWordsInstead() {
        // "\r\n" is one character: a range ending between them can't be drawn.
        let text = "see 3:16\r\nand more"
        let inside = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .definition, range: 4..<9)
        let placed = ScriptureLinkPlacement.place([inside], in: text, field: .definition)
        #expect(placed.map { String(text[$0.range]) } == ["3:16"])
        let layout = ScriptureLinkPlacement.layout([inside], drawing: [(.definition, text, 0)])
        #expect(layout.unplaced.isEmpty)
        #expect(layout.drawn(.definition)?.placed.count == 1)
    }

    @Test func manyRangesResolveInAnyOrder() {
        let text = "a 1:1 b 2:2 c 3:3"
        let resolved = ScriptureLinkPlacement.stringRanges(of: [14..<17, nil, 2..<5, 6..<7, 15..<99, 4..<4], after: 0, in: text)
        #expect(resolved.map { $0.map { String(text[$0]) } } == ["3:3", nil, "1:1", "b", nil, nil])
        let shifted = ScriptureLinkPlacement.stringRanges(of: [0..<3], after: 2, in: text)
        #expect(shifted.map { $0.map { String(text[$0]) } } == ["1:1"])
    }

    // Entry links (a Strong's number) placed with the passages.

    @Test func anEntryLinkStaysOnItsWordsWhereverThePassagesGo() {
        // WSD's G1453: once the passage "15" went on its own words, an
        // earlier unmarked "1537" was free, and the entry link took it.
        let text = "1537 in 15:3; from ek (1537)"
        let passage = LampScriptureLink(text: "15", startReference: 40_015_003, annotation: 0, field: .derivation, range: 8..<10)
        let entry = LampDictionaryLink(text: "1537", key: "G1537", field: .derivation, range: 23..<27)
        let placed = ScriptureLinkPlacement.placeAll([passage], entryLinks: [entry], in: text, field: .derivation, offset: 0)
        #expect(placed.passages.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [8])
        #expect(placed.entries.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [23])
    }

    @Test func anEntryLinkWithoutAPlaceIsFoundByItsWordsInThePlacesLeft() {
        let text = "G25 and G25"
        let passage = LampScriptureLink(text: "G25", startReference: 1_001_001)
        let entry = LampDictionaryLink(text: "G25", key: "G25")
        let placed = ScriptureLinkPlacement.placeAll([passage], entryLinks: [entry], in: text, field: .definition, offset: 0)
        #expect(placed.entries.map { text.distance(from: text.startIndex, to: $0.range.lowerBound) } == [8])
    }

    @Test func entryLinksNoFieldTakesArePrintedAfterTheSense() {
        let elsewhere = LampDictionaryLink(text: "G26", key: "G26", field: .usage, range: 0..<3)
        let placedOne = LampDictionaryLink(text: "G25", key: "G25", field: .definition, range: 5..<8)
        let unwritten = LampDictionaryLink(key: "G27")
        let drawn: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] = [(.definition, "from G25 and G26", 0)]
        let layout = ScriptureLinkPlacement.layout([], entryLinks: [elsewhere, placedOne, unwritten], drawing: drawn)
        #expect(layout.unplacedEntries.map(\.key) == ["G26", "G27"])
        #expect(layout.drawn(.definition)?.placedEntries.map(\.link.key) == ["G25"])
    }

    @Test func wordsAreNeverFoundInTheHeadingBeforeAField() {
        let entry = LampDictionaryLink(text: "Derivation", key: "G1")
        let passage = LampScriptureLink(text: "Usage", startReference: 1_001_001)
        let drawn: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] = [
            (.derivation, "Derivation: from a root", 12), (.usage, "Usage: often", 7),
        ]
        let layout = ScriptureLinkPlacement.layout([passage], entryLinks: [entry], drawing: drawn)
        #expect(layout.unplacedEntries.map(\.key) == ["G1"])
        #expect(layout.unplaced.map(\.startReference) == [1_001_001])
    }


    @Test func aHiddenShortDefinitionsLinkIsNeverMovedOntoTheDefinition() {
        // "See John 3:16…" isn't drawn: the definition opens with it. Its
        // link to John repeats the definition's and is dropped; its link to
        // 1 John, which the definition doesn't give, is printed after, not
        // put on the definition's second "3:16".
        let definition = "See John 3:16; 1 Jn 3:16 and more"
        let shortJohn = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .shortDefinition, range: 9..<13)
        let shortOther = LampScriptureLink(text: "3:16", startReference: 62_003_017, annotation: 1, field: .shortDefinition, range: 9..<13)
        let ownJohn = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 2, field: .definition, range: 9..<13)
        let ownFirstJohn = LampScriptureLink(text: "3:16", startReference: 62_003_016, annotation: 3, field: .definition, range: 20..<24)
        let shortEntry = LampDictionaryLink(text: "G25", key: "G25", field: .shortDefinition, range: 0..<3)
        let drawn: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] = [(.definition, definition, 0)]
        let layout = ScriptureLinkPlacement.layout(
            [shortJohn, shortOther, ownJohn, ownFirstJohn], entryLinks: [shortEntry], drawing: drawn
        )
        #expect(layout.drawn(.definition)?.placed.map { $0.links.map(\.startReference) } == [[43_003_016], [62_003_016]])
        #expect(layout.unplaced.map(\.startReference) == [62_003_017])
        #expect(layout.unplacedEntries.map(\.key) == ["G25"])
    }

    @Test func aShortDefinitionThatIsDrawnKeepsItsLinks() {
        let link = LampScriptureLink(text: "3:16", startReference: 43_003_016, annotation: 0, field: .shortDefinition, range: 0..<4)
        #expect(ScriptureLinkPlacement.placeable([link], drawing: [.shortDefinition, .definition]) == [link])
    }

    @Test func aListWithoutWordsGoesPassageByPassage() {
        let text = "see John 3:16 and Romans 8:1"
        let john = LampScriptureLink(startReference: 43_003_016, annotation: 0)
        let romans = LampScriptureLink(startReference: 45_008_001, annotation: 0)
        let placed = ScriptureLinkPlacement.place([john, romans], in: text, field: .definition)
        #expect(!placed.isEmpty)
        #expect(placed.allSatisfy { $0.links.count == 1 })
        #expect(ScriptureLinkPlacement.groupedByLabel([john, romans]).map(\.count) == [1, 1])
    }

    @Test func onlyTheSameKeyAndWordsCountAsARepeat() {
        let hidden = LampDictionaryLink(text: "B:C", key: "A", field: .shortDefinition)
        let own = LampDictionaryLink(text: "C", key: "A:B", field: .definition)
        let kept = ScriptureLinkPlacement.placeable([hidden, own], drawing: [.definition])
        #expect(kept.map(\.key) == ["A", "A:B"])
        let repeated = LampDictionaryLink(text: "C", key: "A:B", field: .shortDefinition)
        #expect(ScriptureLinkPlacement.placeable([repeated, own], drawing: [.definition]).map(\.field) == [.definition])
    }

    @Test func aListTheDefinitionGivesOnlyPartOfIsListedWhole() {
        let first = LampScriptureLink(text: "7:21, 28", startReference: 27_007_021, annotation: 0, field: .shortDefinition)
        let second = LampScriptureLink(text: "7:21, 28", startReference: 27_007_028, annotation: 0, field: .shortDefinition)
        let own = LampScriptureLink(text: "7:21, 28", startReference: 27_007_021, annotation: 1, field: .definition)
        #expect(ScriptureLinkPlacement.placeable([first, second, own], drawing: [.definition]) == [first, second, own])
        let wholeOwn = LampScriptureLink(text: "7:21, 28", startReference: 27_007_028, annotation: 1, field: .definition)
        #expect(ScriptureLinkPlacement.placeable([first, second, own, wholeOwn], drawing: [.definition]) == [own, wholeOwn])
    }

    @Test func neighboursSharingASpaceDoNotCollide() {
        let text = "Jn 3:16 Rom 8:1"
        let john = LampScriptureLink(text: "Jn 3:16", startReference: 43_003_016, annotation: 0, field: .definition, range: 0..<8)
        let romans = LampScriptureLink(text: "Rom 8:1", startReference: 45_008_001, annotation: 1, field: .definition, range: 7..<15)
        let placed = ScriptureLinkPlacement.place([john, romans], in: text, field: .definition)
        #expect(placed.map { String(text[$0.range]) } == ["Jn 3:16", "Rom 8:1"])
    }

    @Test func aRangeTakingTheCROfALineBreakStaysOnItsOwnWords() {
        let text = "3:16 and see 3:16\r\nmore"
        let link = LampScriptureLink(text: "3:16", startReference: 62_003_016, annotation: 0, field: .definition, range: 13..<18)
        let placed = ScriptureLinkPlacement.place([link], in: text, field: .definition)
        #expect(placed.map { text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: $0.range.lowerBound) } == [13])
    }

    @Test func neighboursSharingAZeroWidthSpaceDoNotCollide() {
        let text = "Jn 3:16\u{200B}Rom 8:1"
        let john = LampScriptureLink(text: "Jn 3:16", startReference: 43_003_016, annotation: 0, field: .definition, range: 0..<8)
        let romans = LampScriptureLink(text: "Rom 8:1", startReference: 45_008_001, annotation: 1, field: .definition, range: 7..<15)
        #expect(ScriptureLinkPlacement.place([john, romans], in: text, field: .definition).count == 2)
    }
}
