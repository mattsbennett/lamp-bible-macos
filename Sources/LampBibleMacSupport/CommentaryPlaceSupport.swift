import Foundation
import LampCore
import LampModuleKit

/// A commentary's note as the pane opens it: the unit core's resolver found
/// (`LampCommentaryReader.LinkedRow`), by its module, its book, the chapter
/// whose page lists it (none for a unit filed under no chapter), its stored
/// id, and the block a link's anchor named in it.
///
/// Where the anchor's block is in a row below the one linked, this is that
/// row: the block carries its own (`LinkedBlock.row`), which may be filed
/// under another chapter. Two notes are one where their module and unit ids
/// are the same bytes (`LampExactID`); the passage is not part of it, as the
/// id names it.
public struct CommentaryNotePlace: Hashable, Sendable {
    public let moduleID: String
    public let bookNumber: Int
    public let chapterNumber: Int?
    /// The unit's stored id, its `unitID`, never `module:unitID`.
    public let unitID: String
    public let block: LampBlockAnchor?
    /// The unit's passage, by which the reader opens it; nil where core
    /// read none.
    public let startReference: Int?
    public let endReference: Int?

    public init(
        moduleID: String, bookNumber: Int, chapterNumber: Int?, unitID: String,
        block: LampBlockAnchor? = nil, startReference: Int? = nil, endReference: Int? = nil
    ) {
        self.moduleID = moduleID
        self.bookNumber = bookNumber
        self.chapterNumber = chapterNumber
        self.unitID = unitID
        self.block = block
        self.startReference = startReference
        self.endReference = endReference
    }

    /// The unit's id as a page gives it (`LampCommentaryUnit.id`).
    public var unitKey: String { "\(moduleID):\(unitID)" }

    /// The page the note is filed on, which the pane reads while away.
    public var page: CommentaryUnitPage {
        CommentaryUnitPage(moduleID: moduleID, bookNumber: bookNumber, chapterNumber: chapterNumber)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID(lhs.moduleID) == LampExactID(rhs.moduleID)
            && lhs.bookNumber == rhs.bookNumber && lhs.chapterNumber == rhs.chapterNumber
            && LampExactID(lhs.unitID) == LampExactID(rhs.unitID) && lhs.block == rhs.block
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(LampExactID(moduleID))
        hasher.combine(bookNumber)
        hasher.combine(chapterNumber)
        hasher.combine(LampExactID(unitID))
        hasher.combine(block)
    }
}

/// One page of a commentary: a chapter of a book, or the book's units filed
/// under no chapter, as `commentaryPages` reads it with a nil chapter. What
/// the pane reads while away at a note, compared by the module's bytes.
public struct CommentaryUnitPage: Hashable, Sendable {
    public let moduleID: String
    public let bookNumber: Int
    public let chapterNumber: Int?

    public init(moduleID: String, bookNumber: Int, chapterNumber: Int?) {
        self.moduleID = moduleID
        self.bookNumber = bookNumber
        self.chapterNumber = chapterNumber
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID(lhs.moduleID) == LampExactID(rhs.moduleID)
            && lhs.bookNumber == rhs.bookNumber && lhs.chapterNumber == rhs.chapterNumber
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(LampExactID(moduleID))
        hasher.combine(bookNumber)
        hasher.combine(chapterNumber)
    }
}

/// A place in a commentary the pane can be sent to: a front-matter section
/// (M3's place) or a block in it, or a note or a block in it.
public enum CommentaryPlace: Hashable, Sendable {
    case frontMatter(CommentaryFrontMatterPlace, block: LampBlockAnchor?)
    case note(CommentaryNotePlace)

    public var moduleID: String {
        switch self {
        case .frontMatter(let place, _): place.moduleID
        case .note(let note): note.moduleID
        }
    }

    public var bookNumber: Int {
        switch self {
        case .frontMatter(let place, _): place.bookNumber
        case .note(let note): note.bookNumber
        }
    }
}

/// Where a commentary link opens, as the Mac follows it.
public enum CommentaryLinkDestination: Hashable, Sendable {
    /// A note, a front-matter section, or a block in either.
    case place(CommentaryPlace)
    /// No note the link names, or a commentary not installed: its passage.
    case passage(reference: Int, endReference: Int?)
    /// A front-matter section the volume lacks: no passage stands in for
    /// it, and the pane says it isn't there (M3's "Section Not Found").
    case missingSection(CommentaryFrontMatterPlace)
}

/// What following a commentary link from outside the pane does (a link
/// Lamp is opened with, Search's Open in Commentary, a book's link): the
/// reader moves to the passage, where the reader's translation has it, and
/// the pane goes to the place.
public struct CommentaryLinkOpening: Equatable, Sendable {
    /// What the reader does (`CommentaryReaderNumbering.readerMove`).
    public let move: CommentaryReaderMove
    /// Where the commentary pane goes; nil for a passage alone.
    public let place: CommentaryPlace?

    public init(move: CommentaryReaderMove, place: CommentaryPlace?) {
        self.move = move
        self.place = place
    }

    /// The verse the reader opens at, in its own numbering; nil where it
    /// stays where it is.
    public var readerAt: Int? { move.verse }

    /// The opening for `destination` (`CommentaryLinkReader.read`) beside a
    /// reader numbered by `numbering`, whose translation holds the chapters
    /// `chapterCounts` gives, with a plan reading's ranges on screen or
    /// none:
    ///
    /// - a note: the reader at its passage where it can show it
    ///   (`readerMove`), and the pane at the note, landed on once the
    ///   reader's chapter draws it, whether or not the reader moves;
    /// - front matter: the pane there, the reader where it is;
    /// - a passage (no note found, or a commentary not installed): the
    ///   reader there, where it can show it;
    /// - a missing section: the pane's "Section Not Found".
    public static func opening(
        for destination: CommentaryLinkDestination, numbering: CommentaryReaderNumbering,
        chapterCounts: [Int: Int], planReadings: [ClosedRange<Int>]? = nil
    ) -> CommentaryLinkOpening {
        func move(_ start: Int?, _ end: Int?) -> CommentaryReaderMove {
            guard let start else { return .stay }
            return numbering.readerMove(start, through: end, chapterCounts: chapterCounts, planReadings: planReadings)
        }
        switch destination {
        case .place(.note(let note)):
            return CommentaryLinkOpening(move: move(note.startReference, note.endReference), place: .note(note))
        case .place(let place):
            return CommentaryLinkOpening(move: .stay, place: place)
        case .passage(let reference, let endReference):
            return CommentaryLinkOpening(move: move(reference, endReference), place: nil)
        case .missingSection(let section):
            return CommentaryLinkOpening(move: .stay, place: .frontMatter(section, block: nil))
        }
    }

    /// The commentary place a search hit names (its `place`, never its
    /// `id`): a note or front matter, which Search opens in the commentary
    /// (Open in Commentary); nil for any other hit.
    public static func link(ofSearchHit result: LampModuleSearchResult) -> LampApplicationLink? {
        switch result.place {
        case .commentaryPassage?, .commentaryFrontMatter?: result.place
        default: nil
        }
    }
}

/// The one read of a commentary link (`LampApplicationLink`'s
/// `.commentaryPassage` and `.commentaryFrontMatter`): core's resolver
/// (`LampLibrary.resolveCommentaryLink`) read as a place the pane opens.
public enum CommentaryLinkReader {
    /// Where `link` opens, among the commentaries `installed`, matched by
    /// their ids' bytes:
    ///
    /// - nil for a link that is no commentary place, or one whose module,
    ///   unit, suffix or section holds a NUL, which core's resolver refuses;
    /// - a commentary not installed: a note link's passage, as the phone's
    ///   `notInstalled` opens it (core's library answers nil there, where
    ///   its bare reader would have answered the passage); a front-matter
    ///   link's nothing, since no passage stands in for front matter;
    /// - otherwise what `resolve` answers, read by `destination(of:in:)`; a
    ///   front-matter section the volume lacks is `missingSection`.
    public static func read(
        _ link: LampApplicationLink,
        installed: [String],
        resolve: (LampApplicationLink) async throws -> LampCommentaryReader.LinkDestination?
    ) async throws -> CommentaryLinkDestination? {
        let moduleID: String
        let keys: [String?]
        switch link {
        case let .commentaryPassage(id, _, _, suffix, unit, _):
            moduleID = id
            keys = [id, suffix, unit]
        case let .commentaryFrontMatter(id, _, sectionID, _):
            moduleID = id
            keys = [id, sectionID]
        default:
            return nil
        }
        guard !keys.contains(where: { $0?.contains("\u{0}") == true }) else { return nil }
        guard installed.contains(where: { LampExactID($0) == LampExactID(moduleID) }) else {
            if case let .commentaryPassage(_, reference, endReference, _, _, _) = link {
                return .passage(reference: reference, endReference: endReference)
            }
            return nil
        }
        guard let resolved = try await resolve(link) else {
            if case let .commentaryFrontMatter(id, book, sectionID, _) = link {
                return .missingSection(CommentaryFrontMatterPlace(moduleID: id, bookNumber: book, sectionID: sectionID))
            }
            return nil
        }
        return destination(of: resolved, in: moduleID)
    }

    /// Core's answer as the Mac opens it, in the commentary `moduleID`: a
    /// unit is a note, landing on the row holding the anchor's block where
    /// one was found (`block?.row ?? row`); a front-matter section is its
    /// place, at the section holding the block; a passage is a passage.
    public static func destination(
        of resolved: LampCommentaryReader.LinkDestination, in moduleID: String
    ) -> CommentaryLinkDestination {
        switch resolved {
        case let .unit(row, block):
            let landing = block?.row ?? row
            return .place(.note(CommentaryNotePlace(
                moduleID: moduleID, bookNumber: landing.bookNumber, chapterNumber: landing.chapterNumber,
                unitID: landing.id, block: block?.anchor,
                startReference: landing.startReference ?? row.startReference,
                endReference: landing.startReference == nil ? row.endReference : landing.endReference
            )))
        case let .frontMatter(row, block):
            let landing = block?.row ?? row
            return .place(.frontMatter(
                CommentaryFrontMatterPlace(moduleID: moduleID, bookNumber: landing.bookNumber, sectionID: landing.sectionID),
                block: block?.anchor
            ))
        case let .passage(reference, endReference):
            return .passage(reference: reference, endReference: endReference)
        }
    }
}
