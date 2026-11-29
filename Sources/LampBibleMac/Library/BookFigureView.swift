import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// A figure drawn by its parts, in core's order (`BookFigureParts`): title,
/// second line, caption, each child as the section's own blocks are drawn,
/// notes, then the key to its legend. Its stored `content` is never drawn.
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

    var body: some View {
        let parts = BookFigureParts.parts(of: figure)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                partView(part)
                    .padding(.top, index == 0 ? 0 : gap(between: parts[index - 1], and: part))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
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

    private func inline(_ text: BookReaderAnnotatedText) -> some View {
        BookInlineText(
            attributedText: document.attributedText(for: text),
            footnotes: document.footnotes,
            selectFootnote: selectFootnote
        )
        .frame(maxWidth: .infinity, alignment: .leading)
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
