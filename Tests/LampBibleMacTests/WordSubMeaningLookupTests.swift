import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A word's lettered number (`subKey`) rides with its lookup from the reader
/// or the verse pane to the dictionary, which opens at what it picks.
struct WordSubMeaningLookupTests {
    @Test func aLookupLinkCarriesTheWordsLetteredNumbersAsTheyAreWritten() throws {
        let link = try #require(LexiconLookupLink(
            keys: ["h2148", "H1254"], reference: 1_001_001, word: "Zechariah",
            subKeys: [" H2148z ", "H1254A", "H2148z", "  "]
        ))
        // Keys are upper-cased; a lettered number keeps its letter's case.
        #expect(link.keys == ["H2148", "H1254"])
        #expect(link.subKeys == ["H2148z", "H1254A"])
        #expect(LexiconLookupLink(url: try #require(link.url)) == link)
        #expect(LexiconLookupLink(keys: ["H7225"], reference: 1_001_001)?.subKeys == [])
    }

    @Test func eachLookedUpKeyTakesItsOwnWordsLetteredNumber() {
        // וּ/דְדָֽן: the conjunction's code is not looked up, Dedan is.
        let dedan = LampVerseAnnotation(
            kind: "strongs", startOffset: 0, endOffset: 5, strongs: "H9002,H1719", subKey: ",H1719A"
        )
        let created = LampVerseAnnotation(
            kind: "strongs", startOffset: 6, endOffset: 10, strongs: "H1254", subKey: "H1254A"
        )
        let plain = LampVerseAnnotation(kind: "strongs", startOffset: 11, endOffset: 14, strongs: "H430")
        #expect(LexiconLookupLink.subKeys(for: ["H1719"], in: [dedan]) == ["H1719A"])
        #expect(LexiconLookupLink.subKeys(for: ["H1719", "H1254", "H430"], in: [dedan, created, plain])
            == ["H1719A", "H1254A"])
        // A key the word doesn't letter has nothing to carry.
        #expect(LexiconLookupLink.subKeys(for: ["H430"], in: [plain, created]) == [])
    }

    @Test func aDictionaryLookupFindsTheLetteredNumberOfEachKey() {
        let lookup = DictionaryLookup(
            keys: ["H1254", "H7225", "H12", "H2148"], word: nil, subKeys: ["H1254A", "H123A", "H2148z"]
        )
        #expect(lookup.subKey(for: "H1254") == "H1254A")
        #expect(lookup.subKey(for: "H01254") == "H1254A")
        #expect(lookup.subKey(for: "H7225") == nil)
        // H123A is not H12's, and the letter's case is kept.
        #expect(lookup.subKey(for: "H12") == nil)
        #expect(lookup.subKey(for: "H2148") == "H2148z")
        // A lookup with lettered numbers is another request from one without.
        #expect(lookup != DictionaryLookup(keys: lookup.keys, word: nil))
    }
}
