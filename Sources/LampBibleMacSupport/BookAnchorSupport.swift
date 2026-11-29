import Foundation
import LampCore
import LampModuleKit

// Where a link into a book lands: the block whose `id` is the link's anchor.
//
// Interim: core's 6.7 adds one block-id walk for books and commentaries, with
// the rule `BookAnchor.find` keeps as its spec, and the Mac takes that in its
// place then (M4).

/// A section's blocks as an anchor is looked for in them: each block's `id`
/// and its children's, in the order they are drawn. Only ids, so finding a
/// place does not wait on how a block or a figure's children are drawn.
public struct BookAnchorIDs: Equatable, Sendable {
    public let id: String?
    public let childIDs: [String?]

    public init(id: String?, childIDs: [String?] = []) {
        self.id = id
        self.childIDs = childIDs
    }

    /// Every block of a section, its children being a figure's parts.
    public static func of(_ blocks: [LampBookContentBlock]) -> [BookAnchorIDs] {
        blocks.map { BookAnchorIDs(id: $0.id, childIDs: $0.children.map(\.id)) }
    }
}

public enum BookAnchor {
    public enum Place: Equatable, Sendable {
        /// A block of the section, by its index.
        case block(Int)
        /// One of a figure's children: the figure's index and the child's.
        case child(block: Int, child: Int)

        /// The section's block the place is in.
        public var blockIndex: Int {
            switch self {
            case .block(let index), .child(let index, _): index
            }
        }
    }

    /// Where `anchor` is in a section: the first block, in the order drawn,
    /// whose `id` it is — a figure before its own children — or nil when no
    /// block has it, which opens the section at its top. By bytes, as core
    /// compares a declared ID: `String` equality takes two spellings of
    /// "Café" as one.
    public static func find(_ anchor: String, in blocks: [BookAnchorIDs]) -> Place? {
        let wanted = Array(anchor.utf8)
        guard !wanted.isEmpty else { return nil }
        func matches(_ id: String?) -> Bool { id.map { Array($0.utf8) == wanted } ?? false }
        for (blockIndex, block) in blocks.enumerated() {
            if matches(block.id) { return .block(blockIndex) }
            if let child = block.childIDs.firstIndex(where: matches) {
                return .child(block: blockIndex, child: child)
            }
        }
        return nil
    }
}

/// The scroll id a figure's child is drawn with, so a link to it can scroll
/// past the figure's title to the child itself. Keyed by the child's own
/// `id`, which the view drawing it has; the section's blocks are scrolled to
/// by their index, so the two never collide.
public struct BookAnchorChildScrollID: Hashable, Sendable {
    public let anchor: String

    public init(anchor: String) {
        self.anchor = anchor
    }
}

/// A link's ask to show a block of a section, handed to the section's reader
/// and dropped once used, so coming back to the section later opens it where
/// it was left rather than at the link's block again.
public struct BookAnchorRequest: Equatable, Sendable {
    /// The section's row (`LampBookSection.id`), not its declared ID.
    public let sectionRowID: String
    public let anchor: String
    /// Told apart from the last request for the same place, so a second
    /// click on one link scrolls back to it.
    public let serial: Int

    public init(sectionRowID: String, anchor: String, serial: Int) {
        self.sectionRowID = sectionRowID
        self.anchor = anchor
        self.serial = serial
    }

    /// Where the reader of section `sectionRowID` lands for this request:
    /// nil when it is for another section, which this one leaves for its
    /// own reader; otherwise the anchor's block, or the section's header
    /// (-1) when no block has it.
    public func landing(inSection sectionRowID: String, blocks: [BookAnchorIDs]) -> BookAnchorLanding? {
        guard sectionRowID == self.sectionRowID else { return nil }
        guard let place = BookAnchor.find(anchor, in: blocks) else {
            return BookAnchorLanding(blockIndex: -1, child: nil)
        }
        switch place {
        case .block(let index):
            return BookAnchorLanding(blockIndex: index, child: nil)
        case .child(let index, _):
            return BookAnchorLanding(blockIndex: index, child: BookAnchorChildScrollID(anchor: anchor))
        }
    }
}

public struct BookAnchorLanding: Equatable, Sendable {
    /// The block scrolled to, and the one the reading position records:
    /// a figure's when the anchor is one of its children. -1 is the header.
    public let blockIndex: Int
    /// The child scrolled to after its figure, when the anchor is one.
    public let child: BookAnchorChildScrollID?
}

/// Where a link in a book's text that names a place in the app goes, given
/// what is installed: a book's section, or a commentary's note. Nil for a
/// place nothing installed can show, which the text then opens its own way.
public enum BookPlaceRoute: Equatable, Sendable {
    /// A book, by the installed module's own ID, and a section in it by its
    /// declared ID, at a block by `anchor`.
    case book(moduleID: String, sectionID: String?, anchor: String?)
    /// A commentary's note, opened in the study pane beside the reader at
    /// the verse its passage opens the reader at
    /// (`LampDeepLink.readerReference(forNoteAt:)`). The exact unit and
    /// anchor wait for a reader that opens a note by itself (M2).
    case commentary(moduleID: String, reference: Int)

    /// The installed IDs are matched by bytes, and the route names the one
    /// installed rather than the link's spelling, which SQLite would not
    /// find.
    public init?(link: LampApplicationLink, bookIDs: [String], commentaryIDs: [String]) {
        func installed(_ moduleID: String?, in ids: [String]) -> String? {
            guard let moduleID else { return nil }
            let wanted = Array(moduleID.utf8)
            return ids.first { Array($0.utf8) == wanted }
        }
        switch link {
        case .book(let moduleID, let sectionID, let anchor):
            guard let book = installed(moduleID, in: bookIDs) else { return nil }
            self = .book(moduleID: book, sectionID: sectionID, anchor: sectionID == nil ? nil : anchor)
        case .commentaryPassage(let moduleID, let reference, _, _, _, _):
            guard let commentary = installed(moduleID, in: commentaryIDs) else { return nil }
            self = .commentary(
                moduleID: commentary,
                reference: LampDeepLink.readerReference(forNoteAt: reference)
            )
        default:
            return nil
        }
    }
}
