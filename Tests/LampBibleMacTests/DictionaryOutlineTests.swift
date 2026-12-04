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
}
