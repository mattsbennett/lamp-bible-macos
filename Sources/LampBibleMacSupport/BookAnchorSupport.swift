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
/// past the figure's title to the child itself. Keyed by the figure's block
/// and the child's place in it, where `BookAnchor.find` found it, never by
/// the child's `id`: SwiftUI hashes that as a `String`, which takes the two
/// spellings of "Café" as one, so a link to the second landed on the first.
/// The section's blocks are scrolled to by a bare index, so the two never
/// collide.
public struct BookAnchorChildScrollID: Hashable, Sendable {
    public let block: Int
    public let child: Int

    public init(block: Int, child: Int) {
        self.block = block
        self.child = child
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
        case .child(let index, let child):
            return BookAnchorLanding(blockIndex: index, child: BookAnchorChildScrollID(block: index, child: child))
        }
    }
}

public struct BookAnchorLanding: Equatable, Sendable {
    /// The block scrolled to, and the one the reading position records:
    /// a figure's when the anchor is one of its children. -1 is the header.
    public let blockIndex: Int
    /// The child scrolled to after its figure, when the anchor is one.
    public let child: BookAnchorChildScrollID?

    public init(blockIndex: Int, child: BookAnchorChildScrollID? = nil) {
        self.blockIndex = blockIndex
        self.child = child
    }
}

/// The block a section's reader scrolled to on opening — a link's, or where
/// the section was left — kept in view while the section is still laying
/// out. A section's pictures are read after it is drawn, each first a line
/// tall, and the scroll offset stays as one above the landing grows, so the
/// landing slid down out of view. Each time the section's height changes
/// the reader scrolls back to it, until the reader scrolls by hand or
/// `length` has passed, after which a change is the reader's own doing
/// (a resized window, a footnote list opened) and moves nothing.
public struct BookLandingHold: Equatable, Sendable {
    /// Long enough for a section's pictures to be read from the disk.
    public static let length: TimeInterval = 3

    private var landing: BookAnchorLanding?
    private var since = Date.distantPast

    public init() {}

    /// The reader has just scrolled to `landing`.
    public mutating func hold(_ landing: BookAnchorLanding, at now: Date) {
        self.landing = landing
        since = now
    }

    /// The reader scrolled by hand: its place is its own.
    public mutating func release() {
        landing = nil
    }

    /// Where to scroll back to after the section's height changed at `now`;
    /// nil once released or `length` after the landing.
    public func landing(afterLayoutChangeAt now: Date) -> BookAnchorLanding? {
        guard let landing, now.timeIntervalSince(since) < Self.length else { return nil }
        return landing
    }
}

/// Where a link in a book's text that names a place in the app goes, given
/// the books installed: a book's section. Nil for a place no installed book
/// has, which the text then opens its own way. A commentary's passage is not
/// followed until core resolves which note it means (step 6; see
/// `BookTextLink`).
public enum BookPlaceRoute: Equatable, Sendable {
    /// A book, by the installed module's own ID, and a section in it by its
    /// declared ID, at a block by `anchor`.
    case book(moduleID: String, sectionID: String?, anchor: String?)

    /// The installed IDs are matched by bytes, and the route names the one
    /// installed rather than the link's spelling, which SQLite would not
    /// find.
    public init?(link: LampApplicationLink, bookIDs: [String]) {
        guard case .book(let moduleID?, let sectionID, let anchor) = link,
              let book = bookIDs.first(where: { sameBytes($0, moduleID) })
        else { return nil }
        self = .book(moduleID: book, sectionID: sectionID, anchor: sectionID == nil ? nil : anchor)
    }
}

/// What a link to a place opens, read before anything moves.
public enum BookPlaceOpening: Equatable, Sendable {
    /// A book, where it opens by itself: the link names no section.
    case book(moduleID: String)
    /// A section of a book, with the book's sections as read, so opening it
    /// does not read the book a second time.
    case section(moduleID: String, section: LampBookSection, sections: [LampBookSection], anchor: String?)
}

extension BookPlaceRoute {
    /// What the route opens, or nil when it would show nothing: a section
    /// the book no longer has — removed or renamed since the link was
    /// written. A link that opens nothing is then opened its own way, at its
    /// web address, and moves nothing first, so the reader stays on the page
    /// it was on.
    ///
    /// `sections` reads a book's sections. A read that fails opens nothing.
    @MainActor
    public func opening(
        sections: (_ moduleID: String) async throws -> [LampBookSection]
    ) async -> BookPlaceOpening? {
        switch self {
        case .book(let moduleID, nil, _):
            return .book(moduleID: moduleID)
        case .book(let moduleID, let sectionID?, let anchor):
            // By bytes, as core compares a declared ID.
            guard let read = try? await sections(moduleID),
                  let section = read.first(where: { sameBytes($0.sectionID, sectionID) })
            else { return nil }
            return .section(moduleID: moduleID, section: section, sections: read, anchor: anchor)
        }
    }
}

/// The links followed in a book's text whose places are being looked up.
/// Only the last link followed lands: a link into the open book reads
/// sections already read and lands at once, so a link to another book
/// followed just before it, still reading that book, finished after it and
/// took the reader there anyway, or opened its web address. A newer link,
/// the reader moving by hand, or the reader leaving the books makes an older
/// lookup land nowhere.
public struct BookPlaceLookups: Equatable, Sendable {
    public struct Lookup: Equatable, Sendable {
        fileprivate let serial: Int
    }

    public enum Outcome: Equatable, Sendable {
        /// Overtaken while it was looked up: neither moves the reader nor
        /// opens the link its own way.
        case superseded
        /// Nothing installed shows the place: the link opens its own way.
        case otherwise
        case open(BookPlaceOpening)
    }

    private var latest = 0

    public init() {}

    /// A link just followed, which overtakes every lookup still running.
    public mutating func begin() -> Lookup {
        latest += 1
        return Lookup(serial: latest)
    }

    /// The reader moved by hand, or left the books: every lookup still
    /// running lands nowhere.
    public mutating func supersede() {
        latest += 1
    }

    /// Whether `lookup` is still the latest: no link followed, nor the
    /// reader moved by hand, since it began.
    public func isLatest(_ lookup: Lookup) -> Bool {
        lookup.serial == latest
    }

    /// What `lookup` does now that it has found `opening`.
    public func outcome(of lookup: Lookup, found opening: BookPlaceOpening?) -> Outcome {
        guard lookup.serial == latest else { return .superseded }
        return opening.map(Outcome.open) ?? .otherwise
    }
}

/// A book's section asked for from outside the reader, as a link Lamp is
/// opened with asks, with an anchor beside it (`initialAnchor`). It is for
/// its own book only: taken as any book's, a link to a section book A has
/// lost left its anchor waiting, and opening book B later, whose section
/// shares the ID, landed B at A's anchor.
public struct BookSectionRequest: Equatable, Sendable {
    /// The book asked for; nil asks the book open.
    public let bookID: String?
    public let sectionID: String?

    public init(bookID: String?, sectionID: String?) {
        self.bookID = bookID
        self.sectionID = sectionID
    }

    public enum Outcome: Equatable, Sendable {
        /// Nothing asked, or `sections` are another book's: the request
        /// waits for its own book's.
        case notHere
        /// The section asked for, by its row or its declared ID.
        case section(LampBookSection)
        /// The book asked for has no such section; its anchor is dropped.
        case missing
    }

    /// What the request comes to in `sections`, the sections read for
    /// `openBookID`, which may still be the last book's as another opens.
    public func outcome(in sections: [LampBookSection], openBookID: String?) -> Outcome {
        guard let sectionID, let book = bookID ?? openBookID,
              sections.contains(where: { $0.moduleID == book })
        else { return .notHere }
        let found = sections.first {
            $0.moduleID == book && (sameBytes($0.id, sectionID) || sameBytes($0.sectionID, sectionID))
        }
        return found.map(Outcome.section) ?? .missing
    }
}

/// The section the latest link Lamp was opened with asks for, and its
/// anchor, kept as one. The reader reads them once the book's sections are
/// read, which is a wait: read apart, a second link into the same book
/// arriving in that wait opened the first link's section at the second's
/// anchor.
public struct BookOutsideLink: Equatable, Sendable {
    public let request: BookSectionRequest
    public let anchor: String?

    /// Nil for a link that names no section, which asks only for its book.
    public init?(bookID: String?, sectionID: String?, anchor: String?) {
        guard sectionID != nil else { return nil }
        request = BookSectionRequest(bookID: bookID, sectionID: sectionID)
        self.anchor = anchor
    }

    public enum Outcome: Equatable, Sendable {
        /// `sections` are another book's: the link waits for its own.
        case waiting
        /// Open `section` at `anchor`; the link is spent.
        case open(LampBookSection, anchor: String?)
        /// Its book has no such section; the link is spent.
        case missing
    }

    public func outcome(in sections: [LampBookSection], openBookID: String?) -> Outcome {
        switch request.outcome(in: sections, openBookID: openBookID) {
        case .notHere: .waiting
        case .section(let section): .open(section, anchor: anchor)
        case .missing: .missing
        }
    }
}

/// Two IDs the same by bytes, as core compares one: `String` equality takes
/// two spellings of "Café" as one.
private func sameBytes(_ a: String, _ b: String) -> Bool {
    a.utf8.elementsEqual(b.utf8)
}
