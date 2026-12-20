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
    /// Its words by their bytes, as two spellings of one file name are two
    /// files.
    func hash(into hasher: inout Hasher) {
        hasher.combine(items.count)
        for item in items {
            hasher.combine(LampExactID(item.id))
            hasher.combine(LampExactID(item.type))
            hasher.combine(LampExactID(item.filename))
            hasher.combine(item.width)
            hasher.combine(item.height)
            hasher.combine(item.duration)
            hasher.combine(item.alt.map(LampExactID.init))
            hasher.combine(item.transcription.map(LampExactID.init))
            hasher.combine(item.waveform)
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
    /// A cited passage clicked in the block.
    var previewPassage: @MainActor (ScriptureAnnotationLink) -> Void = { _ in }
    /// A place clicked in the block, as the pane opens one in its own text,
    /// and what to do where it opens nothing.
    var openPlace: @MainActor (LampApplicationLink, @escaping @MainActor () -> Void) -> Void = { $1() }
    /// A see-note citation clicked in the block: its note, and its own
    /// passage previewed where none opens.
    var openCitation: @MainActor (LampApplicationLink, ScriptureAnnotationLink, @escaping @MainActor () -> Void) -> Void = { $2() }
    /// Any other link followed in the block.
    var followed: @MainActor () -> Void = {}
    /// A figure's child's top within the view, each time it changes.
    var childTopDidChange: @MainActor (Int, CGFloat) -> Void = { _, _ in }
    /// The view's own size, each time it changes: a picture read, a
    /// transcript opened, the pane made wider or narrower.
    var sizeDidChange: (CGSize) -> Void = { _ in }

    /// What the block's text does with a link: a cited passage previewed by
    /// the pane, never by the text's own popover, which needs the app's
    /// library in its environment and has none in a hosted block.
    var linkActions: BookLinkActions {
        var actions = BookLinkActions(opensDictionaryURLs: true)
        actions.previewPassage = previewPassage
        actions.open = openPlace
        actions.openCitation = openCitation
        actions.followed = followed
        return actions
    }
}

/// One block of a unit, drawn by a view, as an attachment character.
///
/// Built off the main thread with the rest of the chapter, and then only
/// read: the block, the unit's document (its notes, numbered as the unit
/// numbers them, its media and folders), and the type. Its height at a width
/// is measured once, on the main thread, where TextKit asks for it, and is
/// the view's as first drawn: a picture whose size the module gives holds
/// that room while it loads (`BookImageView.reserved`). Where a pane's view
/// then grows or shrinks — a picture with no size given, once read, or a
/// recording's transcript opened — that pane keeps its own height and lays
/// the paragraph out anew (`CommentaryBlockViewProvider`); a chapter kept in
/// the cache is shown by more than one pane.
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
    /// Heights measured of a fresh view, by width, which every pane showing
    /// the chapter shares. Read and written on the main thread, where
    /// TextKit lays the pane out.
    private var heights: [CGFloat: CGFloat] = [:]
    /// Each pane's own heights, by width, where its view has changed since
    /// (a picture read, a transcript opened): one pane's open transcript is
    /// not another's. Keyed by the pane's text layout manager, held weakly.
    private let liveHeights = NSMapTable<NSTextLayoutManager, NSMutableDictionary>.weakToStrongObjects()
    /// Where each of a figure's children stands within its view, by child
    /// index, as last drawn in each pane: what a link to a child scrolls on
    /// to, past the figure's top (`LampBlockAnchor.child`). Keyed by the
    /// pane's text layout manager, held weakly, as live heights are: two
    /// panes at two widths draw the figure apart (Codex, round 5). Read and
    /// written on the main thread.
    private let childTops = NSMapTable<NSTextLayoutManager, NSMutableDictionary>.weakToStrongObjects()

    /// Notes where `child` stands in `layoutManager`'s pane; whether that
    /// moved it.
    @discardableResult
    func setChildTop(_ top: CGFloat, of child: Int, in layoutManager: NSTextLayoutManager) -> Bool {
        let tops = childTops.object(forKey: layoutManager) ?? NSMutableDictionary()
        if (tops[NSNumber(value: child)] as? NSNumber)?.doubleValue == Double(top) { return false }
        tops[NSNumber(value: child)] = NSNumber(value: Double(top))
        childTops.setObject(tops, forKey: layoutManager)
        return true
    }

    /// Where `child` stands in `layoutManager`'s pane, if it has said.
    func childTop(of child: Int, in layoutManager: NSTextLayoutManager) -> CGFloat? {
        (childTops.object(forKey: layoutManager)?[NSNumber(value: child)] as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    /// The height of the view `layoutManager`'s pane draws at `width`, which
    /// it has changed to.
    func setLiveHeight(_ height: CGFloat, at width: CGFloat, in layoutManager: NSTextLayoutManager) {
        let heights = liveHeights.object(forKey: layoutManager) ?? NSMutableDictionary()
        heights[NSNumber(value: Double(width))] = NSNumber(value: Double(height))
        liveHeights.setObject(heights, forKey: layoutManager)
    }

    /// The height at `width` in `layoutManager`'s pane: its own where its
    /// view has changed, else the one measured.
    func height(at width: CGFloat, in layoutManager: NSTextLayoutManager?) -> CGFloat {
        if let layoutManager,
           let live = liveHeights.object(forKey: layoutManager)?[NSNumber(value: Double(width))] as? NSNumber {
            return CGFloat(live.doubleValue)
        }
        return height(at: width)
    }

    /// The width a block has on its line: the line's, less its paragraph's
    /// indent, which TextKit leaves in the width it proposes.
    static func width(of proposedLineFragment: CGRect, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        let indent = (attributes[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
        return max((proposedLineFragment.width - indent).rounded(.down), 1)
    }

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
        // A clear image: with none, TextKit draws a document icon under the
        // view, which showed through its clear ground over every table.
        image = NSImage(size: NSSize(width: 1, height: 1))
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
        let width = Self.width(of: proposedLineFragment, attributes: attributes)
        let descent = (-((attributes[.font] as? NSFont)?.descender ?? 0)).rounded(.up)
        return CGRect(x: 0, y: -descent, width: width, height: height(at: width, in: textContainer?.textLayoutManager))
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
        // take all it was given, and measured an infinite one. Kept to it
        // in the room its paragraph holds, the view is that height however
        // much room it has, and says so when it changes.
        .fixedSize(horizontal: false, vertical: true)
        // Width as well as height: a pane made wider may leave a grown view
        // as tall as it was, which its paragraph at the new width is not.
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            actions.sizeDidChange(size)
        }
        .coordinateSpace(.named(BookFigureChildTop.space))
        .environment(\.bookFigureChildTop, { child, top in actions.childTopDidChange(child, top) })
        .environment(\.bookLinkActions, actions.linkActions)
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
                },
                previewPassage: { [weak coordinator] scripture in
                    coordinator?.previewPassage(scripture)
                },
                openPlace: { [weak coordinator] link, otherwise in
                    guard let coordinator else { return otherwise() }
                    coordinator.openPlace(link, otherwise: otherwise)
                },
                openCitation: { [weak coordinator] link, cited, otherwise in
                    guard let coordinator else { return otherwise() }
                    coordinator.openPlace(link, cited: cited, otherwise: otherwise)
                },
                followed: { [weak coordinator] in coordinator?.followed?() },
                childTopDidChange: { [weak coordinator, weak textLayoutManager = self.textLayoutManager] child, top in
                    guard let textLayoutManager, attachment.setChildTop(top, of: child, in: textLayoutManager) else { return }
                    coordinator?.pinNeedsPlacing()
                },
                sizeDidChange: { [weak self] size in
                    self?.viewSizeDidChange(size)
                }
            )
            return NSHostingView(rootView: CommentaryBlockView(attachment: attachment, actions: actions))
        }
    }

    private var drawnHeight: CGFloat?
    private var isRelayoutQueued = false

    /// The view's size changed: its paragraph laid out again once the
    /// change has settled, in the next turn of the run loop, not inside the
    /// SwiftUI pass that reported it.
    private func viewSizeDidChange(_ size: CGSize) {
        drawnHeight = size.height
        guard !isRelayoutQueued else { return }
        isRelayoutQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isRelayoutQueued = false
                self?.relayOutIfGrown()
            }
        }
    }

    /// Where the view's height, at the width TextKit gave it, is not what
    /// its paragraph holds, the attachment keeps the new one and the
    /// paragraph is laid out again, moving what follows.
    @MainActor
    func relayOutIfGrown() {
        guard let attachment = textAttachment as? CommentaryBlockAttachment,
              let width = view?.bounds.width, width > 0,
              let height = drawnHeight?.rounded(.up), height.isFinite, height > 0,
              let layoutManager = textLayoutManager,
              abs(height - attachment.height(at: width, in: layoutManager)) >= 0.5,
              let end = layoutManager.location(location, offsetBy: 1),
              let range = NSTextRange(location: location, end: end) else { return }
        attachment.setLiveHeight(height, at: width, in: layoutManager)
        layoutManager.invalidateLayout(for: range)
        layoutManager.textViewportLayoutController.layoutViewport()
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

/// A divider a unit's blocks draw: a hairline across the column, with room
/// above and below, as a paragraph of its own. Drawn by the paragraph after
/// it, as the pane draws the rule between two rows, a divider ending the
/// chapter had no paragraph to draw it, and two together drew one.
final class CommentaryRuleAttachment: NSTextAttachment, @unchecked Sendable {
    /// The room above the line, and below it.
    static let gap: CGFloat = 10

    init() {
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = false
    }

    required init?(coder: NSCoder) { fatalError("not coded") }

    /// As wide as the line, the line and its room tall, its foot at the
    /// font's descender rounded up, so its line is that tall and no taller.
    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let descent = (-((attributes[.font] as? NSFont)?.descender ?? 0)).rounded(.up)
        return CGRect(x: 0, y: -descent, width: CommentaryBlockAttachment.width(of: proposedLineFragment, attributes: attributes), height: 2 * Self.gap + 1)
    }

    /// The hairline, in the separator colour of the appearance it is drawn
    /// in.
    override func image(
        for bounds: CGRect, attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation, textContainer: NSTextContainer?
    ) -> NSImage? {
        NSImage(size: bounds.size, flipped: true) { rect in
            NSColor.separatorColor.setFill()
            NSRect(x: rect.minX, y: rect.minY + Self.gap, width: rect.width, height: 1).fill()
            return true
        }
    }
}
