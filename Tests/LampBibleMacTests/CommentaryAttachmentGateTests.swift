import AppKit
import LampBibleMacSupport
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac

/// Whether a block drawn by SwiftUI can stand in the commentary pane's one
/// TextKit 2 text view as a text attachment: the design for drawing a unit's
/// tables, pictures and figures (M2's second half) rests on each of these,
/// and they are kept as its guard.
///
/// The block is a minimal `NSTextAttachment` whose
/// `NSTextAttachmentViewProvider`, which it names itself, hosts a
/// fixed SwiftUI view: a wrapping title over a row of cells wider than the
/// pane in a horizontal `ScrollView`. It is its own paragraph, U+FFFC on a
/// line of its own, in a chapter the pane built, shown through the pane's own
/// coordinator as `clicksOverTheTextReachTheTextView` shows one, in a window
/// that is never put on screen.
@MainActor
struct CommentaryAttachmentGateTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private func unit(_ id: String, start: Int, order: Int, commentary: String) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
            startReference: start, endReference: nil, unitType: "block", level: 2,
            commentary: commentary, orderIndex: order
        )
    }

    private static let before = String(repeating: "There is therefore now no condemnation to them which are in Christ Jesus. ", count: 400)
    private static let after = String(repeating: "For as many as are led by the Spirit of God, they are the sons of God. ", count: 400)
    /// The paragraph the block follows.
    private static let lead = "The law of the Spirit of life, set out as a table."

    /// Romans 8 in three rows: a long note at 8:1, a short one at 8:5 that
    /// the block follows, and a long one at 8:14.
    private func chapter() -> CommentaryDocument {
        CommentaryDocument.build(title: "Romans 8", pages: [LampCommentaryPage(units: [
            unit("a", start: 45_008_001, order: 1, commentary: Self.before),
            unit("b", start: 45_008_005, order: 2, commentary: Self.lead),
            unit("c", start: 45_008_014, order: 3, commentary: Self.after),
        ])], style: style)
    }

    /// `document` with `attachment` as a paragraph of its own after the
    /// one holding `lead`, and every place after it moved by the two
    /// characters it adds; and where the attachment character is.
    private func withBlock(_ document: CommentaryDocument, _ attachment: GateAttachment) throws -> (CommentaryDocument, Int) {
        let text = NSMutableAttributedString(attributedString: document.text)
        let string = text.string as NSString
        let lead = string.range(of: Self.lead)
        try #require(lead.location != NSNotFound)
        let paragraph = string.paragraphRange(for: lead)
        // Before the lead paragraph's own break, so the block is a paragraph
        // between it and what follows, ended by that break.
        let insertion = NSMaxRange(paragraph) - 1
        try #require(string.character(at: insertion) == 0x0A)
        let font = text.attribute(.font, at: lead.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 15)
        let block = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
        block.baseWritingDirection = .leftToRight
        let leadAttributes = text.attributes(at: lead.location, effectiveRange: nil)
        let piece = NSMutableAttributedString(string: "\n", attributes: leadAttributes)
        piece.append(NSAttributedString(attachment: attachment))
        piece.addAttributes([.font: font, .paragraphStyle: block], range: NSRange(location: 1, length: 1))
        text.insert(piece, at: insertion)
        // The break after the block is its paragraph's, and takes its style.
        text.addAttribute(.paragraphStyle, value: block, range: NSRange(location: insertion + 2, length: 1))
        let added = piece.length
        func moved(_ location: Int) -> Int { location > insertion ? location + added : location }
        let key = CommentaryDocument.Key(
            title: document.key.title, unitIDs: document.key.unitIDs,
            content: document.key.content &+ 1, style: document.key.style
        )
        return (CommentaryDocument(
            key: key, text: text, anchors: document.anchors,
            anchorLocations: document.anchorLocations.map(moved),
            targets: document.targets, targetLocations: document.targetLocations.map(moved)
        ), insertion + 1)
    }

    // MARK: 1. Still TextKit 2

    /// Laying out a paragraph that is an attachment with a view, scrolling
    /// past it and hit-testing and reading accessibility over it leave the
    /// pane on TextKit 2. Reading `layoutManager` switches it to TextKit 1
    /// for good, as `NSTextTable` does, so nothing here reads it.
    @Test func thePaneStaysOnTextKit2() throws {
        let attachment = GateAttachment()
        let (document, offset) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_005)
        pane.layOut()
        pane.layoutManager.ensureLayout(for: pane.layoutManager.documentRange)
        pane.layOut()
        let view = try #require(pane.view(of: attachment), "the provider's view was loaded")
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        _ = pane.window.contentView?.hitTest(center)
        _ = GatePane.accessibilityElements(under: pane.textView, depth: 6)
        #expect(pane.textView.textLayoutManager != nil)
        #expect(!pane.switchedToTextKit1, "the text view announced a switch to TextKit 1")
        #expect(pane.textView.textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) is GateAttachment)
    }

    // MARK: 2. As tall as its view

    /// The attachment's paragraph is as tall as the SwiftUI view, measured
    /// at the line's width, at two widths; the hosted view is given that
    /// size and the line's width.
    @Test func theBlockIsAsTallAsItsViewAtThatWidth() throws {
        let attachment = GateAttachment()
        let (document, offset) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_005)
        pane.layOut()
        var heights: [CGFloat] = []
        for width in [410.0, 760.0] as [CGFloat] {
            pane.resize(width: width)
            let lineWidth = try #require(pane.textView.textContainer?.size.width)
            let expected = GateBlockView.size(at: lineWidth).height
            heights.append(expected)
            let fragment = try #require(pane.fragment(at: offset))
            #expect(fragment.textLineFragments.count == 1)
            #expect(abs(fragment.layoutFragmentFrame.height - expected) < 0.5,
                    "at \(width): fragment \(fragment.layoutFragmentFrame.height), view \(expected)")
            let view = try #require(pane.view(of: attachment))
            #expect(abs(view.frame.height - expected) < 0.5, "at \(width): view frame \(view.frame)")
            #expect(abs(view.frame.width - lineWidth) < 0.5, "at \(width): view frame \(view.frame), line \(lineWidth)")
            // Its top is the fragment's: nothing of the paragraph above or
            // below it overlaps the block.
            let inText = view.convert(view.bounds, to: pane.textView)
            let origin = pane.textView.textContainerOrigin
            #expect(abs(inText.minY - (fragment.layoutFragmentFrame.minY + origin.y)) < 0.5,
                    "at \(width): view \(inText), fragment \(fragment.layoutFragmentFrame)")
        }
        // The view's height does depend on the width: the gate measured
        // something.
        #expect(heights[0] > heights[1])
        #expect(!pane.switchedToTextKit1)
    }

    // MARK: 3. Places after it

    /// The rows after the block begin where the document says, and the pane
    /// puts a later row's heading where it puts it without the block: 6pt
    /// under the top edge, after the viewport is laid out again, both on a
    /// jump into text laid out nowhere above (where TextKit's estimates
    /// stand in for it) and once the whole text is laid out, as the pane's
    /// layout ahead lays it out. Laid out, the pane scrolls further by
    /// exactly the block's paragraph.
    @Test func placesAfterTheBlockAreUnchanged() throws {
        let plain = chapter()
        let attachment = GateAttachment()
        let (document, offset) = try withBlock(plain, attachment)
        // The text at every row is the same paragraph as without the block.
        for (index, location) in document.anchorLocations.enumerated() {
            let withString = document.text.string as NSString
            let plainString = plain.text.string as NSString
            #expect(withString.substring(with: withString.paragraphRange(for: NSRange(location: location, length: 0)))
                == plainString.substring(with: plainString.paragraphRange(for: NSRange(location: plain.anchorLocations[index], length: 0))))
        }
        var settled: [CGFloat] = []
        var blockHeight: CGFloat = 0
        for shown in [plain, document] {
            let pane = try GatePane(width: 410)
            defer { pane.close() }
            pane.show(shown)
            let target = try #require(shown.target(for: 45_008_014))
            let location = try #require(shown.location(of: target))
            // A jump, nothing above laid out.
            pane.follow(45_008_014)
            pane.layOut()
            pane.layOut()
            let jumped = try #require(pane.firstLineTop(at: location)) - pane.scrollView.contentView.bounds.minY
            #expect(abs(jumped - 6) < 0.5, "on a jump, the heading's line is \(jumped) under the top edge")
            // Everything laid out, and the jump made again.
            pane.layoutManager.ensureLayout(for: pane.layoutManager.documentRange)
            pane.follow(45_008_001)
            pane.follow(45_008_014)
            pane.layOut()
            pane.layOut()
            let top = pane.scrollView.contentView.bounds.minY
            let laidOut = try #require(pane.firstLineTop(at: location)) - top
            #expect(abs(laidOut - 6) < 0.5, "laid out, the heading's line is \(laidOut) under the top edge")
            settled.append(top)
            if shown.text.length != plain.text.length {
                blockHeight = try #require(pane.fragment(at: offset)).layoutFragmentFrame.height
            }
            #expect(!pane.switchedToTextKit1)
        }
        #expect(blockHeight > 0)
        #expect(abs((settled[1] - settled[0]) - blockHeight) < 0.5,
                "scrolled \(settled[1] - settled[0]) further for a block \(blockHeight) tall")
    }

    // MARK: 4. Hit testing

    /// A click inside the block reaches its SwiftUI view; one on the text
    /// above it and below it reaches the text view.
    @Test func clicksInsideTheBlockReachItsView() throws {
        let attachment = GateAttachment()
        let (document, _) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_005)
        pane.layOut()
        let view = try #require(pane.view(of: attachment))
        let content = try #require(pane.window.contentView)
        let frame = view.convert(view.bounds, to: nil)
        try #require(content.bounds.contains(NSPoint(x: frame.midX, y: frame.midY)), "the block is in view: \(frame)")
        for y in [frame.maxY - 10, frame.midY, frame.minY + 10] {
            let hit = content.hitTest(NSPoint(x: frame.midX, y: y))
            #expect(hit.map { $0 === view || $0.isDescendant(of: view) } == true,
                    "inside at \(y): \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
        }
        // The lead paragraph above, and the text below.
        for y in [frame.maxY + 12, frame.minY - 30] where content.bounds.contains(NSPoint(x: 100, y: y)) {
            let hit = content.hitTest(NSPoint(x: 100, y: y))
            #expect(hit is CommentaryTextView, "text at \(y): \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
        }
        #expect(!pane.switchedToTextKit1)
    }

    // MARK: 5. Wheel over a hosted scroll view

    /// A vertical wheel over the block's horizontal `ScrollView` is not the
    /// block's to keep: 29 of ESVSB's tables are wider than the pane, and a
    /// table a person scrolls past must not stop the pane.
    ///
    /// Not provable here with an event. A wheel event made in a test has no
    /// window (`NSEvent(cgEvent:)` gives none, with or without the window
    /// number fields set), and the pane's scroll view does not scroll for
    /// one even when sent it directly, in a window shown or not; nor did the
    /// hosted scroll view pass one on. So this checks what decides where a
    /// real one goes: under the pointer is the block's own scroll view,
    /// which AppKit makes of SwiftUI's; it has no vertical room, so a
    /// vertical wheel is not its to use and goes up its responder chain;
    /// and that chain reaches `CommentaryScrollView`. A real wheel over a
    /// wide table is the in-app probe's to check.
    @Test func aWheelOverAHostedScrollViewGoesToThePane() throws {
        let attachment = GateAttachment()
        let (document, _) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_005)
        pane.layOut()
        let view = try #require(pane.view(of: attachment))
        let content = try #require(pane.window.contentView)
        // The cells' row, at the block's foot.
        let row = view.convert(NSPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.maxY - 26 : 26), to: nil)
        let hit = try #require(content.hitTest(row))
        #expect(hit.isDescendant(of: view), "the pointer is over the block: \(type(of: hit))")
        let inner = try #require(hit.enclosingScrollView, "under the pointer is a scroll view: \(type(of: hit))")
        #expect(inner !== pane.scrollView && inner.isDescendant(of: view),
                "the block's own scroll view: \(type(of: inner))")
        // Room to scroll sideways, none up or down.
        let documentFrame = try #require(inner.documentView?.frame)
        #expect(documentFrame.width > inner.contentView.bounds.width, "it scrolls sideways: \(documentFrame) in \(inner.contentView.bounds)")
        #expect(documentFrame.height <= inner.contentView.bounds.height + 0.5,
                "it has no vertical room: \(documentFrame) in \(inner.contentView.bounds)")
        // Up the chain from what is under the pointer, the pane's scroll view.
        let chain = sequence(first: hit as NSResponder, next: { $0.nextResponder })
        #expect(chain.contains { $0 === pane.scrollView },
                "the responder chain: \(chain.prefix(14).map { String(describing: type(of: $0)) })")
        #expect(!pane.switchedToTextKit1)
    }

    // MARK: 6. Accessibility

    /// VoiceOver reaches the block's SwiftUI content from the text view.
    ///
    /// It does not, today. The hosted view's accessibility parent is the
    /// text view, but the text view lists no children, its accessibility
    /// text for the attachment character carries no attachment element
    /// (only alignment and font), and its accessibility hit test over the
    /// block answers the text view itself: an assistive app walking down
    /// from the text view never meets the block. Kept as a known issue, so
    /// this fails once the pane exposes its blocks (the text view's
    /// `accessibilityChildren` giving the attachment views, or their text by
    /// `accessibilityString(for:)`) and the wrapper must go.
    @Test func theBlockIsReachedByAccessibility() throws {
        let attachment = GateAttachment()
        let (document, offset) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_005)
        pane.layOut()
        let view = try #require(pane.view(of: attachment))
        // Upward the block is the text view's.
        #expect((view.accessibilityParent() as AnyObject?) === pane.textView)
        withKnownIssue("the text view does not expose its attachment views to accessibility") {
            let elements = GatePane.accessibilityElements(under: pane.textView, depth: 8)
            let listed = elements.contains { element in
                if let element = element as? NSView, element === view || element.isDescendant(of: view) { return true }
                return GatePane.accessibilityText(of: element).contains(GateBlockView.marker)
            }
            let text = pane.textView.accessibilityAttributedString(for: NSRange(location: offset, length: 1))
            let attached = text.map { $0.length > 0 && $0.attribute(.accessibilityAttachment, at: 0, effectiveRange: nil) != nil } ?? false
            #expect(listed || attached,
                    "\(elements.count) elements under the text view, and its text for the block holds no attachment")
        }
        #expect(!pane.switchedToTextKit1)
    }

    // MARK: 7. Flicks after a jump

    /// After a jump to a row below a block taller than the pane, with the
    /// text above it not yet laid out, scrolling back up moves the pane by
    /// what each step asks, through the block and above it: the text at the
    /// top edge comes down by that much, and does not jolt as TextKit
    /// replaces estimated heights.
    ///
    /// A real flick is a stream of wheel events with momentum, which only a
    /// person or the window server makes, and a wheel event made here does
    /// not scroll the pane (see check 5). So each step is what one wheel
    /// event of a flick does: `CommentaryScrollView.scrollWheel` tells the
    /// pane a person is scrolling it (begin, then continues), and the clip
    /// view moves 60pt up; then a frame (`GatePane.layOut`).
    @Test func flicksBackUpAfterAJumpMoveAsAsked() throws {
        let attachment = GateAttachment(minimumHeight: 2_400)
        let (document, offset) = try withBlock(chapter(), attachment)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(45_008_014)
        pane.layOut()
        let blockFragment = try #require(pane.fragment(at: offset))
        let blockHeight = blockFragment.layoutFragmentFrame.height
        #expect(blockHeight >= 2_400)
        var jolts: [String] = []
        var steps = 0
        var moved: CGFloat = 0
        let clip = pane.scrollView.contentView
        // Up through the block and two panes' height of the text above it.
        let distance = blockHeight + 2 * clip.bounds.height
        while moved < distance, clip.bounds.minY > 0 {
            let beforeTop = clip.bounds.minY
            guard let marker = pane.textAtTop() else { break }
            let delta = min(60, beforeTop)
            if steps == 0 { pane.scrollView.userScrollDidBegin?() } else { pane.scrollView.userScrollContinues?() }
            clip.scroll(to: NSPoint(x: 0, y: beforeTop - delta))
            pane.scrollView.reflectScrolledClipView(clip)
            pane.layOut()
            steps += 1
            moved += delta
            // The text that was at the top should be `delta` lower.
            guard let after = pane.screenY(ofLineAt: marker.location) else {
                jolts.append("step \(steps): the top text is gone")
                continue
            }
            let shift = after - marker.screenY
            if abs(shift - delta) > 0.5 {
                jolts.append("step \(steps): text moved \(shift) for \(delta) asked (top \(beforeTop) → \(clip.bounds.minY))")
            }
        }
        #expect(steps > 40, "\(steps) steps")
        #expect(jolts.isEmpty, "\(jolts.count) of \(steps) steps jolted: \(jolts.prefix(8))")
        #expect(!pane.switchedToTextKit1)
    }
}

// MARK: - The block

/// A fixed SwiftUI block: a wrapping title, a row of cells wider than any
/// pane in a horizontal `ScrollView`, and room to make it as tall as asked.
struct GateBlockView: View {
    static let marker = "Gate block"
    let minimumHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Self.marker): the kings of Judah and of Israel, reign by reign, set out as a table wider than the pane it is drawn in.")
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(0..<14, id: \.self) { column in
                        Text("Column \(column + 1)")
                            .frame(width: 110, height: 44)
                            .border(Color.gray)
                    }
                }
            }
            .frame(height: 52)
        }
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
    }

    /// Its size at `width`, as SwiftUI lays it out.
    @MainActor
    static func size(at width: CGFloat, minimumHeight: CGFloat = 0) -> CGSize {
        let controller = NSHostingController(rootView: GateBlockView(minimumHeight: minimumHeight))
        let fitted = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fitted.height.rounded(.up))
    }
}

/// The block as a text attachment: as wide as the line, as tall as its view
/// at that width, measured once a width. Its bottom is set at the font's
/// descender, so its line is the view's height and no taller.
///
/// It names its provider itself. Registered for a file type
/// (`registerViewProviderClass(_:forFileType:)`), it got none: an attachment
/// made with no contents keeps no file type (`fileType` reads nil), and one
/// given contents of that type still answered `viewProvider(for:)` with nil.
final class GateAttachment: NSTextAttachment {
    let minimumHeight: CGFloat
    private var sizes: [CGFloat: CGSize] = [:]
    /// The view the provider last loaded.
    weak var hostedView: NSView?

    init(minimumHeight: CGFloat = 0) {
        self.minimumHeight = minimumHeight
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    override func viewProvider(
        for parentView: NSView?, location: NSTextLocation, textContainer: NSTextContainer?
    ) -> NSTextAttachmentViewProvider? {
        GateAttachmentViewProvider(
            textAttachment: self, parentView: parentView,
            textLayoutManager: textContainer?.textLayoutManager, location: location
        )
    }

    required init?(coder: NSCoder) { fatalError("not coded") }

    func size(at width: CGFloat) -> CGSize {
        if let size = sizes[width] { return size }
        let minimumHeight = minimumHeight
        let size = MainActor.assumeIsolated { GateBlockView.size(at: width, minimumHeight: minimumHeight) }
        sizes[width] = size
        return size
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let size = size(at: proposedLineFragment.width)
        let descender = (attributes[.font] as? NSFont)?.descender ?? 0
        return CGRect(x: 0, y: descender, width: size.width, height: size.height)
    }
}

final class GateAttachmentViewProvider: NSTextAttachmentViewProvider {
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
        guard let attachment = textAttachment as? GateAttachment else { return }
        let minimumHeight = attachment.minimumHeight
        let hosting = MainActor.assumeIsolated { NSHostingView(rootView: GateBlockView(minimumHeight: minimumHeight)) }
        view = hosting
        attachment.hostedView = hosting
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        guard let attachment = textAttachment else { return .zero }
        return attachment.attachmentBounds(
            for: attributes, location: location, textContainer: textContainer,
            proposedLineFragment: proposedLineFragment, position: position
        )
    }
}

// MARK: - The pane

/// The commentary pane in a window never put on screen, watched for a
/// switch to TextKit 1.
@MainActor
final class GatePane {
    let window: NSWindow
    let coordinator = CommentaryTextPane.Coordinator()
    let scrollView: CommentaryScrollView
    let textView: CommentaryTextView
    let layoutManager: NSTextLayoutManager
    private(set) var switchedToTextKit1 = false
    private var observer: NSObjectProtocol?

    init(width: CGFloat, height: CGFloat = 640) throws {
        window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        scrollView = CommentaryScrollView(frame: content.bounds)
        content.addSubview(scrollView)
        coordinator.attach(to: scrollView)
        textView = try #require(scrollView.documentView as? CommentaryTextView)
        layoutManager = try #require(textView.textLayoutManager)
        observer = NotificationCenter.default.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification, object: textView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.switchedToTextKit1 = true }
        }
        layOut()
    }

    func show(_ document: CommentaryDocument) {
        coordinator.show(document)
        layOut()
    }

    /// Jumps to `reference` as the reader's selection does.
    func follow(_ reference: Int) {
        coordinator.follow(nil)
        coordinator.follow(reference)
    }

    /// What a frame runs: the views laid out, then the viewport, the window
    /// drawn, and a moment of the run loop, in which TextKit makes an
    /// attachment's view provider; the viewport laid out again then puts its
    /// view in. Without the run loop no provider is ever made. The moment
    /// also runs a slice or two of the pane's own layout ahead, as the gaps
    /// between a real pane's frames do.
    func layOut() {
        scrollView.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        layoutManager.textViewportLayoutController.layoutViewport()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        window.contentView?.layoutSubtreeIfNeeded()
        layoutManager.textViewportLayoutController.layoutViewport()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The attachment's view once it is in the window, a frame or more
    /// after its paragraph comes into view.
    func view(of attachment: GateAttachment) -> NSView? {
        for _ in 0..<20 {
            if let view = attachment.hostedView, view.window === window { return view }
            layOut()
        }
        return nil
    }

    func resize(width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: window.contentView?.bounds.height ?? 640))
        scrollView.frame = window.contentView?.bounds ?? .zero
        layOut()
        layOut()
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        coordinator.detach()
        window.close()
    }

    func fragment(at offset: Int) -> NSTextLayoutFragment? {
        guard let location = layoutManager.location(layoutManager.documentRange.location, offsetBy: offset) else { return nil }
        layoutManager.ensureLayout(for: NSTextRange(location: location))
        return layoutManager.textLayoutFragment(for: location)
    }

    /// The top of the line holding `offset`, as the pane places a heading
    /// (`place(_:)`, by the first line's baseline), in the text view.
    func firstLineTop(at offset: Int) -> CGFloat? {
        guard let fragment = fragment(at: offset), let line = fragment.textLineFragments.first,
              let storage = textView.textStorage else { return nil }
        let font = storage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
        let baseline = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
        return baseline - (font?.ascender.rounded() ?? 0) + textView.textContainerOrigin.y
    }

    /// The line at the top edge: where it begins, and how far below the
    /// top edge its top is.
    func textAtTop() -> (location: Int, screenY: CGFloat)? {
        let top = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y
        guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(top, 0))) else { return nil }
        let frame = fragment.layoutFragmentFrame
        let line = fragment.textLineFragments.last { frame.minY + $0.typographicBounds.minY <= top }
            ?? fragment.textLineFragments.first
        let start = layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let location = start + (line?.characterRange.location ?? 0)
        guard let y = screenY(ofLineAt: location) else { return nil }
        return (location, y)
    }

    /// The top of the line holding `location`, against the pane's top edge.
    func screenY(ofLineAt location: Int) -> CGFloat? {
        guard let textLocation = layoutManager.location(layoutManager.documentRange.location, offsetBy: location),
              let fragment = layoutManager.textLayoutFragment(for: textLocation) else { return nil }
        let start = layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let frame = fragment.layoutFragmentFrame
        let line = fragment.textLineFragments.last { $0.characterRange.location <= location - start }
            ?? fragment.textLineFragments.first
        let lineTop = frame.minY + (line?.typographicBounds.minY ?? 0)
        return lineTop + textView.textContainerOrigin.y - scrollView.contentView.bounds.minY
    }

    /// An element's children, read as an assistive app reads them.
    static func children(of element: Any) -> [Any]? {
        if let view = element as? NSView { return view.accessibilityChildren() }
        if let element = element as? NSAccessibilityElement { return element.accessibilityChildren() }
        return (element as? NSObject)?.accessibilityAttributeValue(.children) as? [Any]
    }

    /// What an element reads: its title, description and value.
    static func accessibilityText(of element: Any) -> String {
        guard let object = element as? NSObject else { return "" }
        let attributes: [NSAccessibility.Attribute] = [.title, .description, .value]
        let texts: [String] = attributes.compactMap { object.accessibilityAttributeValue($0) as? String }
        return texts.joined(separator: " ")
    }

    /// Every accessibility element under `element`, to `depth`.
    static func accessibilityElements(under element: Any, depth: Int) -> [Any] {
        guard depth > 0, let children = Self.children(of: element) else { return [] }
        return children.flatMap { [$0] + accessibilityElements(under: $0, depth: depth - 1) }
    }
}
