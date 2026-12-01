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

/// What the commentary pane shows: a place it was sent to, apart from the
/// reader (a front-matter section, or a note's page that the reader's
/// chapter does not show), or the commentary on the reader's chapter, which
/// it follows.
public enum CommentaryPaneContent: Equatable, Sendable {
    case frontMatter(CommentaryFrontMatterPlace)
    /// The page a note is filed on, its chapter's or the page of no chapter,
    /// in the note's commentary: "away" (M4).
    case away(CommentaryNotePlace)
    case chapter
    /// The reader has no chapter open.
    case noChapter
    /// No commentary is installed.
    case noCommentary

    /// The place, while its commentary is installed, ids by their bytes;
    /// otherwise the reader's chapter. The place's commentary is the pane's
    /// while it shows, whichever the pane's preference names (the owner's
    /// call, M4: only the picker writes the preference). The place stands
    /// whether or not the reader has a chapter, and whichever chapter it has.
    ///
    /// A note is away only where the pane at home would not show it: in
    /// another commentary than `homeModuleID`, the one the preference names,
    /// or in a chapter outside `shown`, the English chapters the reader's
    /// chapter covers, or filed under no chapter (`isHome`).
    ///
    /// `drawn` is the same document-aware answer the state's transitions
    /// take (`isHome`): a note the home document does not draw is away,
    /// though its chapter is shown, so its page is read and landed on
    /// (Codex, round 3).
    public static func resolve(
        place: CommentaryPlace?, homeModuleID: String?,
        installedModuleIDs: [String], hasChapter: Bool,
        shown: [LampVersification.Chapter] = [], drawn: Bool? = nil
    ) -> CommentaryPaneContent {
        guard !installedModuleIDs.isEmpty else { return .noCommentary }
        if let place, isShown(place, installed: installedModuleIDs) {
            switch place {
            case .frontMatter(let section, _):
                return .frontMatter(section)
            case .note(let note):
                if !isHome(note, homeModuleID: homeModuleID, shown: shown, drawn: drawn, confirmed: true) { return .away(note) }
            }
        }
        return hasChapter ? .chapter : .noChapter
    }

    /// Whether the pane at home shows `note`: it is in the commentary
    /// `homeModuleID` names, by bytes, and the home document draws it
    /// (`drawn`: its `location(of:)` is found). The pages of the chapters
    /// another numbering covers are read with the passages earlier chapters
    /// start, so the Russian Romans 14, showing the English 14 and 16, can
    /// draw a note filed under 15 (Codex, round 2). Where no home document
    /// for the reader's chapter is up yet (`drawn` nil), the note's filed
    /// chapter among those `shown` stands in, until one is; but a place
    /// already away (`confirmed`) stays away until the home document says
    /// it draws the note: a chapter cached before a commentary was
    /// installed again may not (Codex, round 5).
    public static func isHome(
        _ note: CommentaryNotePlace, homeModuleID: String?, shown: [LampVersification.Chapter], drawn: Bool? = nil,
        confirmed: Bool = false
    ) -> Bool {
        guard let homeModuleID, LampExactID(homeModuleID) == LampExactID(note.moduleID) else { return false }
        if let drawn { return drawn }
        if confirmed { return false }
        guard let chapter = note.chapterNumber else { return false }
        return shown.contains(LampVersification.Chapter(book: note.bookNumber, chapter: chapter))
    }

    /// Whether `place` is one the pane can show: its commentary installed,
    /// by bytes.
    public static func isShown(_ place: CommentaryPlace?, installed: [String]) -> Bool {
        guard let place else { return false }
        return installed.contains { LampExactID($0) == LampExactID(place.moduleID) }
    }

    /// The commentary the pane shows, in its installed spelling: a place's
    /// while it shows (`resolve`), else the one `preferred` names
    /// (`activeCommentaryID`).
    public static func paneCommentaryID(place: CommentaryPlace?, preferred: String, installed: [String]) -> String? {
        if let place, isShown(place, installed: installed) {
            return installed.first { LampExactID($0) == LampExactID(place.moduleID) }
        }
        return activeCommentaryID(preferred: preferred, installed: installed)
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

}

/// A place the commentary pane lands on once (M4): a note or a block in
/// one, a front-matter section's block. Each link followed is a landing of
/// its own, by `serial`, made by the first document up that draws the place,
/// and not made again: coming back to that chapter later does not jump to
/// it.
public struct CommentaryPlaceLanding: Equatable, Sendable {
    public let place: CommentaryPlace
    public let serial: Int

    public init(place: CommentaryPlace, serial: Int) {
        self.place = place
        self.serial = serial
    }
}

/// Why the commentary pane goes back from a place to the reader's chapter:
/// the one list of what ends "away" (`StudyPaneState.returnToReader`).
/// Nothing else does. Scrolling, changing chapter (but to one that shows the
/// note the pane is at), a tab put back where it was, a passage opened from
/// Search, a link or history, and Read Aloud moving its focus verse by verse
/// are not reasons, so none of them takes the pane back (the owner's calls,
/// 2026-12-01).
public enum CommentaryReturnReason: Equatable, Sendable {
    /// The pane's own Back.
    case back
    /// Another commentary chosen in the pane's picker.
    case commentaryPicked
    /// A verse chosen on purpose: clicked, its number clicked, or Show Study
    /// Tools on it, whether or not it was the verse already selected. The
    /// chapter lands on it.
    case verseChosen(Int)
    /// The reader arrived at a chapter whose commentary shows the note the
    /// pane is at (`CommentaryPaneContent.isHome`): the pane is home by
    /// 0097, and lands on the note.
    case readerArrived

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
