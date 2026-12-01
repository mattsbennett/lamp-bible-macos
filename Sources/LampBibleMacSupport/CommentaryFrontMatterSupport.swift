import Foundation
import LampCore
import LampModuleKit

/// A 2.3 commentary's front-matter section as the commentary pane opens it:
/// its module, the book it is filed under, and the id its author gave it,
/// never its row's id. With no section id, the book's front matter from its
/// top: its only top-level section, or a list where there are several.
///
/// Two places are one where their ids are the same bytes (`LampExactID`), as
/// core reads them: two sections whose ids differ only in their Unicode form
/// are two places, which Swift's `String` equality takes for one.
public struct CommentaryFrontMatterPlace: Hashable, Sendable {
    public let moduleID: String
    public let bookNumber: Int
    /// nil: the book's front matter from its top.
    public let sectionID: String?

    public init(moduleID: String, bookNumber: Int, sectionID: String? = nil) {
        self.moduleID = moduleID
        self.bookNumber = bookNumber
        self.sectionID = sectionID
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID(lhs.moduleID) == LampExactID(rhs.moduleID)
            && lhs.bookNumber == rhs.bookNumber
            && LampExactID.same(lhs.sectionID, rhs.sectionID)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(LampExactID(moduleID))
        hasher.combine(bookNumber)
        hasher.combine(sectionID.map(LampExactID.init))
    }

    /// The same module and book, at `sectionID`.
    public func at(_ sectionID: String?) -> CommentaryFrontMatterPlace {
        CommentaryFrontMatterPlace(moduleID: moduleID, bookNumber: bookNumber, sectionID: sectionID)
    }

    /// Where a search hit opens in the commentary pane: a front-matter
    /// section, by the hit's `place`, never by its `id`; nil for any other
    /// hit, which opens as it always has. Core names no block in a hit's
    /// place (its anchor is nil), so a hit opens its section from the top.
    public init?(searchHit result: LampModuleSearchResult) {
        guard case .commentaryFrontMatter(let moduleID, let book, let sectionID, _)? = result.place else { return nil }
        self.init(moduleID: moduleID, bookNumber: book, sectionID: sectionID)
    }
}

/// What every module search the Mac makes asks of core: a commentary's front
/// matter beside its units (core's 0109). One constant, so Search and the
/// palette cannot disagree.
public enum CommentaryFrontMatterSearch {
    public static let includesFrontMatter = true
}

/// What the commentary pane shows: a front-matter place it was sent to, or
/// the commentary on the reader's chapter, which it follows.
public enum CommentaryPaneContent: Equatable, Sendable {
    case frontMatter(CommentaryFrontMatterPlace)
    case chapter
    /// The reader has no chapter open.
    case noChapter
    /// No commentary is installed.
    case noCommentary

    /// The place, while it is in the commentary the pane reads
    /// (`activeModuleID`) and that commentary is installed, ids by their
    /// bytes; otherwise the reader's chapter. The place stands whether or
    /// not the reader has a chapter, and whichever chapter it has: changing
    /// chapter does not bring the pane back.
    public static func resolve(
        place: CommentaryFrontMatterPlace?, activeModuleID: String?,
        installedModuleIDs: [String], hasChapter: Bool
    ) -> CommentaryPaneContent {
        guard !installedModuleIDs.isEmpty else { return .noCommentary }
        if let place, let activeModuleID, LampExactID(place.moduleID) == LampExactID(activeModuleID),
           installedModuleIDs.contains(where: { LampExactID($0) == LampExactID(place.moduleID) }) {
            return .frontMatter(place)
        }
        return hasChapter ? .chapter : .noChapter
    }

    /// What happens while the pane shows front matter.
    public enum Event: Equatable, Sendable {
        /// Its Back button.
        case back
        /// Another commentary chosen in its picker.
        case commentaryChosen
        /// The reader's selected verse set, or cleared (nil).
        case verseSelected(Int?)
        /// The reader moved to another chapter.
        case chapterChanged
        /// The reader or the pane scrolled.
        case scrolled
    }

    /// Whether `event` takes the pane back to the reader's chapter: Back,
    /// another commentary, or a verse selected; never scrolling or a
    /// chapter change, which clears the selected verse (the owner's call,
    /// 2026-12-01).
    public static func returnsToReader(on event: Event) -> Bool {
        switch event {
        case .back, .commentaryChosen: true
        case .verseSelected(let verse): verse != nil
        case .chapterChanged, .scrolled: false
        }
    }
}
