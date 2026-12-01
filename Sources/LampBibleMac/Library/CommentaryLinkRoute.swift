import Foundation
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit

/// One commentary link followed from outside the pane: a link Lamp is
/// opened with, Search's Open in Commentary, a book's link, or the pane's
/// own Open in Reader (Codex, round 2). One request, read once the library
/// is, bound to the reader tab it was begun in, and dropped if anything
/// overtakes it.
@MainActor
enum CommentaryLinkRoute {
    /// What is followed: a link core's resolver reads, or a place already
    /// read, as the pane's Open in Reader has its note.
    enum Target: Equatable {
        case link(LampApplicationLink)
        case destination(CommentaryLinkDestination)
    }

    /// The reader tab a request is for: its reader and its study pane.
    struct Tab {
        let workspace: ReaderWorkspace
        let pane: StudyPaneState
    }

    /// What a request asks of the window it is followed in.
    struct Window {
        /// Waits until the library's first read has published what is
        /// installed and the reader tab exists: a link Lamp is launched
        /// with comes before either.
        var ready: () async -> Void
        /// The reader tab now on screen, which a request is begun in.
        var currentTab: () -> Tab
        /// Whether `pane`'s tab is still the one on screen: a request whose
        /// tab is not lands nowhere, rather than in another tab.
        var isCurrent: (StudyPaneState) -> Bool
        /// The installed commentaries, read when the request is.
        var installed: () -> [String]
        var resolve: (LampApplicationLink) async throws -> LampCommentaryReader.LinkDestination?
        /// A translation's numbering (`CommentaryNumberings`).
        var numbering: (String) async -> CommentaryReaderNumbering
        /// A translation's books' chapter counts, read for that translation
        /// (`LampLibrary.translationBooks`), never a reader's books, which
        /// lag a switch of translation (Codex, round 3).
        var chapterCounts: (String) async -> [Int: Int]
        /// The ranges of the plan reading on screen, nil where none is.
        var planReadings: () -> [ClosedRange<Int>]?
        /// Leaves plan mode, as Exit Plan Mode does.
        var leavePlan: () -> Void
        /// Shows the reader, with the commentary pane open.
        var show: (_ pane: Bool) -> Void
    }

    /// A request begun where its link was clicked, before the link is read:
    /// the tab it is for and its token in that tab's pane. A newer link
    /// begun meanwhile overtakes it (Codex, round 4).
    struct Pending {
        let tab: Tab
        let lookup: BookPlaceLookups.Lookup
    }

    /// Begins a request in the tab on screen now.
    static func begin(in window: Window) -> Pending {
        let tab = window.currentTab()
        return Pending(tab: tab, lookup: tab.pane.beginLink())
    }

    /// Follows `target`: waits for the window to be ready, binds itself to
    /// the tab then on screen, reads the link, and if it is still the latest
    /// link of that tab and that tab still on screen, moves the reader
    /// (`CommentaryReaderNumbering.readerMove`) and sends the pane to the
    /// place, landed on once the reader's chapter draws it.
    ///
    /// `origin` is the lookup of the place the link was followed from, where
    /// that place read it already: a book's, whose resolved destination
    /// comes here (`.destination`) and whose lookup stays the request's
    /// token through to the reader moving (Codex, round 3). A link followed
    /// in Books then lands nowhere once another is, or Books is left.
    @discardableResult
    ///
    /// `pending` is a request begun at the click, where the place clicked
    /// read the link first (Books): its tab and token, carried through, so
    /// no new token is taken after the read.
    static func follow(
        _ target: Target, in window: Window, origin: @escaping () -> Bool = { true }, pending: Pending? = nil
    ) async -> Bool {
        if pending == nil { await window.ready() }
        let begun = pending ?? begin(in: window)
        let tab = begun.tab
        let lookup = begun.lookup
        func stillWanted() -> Bool { origin() && tab.pane.isLatestLink(lookup) && window.isCurrent(tab.pane) }

        let destination: CommentaryLinkDestination?
        switch target {
        case .destination(let given):
            destination = given
        case .link(let link):
            destination = try? await CommentaryLinkReader.read(link, installed: window.installed(), resolve: window.resolve)
        }
        guard let destination, stillWanted() else { return false }

        let translationID = tab.workspace.selectedTranslationID
        var numbering = CommentaryReaderNumbering(versification: .standard(.english), titleVerses: [])
        var chapters: [Int: Int] = [:]
        if let translationID {
            numbering = await window.numbering(translationID)
            chapters = await window.chapterCounts(translationID)
            guard stillWanted() else { return false }
        }
        let opening = CommentaryLinkOpening.opening(
            for: destination, numbering: numbering, chapterCounts: chapters, planReadings: window.planReadings()
        )
        // The translation the coverage was read for must still be the one
        // read: a switch while it was read is the person's, and the link
        // does not undo it (Codex, round 3). The pane still goes there.
        let sameTranslation = tab.workspace.selectedTranslationID.map { LampExactID($0) } == translationID.map { LampExactID($0) }
        if sameTranslation {
            if case .leavePlanAndOpen = opening.move { window.leavePlan() }
            if let verse = opening.move.verse { tab.workspace.openReference(verse, translationID: translationID) }
        }
        if let place = opening.place {
            // Away until the reader's chapter draws it, which the pane tells
            // (`StudyPaneState.readerShows`).
            tab.pane.showCommentary(place, homeModuleID: nil, shown: [])
        }
        window.show(opening.place != nil)
        return true
    }

}

/// A link to a book's section followed from a commentary: opened in Books
/// only where the book still has the section, read by the book reader's own
/// lookup (`BookPlaceRoute.opening`); else the link opens its web address
/// (Codex, round 2).
enum CommentaryBookLink {
    @MainActor
    static func opens(
        _ link: LampApplicationLink, bookIDs: [String],
        sections: (_ moduleID: String) async throws -> [LampBookSection]
    ) async -> Bool {
        guard let route = BookPlaceRoute(link: link, bookIDs: bookIDs), case .book = route else { return false }
        return await route.opening(sections: sections) != nil
    }
}
