import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookSectionReaderDocument: Sendable {
    let sectionID: String
    /// The book the section is in: what a link target in its text that names
    /// no module means.
    let moduleID: String
    let decoded: BookReaderDecodedBlocks
    let footnotes: [BookReaderFootnote]
    let referencedFootnotes: [BookReaderFootnote]
    /// The section's headings, citations and cited footnotes, in reading order,
    /// a figure's read from its parts. A heading inside a figure is not one of
    /// the section's headings.
    let index: LampBookSectionIndex
    let mediaByID: [String: BookReaderMedia]
    private let attributedTextByContent: [BookReaderAnnotatedText: AttributedString]
    private let footnoteNumbers: [String: Int]

    init(
        sectionID: String,
        moduleID: String,
        contentJSON: String,
        footnotesJSON: String?,
        mediaJSON: String?
    ) {
        self.sectionID = sectionID
        self.moduleID = moduleID
        decoded = BookReaderJSON.decodeBlocks(contentJSON)
        let footnotes = BookReaderJSON.decodeFootnotes(footnotesJSON)
        self.footnotes = footnotes
        // By their place in the book, which is what a marker shows. Numbered
        // by the order this section cites them, every section would start at 1.
        footnoteNumbers = LampBookFootnoteNumbering.numbers(for: footnotes)

        var mediaByID: [String: BookReaderMedia] = [:]
        for item in BookReaderJSON.decodeMedia(mediaJSON) {
            mediaByID[item.id] = item
        }
        self.mediaByID = mediaByID

        // A figure is drawn by its parts, so it is indexed by them: its
        // footnotes cited, and its texts styled here off the main thread, are
        // the ones its title, caption, children and notes show, never its
        // stored content's. Interim: core's index reads a figure as its
        // content, and this stands each figure in by its parts until core's
        // own index reads them (`BookFigureParts.sectionIndexBlocks`).
        let index = LampBookSectionIndex(blocks: BookFigureParts.sectionIndexBlocks(decoded.blocks))
        self.index = index
        let cited = Set(index.footnoteIDs)
        referencedFootnotes = footnotes.filter { cited.contains($0.id) }

        // Once per distinct text: a word repeated down a table's cells is
        // resolved and styled a single time.
        var contents = Set(index.annotatedTexts)
        contents.formUnion(referencedFootnotes.map(\.content.annotatedText))
        var attributedTextByContent: [BookReaderAnnotatedText: AttributedString] = [:]
        for content in contents {
            attributedTextByContent[content] = Self.styled(
                content, footnoteNumbers: footnoteNumbers, moduleID: moduleID
            )
        }
        self.attributedTextByContent = attributedTextByContent
    }

    /// Whether a text was styled with the section, rather than on the main
    /// thread when first drawn.
    func isPrestyled(_ content: BookReaderAnnotatedText) -> Bool {
        attributedTextByContent[content] != nil
    }

    func attributedText(for content: BookReaderAnnotatedText) -> AttributedString {
        attributedTextByContent[content]
            ?? Self.styled(content, footnoteNumbers: footnoteNumbers, moduleID: moduleID)
    }

    /// One way to style a text, for the texts styled up front and any other.
    private static func styled(
        _ content: BookReaderAnnotatedText,
        footnoteNumbers: [String: Int],
        moduleID: String
    ) -> AttributedString {
        BookReaderTextStyling.styled(
            LampBookTextResolver.resolve(
                content, footnoteNumbers: footnoteNumbers, containingKind: "book"
            ),
            moduleID: moduleID
        )
    }

    /// A footnote's number in the book, so the sheet and the marker that opened
    /// it never disagree.
    func number(for footnoteID: String) -> Int? {
        footnoteNumbers[footnoteID]
    }
}
