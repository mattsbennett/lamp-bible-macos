import AppKit
import Foundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

// A 2.3 commentary's front matter (introductions, outlines, key themes) as
// the commentary pane draws it: one section at a time, as a document of the
// pane's own, built off the main thread as a chapter is. The read and the
// outline are core's (`LampLibrary.commentaryFrontMatterSection`,
// `LampCommentaryFrontMatterContents`); the Mac only draws.

/// One front-matter section read to be drawn: the book's outline, the
/// section with its blocks, and the volume's media its blocks name.
struct CommentaryFrontMatterPage: Sendable {
    /// Where it opens, at the section's own id.
    let place: CommentaryFrontMatterPlace
    let contents: LampCommentaryFrontMatterContents
    let page: LampCommentaryFrontMatterPage
    let media: CommentaryModuleMedia
}

/// What a place opens.
enum CommentaryFrontMatterLoad: Sendable {
    case page(CommentaryFrontMatterPage)
    /// The book's front matter from its top, where it has several
    /// top-level sections: a list of them all.
    case top(CommentaryFrontMatterPlace, LampCommentaryFrontMatterContents)
    /// No such section, or no front matter in that book: the book's
    /// outline, empty where it has none.
    case missing(CommentaryFrontMatterPlace, LampCommentaryFrontMatterContents)

    var contents: LampCommentaryFrontMatterContents {
        switch self {
        case .page(let page): page.contents
        case .top(_, let contents), .missing(_, let contents): contents
        }
    }

    /// The place it answers.
    var place: CommentaryFrontMatterPlace {
        switch self {
        case .page(let page): page.place
        case .top(let place, _), .missing(let place, _): place
        }
    }

    /// Whether what this load drew may stay up, live, while `requested` is
    /// read: only for the same commentary and book, by bytes. Another
    /// commentary's document left up kept its section links, and a click
    /// there replaced the place asked for with one in the former commentary
    /// (found by Codex).
    func standsIn(for requested: CommentaryFrontMatterPlace) -> Bool {
        place.at(nil) == requested.at(nil)
    }

    /// How the pane's bar steps from here: the book's outline, the section
    /// shown, and the sections before and after it. Nil unless this load's
    /// commentary and book are `requested`'s, by bytes: while another
    /// book's place is read, the outline held is the last book's, and its
    /// section ids opened in the new book an unrelated section or none
    /// (found by Codex).
    func navigation(toward requested: CommentaryFrontMatterPlace) -> CommentaryFrontMatterNavigation? {
        guard standsIn(for: requested) else { return nil }
        guard case .page(let page) = self else {
            return CommentaryFrontMatterNavigation(contents: contents, shownSectionID: nil, previous: nil, next: nil)
        }
        let shown = page.page.section.sectionID
        let around = contents.neighbours(of: shown)
        return CommentaryFrontMatterNavigation(contents: contents, shownSectionID: shown, previous: around.previous, next: around.next)
    }
}

/// The front-matter bar's contents menu and its Previous and Next.
struct CommentaryFrontMatterNavigation {
    let contents: LampCommentaryFrontMatterContents
    /// The section shown; nil for the list from the top or a section not
    /// found.
    let shownSectionID: String?
    let previous: LampCommentaryFrontMatterSection?
    let next: LampCommentaryFrontMatterSection?
}

enum CommentaryFrontMatterReader {
    /// What `place` opens, through the library's own reads, which run off
    /// the main actor: the book's sections, then the section asked for (or
    /// its only top-level one), then the volume's media. `.top` where a
    /// place with no section finds several top-level sections, `.missing`
    /// where it finds none or not the one asked for.
    ///
    /// `commentaryIDs` are the installed commentaries, which the media
    /// folders are told apart from.
    static func load(
        _ place: CommentaryFrontMatterPlace, library: LampLibrary, commentaryIDs: [String]
    ) async throws -> CommentaryFrontMatterLoad {
        let sections = try await library.commentaryFrontMatterSections(moduleID: place.moduleID, bookNumber: place.bookNumber)
        let contents = LampCommentaryFrontMatterContents(sections: sections)
        try Task.checkCancellation()
        guard let sectionID = place.sectionID ?? contents.entrySectionID else {
            return contents.sections.isEmpty ? .missing(place, contents) : .top(place, contents)
        }
        guard let page = try await library.commentaryFrontMatterSection(
            moduleID: place.moduleID, bookNumber: place.bookNumber, sectionID: sectionID
        ) else { return .missing(place, contents) }
        try Task.checkCancellation()
        // None read is none drawn, as a chapter's: each block says its file
        // is missing.
        let items = (try? await library.commentaryMedia(moduleID: place.moduleID, bookNumber: place.bookNumber)) ?? []
        let root = library.rootURL
        let media = CommentaryModuleMedia(
            items: items,
            folders: LampBookMediaFiles.libraryFolders(
                libraryRootURL: root, moduleID: place.moduleID, kind: .commentary, otherModulesOfKind: commentaryIDs
            ),
            libraryRootURL: root
        )
        return .page(CommentaryFrontMatterPage(
            place: place.at(page.section.sectionID), contents: contents, page: page, media: media
        ))
    }
}

extension NSAttributedString.Key {
    /// On a front-matter section's link: the section (`CommentarySectionMark`),
    /// which clicking it opens.
    static let lampCommentarySection = NSAttributedString.Key("lampCommentarySection")
}

/// On a link to a front-matter section: where it opens. The pane's own
/// attribute, so a module's text cannot forge one with a link of its own.
final class CommentarySectionMark: NSObject, @unchecked Sendable {
    /// What a section's link links to; the section is the link's own
    /// attribute.
    static let url = URL(string: "lampbible://commentary-section")!

    let place: CommentaryFrontMatterPlace

    init(place: CommentaryFrontMatterPlace) {
        self.place = place
    }
}

extension CommentaryDocument {
    /// Everything about a front-matter load that is drawn, hashed: the
    /// book's outline (the trail above a section and the list below it),
    /// the section's title and stored blocks, and the media they name.
    static func contentFingerprint(of load: CommentaryFrontMatterLoad) -> Int {
        var hasher = Hasher()
        let contents: LampCommentaryFrontMatterContents
        switch load {
        case .page(let page):
            hasher.combine(0)
            contents = page.contents
            hasher.combine(LampExactID(page.page.section.sectionID))
            hasher.combine(LampExactID(page.page.section.title))
            // By its bytes: Swift's hashing takes a composed and a
            // decomposed spelling for one, and a web link's address in
            // either is another address (found by Codex).
            if let json = page.page.blocksJSON {
                hasher.combine(LampExactID(json))
            } else {
                // A page made without its stored blocks: their encoding.
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                hasher.combine((try? encoder.encode(page.page.blocks)) ?? Data())
            }
            page.media.hash(into: &hasher)
        case .top(_, let top):
            hasher.combine(1)
            contents = top
        case .missing(_, let missing):
            hasher.combine(2)
            contents = missing
        }
        hasher.combine(contents.sections.count)
        for section in contents.sections {
            hasher.combine(LampExactID(section.sectionID))
            hasher.combine(section.parentSectionID.map(LampExactID.init))
            hasher.combine(LampExactID(section.title))
            hasher.combine(section.depth)
            hasher.combine(section.orderIndex)
        }
        return hasher.finalize()
    }

    /// The key of the document `build(frontMatter:style:)` builds of
    /// `load`, without building it: the place drawn, its title and
    /// `contentFingerprint(of:)`. Nil for a load that draws nothing.
    static func frontMatterKey(of load: CommentaryFrontMatterLoad, style: CommentaryTextStyle) -> Key? {
        let place: CommentaryFrontMatterPlace
        let title: String
        switch load {
        case .page(let page):
            place = page.place
            title = page.page.section.title
        case .top(let top, _):
            place = top.at(nil)
            title = "Front Matter"
        case .missing:
            return nil
        }
        return Key(title: title, unitIDs: [], content: contentFingerprint(of: load), style: style, frontMatter: place)
    }

    /// A front-matter section as the pane draws it, or the list of a book's
    /// sections from its top; nil for a load that found nothing.
    ///
    /// A section draws the sections above it as a quiet trail, each a link
    /// to its own, then its title, then its blocks as a unit's are drawn
    /// (front matter has no notes), then every section below it, each a
    /// link, set in by how far below it is. The list from the top is every
    /// section, set in by its place in the outline.
    ///
    /// It has no anchors and no targets: no verse is followed to it, and
    /// nothing in it moves the reader.
    static func build(frontMatter load: CommentaryFrontMatterLoad, style: CommentaryTextStyle) -> CommentaryDocument? {
        guard let key = frontMatterKey(of: load, style: style), let place = key.frontMatter else { return nil }
        let title = key.title
        let contents = load.contents
        var writer = CommentaryTextWriter(style: style)
        var spacing: CGFloat = 0
        var places = CommentaryDocument.Places()
        @discardableResult
        func add(_ block: NSAttributedString, spacedBy space: CGFloat) -> Int {
            writer.append(block, spacingBefore: space)
        }
        func mark(_ section: LampCommentaryFrontMatterSection) -> CommentarySectionMark {
            CommentarySectionMark(place: place.at(section.sectionID))
        }

        let shownID: String?
        let listed: [LampCommentaryFrontMatterSection]
        if case .page(let page) = load {
            let section = page.page.section
            shownID = section.sectionID
            writer.media = [place.moduleID: page.media]
            let trail = contents.ancestors(of: section.sectionID)
            if !trail.isEmpty {
                add(writer.outlinePath(trail.map(\.title), marks: trail.map(mark)), spacedBy: 0)
            }
            add(writer.heading(title), spacedBy: trail.isEmpty ? 0 : 6)
            spacing = 14
            let (pieces, _) = writer.blockPieces(
                page.page.blocks, sectionID: section.id, moduleID: place.moduleID, notes: [], numbers: [:]
            )
            var blockStarts: [Int?] = Array(repeating: nil, count: page.page.blocks.count)
            for (index, piece) in pieces.enumerated() {
                let location: Int
                switch piece {
                case .text(let text, let space, _):
                    location = add(text, spacedBy: index == 0 ? spacing : space)
                case .attachment(let attachment, let space, let indent, _):
                    location = add(writer.attachmentParagraph(attachment, indent: indent), spacedBy: index == 0 ? spacing : space)
                }
                if blockStarts.indices.contains(piece.block), blockStarts[piece.block] == nil {
                    blockStarts[piece.block] = location
                }
            }
            places.record(blocks: blockStarts, of: LampExactID(section.sectionID), row: 0)
            places.section = LampExactID(section.sectionID)
            if !pieces.isEmpty { spacing = 18 }
            listed = contents.below(section.sectionID)
        } else {
            shownID = nil
            add(writer.heading(title), spacedBy: 0)
            spacing = 14
            listed = contents.sections
        }
        // Each section listed is set in by how many sections stand between
        // it and the one shown, by core's outline.
        let base = shownID.map { contents.ancestors(of: $0).count + 1 } ?? 0
        for (index, section) in listed.enumerated() {
            let depth = max(contents.ancestors(of: section.sectionID).count - base, 0)
            add(writer.sectionLink(section.title, mark: mark(section), depth: depth), spacedBy: index == 0 ? spacing : 6)
        }
        return CommentaryDocument(
            key: key,
            text: writer.output,
            anchors: [],
            anchorLocations: [],
            targets: [],
            targetLocations: [],
            places: places
        )
    }
}

extension CommentaryTextWriter {
    /// A front-matter section's title, as a top-level unit's is set.
    func heading(_ title: String) -> NSAttributedString {
        NSAttributedString(
            string: LampBidiNumbers.holdingLeftToRight(title),
            attributes: attributes(font: proseFont(size: fontSize + 3, weight: .bold), color: .labelColor, spaced: false)
        )
    }

    /// The most steps a section's link is set in: six, 132 points, leaves a
    /// link deeper still room to draw in the inspector at its narrowest,
    /// 332 points inside its insets. At depth 16 the indent took all of it
    /// and the link drew nothing (found by Codex).
    static let deepestSectionIndent = 6

    /// A link to a front-matter section, set in `depth` steps, at most
    /// `deepestSectionIndent`.
    func sectionLink(_ title: String, mark: CommentarySectionMark, depth: Int) -> NSAttributedString {
        let font = proseFont(size: fontSize)
        let indent = CGFloat(min(depth, Self.deepestSectionIndent)) * Self.listStep
        return NSAttributedString(string: LampBidiNumbers.holdingLeftToRight(title), attributes: [
            .font: font,
            .foregroundColor: NSColor.lampLink,
            .paragraphStyle: paragraphStyle(font: font, spaced: false, headIndent: indent),
            .link: CommentarySectionMark.url,
            .lampCommentarySection: mark,
        ])
    }
}

/// The way into a book's front matter from the commentary pane: the book's
/// outline, read once per read identity (`CommentaryFrontMatterReadKey`:
/// commentary by bytes, book, installed revision), so moving to another
/// chapter of the same book reads nothing, and a commentary installed again
/// is read again.
@MainActor
@Observable
final class CommentaryFrontMatterEntry {
    /// A book's sections in a commentary, by module id and book number.
    typealias Read = @Sendable (_ moduleID: String, _ bookNumber: Int) async throws -> [LampCommentaryFrontMatterSection]

    /// The read asked for last; nil with no commentary or book.
    private(set) var key: CommentaryFrontMatterReadKey?
    /// The outline last read, and the read it is of. While another revision
    /// of the same book is read it stays up; another book's never shows.
    private(set) var contents: LampCommentaryFrontMatterContents?
    private(set) var contentsKey: CommentaryFrontMatterReadKey?
    /// How many reads it has made.
    @ObservationIgnored private(set) var reads = 0
    /// Which `show` is the latest: only its read may publish. A read let go
    /// of, A then B then A again before the first A answered, cleared the
    /// entry the second A had asked for (found by Codex).
    @ObservationIgnored private var generation = 0

    /// The commentary and book asked for, as a place with no section.
    var book: CommentaryFrontMatterPlace? { key?.place }

    /// The way in: its title (core's `entryTitle`) and the place it opens,
    /// the only top-level section or the list; nil where the book has no
    /// front matter, or its outline is not yet read.
    var way: (title: String, place: CommentaryFrontMatterPlace)? {
        guard let key, let contentsKey, key.place == contentsKey.place,
              let contents, let title = contents.entryTitle else { return nil }
        return (title, key.place.at(contents.entrySectionID))
    }

    /// Reads the outline `key` names with `read`, unless it holds that read
    /// already. A read failed is no front matter; a read cancelled, as a
    /// pane put away cancels it, publishes nothing, and the next `show`
    /// reads again.
    func show(_ key: CommentaryFrontMatterReadKey?, read: Read) async {
        self.key = key
        guard let key, key != contentsKey else { return }
        generation += 1
        let mine = generation
        reads += 1
        let sections: [LampCommentaryFrontMatterSection]?
        do {
            sections = try await read(key.place.moduleID, key.place.bookNumber)
        } catch {
            sections = Task.isCancelled ? nil : []
        }
        // A later show has its own read.
        guard mine == generation, let sections, !Task.isCancelled else { return }
        contents = LampCommentaryFrontMatterContents(sections: sections)
        contentsKey = key
    }
}
