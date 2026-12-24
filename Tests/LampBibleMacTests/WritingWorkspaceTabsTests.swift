import Foundation
import Testing
@testable import LampBibleMac

/// Which tabs the writing editor shows, where it lands when one closes, what
/// its files menu lists, and the closed set it remembers
/// (`WritingWorkspaceTabs`, `WritingClosedTabs`).
struct WritingWorkspaceTabsTests {
    private func documents(_ ids: String..., needing: Set<String> = []) -> [WritingWorkspaceTabs.Document] {
        ids.map { WritingWorkspaceTabs.Document(id: $0, needsShowing: needing.contains($0)) }
    }

    /// A closed tab stays out of the rank, however often the workspace is
    /// looked at; a file that has just appeared is shown.
    @Test func aClosedTabStaysOutAndANewFileIsShown() {
        let shown = WritingWorkspaceTabs.shown(
            documents: documents("notes.md", "outline.md", "new.md"),
            closed: ["outline.md"], proseIsClosed: false, selected: nil
        )
        #expect(shown == [nil, "notes.md", "new.md"])
    }

    /// Unsaved, in conflict or in error, a document is shown though closed:
    /// its tab is where that is said and answered. And the tab in front is
    /// always shown.
    @Test func aDocumentNeedingItsTabOrInFrontIsShownThoughClosed() {
        let shown = WritingWorkspaceTabs.shown(
            documents: documents("a.md", "b.md", "c.md", needing: ["a.md"]),
            closed: ["a.md", "b.md", "c.md"], proseIsClosed: false, selected: "c.md"
        )
        #expect(shown == [nil, "a.md", "c.md"])
    }

    /// Main Prose is hidden only while another tab is in front.
    @Test func mainProseIsShownWheneverItIsInFront() {
        #expect(WritingWorkspaceTabs.shown(
            documents: documents("a.md"), closed: [], proseIsClosed: true, selected: "a.md"
        ) == ["a.md"])
        #expect(WritingWorkspaceTabs.shown(
            documents: documents("a.md"), closed: [], proseIsClosed: true, selected: nil
        ) == [nil, "a.md"])
    }

    /// The last tab shown is not closed from the rank: the editor never
    /// shows nothing.
    @Test func theLastTabCannotBeClosed() {
        #expect(!WritingWorkspaceTabs.canClose(nil, shown: [nil]))
        #expect(!WritingWorkspaceTabs.canClose("a.md", shown: ["a.md"]))
        #expect(WritingWorkspaceTabs.canClose(nil, shown: [nil, "a.md"]))
        #expect(!WritingWorkspaceTabs.canClose("b.md", shown: [nil, "a.md"]))
    }

    /// Closing lands on the tab to the right, else the one to the left.
    @Test func closingLandsOnTheNeighbour() {
        #expect(WritingWorkspaceTabs.landing(afterClosing: "a.md", shown: [nil, "a.md", "b.md"]) == .some("b.md"))
        #expect(WritingWorkspaceTabs.landing(afterClosing: "b.md", shown: [nil, "a.md", "b.md"]) == .some("a.md"))
        #expect(WritingWorkspaceTabs.landing(afterClosing: "a.md", shown: [nil, "a.md"]) == .some(nil))
        #expect(WritingWorkspaceTabs.landing(afterClosing: nil, shown: [nil, "a.md"]) == .some("a.md"))
        #expect(WritingWorkspaceTabs.landing(afterClosing: "a.md", shown: ["a.md"]) == nil)
    }

    /// Every file is listed by its tab's name, closed ones too, Main Prose
    /// first; only a closed one carries the changed mark.
    @Test func theMenuListsEveryFileByItsTabName() {
        let rows = WritingWorkspaceTabs.menuRows(
            documents: ["outline.md", "notes.md"],
            titles: ["outline.md": "Outline", "notes.md": "Notes"],
            shown: [nil, "notes.md"],
            active: "notes.md",
            changedWhileClosed: ["outline.md", "notes.md"]
        )
        #expect(rows.map(\.title) == ["Main Prose", "Outline", "Notes"])
        #expect(rows.map(\.state) == [.open, .closed, .active])
        #expect(rows.map(\.label) == ["Main Prose", "Outline — changed", "Notes"])
        #expect(rows.map(\.changedWhileClosed) == [false, true, false])
    }

    /// The closed set is kept per writing.
    @Test func theClosedSetIsRememberedPerWriting() throws {
        let temporary = TemporaryDefaults("WritingWorkspaceTabsTests.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        let store = WritingClosedTabs(defaults: defaults)
        store.setClosed(["outline.md", "notes.md"], inWriting: "one")
        store.setClosed(["other.md"], inWriting: "two")
        #expect(WritingClosedTabs(defaults: defaults).closed(inWriting: "one") == ["outline.md", "notes.md"])
        #expect(WritingClosedTabs(defaults: defaults).closed(inWriting: "two") == ["other.md"])
        store.setClosed([], inWriting: "one")
        #expect(store.closed(inWriting: "one").isEmpty)
        #expect(store.closed(inWriting: "two") == ["other.md"])
    }
}
