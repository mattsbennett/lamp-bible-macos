import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// The Search pane's tabs, and whether they come back.
///
/// The pane's filters used to live in `@SceneStorage`, which a clean quit
/// wipes, so a search never saw the next launch; and one bag of values per
/// scene meant one search at a time. These hold the store that replaced it.
struct SearchTabTests {
    private func makeDefaults() -> TemporaryDefaults {
        TemporaryDefaults("search-tabs-")
    }

    @Test func temporaryDefaultsRemoveTheirPlist() throws {
        let temporary = makeDefaults()
        let defaults = temporary.defaults
        let name = temporary.name
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(name).plist")
        // Leave no residue even if the cleanup under test regresses.
        defer {
            defaults.removePersistentDomain(forName: name)
            defaults.synchronize()
            _ = unlink(plist.path)
        }
        defaults.set(true, forKey: "probe")
        try #require(defaults.synchronize())
        try #require(FileManager.default.fileExists(atPath: plist.path))

        temporary.remove()

        #expect(defaults.persistentDomain(forName: name)?["probe"] == nil)
        #expect(!FileManager.default.fileExists(atPath: plist.path))
    }

    /// Every field set to something of its own, so a field dropped on the
    /// way to disk or into a copy fails rather than passing unnoticed. A
    /// Codex review pointed out that the first round trip set three.
    private func fullyFilledTab(name: String? = "Named") -> SearchTab {
        SearchTab(
            name: name,
            query: "grace",
            kind: .commentary,
            moduleID: "nic",
            bookScopeRawValue: "New Testament",
            strongsKey: "G5485",
            highlightColors: ["#ffcc00"],
            highlightStyles: [.underlineDotted],
            highlightThemes: [LampHighlightMark(color: "34C759", style: .underlineSolid)],
            devotionalDate: "12-25",
            devotionalTag: "advent",
            devotionalCategory: "writing"
        )
    }

    private func expectSameSearch(_ a: SearchTab, _ b: SearchTab, _ note: String) {
        #expect(a.name == b.name, "name: \(note)")
        #expect(a.query == b.query, "query: \(note)")
        #expect(a.kind == b.kind, "kind: \(note)")
        #expect(a.moduleID == b.moduleID, "moduleID: \(note)")
        #expect(a.bookScopeRawValue == b.bookScopeRawValue, "bookScope: \(note)")
        #expect(a.strongsKey == b.strongsKey, "strongsKey: \(note)")
        #expect(a.highlightColors == b.highlightColors, "highlightColors: \(note)")
        #expect(a.highlightStyles == b.highlightStyles, "highlightStyles: \(note)")
        #expect(a.highlightThemes == b.highlightThemes, "highlightThemes: \(note)")
        #expect(a.devotionalDate == b.devotionalDate, "devotionalDate: \(note)")
        #expect(a.devotionalTag == b.devotionalTag, "devotionalTag: \(note)")
        #expect(a.devotionalCategory == b.devotionalCategory, "devotionalCategory: \(note)")
    }

    /// A tab kept before highlights were found by their marks held one
    /// colour; it comes back as that colour chosen.
    @Test func aTabsOneColourComesBackAsAMark() throws {
        let id = UUID()
        let old = ##"{"id":"\##(id.uuidString)","query":"","kind":"highlights","highlightColor":"#ffcc00"}"##
        let tab = try JSONDecoder().decode(SearchTab.self, from: Data(old.utf8))
        #expect(tab.highlightColors == ["FFCC00"], "spelled as the picker spells it")
        #expect(tab.highlightStyles.isEmpty && tab.highlightThemes.isEmpty)
        let again = try JSONDecoder().decode(SearchTab.self, from: JSONEncoder().encode(tab))
        #expect(again == tab)
    }

    /// All Highlights asks for every highlight: a tab of green ones is not it.
    @Test func aTabFilteredByMarksIsNotTheListOfAll() {
        var tabs = SearchTabCollection()
        tabs.show(SearchTab(kind: .highlights, highlightColors: ["34C759"]))
        let green = tabs.selectedID
        tabs.show(SearchTab(kind: .highlights))
        #expect(tabs.selectedID != green)
        #expect(tabs.selected.highlightColors.isEmpty)
        tabs.show(SearchTab(kind: .highlights, highlightColors: ["34C759"]))
        #expect(tabs.selectedID == green)
    }

    @Test func aCollectionAlwaysHasATabAndASelectionThatNamesOne() {
        #expect(SearchTabCollection().tabs.count == 1)

        // No tabs at all is not a state the pane can draw.
        let empty = SearchTabCollection(tabs: [])
        #expect(empty.tabs.count == 1)
        #expect(empty.selectedID == empty.tabs[0].id)

        // A selection naming a tab that is not there would show nothing
        // while the bar showed a rank.
        let first = SearchTab(query: "grace")
        let adrift = SearchTabCollection(tabs: [first], selectedID: UUID())
        #expect(adrift.selectedID == first.id)
    }

    @Test func aNewTabOpensBesideTheOneItCameFromAndIsShown() {
        var tabs = SearchTabCollection(tabs: [
            SearchTab(query: "first"), SearchTab(query: "second"), SearchTab(query: "third"),
        ])
        tabs.select(tabs.tabs[0].id)
        let opened = tabs.open(SearchTab(query: "new"))
        #expect(tabs.selectedID == opened)
        #expect(tabs.tabs.map(\.query) == ["first", "new", "second", "third"])
    }

    @Test func closingATabSelectsItsNeighbour() {
        var tabs = SearchTabCollection(tabs: [
            SearchTab(query: "a"), SearchTab(query: "b"), SearchTab(query: "c"),
        ])
        tabs.select(tabs.tabs[1].id)
        tabs.close(tabs.tabs[1].id)
        // The one to its right, as a window of tabs does.
        #expect(tabs.selected.query == "c")

        tabs.select(tabs.tabs[1].id)
        tabs.close(tabs.tabs[1].id)
        // Last in the rank, so the one to its left.
        #expect(tabs.selected.query == "a")

        // Closing the only tab empties it: the pane always shows one.
        tabs.close(tabs.tabs[0].id)
        #expect(tabs.tabs.count == 1)
        #expect(tabs.selected.query.isEmpty)
    }

    @Test func closingAnUnselectedTabLeavesTheSelectionAlone() {
        var tabs = SearchTabCollection(tabs: [
            SearchTab(query: "a"), SearchTab(query: "b"), SearchTab(query: "c"),
        ])
        tabs.select(tabs.tabs[2].id)
        tabs.close(tabs.tabs[0].id)
        #expect(tabs.selected.query == "c")
    }

    @Test func aDuplicateIsItsOwnTabWithTheSameSearch() {
        var tabs = SearchTabCollection(tabs: [fullyFilledTab(name: "Mine")])
        let original = tabs.tabs[0]
        tabs.duplicate(original.id)
        #expect(tabs.tabs.count == 2)
        let copy = tabs.selected
        #expect(copy.id != original.id)
        expectSameSearch(copy, fullyFilledTab(name: "Mine"), "in a duplicate")
    }

    @Test func aBlankNameIsNoName() {
        var tabs = SearchTabCollection()
        let id = tabs.selectedID
        tabs.rename(id, to: "  Kept  ")
        #expect(tabs.selected.name == "Kept")
        tabs.rename(id, to: "   ")
        #expect(tabs.selected.name == nil)
    }

    @Test func tabsComeBackForTheSameWindow() {
        let temporary = makeDefaults()
        defer { temporary.remove() }
        let store = temporary.defaults
        let session = UUID()
        var saved = SearchTabCollection(tabs: [SearchTab(query: "first"), fullyFilledTab()])
        saved.select(saved.tabs[1].id)
        SearchTabSessionStore.save(saved, session: session, defaults: store)

        let loaded = SearchTabSessionStore.load(
            session: session, resumingLastSession: false, defaults: store
        )
        #expect(loaded == saved)
        #expect(loaded.selectedID == saved.selectedID)
        expectSameSearch(loaded.selected, fullyFilledTab(), "after a round trip to disk")
    }

    @Test func aWindowResumingTakesTheLastTabsAndASecondWindowStartsFresh() {
        let temporary = makeDefaults()
        defer { temporary.remove() }
        let store = temporary.defaults
        let first = UUID()
        SearchTabSessionStore.save(
            SearchTabCollection(tabs: [SearchTab(query: "grace")]), session: first, defaults: store
        )

        // A relaunch: a session of its own has nothing, so it picks up where
        // the app left off.
        let resumed = SearchTabSessionStore.load(
            session: UUID(), resumingLastSession: true, defaults: store
        )
        #expect(resumed.tabs.map(\.query) == ["grace"])

        // A second window beside one starts empty rather than mirroring it,
        // which is how two windows came to share one set and save over each
        // other in the reader.
        let beside = SearchTabSessionStore.load(
            session: UUID(), resumingLastSession: false, defaults: store
        )
        #expect(beside.tabs.count == 1)
        #expect(beside.selected.isEmpty)
    }

    @Test func sessionsAreRememberedMostRecentFirstAndCapped() {
        let temporary = makeDefaults()
        defer { temporary.remove() }
        let store = temporary.defaults
        var sessions: [UUID] = []
        for index in 0..<(SearchTabSessionStore.keptSessions + 3) {
            let session = UUID()
            sessions.append(session)
            SearchTabSessionStore.save(
                SearchTabCollection(tabs: [SearchTab(query: "q\(index)")]),
                session: session, defaults: store
            )
        }
        let kept = SearchTabSessionStore.sessions(defaults: store)
        #expect(kept.count == SearchTabSessionStore.keptSessions)
        #expect(kept.first == sessions.last)
        // The ones dropped off the end take their tabs with them, so sessions
        // cannot pile up for as long as the app is installed.
        for forgotten in sessions.prefix(3) {
            #expect(store.data(forKey: SearchTabSessionStore.key(for: forgotten)) == nil)
        }
    }

    @Test func aTabSurvivesAFieldItCannotRead() throws {
        // A kind written by a later Lamp, in a tab otherwise readable. The
        // whole window's tabs are in one value, so failing the decode would
        // lose every tab over one filter.
        let json = """
        {"tabs":[{"id":"\(UUID().uuidString)","query":"grace","kind":"hymnal",
        "strongsKey":"G5485"}],"selectedID":null}
        """
        let decoded = try JSONDecoder().decode(SearchTabCollection.self, from: Data(json.utf8))
        #expect(decoded.tabs.count == 1)
        #expect(decoded.selected.query == "grace")
        #expect(decoded.selected.strongsKey == "G5485")
        #expect(decoded.selected.kind == nil)
    }

    @Test func aTabWithNoIDIsNotATab() throws {
        // The one field worth failing over: without an id a tab cannot be
        // selected, closed, or told from its neighbour. The collection comes
        // back empty-but-usable rather than wrong.
        let json = #"{"tabs":[{"query":"grace"}],"selectedID":null}"#
        let decoded = try JSONDecoder().decode(SearchTabCollection.self, from: Data(json.utf8))
        #expect(decoded.tabs.count == 1)
        #expect(decoded.selected.isEmpty)
    }

    @Test func anEmptyTabIsTheOneWorthReusing() {
        #expect(SearchTab().isEmpty)
        #expect(SearchTab(query: "   ").isEmpty)
        // A kind or a module alone is not a *search*, but it is a setup: it
        // was narrowed on purpose before anything was typed, so a search
        // arriving from the reader opens its own tab rather than take it.
        #expect(!SearchTab(kind: .commentary).isEmpty)
        #expect(!SearchTab(moduleID: "nic").isEmpty)
        // A book range alone is not worth protecting; it comes with a kind.
        #expect(SearchTab(bookScopeRawValue: "New Testament").isEmpty)
        #expect(!SearchTab(query: "grace").isEmpty)
        #expect(!SearchTab(strongsKey: "G5485").isEmpty)
        #expect(!SearchTab(highlightColors: ["#ffcc00"]).isEmpty)
        #expect(!SearchTab(highlightStyles: [.underlineDashed]).isEmpty)
        #expect(!SearchTab(devotionalTag: "advent").isEmpty)
    }

    /// A search asked for from the reader — ⌘L, a word looked up, a key
    /// followed — is shown without taking over a search in progress. These
    /// used to be written to the scene storage the pane has stopped reading,
    /// so every one of them was silently dropped until a Codex review found
    /// it.
    @Test func aSearchAskedForElsewhereReusesAnEmptyTabAndOtherwiseOpensOne() {
        var tabs = SearchTabCollection()
        let empty = tabs.selectedID
        tabs.show(SearchTab(query: "grace"))
        #expect(tabs.tabs.count == 1, "an empty tab is the one worth reusing")
        #expect(tabs.selectedID == empty, "a reused tab is still that tab")
        #expect(tabs.selected.query == "grace")

        // Now it holds a search, so the next one gets a tab of its own.
        tabs.show(SearchTab(query: "faith", kind: .translation, strongsKey: "G4102"))
        #expect(tabs.tabs.count == 2)
        #expect(tabs.selected.query == "faith")
        #expect(tabs.selected.strongsKey == "G4102")
        #expect(tabs.selected.kind == .translation)
        // And the search it was opened from is untouched.
        #expect(tabs.tabs[0].query == "grace")
    }

    @Test func aReusedTabKeepsItsName() {
        // Named but otherwise untouched: the name is the reader's, the tab
        // is still theirs, and the search goes into it.
        var tabs = SearchTabCollection(tabs: [SearchTab(name: "Kept")])
        let id = tabs.selectedID
        tabs.show(SearchTab(query: "grace", kind: .translation))
        #expect(tabs.tabs.count == 1)
        #expect(tabs.selectedID == id)
        #expect(tabs.selected.name == "Kept")
        #expect(tabs.selected.query == "grace")
        #expect(tabs.selected.kind == .translation)
    }

    /// Asking for a search already open takes you to it rather than opening
    /// a second identical tab: ⌘K "grace" while "grace" is showing, or
    /// following one key from two different verses, which is what someone
    /// going down a chain does (macos-9d, reviewing the palette's route).
    @Test func aSearchAlreadyOpenIsSelectedRatherThanOpenedAgain() {
        var tabs = SearchTabCollection()
        tabs.show(SearchTab(query: "grace"))
        tabs.open(SearchTab(query: "faith"))
        #expect(tabs.tabs.count == 2)

        tabs.show(SearchTab(query: "grace"))
        #expect(tabs.tabs.count == 2, "no second tab for a search already open")
        #expect(tabs.selected.query == "grace")

        // The same key from another verse lands in the tab that key is in.
        tabs.show(SearchTab(query: "G5485", kind: .translation, strongsKey: "G5485"))
        #expect(tabs.tabs.count == 3)
        let keyTab = tabs.selectedID
        tabs.select(tabs.tabs[0].id)
        tabs.show(SearchTab(query: "G5485", kind: .translation, strongsKey: "G5485"))
        #expect(tabs.tabs.count == 3)
        #expect(tabs.selectedID == keyTab)
    }

    @Test func aTabIsStillTheSameSearchAfterItsFiltersAreNarrowed() {
        var tabs = SearchTabCollection()
        tabs.show(SearchTab(query: "grace"))
        // Narrowed in the pane afterwards: still where "grace" belongs.
        tabs.updateSelected { $0.moduleID = "nic"; $0.bookScopeRawValue = "New Testament" }
        let narrowed = tabs.selectedID
        tabs.open(SearchTab(query: "faith"))

        tabs.show(SearchTab(query: "grace"))
        #expect(tabs.selectedID == narrowed)
        #expect(tabs.tabs.count == 2)
    }

    /// A chain of different keys gets a tab each: every key is a place you
    /// might want to go back to.
    @Test func followingDifferentKeysOpensATabEach() {
        var tabs = SearchTabCollection()
        for key in ["G5485", "G26", "G4102"] {
            tabs.show(SearchTab(query: key, kind: .translation, strongsKey: key))
        }
        #expect(tabs.tabs.count == 3)
        #expect(tabs.tabs.map(\.strongsKey) == ["G5485", "G26", "G4102"])
    }

    /// A kind or a module chosen with nothing typed is a setup worth
    /// keeping, so a search from the reader opens its own tab instead.
    @Test func aTabNarrowedButNotTypedInIsNotTakenOver() {
        var tabs = SearchTabCollection()
        tabs.updateSelected { $0.kind = .commentary }
        let narrowed = tabs.selectedID

        tabs.show(SearchTab(query: "grace"))
        #expect(tabs.tabs.count == 2, "the Commentaries setup is left alone")
        #expect(tabs.selected.query == "grace")
        #expect(tabs.tabs.first { $0.id == narrowed }?.kind == .commentary)

        // A truly untouched tab is still the one worth reusing.
        var fresh = SearchTabCollection()
        fresh.show(SearchTab(query: "grace"))
        #expect(fresh.tabs.count == 1)
    }

    /// A dragged tab lands where it is dropped, and the open search stays
    /// the open one.
    @Test func aDraggedSearchTabLandsWhereDropped() {
        var tabs = SearchTabCollection()
        let first = tabs.selectedID
        let second = tabs.open(SearchTab(query: "faith"))
        let third = tabs.open(SearchTab(query: "hope"))
        tabs.move(third, to: 0)
        #expect(tabs.tabs.map(\.id) == [third, first, second])
        #expect(tabs.selectedID == third)
        tabs.move(first, to: 99)
        #expect(tabs.tabs.map(\.id) == [third, second, first])
        #expect(tabs.selectedID == third)
    }

    /// A link that opens the window asks before its searches are back.
    @Test func searchesAskedForEarlyFollowTheWindowsOwn() {
        var searches = WindowSearches()
        for words in ["love", "agape"] { searches.show(SearchTab(query: words)) }
        #expect(!searches.areRestored)
        searches.restore(SearchTabCollection(tabs: [SearchTab(query: "faith")]))
        #expect(searches.areRestored)
        #expect(searches.tabs.tabs.map(\.query) == ["faith", "love", "agape"])
        #expect(searches.tabs.selected.query == "agape")
        searches.show(SearchTab(query: "hope"))
        #expect(searches.tabs.selected.query == "hope")
        // Only once: what has been searched for since stays.
        searches.restore(SearchTabCollection())
        #expect(searches.tabs.tabs.count == 4)
    }
}
