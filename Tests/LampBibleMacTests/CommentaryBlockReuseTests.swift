import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// The book reader's pieces, made to draw a commentary unit's blocks as
/// well (M2's second half, step 4) without changing what a book draws.
struct CommentaryBlockReuseTests {
    private static let blocksJSON = #"""
    [{"type":"paragraph","content":{"text":"See note.","footnote_refs":[{"id":"n2","offset":9}]}},
     {"type":"image","mediaId":"map-1"}]
    """#

    /// A unit's blocks, decoded, with its notes numbered as the unit
    /// numbers them, and what they are part of.
    @Test func aDocumentFromDecodedBlocksKeepsItsNumbersKindAndFolders() throws {
        let notes = [
            LampBookFootnote(id: "n1", content: .plain("First.")),
            LampBookFootnote(id: "n2", content: .plain("Second.")),
        ]
        let folders = LampBookMediaFiles.libraryFolders(
            libraryRootURL: URL(fileURLWithPath: "/tmp/library"), moduleID: "ESVSB",
            kind: .commentary, otherModulesOfKind: ["ESVSB"]
        )
        let document = BookSectionReaderDocument(
            sectionID: "unit", moduleID: "ESVSB",
            decoded: BookReaderJSON.decodeBlocks(Self.blocksJSON),
            footnotes: notes, footnoteNumbers: ["n1": 1, "n2": 2],
            mediaByID: [:], containingKind: "commentary", mediaFolders: folders
        )
        #expect(document.containingKind == "commentary")
        #expect(document.mediaFolders == folders)
        #expect(document.number(for: "n2") == 2)
        #expect(document.referencedFootnotes.map(\.id) == ["n2"])
        // The marker drawn is the unit's number for the note.
        let paragraph = try #require(document.decoded.blocks.first?.content)
        #expect(String(document.attributedText(for: paragraph).characters).contains("2"))

        // A book's section is as it was: a book's kind, its library's folders.
        let book = BookSectionReaderDocument(
            sectionID: "s", moduleID: "kings-book", contentJSON: Self.blocksJSON, footnotesJSON: nil, mediaJSON: nil
        )
        #expect(book.containingKind == "book")
        #expect(book.mediaFolders == nil)
    }

    /// A picture in a commentary unit is looked for in the commentary's
    /// folder, `Media/Commentaries/<module>`, and a book's where it always was.
    @Test @MainActor func aPictureIsFoundInTheDocumentsFolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-commentary-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let commentaryFolder = root.appendingPathComponent("Media/Commentaries/ESVSB", isDirectory: true)
        let bookFolder = root.appendingPathComponent("Media/Books/ESVSB", isDirectory: true)
        for folder in [commentaryFolder, bookFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("png".utf8).write(to: folder.appendingPathComponent("map-1.png"))
        }
        let media = try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
        {"id":"map-1","type":"image","filename":"map-1.png","mimeType":"image/png","width":800,"height":600}
        """#.utf8))
        func view(folders: LampBookMediaFiles.Folders?) -> BookMediaBlockView {
            let document = BookSectionReaderDocument(
                sectionID: "unit", moduleID: "ESVSB", decoded: BookReaderJSON.decodeBlocks(Self.blocksJSON),
                footnotes: [], footnoteNumbers: [:], mediaByID: [media.id: media],
                containingKind: folders == nil ? "book" : "commentary", mediaFolders: folders
            )
            return BookMediaBlockView(
                media: media, caption: nil, alignment: nil, showWaveform: false, autoplay: false,
                moduleID: "ESVSB", libraryRootURL: root, document: document,
                selectFootnote: { _ in }, presentImage: { _, _ in }
            )
        }
        let folders = LampBookMediaFiles.libraryFolders(
            libraryRootURL: root, moduleID: "ESVSB", kind: .commentary, otherModulesOfKind: ["ESVSB"]
        )
        #expect(view(folders: folders).url?.resolvingSymlinksInPath()
            == commentaryFolder.appendingPathComponent("map-1.png").resolvingSymlinksInPath())
        #expect(view(folders: nil).url?.resolvingSymlinksInPath()
            == bookFolder.appendingPathComponent("map-1.png").resolvingSymlinksInPath())
    }

    /// While a picture loads it holds the room it will take once read, at
    /// any width: nothing after it moves when it arrives.
    @Test @MainActor func aLoadingPictureHoldsTheRoomItWillTake() throws {
        let image = NSImage(size: NSSize(width: 800, height: 600))
        let view = BookImageView(
            url: URL(fileURLWithPath: "/nonexistent.png"), alt: nil, caption: "The Garden of Eden",
            presentImage: { _, _ in }, pixelSize: CGSize(width: 800, height: 600)
        )
        for width in [300.0, 760.0, 1_200.0] as [CGFloat] {
            let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
            let loaded = NSHostingController(rootView: view.loaded(image)).sizeThatFits(in: proposal)
            let reserved = NSHostingController(rootView: view.reserved(CGSize(width: 800, height: 600))).sizeThatFits(in: proposal)
            #expect(abs(loaded.height - reserved.height) < 0.5 && abs(loaded.width - reserved.width) < 0.5,
                    "at \(width): loaded \(loaded), held \(reserved)")
        }
    }

    /// A unit's notes as stored are drawn, so they are part of what the
    /// pane's cache keys on.
    @Test func aUnitsStoredNotesAreFingerprinted() {
        func unit(notes: String) -> LampCommentaryUnit {
            LampCommentaryUnit(
                unitID: "a", moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 1,
                startReference: 1_001_001, endReference: nil, unitType: "verse", level: 2, orderIndex: 1,
                footnotesJSON: notes, blocksJSON: Self.blocksJSON
            )
        }
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [unit(notes: #"[{"id":"n2","content":"One."}]"#)])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [unit(notes: #"[{"id":"n2","content":"Two."}]"#)])]))
    }
}
