import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

// A 2.3 commentary unit's figures, tables, pictures and recordings, drawn in
// the commentary pane's one TextKit 2 text view as the book reader draws
// them: each is one paragraph holding one attachment character, whose view
// provider hosts the book reader's SwiftUI view of the block. The gate tests
// (`CommentaryAttachmentGateTests`) hold the design to what it rests on.

/// A commentary's pictures and recordings for a chapter, and where their
/// files are kept on this Mac.
struct CommentaryModuleMedia: Equatable, Sendable {
    /// Its media list (`LampLibrary.commentaryMedia`): what a block's
    /// `mediaId` names.
    let items: [LampBookMedia]
    /// `Media/Commentaries/<module>` in the library
    /// (`LampBookMediaFiles.libraryFolders`, of kind `.commentary`).
    let folders: LampBookMediaFiles.Folders
    let libraryRootURL: URL

    /// Everything about it that is drawn, for the chapter's fingerprint: a
    /// picture's file, size and words, and the folders it is read from.
    func hash(into hasher: inout Hasher) {
        hasher.combine(items.count)
        for item in items {
            hasher.combine(LampExactID(item.id))
            hasher.combine(item.type)
            hasher.combine(item.filename)
            hasher.combine(item.width)
            hasher.combine(item.height)
            hasher.combine(item.duration)
            hasher.combine(item.alt)
            hasher.combine(item.transcription)
            hasher.combine(item.waveform.count)
        }
        hasher.combine(folders.read)
    }
}

/// What a block view's links and markers do, which the pane decides: the
/// provider reaches the pane through the text layout manager's delegate,
/// the pane's coordinator.
struct CommentaryBlockActions {
    var selectFootnote: (BookReaderFootnote, BookSectionReaderDocument) -> Void = { _, _ in }
    var presentImage: (NSImage, String) -> Void = { _, _ in }
}

/// One block of a unit, drawn by a view, as an attachment character.
///
/// Built off the main thread with the rest of the chapter, and then only
/// read: the block, the unit's document (its notes, numbered as the unit
/// numbers them, its media and folders), and the type. Its height at a width
/// depends on those alone, never on what has loaded, so TextKit's layout of
/// it never changes under the reader: a picture holds the room its size
/// gives while it loads (`BookImageView.reserved`). Each height is measured
/// once a width, on the main thread, where TextKit asks for it.
final class CommentaryBlockAttachment: NSTextAttachment, @unchecked Sendable {
    enum Content {
        /// A figure, table, picture or recording block.
        case block(LampBookContentBlock)
        /// A picture or recording a paragraph's `media` annotation places
        /// under it, as the book reader draws one.
        case media(LampBookMedia)
    }

    let content: Content
    let document: BookSectionReaderDocument
    let libraryRootURL: URL
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    /// What the block reads as where its view is not reached: core's
    /// projection of it, the words an older reader shows.
    let spokenText: String
    /// Heights measured, by width. Read and written on the main thread,
    /// where TextKit lays the pane out.
    private var heights: [CGFloat: CGFloat] = [:]

    init(
        content: Content, document: BookSectionReaderDocument, libraryRootURL: URL,
        fontSize: Double, lineSpacing: Double, typeface: ProseTypeface, spokenText: String
    ) {
        self.content = content
        self.document = document
        self.libraryRootURL = libraryRootURL
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.typeface = typeface
        self.spokenText = spokenText
        // No contents: an attachment made with none keeps no file type, so
        // a provider registered for one is never found. It names its own.
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    required init?(coder: NSCoder) { fatalError("not coded") }

    override func viewProvider(
        for parentView: NSView?, location: NSTextLocation, textContainer: NSTextContainer?
    ) -> NSTextAttachmentViewProvider? {
        CommentaryBlockViewProvider(
            textAttachment: self, parentView: parentView,
            textLayoutManager: textContainer?.textLayoutManager, location: location
        )
    }

    /// As wide as the line, as tall as the view at that width, its foot at
    /// the font's descender, rounded up as TextKit rounds it, so its line is
    /// the view's height and no taller: unrounded, a 162pt figure's line was
    /// 162.38.
    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let width = max(proposedLineFragment.width.rounded(.down), 1)
        let descent = (-((attributes[.font] as? NSFont)?.descender ?? 0)).rounded(.up)
        return CGRect(x: 0, y: -descent, width: width, height: height(at: width))
    }

    /// The view's height at `width`, measured once.
    func height(at width: CGFloat) -> CGFloat {
        if let height = heights[width] { return height }
        let measured = MainActor.assumeIsolated {
            NSHostingController(rootView: view(actions: CommentaryBlockActions()))
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                .height.rounded(.up)
        }
        // A view that cannot say its height is drawn in none, not one that
        // would lay out the rest of the chapter at infinity.
        let height = measured.isFinite ? max(measured, 1) : 1
        heights[width] = height
        return height
    }

    /// The book reader's view of the block, its links and markers doing
    /// what `actions` says.
    @MainActor
    func view(actions: CommentaryBlockActions) -> some View {
        CommentaryBlockView(attachment: self, actions: actions)
    }
}

/// The book reader's view of a commentary block.
struct CommentaryBlockView: View {
    let attachment: CommentaryBlockAttachment
    let actions: CommentaryBlockActions

    var body: some View {
        let document = attachment.document
        Group {
            switch attachment.content {
            case .block(let block):
                BookContentBlockView(
                    block: block,
                    document: document,
                    moduleID: document.moduleID,
                    libraryRootURL: attachment.libraryRootURL,
                    fontSize: attachment.fontSize,
                    lineSpacing: attachment.lineSpacing,
                    typeface: attachment.typeface,
                    selectFootnote: { actions.selectFootnote($0, document) },
                    presentImage: actions.presentImage
                )
            case .media(let media):
                BookMediaBlockView(
                    media: media,
                    caption: nil,
                    alignment: nil,
                    showWaveform: true,
                    autoplay: false,
                    moduleID: document.moduleID,
                    libraryRootURL: attachment.libraryRootURL,
                    document: document,
                    selectFootnote: { actions.selectFootnote($0, document) },
                    presentImage: actions.presentImage
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Its own height: asked with no height, a table's scroll view would
        // take all it was given, and measured an infinite one.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Hosts a commentary block's view where TextKit puts its attachment. The
/// view belongs to the pane that laid it out: each pane's text layout
/// manager asks for its own.
final class CommentaryBlockViewProvider: NSTextAttachmentViewProvider {
    override init(
        textAttachment: NSTextAttachment,
        parentView: NSView?,
        textLayoutManager: NSTextLayoutManager?,
        location: NSTextLocation
    ) {
        super.init(textAttachment: textAttachment, parentView: parentView, textLayoutManager: textLayoutManager, location: location)
        tracksTextAttachmentViewBounds = true
    }

    override func loadView() {
        guard let attachment = textAttachment as? CommentaryBlockAttachment else { return }
        let coordinator = textLayoutManager?.delegate as? CommentaryTextPane.Coordinator
        view = MainActor.assumeIsolated {
            let actions = CommentaryBlockActions(
                selectFootnote: { [weak coordinator] footnote, document in
                    coordinator?.openNote(footnote, in: document)
                },
                presentImage: { [weak coordinator] image, caption in
                    coordinator?.presentImage?(image, caption)
                }
            )
            return NSHostingView(rootView: attachment.view(actions: actions))
        }
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        textAttachment?.attachmentBounds(
            for: attributes, location: location, textContainer: textContainer,
            proposedLineFragment: proposedLineFragment, position: position
        ) ?? .zero
    }
}
