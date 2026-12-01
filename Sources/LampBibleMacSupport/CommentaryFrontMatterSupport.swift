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

    /// The commentary the pane reads, in its installed spelling: the one
    /// `preferred` names, by its bytes; else one Swift takes for the same
    /// (a preference saved in another Unicode form); else the first
    /// installed. Front matter is read by the installed id's bytes, so the
    /// saved spelling, kept, found none (found by Codex).
    public static func activeCommentaryID(preferred: String, installed: [String]) -> String? {
        installed.first { LampExactID($0) == LampExactID(preferred) }
            ?? installed.first { $0 == preferred }
            ?? installed.first
    }

    /// Whether `place` is what the pane shows, for the commentary
    /// `preferred` names among `installed`.
    public static func showsFrontMatter(
        _ place: CommentaryFrontMatterPlace?, preferred: String, installed: [String]
    ) -> Bool {
        guard let place else { return false }
        return resolve(
            place: place, activeModuleID: activeCommentaryID(preferred: preferred, installed: installed),
            installedModuleIDs: installed, hasChapter: true
        ) == .frontMatter(place)
    }
}

/// Why the commentary pane goes back from front matter to the reader's
/// chapter: the one list of what ends "away" (`StudyPaneState.returnToReader`).
/// Nothing else does. Scrolling, changing chapter, a tab put back where it
/// was, a passage opened from Search, a link or history, and Read Aloud
/// moving its focus verse by verse are not reasons, so none of them takes the
/// pane back (the owner's call, 2026-12-01).
public enum CommentaryReturnReason: Equatable, Sendable {
    /// The pane's own Back.
    case back
    /// Another commentary chosen in the pane's picker.
    case commentaryPicked
    /// A verse chosen on purpose: clicked, its number clicked, or Show Study
    /// Tools on it, whether or not it was the verse already selected. The
    /// chapter lands on it.
    case verseChosen(Int)
    // M4: the reader arriving at a passage a link in front matter opened.

    /// The verse the chapter lands on; nil lands where the reader is.
    public var landingVerse: Int? {
        if case .verseChosen(let verse) = self { verse } else { nil }
    }
}

/// A commentary's installed file as it stands: what tells one install from
/// the next over the same id. Installing replaces the file, so its size,
/// modification time or file number changes, where the module's id, name and
/// metadata may not.
public struct CommentaryModuleRevision: Hashable, Sendable {
    public let size: UInt64
    public let modified: Date
    public let fileNumber: UInt64

    public init(size: UInt64, modified: Date, fileNumber: UInt64) {
        self.size = size
        self.modified = modified
        self.fileNumber = fileNumber
    }

    /// The file at `url` as it stands now, read by `stat` rather than from a
    /// URL's cached resource values; nil where it cannot be read.
    public init?(fileAt url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date else { return nil }
        self.init(
            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
            modified: modified,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        )
    }
}

/// The one identity of a front-matter read, the entry's and a page's alike:
/// the commentary by its id's bytes, the book, the section (none for the
/// entry, or the book's top), and the installed file's revision. Another of
/// any of these is another read: a commentary installed again over the same
/// id is read again, and two ids Swift takes for one are two commentaries.
public struct CommentaryFrontMatterReadKey: Hashable, Sendable {
    public let place: CommentaryFrontMatterPlace
    /// Nil for a commentary with no file of its own, as a bundled one.
    public let revision: CommentaryModuleRevision?

    public init(place: CommentaryFrontMatterPlace, revision: CommentaryModuleRevision?) {
        self.place = place
        self.revision = revision
    }
}
