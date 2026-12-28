import AppKit
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A window's content laid out taller than the window has its top out of reach.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct WindowHeightTests {
    /// Nor does a window open larger than a small screen, which centres it
    /// with its close button off the left edge.
    @Test func aWindowOpensNoLargerThanItsScreen() {
        let size = CGSize(width: 1_240, height: 820)
        #expect(LampWindowSize.opening(size, on: CGSize(width: 1_024, height: 743)) == CGSize(width: 1_024, height: 743))
        #expect(LampWindowSize.opening(size, on: CGSize(width: 1_147, height: 900)) == CGSize(width: 1_147, height: 820))
        #expect(LampWindowSize.opening(size, on: CGSize(width: 1_728, height: 1_080)) == size)
    }

    private static let words = "Started the writing \u{201C}The Hour is Coming - Resurrection and Judgment\u{201D}, asked for in another app."

    /// How tall the library's columns are laid out in a window 923 points
    /// tall, as the owner's was, with `detail` beside the sidebar.
    private func columnsHeight(_ detail: some View) async throws -> CGFloat {
        let size = NSSize(width: 1470, height: 923)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let view = NSHostingView(rootView: NavigationSplitView { Text("Sections") } detail: { detail })
        // The window can't grow past the screen.
        view.sizingOptions = []
        window.contentView = view
        window.showOffScreen()
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            await withCheckedContinuation { turned in onNextIdle { _ in turned.resume() } }
        }
        func splitView(_ view: NSView) -> NSSplitView? {
            (view as? NSSplitView) ?? view.subviews.lazy.compactMap { splitView($0) }.first
        }
        return try #require(splitView(view)).frame.height
    }

    private func pane(_ notice: some View) -> some View {
        Color.clear.safeAreaInset(edge: .top, spacing: 0) { notice }
    }

    /// The library these stand in, and what goes wrong in it.
    @Test func wordsFreeToWrapMakeTheColumnsTallerThanTheWindow() async throws {
        let free = Text(Self.words).fixedSize(horizontal: false, vertical: true)
        #expect(try await columnsHeight(pane(free)) > 923)
        #expect(try await columnsHeight(pane(free).asksItsWindowForTheSameHeight()) == 923)
        #expect(try await columnsHeight(pane(Text(Self.words).wrapsAtFullHeight())) == 923)
    }

    /// A page still runs beneath the title bar, by the same inset.
    @Test func theSameHeightKeepsTheTitleBarsInset() async throws {
        var insets: [CGFloat] = []
        for asks in [true, false] {
            var inset: CGFloat = -1
            let page = GeometryReader { proxy in
                let _ = (inset = proxy.safeAreaInsets.top)
                Color.clear
            }
            _ = try await asks ? columnsHeight(page) : columnsHeight(page.asksItsWindowForTheSameHeight())
            insets.append(inset)
        }
        #expect(insets[0] > 0 && insets[0] == insets[1])
    }

    @Test(arguments: ["started writing", "added plan", "gone elsewhere", "put back"])
    func aNoticeLeavesTheColumnsAsTallAsTheWindow(_ name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-window-height-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.windowHeight.")
        defer { temporary.remove() }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: root)
        let notice: AnyView
        switch name {
        case "started writing":
            model.startedWritingMessage = Self.words
            notice = AnyView(StartedWritingNotice())
        case "added plan":
            model.addedPlanMessage = Self.words
            notice = AnyView(AddedPlanNotice())
        case "gone elsewhere":
            notice = AnyView(WritingGoneElsewhereNotice(model: model, moduleID: LampPersonalModule.writing.id) {})
        default:
            model.writingsPutBack[LampExactID("a")] = (Self.words, UUID())
            notice = AnyView(WritingPutBackNotice(writingID: "a"))
        }
        #expect(try await columnsHeight(pane(notice).environmentObject(model)) == 923)
    }

    /// A title of any length leaves the page its room, and what follows it
    /// is there to be scrolled to.
    @Test func aLongNoticeScrolls() async {
        func shown(_ words: String) async -> (height: CGFloat, scrolls: NSScrollView?) {
            let view = NSHostingView(rootView: Text(words).wrapsAsANotice().frame(width: 400))
            view.frame.size = view.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: view.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            window.contentView = view
            window.showOffScreen()
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                await withCheckedContinuation { turned in onNextIdle { _ in turned.resume() } }
            }
            func scrollView(_ view: NSView) -> NSScrollView? {
                (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView($0) }.first
            }
            return (view.fittingSize.height, scrollView(view))
        }
        func full(_ words: String) -> CGFloat {
            NSHostingController(rootView: Text(words).fixedSize(horizontal: false, vertical: true))
                .sizeThatFits(in: NSSize(width: 400, height: 10_000)).height
        }
        let short = await shown(Self.words)
        #expect(short.height == full(Self.words) && short.scrolls == nil)
        let title = String(repeating: "A long title ", count: 200)
        let long = await shown(title)
        #expect(long.height == 120)
        #expect((long.scrolls?.documentView?.frame.height ?? 0) >= full(title) - 1)
    }

    @Test func theColumnsAskForTheSameHeightWhateverTheyHold() {
        func least(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view.asksItsWindowForTheSameHeight()).sizeThatFits(in: .zero).height
        }
        let free = Text(Self.words).fixedSize(horizontal: false, vertical: true)
        #expect(least(Color.clear) == 400)
        #expect(least(free) == 400)
    }

    /// Never cut: as tall as its words need at the width it has.
    @Test func wordsStillWrapInFull() {
        func height(_ view: some View, width: CGFloat) -> CGFloat {
            NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: width, height: 10_000)).height
        }
        for width in [120.0, 400, 1200] {
            let free = Text(Self.words).fixedSize(horizontal: false, vertical: true)
            #expect(height(Text(Self.words).wrapsAtFullHeight(), width: width) == height(free, width: width))
        }
        #expect(height(Text(Self.words).wrapsAtFullHeight(), width: 120) > 60)
    }

    /// Whatever a section shows, by the library window itself.
    @Test func theLibraryWindowsSectionsAskForTheSameHeight() throws {
        let root = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/LibraryRootView.swift"), encoding: .utf8)
        #expect(root.contains(".overlay(alignment: .top) { Divider() }\n        .asksItsWindowForTheSameHeight()\n    }"))
    }
}
