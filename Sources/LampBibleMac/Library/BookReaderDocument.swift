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
    /// a figure's read as it is drawn. A heading inside a figure is not one of
    /// the section's headings.
    let index: LampBookSectionIndex
    let mediaByID: [String: BookReaderMedia]
    /// What the text is part of, a "book" or a "commentary": what a link
    /// target in it that names no kind means (`LampLinkTarget`).
    let containingKind: String
    /// Where the module's pictures are kept, or nil for a book's library
    /// folders (`LampBookMediaFiles.libraryFolders`), which the book reader
    /// works out from its library where it draws.
    let mediaFolders: LampBookMediaFiles.Folders?
    private let attributedTextByContent: [BookReaderAnnotatedText: AttributedString]
    private let footnoteNumbers: [String: Int]

    /// A book section, from its stored JSON: its notes numbered by their
    /// place in the book.
    init(
        sectionID: String,
        moduleID: String,
        contentJSON: String,
        footnotesJSON: String?,
        mediaJSON: String?
    ) {
        let footnotes = BookReaderJSON.decodeFootnotes(footnotesJSON)
        self.init(
            sectionID: sectionID,
            moduleID: moduleID,
            decoded: BookReaderJSON.decodeBlocks(contentJSON),
            footnotes: footnotes,
            // By their place in the book, which is what a marker shows.
            // Numbered by the order this section cites them, every section
            // would start at 1.
            footnoteNumbers: LampBookFootnoteNumbering.numbers(for: footnotes),
            mediaByID: Self.index(BookReaderJSON.decodeMedia(mediaJSON)),
            containingKind: "book",
            mediaFolders: nil
        )
    }

    /// Blocks already decoded, with their notes numbered as the module
    /// numbers them, its media, and what they are part of: a book section,
    /// or a commentary unit's body.
    init(
        sectionID: String,
        moduleID: String,
        decoded: BookReaderDecodedBlocks,
        footnotes: [BookReaderFootnote],
        footnoteNumbers: [String: Int],
        mediaByID: [String: BookReaderMedia],
        containingKind: String,
        mediaFolders: LampBookMediaFiles.Folders?
    ) {
        self.sectionID = sectionID
        self.moduleID = moduleID
        self.decoded = decoded
        self.footnotes = footnotes
        self.footnoteNumbers = footnoteNumbers
        self.containingKind = containingKind
        self.mediaFolders = mediaFolders
        self.mediaByID = mediaByID

        // Core's index reads a figure as the reader draws it: by its parts,
        // so the footnotes it cites, and the texts styled here off the main
        // thread, are the ones its title, caption, children and notes show,
        // and by its stored content only where no part draws
        // (`LampBookDrawnText.drawsContentInstead`), as `BookFigureView` does.
        let index = LampBookSectionIndex(blocks: decoded.blocks)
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
                content, footnoteNumbers: footnoteNumbers, moduleID: moduleID, containingKind: containingKind
            )
        }
        self.attributedTextByContent = attributedTextByContent
    }

    /// A module's media by id, the first of an id given twice, as a
    /// document holds them: built once, and shared by every document of a
    /// commentary chapter.
    static func index(_ media: [BookReaderMedia]) -> [String: BookReaderMedia] {
        var mediaByID: [String: BookReaderMedia] = [:]
        for item in media where mediaByID[item.id] == nil {
            mediaByID[item.id] = item
        }
        return mediaByID
    }

    /// Whether a text was styled with the section, rather than on the main
    /// thread when first drawn.
    func isPrestyled(_ content: BookReaderAnnotatedText) -> Bool {
        attributedTextByContent[content] != nil
    }

    func attributedText(for content: BookReaderAnnotatedText) -> AttributedString {
        attributedTextByContent[content]
            ?? Self.styled(content, footnoteNumbers: footnoteNumbers, moduleID: moduleID, containingKind: containingKind)
    }

    /// One way to style a text, for the texts styled up front and any other.
    private static func styled(
        _ content: BookReaderAnnotatedText,
        footnoteNumbers: [String: Int],
        moduleID: String,
        containingKind: String
    ) -> AttributedString {
        BookReaderTextStyling.styled(
            LampBookTextResolver.resolve(
                containingKind == "commentary" ? content.readingCrossReferencesAsScripture : content,
                footnoteNumbers: footnoteNumbers, containingKind: containingKind
            ),
            moduleID: moduleID,
            containingKind: containingKind
        )
    }

    /// A footnote's number, so the sheet and the marker that opened it never
    /// disagree.
    func number(for footnoteID: String) -> Int? {
        footnoteNumbers[footnoteID]
    }
}

extension LampBookAnnotatedText {
    /// The text with a commentary's cross-references read as the passages
    /// they cite: core's resolver links a `scripture` annotation, and a
    /// commentary also marks passages as `crossref`, which the pane linked
    /// through the unit's references (`LampCommentaryUnit.scriptureLinks`)
    /// before it drew blocks. Read here until core's resolver reads them.
    var readingCrossReferencesAsScripture: LampBookAnnotatedText {
        guard annotations.contains(where: { $0.type == "crossref" || $0.type == "cross-reference" }) else { return self }
        return LampBookAnnotatedText(
            text: text,
            annotations: annotations.map { annotation in
                guard annotation.type == "crossref" || annotation.type == "cross-reference" else { return annotation }
                return LampBookAnnotation(
                    type: "scripture", start: annotation.start, end: annotation.end,
                    text: annotation.text, data: annotation.data
                )
            },
            footnoteReferences: footnoteReferences
        )
    }
}
