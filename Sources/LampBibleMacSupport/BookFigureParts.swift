import Foundation
import LampModuleKit

/// One thing a figure draws, in the order it draws them.
public enum BookFigurePart: Equatable, Sendable {
    case title(LampBookAnnotatedText)
    case subtitle(LampBookAnnotatedText)
    case caption(LampBookAnnotatedText)
    /// A child block, with its place among the figure's children.
    case child(index: Int, block: LampBookContentBlock)
    case note(LampBookAnnotatedText)
    /// The key to the labels on the figure's tables, entries with a title only.
    case legend([LampBookLegendEntry])
}

/// A figure drawn by its parts, in the order core's walk reads them
/// (`LampBookDrawnText.lines(of:figures: .asParts)`): title, second line,
/// caption, each child, notes, then the key to its legend.
///
/// Its `content` is never among them. That is the projection a book compiler
/// writes for readers that know no figures, and it goes stale: drawn, it
/// showed words the parts no longer hold. Where no part draws anything, by
/// core's rule (`LampBookDrawnText.drawsContentInstead`), `BookFigureView`
/// draws that `content` in place of the parts; it is still none of them.
public enum BookFigureParts {
    public static func parts(of figure: LampBookContentBlock) -> [BookFigurePart] {
        var parts: [BookFigurePart] = []
        if let title = drawnPart(figure.title?.annotatedText) { parts.append(.title(title)) }
        if let subtitle = drawnPart(figure.subtitle?.annotatedText) { parts.append(.subtitle(subtitle)) }
        if let caption = drawnPart(figure.caption?.annotatedText) { parts.append(.caption(caption)) }
        // Core never lets a figure hold a figure, on decoding or in code
        // (`LampBookContentBlock.figureChildTypes`), so a child is drawn once
        // and nothing here recurses.
        for (index, child) in figure.children.enumerated() {
            parts.append(.child(index: index, block: child))
        }
        for note in figure.notes {
            if let note = drawnPart(note) { parts.append(.note(note)) }
        }
        let keyed = keyedEntries(figure.legend)
        if !keyed.isEmpty { parts.append(.legend(keyed)) }
        return parts
    }

    /// The legend entries a key shows: one with no title says nothing, and
    /// core's walk leaves it out too.
    public static func keyedEntries(_ legend: [LampBookLegendEntry]) -> [LampBookLegendEntry] {
        legend.filter { !$0.title.isEmpty }
    }

    /// The texts the figure draws, in drawing order: each part's, a child's as
    /// the reader's block view draws that kind of block, and a legend entry's
    /// title. What the differential check holds to core's walk.
    public static func drawnTexts(of figure: LampBookContentBlock) -> [LampBookAnnotatedText] {
        parts(of: figure).flatMap { part -> [LampBookAnnotatedText] in
            switch part {
            case .title(let text), .subtitle(let text), .caption(let text), .note(let text):
                [text]
            case .child(_, let block):
                drawnTexts(ofChild: block)
            case .legend(let entries):
                entries.map { LampBookAnnotatedText(text: $0.title) }
            }
        }
    }

    /// What `BookContentBlockView` draws for each kind a figure may hold, read
    /// from the block view rather than from core's walk, so the two can be
    /// held to each other: a heading or paragraph its content; a list its
    /// items, depth first; a table its cells as the layout places them, then
    /// its own legend's key; a picture its caption, never its alt text.
    static func drawnTexts(ofChild block: LampBookContentBlock) -> [LampBookAnnotatedText] {
        let texts: [LampBookAnnotatedText?]
        switch block.type {
        case "list":
            texts = block.items.flatMap(itemTexts)
        case "table":
            let columnCount = LampBookTableLayout.resolvedColumnCount(
                declared: block.columnCount, rows: block.rows
            )
            texts = block.rows.flatMap { row in
                LampBookTableLayout.placements(of: row, columnCount: columnCount).compactMap { $0.cell?.content }
            } + keyedEntries(block.legend).map { LampBookAnnotatedText(text: $0.title) }
        case "image", "audio":
            texts = [block.caption?.annotatedText]
        default:
            texts = [block.content]
        }
        return texts.compactMap(drawn)
    }

    private static func itemTexts(_ item: LampBookListItem) -> [LampBookAnnotatedText?] {
        [item.content] + item.children.flatMap(itemTexts)
    }

    /// A text that draws something: words, or a footnote or page marker on
    /// nothing. An empty title is no line in the figure. Words or a footnote
    /// reference say so at once; only an empty text with annotations is
    /// asked of core's resolver, whose page-marker rule (a page named, at a
    /// start not before the text) has one copy there. Judged by words and
    /// footnote markers alone, a note holding only "[p. 12]" was dropped,
    /// though core's projection of the figure keeps it.
    public static func drawn(_ text: LampBookAnnotatedText?) -> LampBookAnnotatedText? {
        guard let text else { return nil }
        if !text.text.isEmpty || !text.footnoteReferences.isEmpty { return text }
        guard !text.annotations.isEmpty,
              !LampBookTextResolver.resolve(text, footnoteNumbers: [:]).characters.isEmpty
        else { return nil }
        return text
    }

    /// A figure's title, second line, caption or note that draws something:
    /// a text that does (`drawn`), or one holding only a picture or
    /// recording its `media` annotations place, which the figure draws under
    /// it as prose draws its own. Judged by `drawn` alone, a caption holding
    /// only a picture was dropped, though core's projection keeps it.
    public static func drawnPart(_ text: LampBookAnnotatedText?) -> LampBookAnnotatedText? {
        guard let text else { return nil }
        if let drawn = drawn(text) { return drawn }
        return mediaIDs(in: text).isEmpty ? nil : text
    }

    /// The media ids a figure part's `media` annotations name, each once, in
    /// the order written: those core keeps when it projects the figure into
    /// its stored `content` (`LampBookStoredContent`, with `mediaPoints`) —
    /// a span on its words, or a point within them — so the figure shows
    /// the pictures a reader drawing that content did, and no others.
    public static func mediaIDs(in text: LampBookAnnotatedText) -> [String] {
        var seen: Set<String> = []
        return mediaPlacements(in: text).compactMap { seen.insert($0.id).inserted ? $0.id : nil }
    }

    /// Every `media` annotation of a figure part that core keeps, as
    /// `mediaIDs` reads them, in the order written, with the kind each
    /// declares; not yet one per id, which the document's lookup decides
    /// once it knows which draw (`BookSectionReaderDocument.placedMedia`).
    public static func mediaPlacements(in text: LampBookAnnotatedText) -> [BookMediaPlacement] {
        BookMediaPlacement.placements(in: text)
    }
}

/// Where a text names a picture or recording: its id, and the kind its
/// annotation declares, if any.
public struct BookMediaPlacement: Equatable, Sendable {
    public let id: String
    public let declaredKind: String?

    public init(id: String, declaredKind: String?) {
        self.id = id
        self.declaredKind = declaredKind
    }

    /// Each `media` annotation of `text` that core keeps when it projects
    /// the text (`LampBookDrawnText.projection`, with `mediaPoints`), in the
    /// order written: a span on its words, or a point within them or at
    /// their end; not one that starts past the end. The one reading of where
    /// a text places media, for prose, list items, notes, captions, cells
    /// and figure parts alike.
    public static func placements(in text: LampBookAnnotatedText) -> [BookMediaPlacement] {
        let kept = LampBookDrawnText.projection(
            of: [LampBookContentBlock(type: "paragraph", content: text)],
            figures: .asParts,
            keeping: { $0.type == "media" },
            mediaPoints: true
        )
        return kept.annotations.compactMap { annotation in
            guard annotation.type == "media", let id = annotation.data?.mediaID else { return nil }
            return BookMediaPlacement(id: id, declaredKind: annotation.data?.mediaType)
        }
    }
}
