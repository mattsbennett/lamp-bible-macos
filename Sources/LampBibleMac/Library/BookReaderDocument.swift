import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookSectionReaderDocument: Sendable {
    let sectionID: String
    let decoded: BookReaderDecodedBlocks
    let footnotes: [BookReaderFootnote]
    let referencedFootnotes: [BookReaderFootnote]
    /// The section's headings, citations and cited footnotes, in reading order.
    let index: LampBookSectionIndex
    let mediaByID: [String: BookReaderMedia]
    private let attributedTextByContent: [BookReaderAnnotatedText: AttributedString]
    private let footnoteNumbers: [String: Int]

    init(
        sectionID: String,
        contentJSON: String,
        footnotesJSON: String?,
        mediaJSON: String?
    ) {
        self.sectionID = sectionID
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
            attributedTextByContent[content] = BookReaderTextStyling.styled(
                LampBookTextResolver.resolve(content, footnoteNumbers: footnoteNumbers)
            )
        }
        self.attributedTextByContent = attributedTextByContent
    }

    func attributedText(for content: BookReaderAnnotatedText) -> AttributedString {
        attributedTextByContent[content]
            ?? BookReaderTextStyling.styled(
                LampBookTextResolver.resolve(content, footnoteNumbers: footnoteNumbers)
            )
    }

    /// A footnote's number in the book, so the sheet and the marker that opened
    /// it never disagree.
    func number(for footnoteID: String) -> Int? {
        footnoteNumbers[footnoteID]
    }
}
