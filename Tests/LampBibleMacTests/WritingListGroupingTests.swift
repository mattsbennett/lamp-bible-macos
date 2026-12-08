import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// The writing list grouped by kind or by series.
///
/// The category chips fold case and the group-by did not, so fifteen talks
/// imported as "Bible class" beside one typed "Bible Class" showed as one chip
/// counting sixteen and two groups under it.
struct WritingListGroupingTests {
    private func writing(_ id: String, category: String? = nil, series: String? = nil) -> LampDevotional {
        LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
            title: id, category: category, seriesName: series, content: "Text.", isEditable: true
        )
    }

    /// The writings in each group, by its title. Grouped by the whole group,
    /// id and title, so two sections under one title would show as a
    /// failure rather than be merged here.
    private func groups(_ by: WritingGroupBy, _ library: [LampDevotional]) -> [String: [String]] {
        let grouping = WritingListGrouping(by: by, library: library)
        let sections = Dictionary(grouping: library, by: grouping.group(of:))
        #expect(Set(sections.keys.map(\.title)).count == sections.count, "two sections share a title: \(sections.keys)")
        return Dictionary(sections.map { ($0.key.title, $0.value.map(\.id).sorted()) }, uniquingKeysWith: { $0 + $1 })
    }

    @Test func twoSpellingsOfAkindAreOneGroupUnderTheSpellingMostUse() {
        let library = (1...3).map { writing("talk-\($0)", category: "Bible class") }
            + [writing("typed", category: "Bible Class"), writing("loose")]
        #expect(groups(.category, library) == [
            "Bible class": ["talk-1", "talk-2", "talk-3", "typed"],
            "Uncategorized": ["loose"],
        ])
        // The chips name it the same way.
        #expect(LampWritingCategory.kindsHeld(library.map(\.category)) == ["Bible class"])
    }

    /// A tie goes the same way whichever order the library lists them in.
    @Test(arguments: [false, true])
    func atieBetweenSpellingsIsSettledTheSameWayEitherOrder(reversed: Bool) {
        let pair = [writing("a", category: "q&a"), writing("b", category: "Q&A")]
        let library = reversed ? pair.reversed() : pair
        #expect(groups(.category, library) == ["Q&A": ["a", "b"]])
    }

    /// The group's title follows the library, not the writings a search
    /// leaves in view.
    @Test func agroupIsTitledFromTheWholeLibrary() {
        let library = [writing("a", category: "study notes"), writing("b", category: "study notes"),
                       writing("c", category: "Study Notes")]
        let grouping = WritingListGrouping(by: .category, library: library)
        #expect(grouping.group(of: library[2]).title == "Study notes")
        #expect(grouping.group(of: library[2]) == grouping.group(of: library[0]))
    }

    @Test func twoSpellingsOfAseriesAreOneGroup() {
        let library = [writing("1", series: "Parables of the Kingdom"), writing("2", series: "Parables of the Kingdom "),
                       writing("3", series: "parables of the  kingdom"), writing("4")]
        #expect(groups(.series, library) == [
            "Parables of the Kingdom": ["1", "2", "3"],
            "No Series": ["4"],
        ])
        #expect(LampWritingSeries.spellingsHeld(library.map(\.seriesName)).values.sorted() == ["Parables of the Kingdom"])
    }
}
