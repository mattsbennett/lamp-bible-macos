import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookContentBlockView: View {
    let block: BookReaderContentBlock
    let document: BookSectionReaderDocument
    let moduleID: String
    let libraryRootURL: URL
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void
    let presentImage: (NSImage, String) -> Void
    /// Set for a figure's child: the figure's legend, for a table with none
    /// of its own, which keys its labels by it.
    var inheritedLegend: [LampBookLegendEntry] = []
    /// Off for a figure's child: in a figure a picture's alt text is its
    /// accessibility label only, never a caption.
    var showsAltAsCaption: Bool = true

    private func inlineMedia(in content: BookReaderAnnotatedText) -> [BookReaderMedia] {
        BookProseView.media(in: content, document: document)
    }

    @ViewBuilder
    var body: some View {
        switch block.type {
        case "heading":
            prose(block.content)
                .bookFont(
                    size: headingSize,
                    weight: (block.level ?? 2) <= 2 ? .bold : .semibold,
                    design: typeface.design
                )
                .padding(.top, 6)
        case "blockquote":
            // Some books quote more than they write: in christadelphian-instructor
            // and declaration-of-the-truth the quotations outnumber the author's
            // own paragraphs, so secondary italic was most of the page and hard
            // to read for any length. The rule beside it already says this is a
            // quotation, which leaves the text free to stay in the primary
            // colour and merely step down a point.
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.tint.opacity(0.7))
                    .frame(width: 3)
                prose(block.content)
                    .bookFont(size: fontSize - 1, design: typeface.design)
                    .lineSpacing(lineSpacing)
            }
        case "list":
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(block.items.enumerated()), id: \.offset) { index, item in
                    BookListItemView(
                        item: item,
                        marker: BookListMarker.text(label: item.label, numbered: block.listType == "numbered", index: index),
                        document: document,
                        fontSize: fontSize,
                        lineSpacing: lineSpacing,
                        typeface: typeface,
                        moduleID: moduleID,
                        libraryRootURL: libraryRootURL,
                        selectFootnote: selectFootnote,
                        presentImage: presentImage,
                        showsAltAsCaption: showsAltAsCaption
                    )
                }
            }
        case "table":
            BookTableBlockView(
                rows: block.rows,
                columnCount: block.columnCount,
                document: document,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                typeface: typeface,
                selectFootnote: selectFootnote,
                legend: block.legend,
                inheritedLegend: inheritedLegend,
                cellMedia: BookCellMediaContext(
                    moduleID: moduleID,
                    libraryRootURL: libraryRootURL,
                    presentImage: presentImage,
                    showsAltAsCaption: showsAltAsCaption
                )
            )
        case "figure":
            // By its parts, and by its stored content only where no part
            // draws: see `BookFigureView`.
            BookFigureView(
                figure: block,
                document: document,
                moduleID: moduleID,
                libraryRootURL: libraryRootURL,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                typeface: typeface,
                selectFootnote: selectFootnote,
                presentImage: presentImage
            )
        case "thematic-break":
            Divider().padding(.vertical, 8)
        case "image", "audio":
            if let mediaBlock = mediaBlockView() {
                mediaBlock
            } else if !unavailableCaptionMedia.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    missingMedia()
                    ForEach(unavailableCaptionMedia) { media in
                        BookMediaBlockView(
                            media: media, caption: nil, alignment: block.alignment,
                            showWaveform: block.showWaveform, autoplay: false,
                            moduleID: moduleID, libraryRootURL: libraryRootURL, document: document,
                            selectFootnote: selectFootnote, presentImage: presentImage,
                            showsAltAsCaption: showsAltAsCaption, drawsCaptionMedia: false
                        )
                    }
                }
            } else {
                missingMedia()
            }
        default:
            prose(block.content)
                .bookFont(size: fontSize, design: typeface.design)
                .lineSpacing(lineSpacing)
        }
    }

    @ViewBuilder
    private func prose(_ content: BookReaderAnnotatedText?) -> some View {
        if let content {
            BookProseView(
                content: content,
                media: inlineMedia(in: content),
                document: document,
                moduleID: moduleID,
                libraryRootURL: libraryRootURL,
                selectFootnote: selectFootnote,
                presentImage: presentImage,
                showsAltAsCaption: showsAltAsCaption
            )
        }
    }

    /// A picture or recording block's media view, its file found in the
    /// book's media by `mediaId`; nil when the book has no such item.
    func mediaBlockView() -> BookMediaBlockView? {
        guard let mediaID = block.mediaID, let media = document.media(id: mediaID, declaredKind: block.type) else { return nil }
        return BookMediaBlockView(
            media: media,
            caption: block.caption?.annotatedText,
            alignment: block.alignment,
            showWaveform: block.showWaveform,
            autoplay: block.autoplay,
            moduleID: moduleID,
            libraryRootURL: libraryRootURL,
            document: document,
            selectFootnote: selectFootnote,
            presentImage: presentImage,
            showsAltAsCaption: showsAltAsCaption
        )
    }

    /// In a commentary, the pictures and recordings a media block's caption
    /// places when its own item does not draw, missing or of another kind:
    /// drawn under the box, as `BookMediaBlockView` draws them under a file
    /// missing from the Mac. A book's block draws only the box, as it did.
    var unavailableCaptionMedia: [BookReaderMedia] {
        guard document.containingKind == "commentary", let caption = block.caption?.annotatedText else { return [] }
        return document.placedMedia(BookFigureParts.mediaPlacements(in: caption).filter { $0.id != block.mediaID })
    }

    /// A picture or recording block whose `mediaId` the book has no item
    /// for, or, in a commentary, one of another kind: said so, its caption
    /// styled under it, links and markers live.
    func missingMedia() -> BookUnavailableMediaView {
        // There, but not of the block's kind: a commentary's lookup refuses it.
        let other = block.mediaID.map { document.mediaByID[$0] != nil && document.media(id: $0, declaredKind: block.type) == nil } == true
        // A caption with words always draws, so the label is never them.
        return BookUnavailableMediaView(
            label: block.type == "image" ? "Image" : "Audio",
            systemImage: block.type == "image" ? "photo" : "waveform",
            detail: block.mediaID.map {
                other
                    ? "Media item \($0) is not \(block.type == "image" ? "a picture" : "a recording")."
                    : "Media item \($0) is missing from this module."
            },
            styledCaption: BookFigureParts.drawn(block.caption?.annotatedText).map {
                BookInlineText(
                    attributedText: document.attributedText(for: $0),
                    footnotes: document.footnotes,
                    selectFootnote: selectFootnote
                )
            }
        )
    }

    private var headingSize: Double {
        switch block.level ?? 2 {
        case 1: fontSize * 1.55
        case 2: fontSize * 1.32
        case 3: fontSize * 1.16
        default: fontSize * 1.05
        }
    }
}

struct BookListItemView: View {
    let item: BookReaderListItem
    let marker: String
    let document: BookSectionReaderDocument
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let moduleID: String
    let libraryRootURL: URL
    let selectFootnote: (BookReaderFootnote) -> Void
    let presentImage: (NSImage, String) -> Void
    /// Off in a figure, as for its blocks (`BookContentBlockView`).
    var showsAltAsCaption: Bool = true

    private var inlineMedia: [BookReaderMedia] {
        BookProseView.media(in: item.content, document: document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 20, alignment: .trailing)
                BookInlineText(
                    attributedText: document.attributedText(for: item.content),
                    footnotes: document.footnotes,
                    selectFootnote: selectFootnote
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .bookFont(size: fontSize, design: typeface.design)
            .lineSpacing(lineSpacing)
            ForEach(inlineMedia) { media in
                BookMediaBlockView(
                    media: media,
                    caption: nil,
                    alignment: nil,
                    showWaveform: true,
                    autoplay: false,
                    moduleID: moduleID,
                    libraryRootURL: libraryRootURL,
                    document: document,
                    selectFootnote: selectFootnote,
                    presentImage: presentImage,
                    showsAltAsCaption: showsAltAsCaption
                )
                .padding(.leading, 28)
            }
            ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                BookListItemView(
                    item: child,
                    marker: BookListMarker.text(label: child.label, numbered: false, index: 0),
                    document: document,
                    fontSize: fontSize,
                    lineSpacing: lineSpacing,
                    typeface: typeface,
                    moduleID: moduleID,
                    libraryRootURL: libraryRootURL,
                    selectFootnote: selectFootnote,
                    presentImage: presentImage,
                    showsAltAsCaption: showsAltAsCaption
                )
                .padding(.leading, 24)
            }
        }
    }
}

/// A text, then each picture or recording its `media` annotations place:
/// how the reader draws prose, and a figure's title, caption and notes.
struct BookProseView: View {
    let content: BookReaderAnnotatedText
    let media: [BookReaderMedia]
    let document: BookSectionReaderDocument
    let moduleID: String
    let libraryRootURL: URL
    let selectFootnote: (BookReaderFootnote) -> Void
    let presentImage: (NSImage, String) -> Void
    /// Off in a figure, where a picture's alt text is its accessibility
    /// label only.
    var showsAltAsCaption: Bool = true

    /// The pictures and recordings a text's `media` annotations name, each
    /// once, in the order written, and only those the book has: what prose
    /// draws under its words.
    nonisolated static func media(in content: BookReaderAnnotatedText, document: BookSectionReaderDocument) -> [BookReaderMedia] {
        document.placedMedia(BookMediaPlacement.placements(in: content))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BookInlineText(
                attributedText: document.attributedText(for: content),
                footnotes: document.footnotes,
                selectFootnote: selectFootnote
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(media) { media in
                BookMediaBlockView(
                    media: media,
                    caption: nil,
                    alignment: nil,
                    showWaveform: true,
                    autoplay: false,
                    moduleID: moduleID,
                    libraryRootURL: libraryRootURL,
                    document: document,
                    selectFootnote: selectFootnote,
                    presentImage: presentImage,
                    showsAltAsCaption: showsAltAsCaption
                )
            }
        }
    }
}
