import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// A figure drawn by its parts, in core's order (`BookFigureParts`): title,
/// second line, caption, each child as the section's own blocks are drawn,
/// notes, then the key to its legend. Its stored `content` is drawn only
/// where no part draws anything, by core's rule
/// (`LampBookDrawnText.drawsContentInstead`), as prose with the pictures it
/// names: a figure stored with its words in `content` alone, as a book built
/// before core 8e69210 may hold, was drawn blank.
struct BookFigureView: View {
    let figure: BookReaderContentBlock
    let document: BookSectionReaderDocument
    let moduleID: String
    let libraryRootURL: URL
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void
    let presentImage: (NSImage, String) -> Void
    @Environment(\.bookAnchorBlockIndex) private var blockIndex
    @Environment(\.bookFigureChildTop) private var reportChildTop

    var body: some View {
        Group {
            if let content = drawnContent {
                contentView(content)
            } else {
                let parts = BookFigureParts.parts(of: figure)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        partView(part)
                            .padding(.top, index == 0 ? 0 : gap(between: parts[index - 1], and: part))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    /// The stored `content`, where it is what the figure draws: no part
    /// draws, and it does. Core's index reads the figure the same way, so
    /// the footnotes it cites are listed and its text is styled up front.
    var drawnContent: BookReaderAnnotatedText? {
        LampBookDrawnText.drawsContentInstead(figure) ? figure.content : nil
    }

    /// The content drawn as a paragraph is, with the pictures and recordings
    /// its `media` annotations name under it; as in a figure's parts, no alt
    /// text is drawn as a caption.
    func contentView(_ content: BookReaderAnnotatedText) -> some View {
        BookProseView(
            content: content,
            media: BookProseView.media(in: content, document: document),
            document: document,
            moduleID: moduleID,
            libraryRootURL: libraryRootURL,
            selectFootnote: selectFootnote,
            presentImage: presentImage,
            showsAltAsCaption: false
        )
        .font(.system(size: fontSize, design: typeface.design))
        .lineSpacing(lineSpacing)
    }

    @ViewBuilder
    func partView(_ part: BookFigurePart) -> some View {
        switch part {
        case .title(let text):
            inline(text)
                .font(.system(size: fontSize * 1.1, weight: .semibold, design: typeface.design))
                .accessibilityAddTraits(.isHeader)
        case .subtitle(let text):
            inline(text)
                .font(.system(size: max(fontSize - 1, 11), design: typeface.design))
                .foregroundStyle(.secondary)
        case .caption(let text):
            inline(text)
                .font(.system(size: max(fontSize - 1, 11), design: typeface.design))
                .lineSpacing(lineSpacing)
        case .child(let index, _):
            // A child with an `id` is where an anchor naming it scrolls to,
            // by the place the anchor was found at.
            if let blockIndex, figure.children[index].id != nil {
                childView(at: index).id(BookAnchorChildScrollID(block: blockIndex, child: index))
            } else if let reportChildTop {
                // Hosted where no scroll view can reach it (the commentary
                // pane's attachment): where the child stands in the figure,
                // for its host to scroll to.
                childView(at: index)
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(BookFigureChildTop.space)).minY }) { top in
                        reportChildTop(index, top)
                    }
            } else {
                childView(at: index)
            }
        case .note(let text):
            inline(text)
                .font(.system(size: max(fontSize - 2, 11), design: typeface.design))
                .lineSpacing(lineSpacing)
                .foregroundStyle(.secondary)
        case .legend(let entries):
            BookLegendKeyView(entries: entries)
        }
    }

    /// A child drawn as a block of the section is, given the figure's legend
    /// for a table that has none of its own, and with a picture's alt text
    /// kept to its accessibility label.
    func childView(at index: Int) -> BookContentBlockView {
        BookContentBlockView(
            block: figure.children[index],
            document: document,
            moduleID: moduleID,
            libraryRootURL: libraryRootURL,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            typeface: typeface,
            selectFootnote: selectFootnote,
            presentImage: presentImage,
            inheritedLegend: figure.legend,
            showsAltAsCaption: false
        )
    }

    /// A part's text drawn as prose is, with the pictures and recordings its
    /// `media` annotations place under it: drawn as words alone, a caption's
    /// or note's picture was lost. The media are those core keeps in the
    /// figure's projection (`BookFigureParts.mediaIDs`); as in a figure's
    /// children, no alt text is drawn as a caption.
    private func inline(_ text: BookReaderAnnotatedText) -> BookProseView {
        BookProseView(
            content: text,
            media: document.placedMedia(BookFigureParts.mediaPlacements(in: text)),
            document: document,
            moduleID: moduleID,
            libraryRootURL: libraryRootURL,
            selectFootnote: selectFootnote,
            presentImage: presentImage,
            showsAltAsCaption: false
        )
    }

    /// The heading lines sit close, the body a block's gap from them, and the
    /// notes closer under it.
    private func gap(between previous: BookFigurePart, and part: BookFigurePart) -> CGFloat {
        switch (previous, part) {
        case (.title, .subtitle): 2
        case (.title, .caption), (.subtitle, .caption): 6
        case (.note, .note): 4
        case (.child, .note): 10
        default: 14
        }
    }
}
