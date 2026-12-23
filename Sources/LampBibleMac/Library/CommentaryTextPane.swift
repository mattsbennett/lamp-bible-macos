import AppKit
import Combine
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

// The commentary pane draws a chapter's comment as one text view.
//
// It was a SwiftUI lazy stack with a verse group per row. NIC's groups run to
// 90,000 characters, and the scroll link jumps to a new group at every verse
// the reader passes, so each jump built and laid out a group whole on the main
// thread: the styled text, a search for every reference in it, then the
// layout. Now the chapter's text is built once, off the main thread, and
// TextKit 2 lays it out ahead of the pane in idle moments, so following the
// reader is a scroll to text already laid out.

/// What a chapter's commentary is drawn with, which a change to rebuilds it.
struct CommentaryTextStyle: Hashable, Sendable {
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
}

/// A chapter's commentary as the pane draws it: the text, and where each
/// row begins in it.
struct CommentaryDocument: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let title: String
        let unitIDs: [String]
        /// `contentFingerprint(of:)` of the pages.
        let content: Int
        let style: CommentaryTextStyle
        /// The front-matter section drawn, or the book's front matter from
        /// its top (no section id); nil for a chapter.
        var frontMatter: CommentaryFrontMatterPlace? = nil
        /// The reader's chapter, in its own numbering, where the chapters
        /// drawn are not its own (`CommentaryChapterRequest.readerChapter`):
        /// the Septuagint's Psalm 50 beside the English 51. Nil where they
        /// are, as for every English reader, whose key is what it always was.
        var reader: LampVersification.Chapter? = nil
        /// The note's page drawn while the pane is away at it; nil for the
        /// reader's chapter.
        var away: CommentaryUnitPage? = nil

        /// Whether the document stands apart from the reader: front matter,
        /// or a note's page while away. It neither follows the reader nor
        /// leads it.
        var standsApart: Bool { frontMatter != nil || away != nil }
    }

    /// Everything about the pages that is drawn, hashed: the units' order,
    /// heading levels, words, references and places in the outline, and the
    /// sections above each page, which name the section a chapter opens
    /// inside. The same units with other words, as a reinstalled commentary
    /// has, or under another section, or printed in another order, are
    /// another document.
    ///
    /// A unit's references are read from it where they are needed: core
    /// works them out on a first read and keeps them. Gathered by id, as
    /// they were, two ids SQLite tells apart and Swift does not (one
    /// spelled composed, one decomposed) shared one unit's links (found by
    /// Codex).
    /// `contentFingerprint(of:)` with each commentary's media, which its
    /// blocks draw: none given, it is the pages' alone.
    static func contentFingerprint(of pages: [LampCommentaryPage], media: [String: CommentaryModuleMedia]) -> Int {
        guard !media.isEmpty else { return contentFingerprint(of: pages) }
        var hasher = Hasher()
        hasher.combine(contentFingerprint(of: pages))
        for (moduleID, entry) in media.sorted(by: { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }) {
            hasher.combine(LampExactID(moduleID))
            entry.hash(into: &hasher)
        }
        return hasher.finalize()
    }

    static func contentFingerprint(of pages: [LampCommentaryPage]) -> Int {
        // Each text by its bytes: Swift's hashing takes a composed and a
        // decomposed spelling for one, and a web address or a picture's
        // file in either is another (found by Codex in M3's front matter).
        func bytes(_ text: String?) -> LampExactID? { text.map(LampExactID.init) }
        var hasher = Hasher()
        for page in pages {
            hasher.combine(page.units.count)
            for unit in page.units {
                // Ids byte for byte, as core's outline looks them up: a
                // parent spelled composed or decomposed is another parent.
                hasher.combine(LampExactID(unit.id))
                hasher.combine(bytes(unit.moduleName))
                hasher.combine(unit.orderIndex)
                hasher.combine(unit.level)
                hasher.combine(unit.parentID.map(LampExactID.init))
                hasher.combine(unit.hasChildren)
                // The stored blocks, not `hasBlocks`, which decodes them.
                hasher.combine(bytes(unit.blocksJSON))
                hasher.combine(bytes(unit.title))
                hasher.combine(bytes(unit.introduction))
                hasher.combine(bytes(unit.translation))
                hasher.combine(bytes(unit.commentary))
                hasher.combine(bytes(unit.footnotes))
                // Its notes as stored, which a unit drawn by its blocks
                // numbers and draws one by one.
                hasher.combine(bytes(unit.footnotesJSON))
                hasher.combine(unit.startReference)
                hasher.combine(unit.endReference)
                // What its label is made of, with the title and verses.
                hasher.combine(bytes(unit.unitType))
                hasher.combine(bytes(unit.suffix))
                for link in unit.scriptureLinks {
                    hasher.combine(bytes(link.text))
                    hasher.combine(link.startReference)
                    hasher.combine(link.endReference)
                }
            }
            hasher.combine(page.ancestors.count)
            for ancestor in page.ancestors {
                hasher.combine(LampExactID(ancestor.id))
                hasher.combine(ancestor.bookNumber)
                hasher.combine(ancestor.parentID.map(LampExactID.init))
                hasher.combine(bytes(ancestor.title))
                hasher.combine(ancestor.level)
                hasher.combine(ancestor.orderIndex)
            }
        }
        return hasher.finalize()
    }

    let key: Key
    /// Immutable once built; only ever read.
    let text: NSAttributedString
    /// One per row, where it begins, over its own unit's verses: what the
    /// top of the pane is read as (`anchorIndex(containing:)`). Rows are in
    /// printed order, so a later row can start at an earlier verse and a
    /// verse can begin more than one row: the locations rise, the references
    /// need not.
    let anchors: [VerseAnchor]
    /// Where each anchor's row begins, in UTF-16 offsets into `text`.
    let anchorLocations: [Int]
    /// A place a verse is followed to: a row, where it begins, or the outline
    /// path a section folded into a row's trail is drawn in.
    struct Target: Hashable, Sendable {
        let anchor: VerseAnchor
        /// A row's own target, not a folded section's.
        let isRow: Bool
    }

    /// What a verse is followed to (`target(for:)`): every row, over its own
    /// unit's verses, and every section folded into a row's trail, over its
    /// own verses, its start to its end or its start alone, at that row's
    /// path. One a section, not one a row over all its sections: merged,
    /// headings at 2:2 and 2:5 folded into a path at 2:8 covered 2:3 and
    /// took it from a note over 2:1–4 (found by Codex).
    let targets: [Target]
    /// Where each target is, in UTF-16 offsets into `text`.
    let targetLocations: [Int]
    /// Where a link's place is in the text: each unit drawn, and each of a
    /// unit's or a front-matter section's blocks.
    var places = Places()

    /// Where the places a link names are in a document: a unit at its row,
    /// and a block where its first piece is drawn.
    struct Places: Sendable {
        /// A unit's or a section's block, by the owner's id's bytes and the
        /// block's index among its blocks.
        struct BlockKey: Hashable, Sendable {
            let owner: LampExactID
            let block: Int
        }

        /// Each unit, by its id's bytes (`LampCommentaryUnit.id`): where its
        /// row begins, or the row whose outline path it is folded into.
        private(set) var units: [LampExactID: Int] = [:]
        private(set) var blocks: [BlockKey: Int] = [:]
        /// The front-matter section drawn, by its id's bytes; nil for a
        /// chapter, or the list of a book's sections.
        var section: LampExactID?

        /// Records `unit` at `location`, unless it is already recorded: a
        /// unit is drawn once, and folded into one path.
        mutating func record(unit: String, at location: Int) {
            let key = LampExactID(unit)
            if units[key] == nil { units[key] = location }
        }

        /// Records where each of `owner`'s blocks begins, `starts` by block
        /// index. A block that draws nothing is at the next block drawn, or
        /// with none after it, the last drawn before it, or with none drawn,
        /// at `row`, where its unit or section begins.
        mutating func record(blocks starts: [Int?], of owner: LampExactID, row: Int) {
            var previous = Array<Int?>(repeating: nil, count: starts.count)
            var last: Int?
            for index in starts.indices {
                last = starts[index] ?? last
                previous[index] = last
            }
            var next: Int?
            for index in starts.indices.reversed() {
                next = starts[index] ?? next
                let key = BlockKey(owner: owner, block: index)
                if blocks[key] == nil { blocks[key] = next ?? previous[index] ?? row }
            }
        }

        /// Where `owner`'s `block` begins, or with no block, or one it does
        /// not hold, where the unit does; nil for a unit not drawn here.
        func location(of owner: String, block: Int?) -> Int? {
            let key = LampExactID(owner)
            if let block, let location = blocks[BlockKey(owner: key, block: block)] { return location }
            return units[key]
        }
    }

    /// The figure's child `place` names, where its block is drawn here: what
    /// the landing scrolls on to within the figure's view.
    func child(of place: CommentaryPlace) -> Int? {
        guard location(of: place) != nil else { return nil }
        switch place {
        case .note(let note): return note.block?.child
        case .frontMatter(_, let block): return block?.child
        }
    }

    /// Where the pane goes to show `place`: a note's row, or its block; a
    /// front-matter section's block, or the section's top. Nil for a place
    /// this document does not draw: another commentary's or book's front
    /// matter, a note in a chapter's document it is not in, or any note in
    /// front matter.
    func location(of place: CommentaryPlace) -> Int? {
        switch place {
        case .note(let note):
            guard key.frontMatter == nil else { return nil }
            return places.location(of: note.unitKey, block: note.block?.block)
        case .frontMatter(let section, let block):
            guard let shown = key.frontMatter,
                  LampExactID(shown.moduleID) == LampExactID(section.moduleID),
                  shown.bookNumber == section.bookNumber else { return nil }
            // Only the section drawn, by its id's bytes: another section of
            // the same book, the one before it still up while it is read, is
            // no landing (Codex, M4 item 1). No section id is the book's
            // front matter from its top, as the document asked for it.
            if let sectionID = section.sectionID {
                guard places.section == LampExactID(sectionID) else { return nil }
            } else {
                guard shown.sectionID == nil else { return nil }
            }
            guard let block, let sectionID = section.sectionID else { return 0 }
            return places.location(of: sectionID, block: block.block) ?? 0
        }
    }

    /// Where the pane goes to show `target`: one of `targets`.
    func location(of target: Target) -> Int? {
        targets.firstIndex(of: target).map { targetLocations[$0] }
    }

    /// The verse the pane is read as once it shows `target`: that of the row
    /// it is in, as `anchorIndex(containing:)` reads the top edge. A section folded into a 2:5 path, followed from 2:3, is
    /// shown as 2:5, and recorded as 2:3 a later layout read 2:5 as a move
    /// of the pane's own and sent the reader there (found by Codex).
    func passage(showing target: Target) -> Int? {
        anchor(showing: target)?.reference
    }

    /// The row the pane is read as once it shows `target`
    /// (`passage(showing:)`), whole: what is mapped to the reader's
    /// numbering, which a row's range can reach where its start cannot.
    func anchor(showing target: Target) -> VerseAnchor? {
        location(of: target).flatMap(anchorIndex(containing:)).map { anchors[$0] }
    }

    /// Where verse `reference` is followed to: of the targets covering it,
    /// the one starting latest; with none, the one starting latest before
    /// it; with none, the first. A row wins a tie with a folded section's
    /// path, and of two rows starting at one verse, which a chapter in
    /// printed order often has, the first in reading order wins. The shared
    /// `VerseAnchorResolver` picks the same way but breaks ties by list
    /// order, which cannot favour the row in all three cases at once.
    ///
    /// A section folded into a later verse is a target of its own: over John
    /// 2:1–11, drawn at its 2:3 sub-heading beside a note at 2:1, it takes
    /// 2:2–11 while the note keeps 2:1; at 2:3–11 drawn at 2:5 with nothing
    /// at 2:3, it takes 2:3 and 2:4. A row's target does not take the range
    /// of a section folded away from it: inherited, 2:4 went to the 2:1 note
    /// (found by Codex, twice, and replaced the case-by-case targets with
    /// this rule).
    func target(for reference: Int) -> Target? {
        func outranks(_ candidate: Target, _ held: Target?) -> Bool {
            guard let held else { return true }
            if candidate.anchor.reference != held.anchor.reference {
                return candidate.anchor.reference > held.anchor.reference
            }
            return candidate.isRow && !held.isRow
        }
        var covering: Target?
        var preceding: Target?
        var first: Target?
        for target in targets {
            if target.anchor.covers(reference), outranks(target, covering) { covering = target }
            if target.anchor.reference <= reference, outranks(target, preceding) { preceding = target }
            if first.map({ target.anchor.reference < $0.anchor.reference
                || (target.anchor.reference == $0.anchor.reference && target.isRow && !$0.isRow) }) ?? true {
                first = target
            }
        }
        return covering ?? preceding ?? first
    }

    /// Where the reader's verse, as the English `references` it is, is
    /// followed to: the first a target covers, in their order; with none
    /// covered, `target(for:)` of the first (Codex, M4 item 1).
    func target(forAny references: [Int]) -> Target? {
        for reference in references {
            if let target = target(for: reference), target.anchor.covers(reference) { return target }
        }
        return references.first.flatMap(target(for:))
    }

    /// Each page's rows in the order the commentary prints them
    /// (`order_index`, the page's order), as the phone draws them: the
    /// owner's choice, so a section's notes stay together under its title.
    /// One module's rows follow another's, by name then ID. The rows are
    /// core's (`LampCommentaryOutline.rows(of:)`), read a page whole: a
    /// title-only row is an outline path, its trail's titles and its own,
    /// and a row with text is the unit. A row opens with the sections above
    /// it that its page does not hold, each named once, at the first row
    /// drawn under it (`Row.opening`), drawn before its trail.
    ///
    /// No verse heads a run of rows: each unit is labelled where the phone
    /// labels it (`LampCommentaryUnit.verseLabel`, core's), by its title or,
    /// for a verse note, its verse. In printed order NIC returns to a pericope's first verse
    /// between later ones, and run headings repeated it, eighty of them in
    /// Mark 1 where verse order had forty.
    static func build(
        title: String, pages: [LampCommentaryPage], style: CommentaryTextStyle,
        media: [String: CommentaryModuleMedia] = [:], reader: LampVersification.Chapter? = nil,
        away: CommentaryUnitPage? = nil
    ) -> CommentaryDocument {
        let units = pages.flatMap(\.units)
        // Sorted only to be drawn: the key is the pages as given, as the
        // pane fingerprints them when it reads them, or the two keys
        // differed for pages out of order (found by Codex).
        let drawn = modulesDrawn(pages)
        var writer = CommentaryTextWriter(style: style)
        writer.media = media
        var anchors: [VerseAnchor] = []
        var locations: [Int] = []
        var targets: [Target] = []
        var targetLocations: [Int] = []
        var places = Places()
        // A folded row's path is reached over each section in its trail.
        func reach(_ trail: [LampCommentaryUnit], at location: Int) {
            for section in trail {
                targets.append(Target(
                    anchor: VerseAnchor(reference: section.startReference, endReference: section.endReference),
                    isRow: false
                ))
                targetLocations.append(location)
            }
        }

        writer.append(
            NSAttributedString(string: title, attributes: writer.attributes(font: .systemFont(ofSize: 15, weight: .bold), spaced: false)),
            spacingBefore: 0
        )
        let rows = drawn.flatMap { module in module.outline.rows(of: module.units) }
        // The label the reader last saw: a row's own label is drawn only
        // where it says something new. A pericope's exposition runs to
        // several units, each labelled with the pericope's range, and NIC's
        // Mark 1 read "vv. 1–13" over each of them. A path or a title drawn
        // between, or another module, is a new start.
        var shownLabel: String?
        var shownModule: String?
        for (index, row) in rows.enumerated() {
            if row.unit.moduleID != shownModule {
                shownLabel = nil
                shownModule = row.unit.moduleID
            }
            // The first row drawn 24pt under the title, as the first passage was.
            let spacing: CGFloat = locations.isEmpty ? 24 : 14
            let path = row.opening + row.titles
            // Where the row begins: none for a row that draws nothing, such
            // as a container whose notes are in the next chapter, which is
            // then no place to go. Its target at the text's end had the
            // pane read past the text when followed (found by Codex).
            let start: Int?
            var blockStarts: [Int?] = []
            if let title = row.unit.outlineTitle {
                let pathStart = writer.append(writer.outlinePath(path + [title]), spacingBefore: spacing)
                reach(row.trail, at: pathStart)
                start = pathStart
                shownLabel = nil
            } else {
                // `rows(of:)` folds only title-only units, so a row with
                // text has no trail, only the sections it opens with.
                if !path.isEmpty {
                    let pathStart = writer.append(writer.outlinePath(path), spacingBefore: spacing)
                    reach(row.trail, at: pathStart)
                    start = pathStart
                    let drawnUnit = writer.appendUnit(row.unit, underPath: true, after: nil, spacingBefore: 14)
                    shownLabel = drawnUnit.label
                    blockStarts = drawnUnit.blocks
                } else {
                    // A row whose label repeats the one above is reached at
                    // its words, its first paragraph drawn.
                    let drawnUnit = writer.appendUnit(row.unit, underPath: false, after: shownLabel, spacingBefore: spacing)
                    start = drawnUnit.start
                    blockStarts = drawnUnit.blocks
                    if drawnUnit.start != nil { shownLabel = drawnUnit.label }
                }
                // A rule between two pieces of comment, but not under an
                // outline path, which leads into the comment after it.
                if index < rows.count - 1 {
                    writer.ruleBeforeNext(gapAbove: 16, gapBelow: 16)
                }
            }
            // The row is reached where it begins, its sections' path above
            // its label, so the section it is under is in view.
            guard let rowStart = start else { continue }
            // A link to the unit lands on its row, and one to a unit folded
            // into the row's path lands on the path; a block, where it is
            // drawn.
            places.record(unit: row.unit.id, at: rowStart)
            for folded in row.trail { places.record(unit: folded.id, at: rowStart) }
            places.record(blocks: blockStarts, of: LampExactID(row.unit.id), row: rowStart)
            let anchor = VerseAnchor(reference: row.unit.startReference, endReference: row.unit.endReference)
            anchors.append(anchor)
            locations.append(rowStart)
            targets.append(Target(anchor: anchor, isRow: true))
            targetLocations.append(rowStart)
        }
        return CommentaryDocument(
            key: Key(
                title: title, unitIDs: units.map(\.id), content: contentFingerprint(of: pages, media: media), style: style,
                reader: reader, away: away
            ),
            text: writer.output,
            anchors: anchors,
            anchorLocations: locations,
            targets: targets,
            targetLocations: targetLocations,
            places: places
        )
    }

    /// Each commentary's pages as one outline, and its units in the order
    /// they are drawn, each once by its id's bytes: a chapter's own page,
    /// or the pages of the English chapters a reader's chapter covers, read
    /// with the passages an earlier chapter starts, so a unit running from
    /// one into the next is on both. One outline over the joined pages, its
    /// rows made once, so a section opened on the first page is not opened
    /// again on the second. Commentaries in the order the pane prints them,
    /// by name then id; each one's pages in the order given.
    static func modulesDrawn(_ pages: [LampCommentaryPage]) -> [(outline: LampCommentaryOutline, units: [LampCommentaryUnit])] {
        var modules: [(first: LampCommentaryUnit, outline: LampCommentaryOutline, units: [LampCommentaryUnit], seen: Set<LampExactID>)] = []
        for page in pages {
            guard let first = page.units.first else { continue }
            let index = modules.firstIndex { LampExactID($0.first.moduleID) == LampExactID(first.moduleID) } ?? {
                modules.append((first, LampCommentaryOutline(), [], []))
                return modules.count - 1
            }()
            modules[index].outline.add(page)
            for unit in page.units where modules[index].seen.insert(LampExactID(unit.id)).inserted {
                modules[index].units.append(unit)
            }
        }
        return modules
            .sorted { ($0.first.moduleName, $0.first.moduleID) < ($1.first.moduleName, $1.first.moduleID) }
            .map { ($0.outline, $0.units) }
    }

    /// The passage whose comment `offset` falls in: the last to begin at or
    /// before it, or the first when it is above them all.
    func anchorIndex(containing offset: Int) -> Int? {
        guard !anchorLocations.isEmpty else { return nil }
        var low = 0
        var high = anchorLocations.count - 1
        guard offset >= anchorLocations[0] else { return 0 }
        while low < high {
            let middle = (low + high + 1) / 2
            if anchorLocations[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

extension LampCommentaryUnit {
    /// The unit's title, where it has nothing else to say by core's count of
    /// a body (`LampCommentaryOutline.hasText`): drawn as an outline path,
    /// not as a unit.
    var outlineTitle: String? {
        guard !LampCommentaryOutline.hasText(self) else { return nil }
        return shownTitle
    }

    /// The unit's title, trimmed, or nil where it has none or only blanks:
    /// the one test of a title throughout the pane.
    var shownTitle: String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    /// Notes that are the whole of what the unit says, which some
    /// commentaries keep their main comment in. Set as the comment, not as
    /// small grey footnotes, or the pane's main text is its faintest.
    var footnotesAreTheComment: Bool {
        [introduction, translation, commentary].allSatisfy { $0?.isEmpty != false }
    }
}


extension NSAttributedString.Key {
    /// A hairline drawn above a paragraph, as a `Divider` was between two
    /// views: the value is the gap under it, in points, to the paragraph's
    /// first line.
    static let lampCommentaryRuleAbove = NSAttributedString.Key("lampCommentaryRuleAbove")
    /// The SF Symbol drawn before a paragraph's first line, in its indent:
    /// a `CommentaryIcon`.
    static let lampCommentaryIcon = NSAttributedString.Key("lampCommentaryIcon")
    /// The empty paragraph that leaves room under the last passage.
    static let lampCommentaryTail = NSAttributedString.Key("lampCommentaryTail")
    /// On a note's marker in a unit drawn by its blocks: the note
    /// (`CommentaryNoteMark`), which clicking it opens.
    static let lampCommentaryNote = NSAttributedString.Key("lampCommentaryNote")
}

/// A symbol set before a paragraph, as a SwiftUI `Label` sets its icon.
final class CommentaryIcon: NSObject {
    let symbolName: String
    let pointSize: CGFloat
    let weight: NSFont.Weight
    let color: NSColor

    init(symbolName: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor) {
        self.symbolName = symbolName
        self.pointSize = pointSize
        self.weight = weight
        self.color = color
    }

    /// The symbol in `color` as it resolves in the appearance being drawn.
    func image() -> NSImage? {
        NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            )
    }

    var width: CGFloat { image()?.size.width ?? pointSize }
}

/// Builds the chapter's text, a paragraph style per block so the gaps match
/// the stack the pane used to be.
struct CommentaryTextWriter {
    let style: CommentaryTextStyle
    /// Each commentary's media and folders, by module, for the blocks
    /// drawn by views, and its media by id, built once for the chapter.
    var media: [String: CommentaryModuleMedia] = [:] {
        didSet { mediaIndex = media.mapValues { BookSectionReaderDocument.index($0.items) } }
    }
    private(set) var mediaIndex: [String: [String: LampBookMedia]] = [:]
    let output = NSMutableAttributedString()
    /// A rule to draw above the next block: the gap over it and under it.
    private var pendingRule: (above: CGFloat, below: CGFloat)?
    let fontSize: CGFloat
    let lineSpacing: CGFloat

    init(style: CommentaryTextStyle) {
        self.style = style
        fontSize = LampTextScale.commentaryText.clamped(style.fontSize)
        lineSpacing = LampTextScale.commentaryLineSpacing.clamped(style.lineSpacing)
    }

    /// Commentary is English that quotes Hebrew. A paragraph opening on a
    /// Hebrew word would take a right-to-left base direction and draw
    /// "(2 Sam. 22:1)" as "(Sam. 22:1 2)", so every paragraph is held left to
    /// right.
    /// `spaced` for text inside a unit, which the stack set with the reader's
    /// line spacing; headings and paths outside it had none.
    func paragraphStyle(
        font: NSFont,
        spaced: Bool = true,
        lineBreakMode: NSLineBreakMode = .byWordWrapping,
        headIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spaced ? lineSpacing : 0
        paragraph.minimumLineHeight = Self.lineHeight(of: font)
        paragraph.baseWritingDirection = .leftToRight
        paragraph.alignment = .left
        paragraph.lineBreakMode = lineBreakMode
        paragraph.firstLineHeadIndent = headIndent
        paragraph.headIndent = headIndent
        return paragraph
    }

    func attributes(font: NSFont, color: NSColor = .labelColor, spaced: Bool = true) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: paragraphStyle(font: font, spaced: spaced)]
    }

    /// A line's height as SwiftUI's `Text` sets it, which the pane was: the
    /// ascender rounded and the descender rounded up. TextKit rounds their
    /// sum, a point shorter at the default 15pt; measured against SwiftUI
    /// for both typefaces from 11 to 20pt.
    static func lineHeight(of font: NSFont) -> CGFloat {
        font.ascender.rounded() + (-font.descender).rounded(.up)
    }

    func proseFont(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        var descriptor = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        if style.typeface == .serif, let serif = descriptor.withDesign(.serif) { descriptor = serif }
        if italic { descriptor = descriptor.withSymbolicTraits(.italic) }
        return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// Appends `block` as one or more paragraphs, `spacingBefore` above the
    /// first, and returns where it begins.
    @discardableResult
    mutating func append(_ block: NSAttributedString, spacingBefore: CGFloat) -> Int {
        if output.length > 0 {
            let previous = output.attributes(at: output.length - 1, effectiveRange: nil)
            output.append(NSAttributedString(string: "\n", attributes: previous))
        }
        let start = output.length
        output.append(block)
        let string = output.string as NSString
        let firstParagraph = string.paragraphRange(for: NSRange(location: start, length: 0))
        var space = spacingBefore
        if let rule = pendingRule {
            // The rule's room, a point for the line itself, is the space
            // above this paragraph, which draws the rule in it.
            space = rule.above + 1 + rule.below
            output.addAttribute(.lampCommentaryRuleAbove, value: rule.below, range: firstParagraph)
            pendingRule = nil
        }
        // TextKit sets a paragraph's line spacing above its first line too,
        // where the stack of views set none, so that much less space here.
        // Measured: a heading with none, then text with 6pt, had 6pt too many.
        let ownLineSpacing = block.length > 0
            ? (block.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            : 0
        let spacing = max(space - ownLineSpacing, 0)
        guard spacing > 0 else { return start }
        output.enumerateAttribute(.paragraphStyle, in: firstParagraph) { value, range, _ in
            guard let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            paragraph.paragraphSpacingBefore = spacing
            output.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
        return start
    }

    /// A hairline across the column above the next block, as a `Divider`
    /// drew it between two views. It is drawn by that block's paragraph
    /// rather than being one of its own: TextKit gives a line holding only
    /// a space a height of its own, whatever its font.
    mutating func ruleBeforeNext(gapAbove: CGFloat, gapBelow: CGFloat) {
        pendingRule = (gapAbove, gapBelow)
    }

    /// A verse note's label, "v. 3" or "vv. 3–5", where a titled unit sets
    /// its title: small, semibold and grey, as the phone sets it, so it reads
    /// as the note's place, not as its words.
    func verseLabel(_ label: String) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: max(fontSize - 2, 11), weight: .semibold)
        return NSAttributedString(string: label, attributes: [
            .font: font,
            .foregroundColor: NSColor.lampSecondaryText,
            .paragraphStyle: paragraphStyle(font: font, spaced: false),
        ])
    }

    /// Where the comment sits in the commentary's outline: its headings that
    /// have nothing under them, as one quiet line ("Opening discussion ›
    /// Text, Exposition, and Notes") cut short in the middle. A title with
    /// a mark in `marks`, at its place, is a link to that front-matter
    /// section.
    func outlinePath(_ titles: [String], marks: [CommentarySectionMark] = []) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: max(fontSize - 2, 11), weight: .medium)
        let icon = CommentaryIcon(
            symbolName: "list.bullet.indent",
            pointSize: max(fontSize - 3, 10),
            weight: .semibold,
            color: .lampSecondaryText
        )
        var base: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.lampSecondaryText,
            .paragraphStyle: paragraphStyle(font: font, spaced: false, lineBreakMode: .byTruncatingMiddle, headIndent: icon.width + 7),
            .lampCommentaryIcon: icon,
            .toolTip: titles.joined(separator: " › "),
        ]
        let path = NSMutableAttributedString()
        for (index, title) in titles.enumerated() {
            if index > 0 {
                var separator = base
                separator[.foregroundColor] = NSColor.tertiaryLabelColor
                path.append(NSAttributedString(string: "  ›  ", attributes: separator))
            }
            var attributes = base
            if marks.indices.contains(index) {
                attributes[.link] = CommentarySectionMark.url
                attributes[.lampCommentarySection] = marks[index]
            }
            path.append(NSAttributedString(string: LampBidiNumbers.holdingLeftToRight(title), attributes: attributes))
        }
        base.removeAll()
        return path
    }

    /// Appends the unit, its label first (core's `verseLabel`), and returns
    /// where it begins, or nil when it draws nothing.
    @discardableResult
    ///
    /// The label is drawn only over something else the row draws: the
    /// unit's words, notes or references, or the path `underPath` says is
    /// above it. Core labels every untitled unit by its verses, an empty
    /// container too, which alone was a bare "vv. 12–25" that its verse went
    /// to (found by Codex).
    ///
    /// A label the same as `after`, the one the reader last saw, is not
    /// drawn again. Returns where the unit begins, or nil when it draws
    /// nothing, and the label now in force: its own, drawn or not, or nil
    /// where it set its title.
    mutating func appendUnit(
        _ unit: LampCommentaryUnit, underPath: Bool, after shown: String?, spacingBefore: CGFloat
    ) -> (start: Int?, label: String?, blocks: [Int?]) {
        let links = unit.scriptureLinks
        let unmatched = Self.unmatchedLinks(of: unit, links: links)
        // A unit whose blocks draw is drawn by them, where their copy for an
        // older reader is stored, and its other columns as before; any other
        // unit by its columns. Its parts are read once: each read decodes
        // its blocks.
        let parts = unit.blocksJSON == nil ? [] : unit.storedParts
        let drawsBlocks = parts.contains(where: { if case .blocks = $0 { true } else { false } })
        // Blocks are a body, words or none: an uncaptioned picture alone
        // still has its verse label over it.
        let hasBody = [unit.introduction, unit.translation, unit.commentary, unit.footnotes]
            .contains { $0 != nil } || !unmatched.isEmpty || drawsBlocks
        var spacing = spacingBefore
        var start: Int?
        var label: String?
        /// Where each of the unit's blocks begins, by its index: nil for one
        /// that draws nothing.
        var blockStarts: [Int?] = []
        @discardableResult
        func add(_ block: NSAttributedString, spacedBy space: CGFloat? = nil) -> Int {
            let location = append(block, spacingBefore: start == nil ? spacing : space ?? spacing)
            if start == nil { start = location }
            spacing = 10
            return location
        }
        if let title = unit.shownTitle {
            let hasText = LampCommentaryOutline.hasText(unit)
            let font = hasText
                ? proseFont(size: fontSize + (unit.level <= 1 ? 3 : 1), weight: unit.level <= 1 ? .bold : .semibold)
                : NSFont.systemFont(ofSize: max(fontSize - 2, 11), weight: .medium)
            add(NSAttributedString(
                string: LampBidiNumbers.holdingLeftToRight(title),
                attributes: attributes(font: font, color: hasText ? .labelColor : .lampSecondaryText)
            ))
        } else if hasBody || underPath, let own = unit.verseLabel {
            // Untitled or titled only with blanks, which core's label counts
            // as no title too, so this is the unit's verses.
            if own != shown { add(verseLabel(own)) }
            label = own
        }
        func addColumn(_ column: LampCommentaryStoredBody.Column) {
            switch column {
            case .introduction:
                if let introduction = unit.introduction {
                    add(linked(introduction, links: links, font: proseFont(size: fontSize), color: .lampProse))
                }
            case .translation:
                if let translation = unit.translation {
                    add(linked(translation, links: links, font: proseFont(size: fontSize, italic: true), color: .lampSecondaryText))
                }
            case .commentary:
                if let commentary = unit.commentary {
                    add(linked(commentary, links: links, font: proseFont(size: fontSize), color: .lampProse))
                }
            }
        }
        // A unit drawn by its blocks numbers its notes and draws each, as
        // core numbers them (`LampCommentaryUnit.footnoteNumbers`); read
        // once here, as each read decodes them.
        let notes = drawsBlocks ? unit.notes : []
        var marks: CommentaryNoteMarks?
        if drawsBlocks {
            for part in parts {
                switch part {
                case .text(let column, _):
                    addColumn(column)
                case .blocks(let blocks):
                    let (pieces, unitMarks) = blockPieces(
                        blocks, sectionID: unit.id, moduleID: unit.moduleID, notes: notes, numbers: unit.footnoteNumbers
                    )
                    marks = unitMarks
                    blockStarts = Array(repeating: nil, count: blocks.count)
                    for piece in pieces {
                        let location: Int
                        switch piece {
                        case .text(let text, let space, _):
                            location = add(text, spacedBy: space)
                        case .attachment(let attachment, let space, let indent, _):
                            location = add(attachmentParagraph(attachment, indent: indent), spacedBy: space)
                        }
                        if blockStarts.indices.contains(piece.block), blockStarts[piece.block] == nil {
                            blockStarts[piece.block] = location
                        }
                    }
                }
            }
        } else {
            for column in LampCommentaryStoredBody.Column.allCases { addColumn(column) }
        }
        if let marks, !notes.isEmpty {
            for (index, note) in marks.drawnNotes.enumerated() {
                add(noteParagraph(note, marks: marks), spacedBy: index == 0 ? 12 : 6)
                // A note's pictures and recordings, under it, by the one
                // lookup: a note may hold nothing else.
                for item in marks.document.placedMedia(BookMediaPlacement.placements(in: note.content.annotatedText)) {
                    let attachment = blockAttachment(.media(item), document: marks.document, moduleID: unit.moduleID, spoken: item.alt ?? item.filename)
                    add(attachmentParagraph(attachment, indent: 20), spacedBy: 6)
                }
            }
        } else if let footnotes = unit.footnotes {
            if unit.footnotesAreTheComment {
                add(linked(footnotes, links: links, font: proseFont(size: fontSize), color: .lampProse))
            } else {
                add(linked(footnotes, links: links, font: proseFont(size: max(fontSize - 1.5, 10)), color: .lampSecondaryText))
            }
        }
        // A unit drawn by its blocks appends each of its references the
        // drawn unit does not link, judged by what it links, not by its
        // words: a note over a citation's words takes them, and its label
        // is still there to read.
        let appended = drawsBlocks
            // From the unit's first character drawn: the break before it
            // takes the paragraph before's attributes, a link among them.
            ? Self.unlinked(links, in: output, from: start ?? output.length, documents: marks.map { [$0.document] } ?? [])
            : unmatched
        if !appended.isEmpty {
            add(appendedLinks(appended, font: proseFont(size: fontSize)))
        }
        return (start, label, blockStarts)
    }

    /// The passage a reference covers, its end its start where it has none,
    /// to tell two references to one passage apart from two others.
    private struct Passage: Hashable {
        let start: Int
        let end: Int
        init(_ start: Int, _ end: Int?) {
            self.start = start
            self.end = end ?? start
        }
    }

    /// The references of `links` that nothing the unit drew links: neither
    /// its text in `output` from `start`, nor the texts its blocks drawn by
    /// views style (each unit document's texts, as it styles them).
    static func unlinked(
        _ links: [LampScriptureLink], in output: NSAttributedString, from start: Int,
        documents: [BookSectionReaderDocument]
    ) -> [LampScriptureLink] {
        guard !links.isEmpty else { return [] }
        var linked: Set<Passage> = []
        output.enumerateAttribute(.link, in: NSRange(location: start, length: output.length - start)) { value, _, _ in
            if let url = value as? URL, let link = LampScriptureLink(previewURL: url) {
                linked.insert(Passage(link.startReference, link.endReference))
            } else if let url = value as? URL, let cited = BookTextLink.citedPassage(of: url) {
                // A see-note citation, drawn as its note's place.
                linked.insert(Passage(cited.startReference, cited.endReference))
            }
        }
        for document in documents {
            for content in document.index.annotatedTexts {
                for run in document.attributedText(for: content).runs {
                    if let url = run.link, let passage = BookTextLink.citedPassage(of: url) {
                        linked.insert(Passage(passage.startReference, passage.endReference))
                    }
                }
            }
        }
        var seen: Set<Passage> = []
        return links.filter { link in
            let passage = Passage(link.startReference, link.endReference)
            return !linked.contains(passage) && seen.insert(passage).inserted
        }
    }

    /// One thing a unit's blocks draw in the pane, with the space above it:
    /// a paragraph or more of text, or an attachment of its own, a block
    /// drawn by a view or a divider, set in by `indent`.
    ///
    /// Each piece names the block it is of, by its index among the blocks
    /// given, before those that draw nothing are left out: the index a
    /// link's anchor names (`LampBlockAnchor.block`).
    enum BlockPiece {
        case text(NSAttributedString, spacing: CGFloat, block: Int)
        case attachment(NSTextAttachment, spacing: CGFloat, indent: CGFloat, block: Int)

        var block: Int {
            switch self {
            case .text(_, _, let block), .attachment(_, _, _, let block): block
            }
        }
    }

    /// A unit's blocks, or a front-matter section's, as the pane draws them,
    /// in the document of `sectionID` in `moduleID`. Prose is text: a paragraph,
    /// heading, quotation, list, divider, a block of a kind no reader knows
    /// (drawn as a paragraph, as both apps draw it), and the content of a
    /// figure none of whose parts draws, each text resolved by core
    /// (`LampBookTextResolver`, in a commentary) with the unit's numbers for
    /// its notes. A figure, table, picture or recording is drawn by the book
    /// reader's view of it, an attachment; so is each picture or recording
    /// a prose text's `media` annotations place, under it, as the book
    /// reader draws them. A block that draws nothing by core's rule
    /// (`LampBookDrawnText.draws`) adds nothing.
    func blockPieces(
        _ blocks: [LampBookContentBlock], sectionID: String, moduleID: String,
        notes: [LampBookFootnote], numbers footnoteNumbers: [String: Int]
    ) -> (pieces: [BlockPiece], marks: CommentaryNoteMarks) {
        let drawn = blocks.enumerated().filter { LampBookDrawnText.draws($0.element) }
        let moduleMedia = media[moduleID]
        let mediaByID = mediaIndex[moduleID] ?? [:]
        func isView(_ block: LampBookContentBlock) -> Bool {
            switch block.type {
            case "figure": !LampBookDrawnText.drawsContentInstead(block)
            case "table", "image", "audio": true
            default: false
            }
        }
        // The unit's document: its blocks drawn by views alone, so a unit's
        // prose styles its texts once, as the pane's text, and its notes,
        // which a marker opens.
        let viewBlocks = drawn.map(\.element).filter(isView)
        let document = BookSectionReaderDocument(
            sectionID: sectionID,
            moduleID: moduleID,
            decoded: BookReaderDecodedBlocks(blocks: viewBlocks, discardedBlockCount: 0),
            footnotes: notes,
            footnoteNumbers: footnoteNumbers,
            mediaByID: mediaByID,
            containingKind: "commentary",
            mediaFolders: moduleMedia?.folders ?? LampBookMediaFiles.Folders(
                read: [], install: URL(fileURLWithPath: NSTemporaryDirectory()), kind: .commentary
            )
        )
        let marks = CommentaryNoteMarks(notes: notes, numbers: footnoteNumbers, document: document)
        /// What a text places, by the document's one lookup.
        func placedMedia(_ content: LampBookAnnotatedText) -> [LampBookMedia] {
            document.placedMedia(BookMediaPlacement.placements(in: content))
        }
        func attachment(_ content: CommentaryBlockAttachment.Content, spoken: String) -> CommentaryBlockAttachment? {
            blockAttachment(content, document: document, moduleID: moduleID, spoken: spoken)
        }

        var pieces: [BlockPiece] = []
        /// The block the pieces now appended are of.
        var current = 0
        func prose(_ content: LampBookAnnotatedText, font: NSFont, color: NSColor = .lampProse,
                   indent: CGFloat = 0, spacing: CGFloat = 10) {
            let paragraph = paragraphStyle(font: font, headIndent: indent)
            pieces.append(.text(blockText(content, font: font, color: color, paragraph: paragraph,
                                          marks: marks), spacing: spacing, block: current))
            for item in placedMedia(content) {
                if let attachment = attachment(.media(item), spoken: item.alt ?? item.filename) {
                    pieces.append(.attachment(attachment, spacing: 12, indent: indent, block: current))
                }
            }
        }
        // Children of different parents still share the hang of their level.
        var hangs: [Int: CGFloat] = [:]
        func measureLabels(_ items: [LampBookListItem], depth: Int, font: NSFont) {
            for item in items {
                if let label = item.label {
                    let width = (label as NSString).size(withAttributes: [.font: font]).width
                    hangs[depth] = max(hangs[depth] ?? Self.listStep, ceil(width) + 6)
                }
                measureLabels(item.children, depth: depth + 1, font: font)
            }
        }

        /// A list's items, each its own paragraph, its marker hanging in
        /// the indent; then each picture or recording its words place, set
        /// in under it, as the book reader draws an item's; then its own
        /// items, one step in.
        func listItems(_ items: [LampBookListItem], numbered: Bool, depth: Int, indent: CGFloat, first: inout Bool) {
            let inset = indent + (hangs[depth] ?? Self.listStep)
            for (index, item) in items.enumerated() {
                let marker = BookListMarker.text(label: item.label, numbered: numbered, index: index)
                pieces.append(.text(listItemText(item, marker: marker, indent: indent, inset: inset,
                                                 marks: marks), spacing: first ? 10 : 0, block: current))
                first = false
                for media in placedMedia(item.content) {
                    if let attachment = attachment(.media(media), spoken: media.alt ?? media.filename) {
                        pieces.append(.attachment(attachment, spacing: 6, indent: inset, block: current))
                    }
                }
                listItems(item.children, numbered: false, depth: depth + 1, indent: inset, first: &first)
            }
        }
        for (index, block) in drawn {
            current = index
            switch block.type {
            case "paragraph":
                if let content = block.content { prose(content, font: proseFont(size: fontSize)) }
            case "heading":
                let level = block.level ?? 2
                if let content = block.content {
                    prose(content, font: proseFont(size: fontSize + (level <= 1 ? 3 : level == 2 ? 2 : 1),
                                                    weight: level <= 2 ? .bold : .semibold),
                          color: .labelColor, spacing: 14)
                }
            case "blockquote":
                if let content = block.content {
                    prose(content, font: proseFont(size: max(fontSize - 1, 10)), indent: 16)
                }
            case "list":
                var first = true
                hangs.removeAll(keepingCapacity: true)
                measureLabels(block.items, depth: 0, font: proseFont(size: fontSize))
                listItems(block.items, numbered: block.listType == "numbered", depth: 0, indent: 0, first: &first)
            case "thematic-break":
                // A paragraph of its own, so a divider ending the chapter,
                // or two together, each draw.
                pieces.append(.attachment(CommentaryRuleAttachment(), spacing: 0, indent: 0, block: index))
            case _ where isView(block):
                let spoken = LampBookDrawnText.projection(of: [block], figures: .asParts).text
                if let attachment = attachment(.block(block), spoken: spoken) {
                    pieces.append(.attachment(attachment, spacing: 14, indent: 0, block: index))
                }
            default:
                // A paragraph's kin, and a figure drawn by its content.
                if let content = block.content { prose(content, font: proseFont(size: fontSize)) }
            }
        }
        return (pieces, marks)
    }

    /// A block, or a picture or recording, drawn by a view, in `document`,
    /// of `moduleID`.
    func blockAttachment(
        _ content: CommentaryBlockAttachment.Content, document: BookSectionReaderDocument,
        moduleID: String, spoken: String
    ) -> CommentaryBlockAttachment {
        CommentaryBlockAttachment(
            content: content, document: document,
            libraryRootURL: media[moduleID]?.libraryRootURL ?? URL(fileURLWithPath: NSTemporaryDirectory()),
            fontSize: Double(fontSize), lineSpacing: Double(lineSpacing), typeface: style.typeface, spokenText: spoken
        )
    }

    /// One of a unit's notes, after its blocks: its number, then its words,
    /// resolved as its blocks' are, small and grey as the pane sets notes.
    func noteParagraph(_ note: LampBookFootnote, marks: CommentaryNoteMarks) -> NSAttributedString {
        let font = proseFont(size: max(fontSize - 1.5, 10))
        let hang: CGFloat = 20
        let paragraph = paragraphStyle(font: font, headIndent: hang).mutableCopy() as! NSMutableParagraphStyle
        paragraph.firstLineHeadIndent = 0
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: hang)]
        let number = marks.numbers[note.id].map(String.init) ?? "•"
        let text = NSMutableAttributedString(string: "\(number)\t", attributes: [
            .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold),
            .foregroundColor: NSColor.lampSecondaryText,
            .paragraphStyle: paragraph,
        ])
        text.append(blockText(note.content.annotatedText, font: font, color: .lampSecondaryText,
                              paragraph: paragraph, marks: marks))
        return text
    }

    /// A block drawn by a view: its attachment character as a paragraph of
    /// its own, with no line spacing or least line height of its own, so
    /// its line is the block's height.
    func attachmentParagraph(_ attachment: NSTextAttachment, indent: CGFloat = 0) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .leftToRight
        paragraph.firstLineHeadIndent = indent
        paragraph.headIndent = indent
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttributes([
            .font: proseFont(size: fontSize),
            .paragraphStyle: paragraph,
        ], range: NSRange(location: 0, length: text.length))
        return text
    }

    /// How far each level of a list is set in.
    static let listStep: CGFloat = 22

    /// A list item's own paragraph: its marker hanging in the indent of its
    /// level, then its words.
    func listItemText(_ item: LampBookListItem, marker: String, indent: CGFloat, inset: CGFloat,
                      marks: CommentaryNoteMarks) -> NSAttributedString {
        let font = proseFont(size: fontSize)
        let paragraph = paragraphStyle(font: font, headIndent: inset).mutableCopy() as! NSMutableParagraphStyle
        paragraph.firstLineHeadIndent = indent
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: inset)]
        let result = NSMutableAttributedString(string: marker + "\t", attributes: [
            .font: font, .foregroundColor: NSColor.lampSecondaryText, .paragraphStyle: paragraph,
        ])
        result.append(blockText(item.content, font: font, color: .lampProse, paragraph: paragraph, marks: marks))
        return result
    }

    /// A block's text as the pane draws it, from what core resolves each
    /// stretch to be (`LampBookTextResolver.resolve`, in a commentary):
    ///
    /// - emphasis as italic or bold, small capitals as small capitals;
    /// - a cited passage linked as the pane links every reference, opening
    ///   its preview, a web link at its address and a place in the pane
    ///   through the same actions as a hosted block;
    /// - an original-language word underlined in its colour, as the book
    ///   reader draws one;
    /// - a note's marker as its number, raised and small, by the owner's
    ///   rule that markers are numerals; a page marker small and grey.
    ///
    /// Built off the main thread with the rest of the chapter, so it sets
    /// only fonts and colours the pane's style decides.
    func blockText(
        _ content: LampBookAnnotatedText, font: NSFont, color: NSColor,
        paragraph: NSParagraphStyle, marks: CommentaryNoteMarks
    ) -> NSAttributedString {
        let resolved = LampBookTextResolver.resolve(
            content, footnoteNumbers: marks.numbers, containingKind: "commentary"
        )
        let result = NSMutableAttributedString()
        for run in resolved.runs {
            var text = String(resolved[run.range].characters)
            var runFont = font
            var traits: NSFontDescriptor.SymbolicTraits = []
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
            }
            if !traits.isEmpty {
                let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
                runFont = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
            }
            if run.bookSmallCaps == true {
                let descriptor = runFont.fontDescriptor.addingAttributes([.featureSettings: [
                    [NSFontDescriptor.FeatureKey.typeIdentifier: kLowerCaseType,
                     NSFontDescriptor.FeatureKey.selectorIdentifier: kLowerCaseSmallCapsSelector],
                    [NSFontDescriptor.FeatureKey.typeIdentifier: kUpperCaseType,
                     NSFontDescriptor.FeatureKey.selectorIdentifier: kUpperCaseSmallCapsSelector],
                ]])
                runFont = NSFont(descriptor: descriptor, size: runFont.pointSize) ?? runFont
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: runFont, .foregroundColor: color, .paragraphStyle: paragraph,
            ]
            // What a click does: the commentary's one policy, shared with
            // its blocks drawn by views (`CommentaryLink`).
            switch CommentaryLink(
                passage: run.bookScripture, footnote: run.bookFootnote, linkTarget: run.bookLinkTarget,
                scriptureTarget: run.bookScriptureTarget, web: run.link, moduleID: marks.document.moduleID
            ) {
            case .place(let place, let web):
                // The one encoding of a place, which a block's text writes
                // too (`BookTextLink.url`), read back when clicked.
                if let url = BookTextLink.place(place, web: web).url {
                    attributes[.link] = url
                    attributes[.foregroundColor] = NSColor.lampLink
                }
            case .note(let id):
                if let mark = marks.mark(for: id) {
                    attributes[.lampCommentaryNote] = mark
                    attributes[.link] = CommentaryNoteMark.url
                    attributes[.foregroundColor] = NSColor.lampLink
                }
            case .passage(let start, let end):
                if let url = LampScriptureLink(startReference: start, endReference: end).inlineURL {
                    attributes[.link] = url
                    attributes[.foregroundColor] = NSColor.lampLink
                }
            case .web(let url):
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor.lampLink
            case nil:
                break
            }
            if let footnote = run.bookFootnote, footnote.isMarker {
                text = footnote.number.map(String.init) ?? "•"
                attributes[.font] = NSFont.systemFont(ofSize: max(font.pointSize * 0.68, 9), weight: .medium)
                attributes[.baselineOffset] = (font.pointSize * 0.36).rounded()
                attributes[.foregroundColor] = NSColor.lampLink
            } else if run.bookSuperscript == true {
                attributes[.font] = NSFont(descriptor: runFont.fontDescriptor, size: max(font.pointSize * 0.68, 9)) ?? runFont
                attributes[.baselineOffset] = (font.pointSize * 0.36).rounded()
            } else if run.bookPage != nil {
                attributes[.font] = NSFont.systemFont(ofSize: max(font.pointSize - 3, 9))
                attributes[.foregroundColor] = NSColor.lampSecondaryText
            }
            if run.bookOriginalLanguage != nil {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = NSColor.lampOriginalLanguage
            }
            if run.bookUnderline == true {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        // Last: Hebrew followed by "1 Kgs" would draw the 1 before the Hebrew.
        LampBidiNumbers.holdLeftToRight(in: result)
        return result
    }

    /// `text` with each reference linked where its words first appear and
    /// are not already a link: as written, then in any case.
    ///
    /// Once the links are placed, a number after a Hebrew word is held to
    /// the English after it ("1 Kgs"), where the word would take it.
    func linked(_ text: String, links: [LampScriptureLink], font: NSFont, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: attributes(font: font, color: color))
        let string = text as NSString
        var occupied: [NSRange] = []
        for link in links {
            guard let url = link.inlineURL,
                  let range = Self.firstAvailableRange(of: link.inlineLabel, in: string, occupied: occupied) else { continue }
            result.addAttributes([.link: url, .foregroundColor: NSColor.lampLink], range: range)
            occupied.append(range)
        }
        LampBidiNumbers.holdLeftToRight(in: result)
        return result
    }

    static func firstAvailableRange(of label: String, in string: NSString, occupied: [NSRange]) -> NSRange? {
        guard !label.isEmpty else { return nil }
        for options: NSString.CompareOptions in [[], [.caseInsensitive]] {
            var searchRange = NSRange(location: 0, length: string.length)
            while searchRange.length > 0 {
                let range = string.range(of: label, options: options, range: searchRange)
                guard range.location != NSNotFound else { break }
                if !occupied.contains(where: { NSIntersectionRange($0, range).length > 0 }) { return range }
                let next = NSMaxRange(range)
                searchRange = NSRange(location: next, length: string.length - next)
            }
        }
        return nil
    }

    /// Annotation offsets are local to the source JSON objects and the core model
    /// exposes their derived labels. Almost every annotation therefore maps back
    /// to its phrase exactly; this keeps malformed legacy annotations available as
    /// inline trailing links without bringing back a separate references panel.
    static func unmatchedLinks(of unit: LampCommentaryUnit, links: [LampScriptureLink]) -> [LampScriptureLink] {
        let texts = [unit.introduction, unit.translation, unit.commentary, unit.footnotes]
            .compactMap { $0 }
        return links.filter { link in
            let label = link.inlineLabel
            return !texts.contains { $0.range(of: label, options: [.caseInsensitive]) != nil }
        }
    }

    func appendedLinks(_ links: [LampScriptureLink], font: NSFont) -> NSAttributedString {
        let base = attributes(font: font)
        let result = NSMutableAttributedString(string: "(", attributes: base)
        for (index, link) in links.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "; ", attributes: base)) }
            var attributes = base
            if let url = link.inlineURL {
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor.lampLink
            }
            result.append(NSAttributedString(string: link.inlineLabel, attributes: attributes))
        }
        result.append(NSAttributedString(string: ")", attributes: base))
        return result
    }
}

/// Built chapters, so returning to one, or to its tab, draws it at once.
@MainActor
enum CommentaryDocumentCache {
    private static var entries: [CommentaryDocument] = []
    private static let capacity = 6

    static func document(for key: CommentaryDocument.Key) -> CommentaryDocument? {
        entries.first { $0.key == key }
    }

    static func keep(_ document: CommentaryDocument) {
        entries.removeAll { $0.key == document.key }
        entries.insert(document, at: 0)
        if entries.count > capacity { entries.removeLast(entries.count - capacity) }
    }
}

// MARK: - The pane

/// A chapter's commentary in one text view, linked to the reader's scroll.
///
/// It reports the passage at its top edge to the scroll link and follows the
/// reader's, as `VerseAnchoredScrollView` does for the other panes. A tab kept
/// out of sight neither follows the reader on screen nor speaks for it.
struct CommentaryTextPane: NSViewRepresentable {
    let document: CommentaryDocument
    /// The verse the reader has selected, followed whether or not the link
    /// is on: that is selection, not scroll linking.
    let focusedReference: Int?
    let scrollLink: ReaderScrollLink
    let pane: StudyPaneState?
    /// A reference clicked, and where its words are, in this view's space.
    let openLink: (URL, CGRect) -> Void
    /// A picture in a block clicked, to be shown large, with its caption.
    var presentImage: ((NSImage, String) -> Void)? = nil
    /// A note's marker clicked in a block: the note, the unit's document it
    /// belongs to, and where the click was, in this view's space.
    var showNote: ((BookReaderFootnote, BookSectionReaderDocument, CGRect) -> Void)? = nil
    /// A front-matter section's link clicked: the section it opens.
    var openSection: ((CommentaryFrontMatterPlace) -> Void)? = nil
    /// How the reader's verses cross to the commentary's at its chapter;
    /// nil for the same verse ids both ways.
    var readerSync: CommentaryReaderSync? = nil
    /// A place a link names clicked, in the text or a block: the place,
    /// where the click was, and what to do where it opens nothing.
    /// `cited`: a see-note citation, whose `otherwise` previews its own
    /// passage, the fallback where no note opens.
    var openPlace: ((LampApplicationLink, CGRect, _ cited: ScriptureAnnotationLink?, @escaping @MainActor () -> Void) -> Void)? = nil
    /// Any other link followed, which overtakes a place still being read.
    var followed: (() -> Void)? = nil
    /// The place to land on once (`StudyPaneState.placeLanding`).
    var landing: CommentaryPlaceLanding? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CommentaryScrollView {
        let scrollView = CommentaryScrollView()
        context.coordinator.attach(to: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: CommentaryScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.scrollLink = scrollLink
        coordinator.pane = pane
        coordinator.openLink = openLink
        coordinator.presentImage = presentImage
        coordinator.showNote = showNote
        coordinator.openSection = openSection
        coordinator.openPlace = openPlace
        coordinator.followed = followed
        coordinator.apply(document: document, readerSync: readerSync, focusedReference: focusedReference, landing: landing)
    }

    static func dismantleNSView(_ scrollView: CommentaryScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextLayoutManagerDelegate {
        var scrollLink: ReaderScrollLink? {
            didSet {
                guard scrollLink !== oldValue else { return }
                readerSubscription = scrollLink?.readerAnchors.sink { [weak self] reference in
                    self?.followReader(to: reference)
                }
            }
        }
        weak var pane: StudyPaneState?
        var openLink: ((URL, CGRect) -> Void)?
        var presentImage: ((NSImage, String) -> Void)?
        var showNote: ((BookReaderFootnote, BookSectionReaderDocument, CGRect) -> Void)?
        var openSection: ((CommentaryFrontMatterPlace) -> Void)?
        /// How the reader's verses cross to the rows' English ones and back
        /// (0097): every verse the reader sends is mapped before it is
        /// followed, and every row reported to the reader is mapped back to
        /// a verse it has loaded, or not reported. Nil syncs by verse ids.
        var readerSync: CommentaryReaderSync?
        var openPlace: ((LampApplicationLink, CGRect, _ cited: ScriptureAnnotationLink?, @escaping @MainActor () -> Void) -> Void)?
        var followed: (() -> Void)?

        private weak var scrollView: CommentaryScrollView?
        private var textView: CommentaryTextView?
        private var document: CommentaryDocument?
        /// The selected verse last seen, and whether one has been: the first
        /// is where the pane starts, not a selection to follow.
        private var focusedReference: Int?
        private var hasSeenFocus = false
        private var covered: CoveredStudyPosition<CommentaryDocument.Key>?
        /// The passage the pane last moved itself to, held at the top until a
        /// person scrolls, clicks or types in the pane. TextKit moves the
        /// view itself in its layout passes, and does not always keep what
        /// was at the top there, so after each pass the pane puts it back.
        private var pinnedAnchor: Pin?

        /// What the pane put at its top and holds there: a verse's target,
        /// or a place a link landed on (`CommentaryPlaceLanding`).
        private enum Pin: Equatable {
            case target(CommentaryDocument.Target)
            case place(CommentaryPlace)
        }

        /// The landing last made, so it is made once.
        private var landedSerial: Int?
        private var isHoldingPin = false
        /// Whether a person is dragging or flicking the pane, while which
        /// the layout ahead waits.
        private var isLiveScrolling = false
        /// Where the layout ahead of a move has reached, and which pass it
        /// belongs to. A move lays out only as far as a flick reaches.
        private var layoutCursor: NSTextLocation?
        private var layoutGeneration = 0
        /// Where the layout of the rest of the text, once per chapter and
        /// width, has reached: nil once it is done. A move does not start it
        /// again. Starting it again at every follow laid out the rest of a
        /// long commentary each time, as TextKit 2 had let go of much of it,
        /// and that was half of what following the reader cost.
        private var wholeCursor: NSTextLocation?
        /// The bottom of the last paragraph laid out ahead.
        private var laidOutThrough: CGFloat = 0
        /// How many panes' height below its bottom edge a move lays out.
        private static let panesAhead: CGFloat = 3
        private var readerSubscription: AnyCancellable?
        private var observers: [NSObjectProtocol] = []
        /// Set while this pane moves itself, so the move is not reported as
        /// the reader's own scrolling of it.
        private var isMovingItself = false
        /// The text at the top edge, kept so a change of width or of layout
        /// above it leaves the same words there: the line holding `topOffset`,
        /// with the top edge `topLineInset` below that line's top.
        private var topOffset = 0
        private var topLineInset: CGFloat = 0
        private var isOnScreen: Bool { pane?.isStudyOnScreen ?? true }
        /// Whether the pane shows the reader's chapter, and so takes part in
        /// the scroll link. Front matter stands apart from the reader: it
        /// neither follows the reader nor leads it, and leaves the link as
        /// it found it, so the chapter it returns to takes up the reader's
        /// place.
        private var followsReader: Bool { document?.key.standsApart != true }

        func attach(to scrollView: CommentaryScrollView) {
            self.scrollView = scrollView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            let scroller = CommentaryScroller()
            scroller.userScrollDidBegin = { [weak self] in self?.userScrollDidBegin() }
            scrollView.verticalScroller = scroller
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder
            scrollView.automaticallyAdjustsContentInsets = false

            let textView = CommentaryTextView(usingTextLayoutManager: true)
            textView.didInteract = { [weak self] scrolls in self?.userDidInteract(scrolls: scrolls) }
            textView.didLayOutViewport = { [weak self] in self?.holdPin() }
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = true
            textView.importsGraphics = false
            textView.drawsBackground = false
            textView.allowsUndo = false
            textView.displaysLinkToolTips = false
            textView.isAutomaticLinkDetectionEnabled = false
            textView.textContainerInset = NSSize(width: StudyPaneMetrics.contentInset, height: StudyPaneMetrics.contentInset)
            textView.textContainer?.lineFragmentPadding = 0
            textView.textContainer?.widthTracksTextView = true
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.minSize = .zero
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.linkTextAttributes = [
                .foregroundColor: NSColor.lampLink,
                .cursor: NSCursor.pointingHand,
            ]
            textView.delegate = self
            textView.textLayoutManager?.delegate = self
            scrollView.documentView = textView
            self.textView = textView

            scrollView.didUnhide = { [weak self] in self?.resumeLayoutAhead() }
            scrollView.userScrollDidBegin = { [weak self] in self?.userScrollDidBegin() }
            scrollView.userScrollContinues = { [weak self] in self?.userScrollContinues() }
            let clip = scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.textView?.updateToolTipUnderPointer()
                        self?.didScroll()
                    }
                },
                center.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.didResize() }
                },
                center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = true
                        self?.userScrollDidBegin()
                    }
                },
                center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.isLiveScrolling = false }
                },
            ]
        }

        func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            readerSubscription = nil
            layoutGeneration += 1
        }

        // MARK: Content

        /// One update's document, sync, selected verse and landing, in their
        /// order: the sync taken up, the selected verse followed, the
        /// document shown, then, for a sync that changed with the same
        /// document up, the reader's place again, and last the landing. A
        /// new document already opened by the new sync, and at any landing
        /// it took (the verse a return chose), is not placed again: that
        /// lost the chosen verse (Codex, round 2).
        func apply(
            document: CommentaryDocument, readerSync: CommentaryReaderSync?, focusedReference: Int?,
            landing: CommentaryPlaceLanding?
        ) {
            guard isOnScreen else {
                // Only the active tab owns the window's anchor. A kept tab
                // can still receive a view update while another tab is up.
                if pane?.isOnScreen == true, covered == nil, let key = self.document?.key {
                    covered = CoveredStudyPosition(
                        document: key, anchor: scrollLink?.currentReaderAnchor, focus: self.focusedReference
                    )
                }
                return
            }
            let syncChanged = update(readerSync: readerSync)
            let destination: Int?
            if let covered, let scrollLink {
                self.covered = nil
                self.focusedReference = focusedReference
                resumeLayoutAhead()
                destination = document.key.standsApart ? nil
                    : covered.destination(on: document.key, link: scrollLink, focus: focusedReference)
            } else {
                // The selected verse first, so a chapter shown before the
                // reader has reported a position still opens at it.
                follow(focusedReference)
                destination = nil
            }
            if !show(document, adopting: destination) {
                if let destination {
                    adoptReaderPosition(at: destination)
                } else if syncChanged {
                    readerSyncDidChange()
                }
            }
            land(landing)
        }

        /// Shows `document`; whether it was another than the one up.
        @discardableResult
        func show(_ document: CommentaryDocument, adopting reference: Int? = nil) -> Bool {
            guard document.key != self.document?.key, let textView, let scrollView else { return false }
            let sameChapter = self.document.map {
                $0.key.title == document.key.title && $0.key.unitIDs == document.key.unitIDs
                    && $0.key.frontMatter == document.key.frontMatter && $0.key.away == document.key.away
            } ?? false
            self.document = document
            moveItself {
                textView.contentLength = nil
                textView.textStorage?.setAttributedString(document.text)
                updateTail()
                textView.contentLength = document.text.length
                // Set again, to be held to the commentary: replacing the text
                // left the caret after the room under the last passage.
                textView.setSelectedRanges(textView.selectedRanges, affinity: textView.selectionAffinity, stillSelecting: false)
            }
            textView.updateToolTipUnderPointer()
            if sameChapter, reference == nil {
                // Only the type changed: the same words stay at the top.
                if let pinnedAnchor { scroll(to: pinnedAnchor) } else { restoreTop() }
            } else {
                pinnedAnchor = nil
                topOffset = 0
                topLineInset = 0
                moveItself { scrollView.contentView.scroll(to: .zero) }
                adoptReaderPosition(at: reference)
            }
            layOutAhead(throughEnd: true)
            return true
        }

        /// A newly shown chapter starts where the reader is, not at its own
        /// first passage, and does not report that first position back.
        /// A chapter shown on coming back from front matter for a verse chosen
        /// lands on that verse, which the pane's state carries
        /// (`StudyPaneState.returnToReader`), not on the reader's top edge:
        /// a verse chosen again changed no selection for the pane to see
        /// (found by Codex).
        private func adoptReaderPosition(at destination: Int?) {
            guard isOnScreen, followsReader, let scrollLink, let document else { return }
            // The landing is a verse of the reader's, so it is asked by the
            // reader's chapter: a document drawn from the chapters another
            // numbering covers names it (`Key.reader`).
            let readerChapter = document.key.reader.map { $0.book * 1_000_000 + $0.chapter * 1_000 + 1 }
            let landing = pane?.takeCommentaryLanding(inChapterOf: readerChapter ?? document.anchors.first?.reference)
            scrollLink.prepareForStudyPaneChange()
            guard let reference = landing ?? destination ?? scrollLink.currentReaderAnchor ?? focusedReference,
                  let target = target(forReader: reference) else { return }
            scroll(to: target)
            adopt(target)
        }

        /// Takes `sync` up, and whether it is another than the one before.
        func update(readerSync sync: CommentaryReaderSync?) -> Bool {
            guard sync != readerSync else { return false }
            readerSync = sync
            return true
        }

        /// The sync changed for the document up, as a translation's
        /// numbering read once its reader had reported its place: the pane is
        /// placed again where the reader is, by the new map (Codex, M4
        /// item 1). Not while a person scrolls the pane.
        func readerSyncDidChange() {
            guard isOnScreen, followsReader, !isUserScrolling, let scrollLink,
                  let reference = scrollLink.currentReaderAnchor ?? focusedReference,
                  let target = target(forReader: reference) else { return }
            scroll(to: target)
            adopt(target)
        }

        /// Where the reader's `verse` is followed to in the document up: the
        /// first of its English counterparts a row covers, else the row
        /// before the first (`CommentaryDocument.target(forAny:)`); nil for
        /// a verse with none.
        private func target(forReader verse: Int) -> CommentaryDocument.Target? {
            let rows = readerSync.map { $0.rowVerses(forReader: verse) } ?? [verse]
            return document?.target(forAny: rows)
        }

        /// The reader's verse reported for a row on `anchor`
        /// (`CommentaryReaderSync.readerVerse(for:)`); nil reports nothing.
        private func readerVerse(for anchor: VerseAnchor) -> Int? {
            readerSync.map { $0.readerVerse(for: anchor) } ?? anchor.reference
        }

        /// Records the row `target` shows as the position adopted from the
        /// reader, in the reader's numbering, so it is not echoed back.
        private func adopt(_ target: CommentaryDocument.Target) {
            guard let document, let verse = readerVerse(for: document.anchor(showing: target) ?? target.anchor) else { return }
            scrollLink?.toolDidAdopt(verse)
        }

        func follow(_ reference: Int?) {
            guard hasSeenFocus else {
                hasSeenFocus = true
                focusedReference = reference
                return
            }
            guard reference != focusedReference else { return }
            focusedReference = reference
            guard isOnScreen, followsReader, let reference,
                  let target = target(forReader: reference) else { return }
            scrollLink?.reset()
            scroll(to: target)
        }

        private func followReader(to reference: Int) {
            // Not while a person is scrolling the pane: it is the one leading,
            // and following the reader then pulled it back mid-gesture.
            guard isOnScreen, followsReader, !isUserScrolling,
                  let target = target(forReader: reference) else { return }
            let rows = readerSync.map { $0.rowVerses(forReader: reference) } ?? [reference]
            if rows.contains(where: holdsLanding(over:)) { return }
            scroll(to: target)
            adopt(target)
        }

        /// A figure's child reported where it stands: a pin on a place is put
        /// back, now at the child.
        func pinNeedsPlacing() {
            guard case .place? = pinnedAnchor else { return }
            holdPin()
        }

        /// Lands on `landing`'s place, once, in the document up, where it
        /// draws it: a link's note or block, at home or away. Made after the
        /// document is shown, so it takes precedence over the reader's place
        /// the document opened at. One the document does not draw waits for
        /// the one that does.
        func land(_ landing: CommentaryPlaceLanding?) {
            guard let landing, landing.serial != landedSerial, let document,
                  document.location(of: landing.place) != nil else { return }
            landedSerial = landing.serial
            scroll(to: .place(landing.place))
            // Taken after this update: the pane's state is observed.
            DispatchQueue.main.async { [weak pane] in pane?.landingMade(landing.serial) }
        }

        /// Whether the pane holds a place a link landed on whose row covers
        /// `row`, an English verse: the reader at the note's passage does not
        /// move the pane off the note to another row at the same verse.
        private func holdsLanding(over row: Int) -> Bool {
            guard case .place(let place)? = pinnedAnchor, let document,
                  let offset = document.location(of: place),
                  let index = document.anchorIndex(containing: offset) else { return false }
            return document.anchors[index].covers(row)
        }

        // MARK: Scrolling

        /// Puts the passage's heading where the stack put it: its line 6pt
        /// below the top edge, the group's own padding. Placed by the heading's
        /// baseline, which does not depend on where TextKit puts the space
        /// above a paragraph.
        private func scroll(to target: CommentaryDocument.Target) {
            scroll(to: .target(target))
        }

        private func scroll(to pin: Pin) {
            place(pin)
            layOutAhead()
        }

        /// Scrolls to `pin` and pins it there, without restarting the layout
        /// ahead.
        private func place(_ pin: Pin) {
            let offset: Int?
            switch pin {
            case .target(let target): offset = document?.location(of: target)
            case .place(let place): offset = document?.location(of: place)
            }
            guard let document, let textView, let scrollView,
                  let layoutManager = textView.textLayoutManager,
                  let offset else { return }
            // A link to a figure's child: the figure, then the child within
            // it, where its view has said where the child stands (Codex,
            // round 4).
            var child: Int?
            if case .place(let place) = pin { child = document.child(of: place) }
            guard let location = layoutManager.location(layoutManager.documentRange.location, offsetBy: offset) else { return }
            layoutManager.ensureLayout(for: NSTextRange(location: location))
            guard let fragment = layoutManager.textLayoutFragment(for: location),
                  let line = fragment.textLineFragments.first else { return }
            let font = document.text.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
            let baseline = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
            var y = baseline - (font?.ascender.rounded() ?? 0) - 6 + textView.textContainerOrigin.y
            if let attachment = document.text.attribute(.attachment, at: offset, effectiveRange: nil) as? CommentaryBlockAttachment {
                // A figure stands on its line's baseline, so it is placed by
                // its line's top: by the baseline, only its bottom edge showed.
                y = lineTop(of: fragment, at: location) + textView.textContainerOrigin.y - 6
                if let child, let top = attachment.childTop(of: child, in: layoutManager) {
                    y += top
                }
            }
            moveItself {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(y, 0)))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            recordTop()
            pinnedAnchor = pin
        }

        /// Scrolls so the top edge is `topLineInset` below the top of the line
        /// holding `topOffset`, laying out only as far as that text needs.
        private func restoreTop() {
            guard let textView, let scrollView, let layoutManager = textView.textLayoutManager,
                  let location = layoutManager.location(layoutManager.documentRange.location, offsetBy: topOffset) else { return }
            layoutManager.ensureLayout(for: NSTextRange(location: location))
            guard let fragment = layoutManager.textLayoutFragment(for: location) else { return }
            let lineTop = lineTop(of: fragment, at: location)
            let y = lineTop + textView.textContainerOrigin.y + topLineInset
            let maxY = max(textView.frame.height - scrollView.contentView.bounds.height, 0)
            moveItself {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(y, 0), maxY)))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        /// The top of the line holding `location`, in the text container.
        private func lineTop(of fragment: NSTextLayoutFragment, at location: NSTextLocation) -> CGFloat {
            let frame = fragment.layoutFragmentFrame
            guard let layoutManager = fragment.textLayoutManager,
                  let start = fragment.rangeInElement.location as NSTextLocation?,
                  !fragment.textLineFragments.isEmpty else { return frame.minY }
            let offset = layoutManager.offset(from: start, to: location)
            let line = fragment.textLineFragments.first {
                NSLocationInRange(offset, $0.characterRange) || offset < $0.characterRange.location
            } ?? fragment.textLineFragments[0]
            return frame.minY + line.typographicBounds.minY
        }

        private func moveItself(_ body: () -> Void) {
            let wasMoving = isMovingItself
            isMovingItself = true
            body()
            isMovingItself = wasMoving
        }

        private func didScroll() {
            guard !isMovingItself else { return }
            recordTop()
            // Scrolled near where the layout ahead stopped: lay out further.
            if layoutCursor == nil, wholeCursor == nil, let scrollView, let textView {
                let bounds = scrollView.contentView.bounds
                if bounds.maxY - textView.textContainerOrigin.y + bounds.height > laidOutThrough { layOutAhead() }
            }
            // Pinned, the pane is where it put itself, and any move is
            // TextKit's own, not a person's scrolling to tell the reader of.
            guard pinnedAnchor == nil, isOnScreen, followsReader, let document,
                  let index = document.anchorIndex(containing: topOffset),
                  let verse = readerVerse(for: document.anchors[index]) else { return }
            scrollLink?.toolDidScroll(to: verse)
        }

        /// Notes the text at the top edge, for `restoreTop`.
        private func recordTop() {
            guard let textView, let scrollView, let layoutManager = textView.textLayoutManager else { return }
            let top = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y
            guard let fragment = fragment(at: top, in: layoutManager) else { return }
            let frame = fragment.layoutFragmentFrame
            let line = fragment.textLineFragments.last { frame.minY + $0.typographicBounds.minY <= top }
                ?? fragment.textLineFragments.first
            let start = layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            topOffset = start + (line?.characterRange.location ?? 0)
            topLineInset = top - (line.map { frame.minY + $0.typographicBounds.minY } ?? frame.minY)
        }

        private func didResize() {
            updateTail()
            // A new width wraps every line again; keep the same words on top.
            if let pinnedAnchor { scroll(to: pinnedAnchor) } else { restoreTop() }
            layOutAhead(throughEnd: true)
        }

        private func userScrollDidBegin() {
            pinnedAnchor = nil
            lastUserScroll = CFAbsoluteTimeGetCurrent()
            guard isOnScreen, followsReader else { return }
            scrollLink?.toolUserScrollDidBegin()
        }

        /// Each later event of a gesture, its momentum included.
        private func userScrollContinues() {
            pinnedAnchor = nil
            lastUserScroll = CFAbsoluteTimeGetCurrent()
            guard isOnScreen, followsReader else { return }
            scrollLink?.toolUserScrollContinues()
        }

        /// When a person last moved the pane, by wheel, trackpad or scroller.
        private var lastUserScroll: CFAbsoluteTime = 0

        /// Whether a person is scrolling the pane now: dragging, flicking, its
        /// momentum still running, or a wheel turned within the last moment.
        private var isUserScrolling: Bool {
            isLiveScrolling || CFAbsoluteTimeGetCurrent() - lastUserScroll < 0.3
        }

        /// Puts a pinned passage back where it was put, after TextKit has
        /// moved the view. Placing it lays out again, which comes back here;
        /// the second time nothing moves.
        private func holdPin() {
            guard let pinnedAnchor, !isHoldingPin else { return }
            isHoldingPin = true
            place(pinnedAnchor)
            isHoldingPin = false
        }

        /// A key or a click in the text, or VoiceOver or Find moving through
        /// it: the person has the pane now. All but a click can scroll it,
        /// so they take the link's lead as scrolling does; a click that
        /// selects leaves the lead where it was, as it always did.
        fileprivate func userDidInteract(scrolls: Bool) {
            if scrolls { userScrollDidBegin() } else { pinnedAnchor = nil }
        }

        /// Room under the last passage for it to reach the top, as the reader
        /// leaves under its last verse: a last, empty paragraph as tall as the
        /// pane. Not a bottom content inset, over which AppKit lays a scroll
        /// edge view that takes every click, so links and selection never
        /// reached the text.
        private func updateTail() {
            guard let scrollView, let storage = textView?.textStorage else { return }
            // Only a chapter's: it lets the last passage reach the top for
            // the reader's verse to be followed to it. Front matter follows
            // no verse, and a short section scrolled until the pane was
            // nearly blank (found by Codex).
            let tail = followsReader ? max(ReaderScrollTail.height(for: scrollView.contentView.bounds.height), 1) : 1
            var range = NSRange(location: NSNotFound, length: 0)
            let hasTail = storage.length > 0
                && storage.attribute(.lampCommentaryTail, at: storage.length - 1, effectiveRange: &range) != nil
            if hasTail,
               (storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.minimumLineHeight == tail {
                return
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = tail
            paragraph.maximumLineHeight = tail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 1),
                .paragraphStyle: paragraph,
                .lampCommentaryTail: true,
            ]
            if hasTail {
                storage.setAttributes(attributes, range: range)
            } else {
                // The break belongs to the paragraph it ends, and keeps its look.
                let previous = storage.length > 0 ? storage.attributes(at: storage.length - 1, effectiveRange: nil) : [:]
                storage.append(NSAttributedString(string: "\n", attributes: previous))
                storage.append(NSAttributedString(string: " ", attributes: attributes))
            }
        }

        // MARK: Layout ahead

        /// Lays out the chapter from the top of the pane down, a few
        /// milliseconds at a time while nothing else is happening, so the
        /// next passage the reader reaches is already laid out and scrolling
        /// to it only draws. Never above the top edge: text laid out there
        /// changes height from TextKit's estimate, and TextKit's correction
        /// for that moved what was on screen. TextKit lays out what is above
        /// itself, as it comes into view.
        /// Lays out ahead of the pane's top edge: as far as a flick reaches,
        /// and then, through the end, whatever of the rest is still to do.
        private func layOutAhead(throughEnd: Bool = false) {
            layoutGeneration += 1
            laidOutThrough = 0
            layoutCursor = viewTopLocation()
            if throughEnd { wholeCursor = layoutCursor }
            scheduleLayoutAhead(generation: layoutGeneration)
        }

        /// Where the paragraph at the pane's top edge begins.
        private func viewTopLocation() -> NSTextLocation? {
            guard let textView, let scrollView, let layoutManager = textView.textLayoutManager else { return nil }
            let top = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y
            return fragment(at: top, in: layoutManager)?.rangeInElement.location
        }

        /// The paragraph at `y` in the text container, or the last one when
        /// `y` is in the room left under it for the last passage to reach
        /// the top.
        private func fragment(at y: CGFloat, in layoutManager: NSTextLayoutManager) -> NSTextLayoutFragment? {
            if let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(y, 0))) { return fragment }
            var last: NSTextLayoutFragment?
            layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.endLocation, options: [.reverse]) { fragment in
                last = fragment
                return false
            }
            return last
        }

        private func resumeLayoutAhead() {
            guard layoutCursor != nil || wholeCursor != nil else { return }
            layoutGeneration += 1
            scheduleLayoutAhead(generation: layoutGeneration)
        }

        private func scheduleLayoutAhead(generation: Int, after delay: TimeInterval = 0) {
            guard isOnScreen, generation == layoutGeneration else { return }
            guard delay > 0 else {
                RunLoop.main.perform(inModes: [.default]) { [weak self] in
                    MainActor.assumeIsolated { self?.layOutSomeAhead(generation: generation) }
                }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleLayoutAhead(generation: generation) }
            }
        }

        private func layOutSomeAhead(generation: Int) {
            guard generation == layoutGeneration,
                  let layoutManager = textView?.textLayoutManager,
                  let scrollView, let textView else { return }
            let isMove = layoutCursor != nil
            guard var start = layoutCursor ?? wholeCursor else { return }
            // Never in a frame a person is scrolling through, nor for a tab
            // kept out of sight, which waits until it is shown.
            guard isOnScreen else { return }
            guard !isLiveScrolling else {
                scheduleLayoutAhead(generation: generation, after: 0.1)
                return
            }
            // A person may have scrolled past where this had reached: carry
            // on from the top edge, never above it.
            if let top = viewTopLocation(), start.compare(top) == .orderedAscending { start = top }
            let bounds = scrollView.contentView.bounds
            let limit = isMove
                ? bounds.maxY - textView.textContainerOrigin.y + Self.panesAhead * bounds.height
                : .greatestFiniteMagnitude
            let deadline = CFAbsoluteTimeGetCurrent() + 0.004
            var next: NSTextLocation? = start
            layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                next = fragment.rangeInElement.endLocation
                laidOutThrough = fragment.layoutFragmentFrame.maxY
                return laidOutThrough < limit && CFAbsoluteTimeGetCurrent() < deadline
            }
            guard let next, next.compare(start) == .orderedDescending else {
                if isMove { layoutCursor = nil } else { wholeCursor = nil }
                return
            }
            if next.compare(layoutManager.documentRange.endLocation) != .orderedAscending {
                // The end: nothing further to lay out however far it scrolls.
                laidOutThrough = .greatestFiniteMagnitude
                layoutCursor = nil
                wholeCursor = nil
                return
            }
            if isMove {
                guard laidOutThrough >= limit else {
                    layoutCursor = next
                    scheduleLayoutAhead(generation: generation)
                    return
                }
                // Far enough for a flick. What it laid out, the rest of the
                // text need not walk again.
                layoutCursor = nil
                if let whole = wholeCursor, whole.compare(next) == .orderedAscending { wholeCursor = next }
                if wholeCursor != nil { scheduleLayoutAhead(generation: generation) }
            } else {
                wholeCursor = next
                scheduleLayoutAhead(generation: generation)
            }
        }

        // MARK: TextKit

        func textLayoutManager(
            _ textLayoutManager: NSTextLayoutManager,
            textLayoutFragmentFor location: NSTextLocation,
            in textElement: NSTextElement
        ) -> NSTextLayoutFragment {
            if let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0 {
                let attributes = paragraph.attributedString.attributes(at: 0, effectiveRange: nil)
                let icon = attributes[.lampCommentaryIcon] as? CommentaryIcon
                let ruleGap = (attributes[.lampCommentaryRuleAbove] as? NSNumber).map { CGFloat($0.doubleValue) }
                if icon != nil || ruleGap != nil {
                    let fragment = CommentaryFragment(textElement: textElement, range: textElement.elementRange)
                    fragment.icon = icon
                    fragment.ruleGap = ruleGap
                    return fragment
                }
            }
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
            if let place = DictionaryArticlePlace(url: url) {
                openPlace?(place.link, pointerRect() ?? rect(ofLinkAt: charIndex, in: textView), nil) {}
                return true
            }
            if url.scheme?.lowercased() == "lamp-book" {
                // A place, as the pane writes it (`BookTextLink.place`); an
                // address naming no real place opens nothing.
                if case .place(let place, let web)? = BookTextLink(url: url) {
                    let clickedAt = pointerRect() ?? rect(ofLinkAt: charIndex, in: textView)
                    if let web, case .passage(let cited)? = BookTextLink(url: web) {
                        // A see-note citation: its own passage where no
                        // note opens.
                        openPlace?(place, clickedAt, cited) { [weak self] in self?.previewPassage(cited) }
                    } else {
                        openPlace?(place, clickedAt, nil) {
                            if let web { NSWorkspace.shared.open(web) }
                        }
                    }
                }
                return true
            }
            guard url.scheme == "lampbible" else {
                followed?()
                return false
            }
            followed?()
            if url == CommentaryNoteMark.url {
                // A note's marker: the note it carries, shown where it is.
                guard let storage = textView.textStorage, charIndex < storage.length,
                      let mark = storage.attribute(.lampCommentaryNote, at: charIndex, effectiveRange: nil) as? CommentaryNoteMark
                else { return true }
                showNote?(mark.footnote, mark.document, pointerRect() ?? rect(ofLinkAt: charIndex, in: textView))
                return true
            }
            if url == CommentarySectionMark.url {
                // A front-matter section's link: the section it carries.
                guard let storage = textView.textStorage, charIndex < storage.length,
                      let mark = storage.attribute(.lampCommentarySection, at: charIndex, effectiveRange: nil) as? CommentarySectionMark
                else { return true }
                openSection?(mark.place)
                return true
            }
            openLink?(url, pointerRect() ?? rect(ofLinkAt: charIndex, in: textView))
            return true
        }

        /// A place clicked in a block drawn by a view: opened as one in the
        /// pane's own text is.
        func openPlace(_ link: LampApplicationLink, cited: ScriptureAnnotationLink? = nil, otherwise: @escaping @MainActor () -> Void) {
            guard let openPlace else { return otherwise() }
            openPlace(link, pointerRect() ?? .zero, cited, otherwise)
        }

        /// A citation clicked in a block drawn by a view: previewed as one
        /// in the pane's own text is, where the click was.
        func previewPassage(_ scripture: ScriptureAnnotationLink) {
            guard let url = LampScriptureLink(startReference: scripture.startReference, endReference: scripture.endReference).inlineURL
            else { return }
            openLink?(url, pointerRect() ?? .zero)
        }

        /// A note's marker clicked in a block drawn by a view: shown where
        /// the click was.
        func openNote(_ footnote: BookReaderFootnote, in document: BookSectionReaderDocument) {
            showNote?(footnote, document, pointerRect() ?? .zero)
        }

        /// Where the click was, as the old pane's preview pointed: a link
        /// that wraps may have its first line out of sight.
        private func pointerRect() -> CGRect? {
            guard let scrollView, let event = NSApp.currentEvent,
                  event.window === scrollView.window else { return nil }
            var point = scrollView.convert(event.locationInWindow, from: nil)
            if !scrollView.isFlipped { point.y = scrollView.bounds.height - point.y }
            return CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        }

        /// The first line of the link at `charIndex`, in the scroll view's
        /// space as SwiftUI reads it, for the preview to point at.
        private func rect(ofLinkAt charIndex: Int, in textView: NSTextView) -> CGRect {
            guard let scrollView, let storage = textView.textStorage,
                  let layoutManager = textView.textLayoutManager,
                  charIndex < storage.length else { return .zero }
            var linkRange = NSRange(location: charIndex, length: 1)
            _ = storage.attribute(.link, at: charIndex, effectiveRange: &linkRange)
            guard let start = layoutManager.location(layoutManager.documentRange.location, offsetBy: linkRange.location),
                  let end = layoutManager.location(start, offsetBy: linkRange.length),
                  let range = NSTextRange(location: start, end: end) else { return .zero }
            var first = CGRect.zero
            layoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                first = frame
                return false
            }
            let origin = textView.textContainerOrigin
            let inTextView = first.offsetBy(dx: origin.x, dy: origin.y)
            var inScrollView = textView.convert(inTextView, to: scrollView)
            if !scrollView.isFlipped {
                inScrollView.origin.y = scrollView.bounds.height - inScrollView.maxY
            }
            return inScrollView
        }
    }
}

/// Tells the pane when a person starts scrolling it, which is the one move
/// that is unambiguously theirs: the link gives it the lead at once.
/// Tells the pane when a person clicks or types in it, which takes the
/// pane back from following the reader just as scrolling does.
final class CommentaryTextView: NSTextView {
    /// How much of the text is the commentary, before the empty paragraph
    /// that leaves room under the last passage. A selection stops there, so
    /// copying never takes that paragraph, a pane high, with it.
    var contentLength: Int?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        guard let contentLength else {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            return
        }
        let clamped = ranges.map { value -> NSValue in
            let range = value.rangeValue
            let start = min(range.location, contentLength)
            return NSValue(range: NSRange(location: start, length: min(NSMaxRange(range), contentLength) - start))
        }
        super.setSelectedRanges(clamped, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// Whether what the person did can scroll the pane.
    var didInteract: ((_ scrolls: Bool) -> Void)?
    /// After each of TextKit's layout passes over what is on screen, which
    /// is when it moves the view itself.
    var didLayOutViewport: (() -> Void)?

    // A TextKit 2 text view shows no tooltip of its own for `.toolTip`
    // text, which the outline path's full title is: the view's tooltip is
    // set from the text under the pointer instead.
    private var toolTipArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let toolTipArea { removeTrackingArea(toolTipArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        toolTipArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateToolTip(at: convert(event.locationInWindow, from: nil))
    }

    /// Again when the text moves under a pointer that has not, as it does
    /// when the pane scrolls or follows the reader.
    func updateToolTipUnderPointer() {
        guard let window, window.isKeyWindow else { return }
        updateToolTip(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func updateToolTip(at point: NSPoint) {
        let tip = visibleRect.contains(point) ? toolTip(at: point) : nil
        if tip != toolTip { toolTip = tip }
    }

    /// The `.toolTip` of the text under `point`, in the view's space.
    func toolTip(at point: NSPoint) -> String? {
        guard let storage = textStorage,
              let index = ReaderTextLinkHitTester.characterIndex(at: point, inTextKit2View: self) else { return nil }
        return storage.attribute(.toolTip, at: index, effectiveRange: nil) as? String
    }

    // MARK: Blocks drawn by views

    /// The selection as it is copied: each block drawn by a view as its
    /// words, core's projection of it (`CommentaryBlockAttachment.spokenText`),
    /// in place of its attachment character, and a divider as nothing. Nil
    /// where the selection holds no attachment, which copies as it always did.
    func copiedSelection() -> NSAttributedString? {
        guard let storage = textStorage else { return nil }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
        guard !ranges.isEmpty else { return nil }
        var holdsAttachment = false
        for range in ranges {
            storage.enumerateAttribute(.attachment, in: range) { value, _, stop in
                if value is CommentaryBlockAttachment || value is CommentaryRuleAttachment {
                    holdsAttachment = true
                    stop.pointee = true
                }
            }
        }
        guard holdsAttachment else { return nil }
        let copied = NSMutableAttributedString()
        for (index, range) in ranges.enumerated() {
            if index > 0 { copied.append(NSAttributedString(string: "\n")) }
            let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            var replacements: [(NSRange, NSAttributedString)] = []
            piece.enumerateAttribute(.attachment, in: NSRange(location: 0, length: piece.length)) { value, at, _ in
                let attributes = piece.attributes(at: at.location, effectiveRange: nil).filter { $0.key != .attachment }
                if let block = value as? CommentaryBlockAttachment {
                    replacements.append((at, NSAttributedString(string: block.spokenText, attributes: attributes)))
                } else if value is CommentaryRuleAttachment {
                    replacements.append((at, NSAttributedString(string: "", attributes: attributes)))
                }
            }
            for (at, replacement) in replacements.reversed() {
                piece.replaceCharacters(in: at, with: replacement)
            }
            copied.append(piece)
        }
        return copied
    }

    /// Copying a selection that spans a table or figure copies its words:
    /// its attachment character alone, the default, dropped its title,
    /// caption and cells, which the pane's text held as words before.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let copied = copiedSelection() else { return super.writeSelection(to: pboard, types: types) }
        let whole = NSRange(location: 0, length: copied.length)
        var written: [NSPasteboard.PasteboardType] = []
        if types.contains(.string) { written.append(.string) }
        if types.contains(.rtf) { written.append(.rtf) }
        guard !written.isEmpty else { return super.writeSelection(to: pboard, types: types) }
        pboard.declareTypes(written, owner: nil)
        if written.contains(.string) { pboard.setString(copied.string, forType: .string) }
        if written.contains(.rtf), let rtf = copied.rtf(from: whole, documentAttributes: [:]) {
            pboard.setData(rtf, forType: .rtf)
        }
        return true
    }

    /// The text, and then the view of each block drawn by one that is laid
    /// out now: the text view lists no attachment views of its own, so an
    /// assistive app walking down from it never met a table or picture.
    override func accessibilityChildren() -> [Any]? {
        let children = super.accessibilityChildren() ?? []
        let views = attachmentViews().filter { view in !children.contains { ($0 as AnyObject) === view } }
        return children + views
    }

    /// The views of the attachments in the viewport, which are the ones
    /// TextKit has laid out and put in the view.
    func attachmentViews() -> [NSView] {
        guard let layoutManager = textLayoutManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else { return [] }
        var views: [NSView] = []
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            for provider in fragment.textAttachmentViewProviders {
                if let view = provider.view, view.isDescendant(of: self) { views.append(view) }
            }
            return true
        }
        return views
    }

    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        didLayOutViewport?()
        putInBlockViews(after: controller)
    }

    // MARK: Block views put in

    /// Whether a pass over the viewport is queued for a block's view.
    private var isBlockViewPassQueued = false
    /// Whether the pass running is one queued here.
    private var isBlockViewPass = false
    /// How many passes queued here in a row have still left a view out.
    private var blockViewPasses = 0
    private static let blockViewPassLimit = 10

    /// TextKit makes a block's view provider a run-loop turn after the pass
    /// that lays its paragraph out, and puts the view in only at a later
    /// pass over the viewport, which nothing but a scroll ran: a figure on
    /// screen when a chapter opened, or where a jump landed, stayed out,
    /// and the pane was blank from it down until a scroll. A pass that
    /// leaves one out queues another, a turn later, until each is in.
    private func putInBlockViews(after controller: NSTextViewportLayoutController) {
        if !isBlockViewPass { blockViewPasses = 0 }
        guard !isBlockViewPassQueued, window != nil, viewportLacksBlockView(controller),
              blockViewPasses < Self.blockViewPassLimit else { return }
        blockViewPasses += 1
        isBlockViewPassQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isBlockViewPassQueued = false
                self.isBlockViewPass = true
                self.textLayoutManager?.textViewportLayoutController.layoutViewport()
                self.isBlockViewPass = false
            }
        }
    }

    /// Whether a block laid out in the viewport has no view in this text
    /// view.
    private func viewportLacksBlockView(_ controller: NSTextViewportLayoutController) -> Bool {
        guard let layoutManager = textLayoutManager, let storage = textStorage,
              let viewport = controller.viewportRange else { return false }
        let documentStart = layoutManager.documentRange.location
        let start = layoutManager.offset(from: documentStart, to: viewport.location)
        let end = min(layoutManager.offset(from: documentStart, to: viewport.endLocation), storage.length)
        guard start >= 0, end > start else { return false }
        var lacks = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: start, length: end - start)) { value, range, stop in
            guard let attachment = value as? CommentaryBlockAttachment,
                  let location = layoutManager.location(documentStart, offsetBy: range.location),
                  let fragment = layoutManager.textLayoutFragment(for: location) else { return }
            let shown = fragment.textAttachmentViewProviders.contains {
                $0.textAttachment === attachment && $0.view?.isDescendant(of: self) == true
            }
            if !shown {
                lacks = true
                stop.pointee = true
            }
        }
        return lacks
    }

    /// Keys a read-only text view scrolls with; any other key only stops
    /// the pane holding its passage.
    private static let scrollingKeys: Set<NSEvent.SpecialKey> = [
        .pageUp, .pageDown, .home, .end, .upArrow, .downArrow,
    ]

    override func keyDown(with event: NSEvent) {
        let scrolls = event.specialKey.map { Self.scrollingKeys.contains($0) }
            ?? (event.charactersIgnoringModifiers == " ")
        didInteract?(scrolls)
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        didInteract?(false)
        super.mouseDown(with: event)
    }

    // VoiceOver and Find move through the text without a key or a click.
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        didInteract?(true)
        super.setAccessibilitySelectedTextRange(range)
    }

    override func setAccessibilityVisibleCharacterRange(_ range: NSRange) {
        didInteract?(true)
        super.setAccessibilityVisibleCharacterRange(range)
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        didInteract?(true)
        super.scrollRangeToVisible(range)
    }
}

/// The pane's scroller, which tells it when VoiceOver moves it: that
/// scrolls the pane without a live scroll or a wheel.
final class CommentaryScroller: NSScroller {
    var userScrollDidBegin: (() -> Void)?

    // A subclass is held to the legacy style unless it says it can overlay:
    // always shown, it took width from the text and moved every line.
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func setAccessibilityValue(_ value: Any?) {
        userScrollDidBegin?()
        super.setAccessibilityValue(value)
    }
}

final class CommentaryScrollView: NSScrollView {
    var didUnhide: (() -> Void)?

    override func viewDidUnhide() {
        super.viewDidUnhide()
        didUnhide?()
    }

    var userScrollDidBegin: (() -> Void)?
    var userScrollContinues: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        // A gesture's first event, or any click of a wheel, which has no
        // phase, begins; every other event of a gesture, momentum included,
        // continues it.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            userScrollDidBegin?()
        } else if event.phase == .changed || event.momentumPhase == .began || event.momentumPhase == .changed {
            userScrollContinues?()
        }
        super.scrollWheel(with: event)
    }
}

/// A paragraph with a hairline above it, its symbol in its first line's
/// indent, or both. Both are placed from the first line's baseline, which
/// does not depend on where TextKit puts the space above a paragraph.
final class CommentaryFragment: NSTextLayoutFragment {
    var icon: CommentaryIcon?
    /// The gap from the rule down to the first line, when there is a rule.
    var ruleGap: CGFloat?

    private var firstCharacterAttributes: [NSAttributedString.Key: Any] {
        guard let paragraph = (textElement as? NSTextParagraph)?.attributedString, paragraph.length > 0 else { return [:] }
        return paragraph.attributes(at: 0, effectiveRange: nil)
    }

    /// How far the paragraph is indented, which its frame begins at.
    private var indent: CGFloat {
        (firstCharacterAttributes[.paragraphStyle] as? NSParagraphStyle)?.headIndent ?? 0
    }

    private var font: NSFont? { firstCharacterAttributes[.font] as? NSFont }

    private var width: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
    }

    /// The first line's baseline, and the top of its line as SwiftUI set it,
    /// in the fragment's own space. A paragraph that opens with an
    /// attachment, a block drawn by a view, has no line of text to measure
    /// from the font: its top is the line's own, which is the block's.
    private var firstLine: (baseline: CGFloat, top: CGFloat)? {
        guard let line = textLineFragments.first else { return nil }
        let baseline = line.typographicBounds.minY + line.glyphOrigin.y
        if firstCharacterAttributes[.attachment] != nil {
            return (baseline, line.typographicBounds.minY)
        }
        return (baseline, baseline - (font?.ascender.rounded() ?? 0))
    }

    private func ruleRect() -> CGRect? {
        guard let ruleGap, let firstLine else { return nil }
        return CGRect(x: -indent, y: (firstLine.top - ruleGap - 1).rounded(.down), width: width, height: 1)
    }

    private func iconRect(for image: NSImage) -> CGRect? {
        guard let icon, let firstLine else { return nil }
        // Centred on the text's capitals, as a label centres its icon.
        let capCentre = firstLine.baseline - (font?.capHeight ?? icon.pointSize * 0.7) / 2
        return CGRect(x: -indent, y: capCentre - image.size.height / 2, width: image.size.width, height: image.size.height)
    }

    // TextKit draws a fragment only inside these bounds, which end at its
    // text: the rule above it and the icon beside it are outside.
    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        if let rule = ruleRect() { bounds = bounds.union(rule.insetBy(dx: 0, dy: -1)) }
        if let image = icon?.image(), let rect = iconRect(for: image) { bounds = bounds.union(rect.insetBy(dx: -1, dy: -1)) }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        if let rule = ruleRect() {
            context.saveGState()
            context.setFillColor(NSColor.separatorColor.cgColor)
            context.fill(rule.offsetBy(dx: point.x, dy: point.y))
            context.restoreGState()
        }
        if let image = icon?.image(), let rect = iconRect(for: image) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            image.draw(
                in: rect.offsetBy(dx: point.x, dy: point.y),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// A unit's notes, numbered as core numbers them
/// (`LampCommentaryUnit.footnoteNumbers`), and the unit's document, in which
/// a note opened from its marker is styled.
final class CommentaryNoteMarks: @unchecked Sendable {
    let numbers: [String: Int]
    let document: BookSectionReaderDocument
    private let marks: [String: CommentaryNoteMark]
    /// The notes drawn after the unit's blocks: each id once, first as
    /// stored.
    let drawnNotes: [LampBookFootnote]

    init(notes: [LampBookFootnote], numbers: [String: Int], document: BookSectionReaderDocument) {
        self.numbers = numbers
        self.document = document
        var marks: [String: CommentaryNoteMark] = [:]
        var drawn: [LampBookFootnote] = []
        for note in notes where marks[note.id] == nil {
            marks[note.id] = CommentaryNoteMark(footnote: note, number: numbers[note.id], document: document)
            drawn.append(note)
        }
        self.marks = marks
        drawnNotes = drawn
    }

    func mark(for id: String) -> CommentaryNoteMark? { marks[id] }
}

/// On a note's marker: the note, its number, and the unit's document.
final class CommentaryNoteMark: NSObject, @unchecked Sendable {
    /// What a marker links to; the note is the marker's own attribute.
    static let url = URL(string: "lampbible://commentary-note")!

    let footnote: LampBookFootnote
    let number: Int?
    let document: BookSectionReaderDocument

    init(footnote: LampBookFootnote, number: Int?, document: BookSectionReaderDocument) {
        self.footnote = footnote
        self.number = number
        self.document = document
    }
}
