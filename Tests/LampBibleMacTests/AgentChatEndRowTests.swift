import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The chat's end is the last row's where the list's own height overshoots
/// it: a row just added is given a guessed height, and a view put at the end
/// of the guess stood over empty space past the waiting dots, inside the
/// list's height, so the pane showed nothing (owner, 2026-12-04).
@MainActor
struct AgentChatEndRowTests {
    /// A list laid out top down, as SwiftUI's is.
    final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    /// A 600-point chat over a list `height` tall, with the message field's
    /// 63-point inset, and a 35-point ending row whose bottom is at
    /// `rowBottom`; in a window never shown, which a view needs to count.
    private func chat(height: CGFloat, rowBottom: CGFloat?) -> (window: NSWindow, scroll: NSScrollView, row: NSView?) {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 63, right: 0)
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: height))
        scroll.documentView = document
        var row: NSView?
        if let rowBottom {
            let view = NSView(frame: NSRect(x: 18, y: rowBottom - 35, width: 60, height: 35))
            document.addSubview(view)
            row = view
        }
        window.contentView = scroll
        return (window, scroll, row)
    }

    private func scroll(_ scroll: NSScrollView, to y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 537 points show above the field, so the end puts the row's bottom,
    /// with its margin, at the 537th.
    @Test func theEndIsTheEndingRowsWhereTheListOvershootsIt() throws {
        let shown: CGFloat = 600 - 63
        // A guessed row of 600 points below a row ending at 935.
        let guessed = chat(height: 1535, rowBottom: 935)
        #expect(ChatScrollEndKeeper.end(of: guessed.scroll, endingRow: guessed.row)
            == 935 + ChatScrollEndKeeper.endingRowMargin - shown)
        // The list's end is the row's, give or take its padding: the list's.
        let measured = chat(height: 943, rowBottom: 935)
        #expect(ChatScrollEndKeeper.end(of: measured.scroll, endingRow: measured.row) == 943 - shown)
        // No ending row drawn: the list's.
        let none = chat(height: 1535, rowBottom: nil)
        #expect(ChatScrollEndKeeper.end(of: none.scroll, endingRow: nil) == 1535 - shown)
        // A short chat stands at the top.
        let short = chat(height: 1535, rowBottom: 100)
        #expect(ChatScrollEndKeeper.end(of: short.scroll, endingRow: short.row) == 0)
        // A row not yet laid out, at the top with no size, says nothing:
        // taken as the end, it put the view at the top.
        let unplaced = chat(height: 1535, rowBottom: nil)
        let fresh = NSView(frame: .zero)
        unplaced.scroll.documentView?.addSubview(fresh)
        #expect(ChatScrollEndKeeper.end(of: unplaced.scroll, endingRow: fresh) == 1535 - shown)
        // A row from another list says nothing of this one.
        #expect(ChatScrollEndKeeper.end(of: none.scroll, endingRow: guessed.row) == 1535 - shown)
    }

    /// Standing at the guess's end, the view goes back to the row; a reader
    /// scrolled up above it is left there.
    @Test func theKeeperPutsTheViewBackToTheEndingRow() throws {
        let shown: CGFloat = 600 - 63
        let guessed = chat(height: 1535, rowBottom: 935)
        let keeper = ChatScrollEndKeeper.keeper(for: guessed.scroll)
        keeper.addEndingRow(try #require(guessed.row))
        scroll(guessed.scroll, to: 1535 - shown)
        keeper.clamp()
        #expect(guessed.scroll.contentView.bounds.origin.y == 935 + ChatScrollEndKeeper.endingRowMargin - shown)
        scroll(guessed.scroll, to: 120)
        keeper.clamp()
        #expect(guessed.scroll.contentView.bounds.origin.y == 120)
        // Gone, the row is forgotten: the list's end holds again.
        keeper.rowGone(try #require(guessed.row))
        #expect(keeper.endingRow == nil)
    }

    /// Two drawn at once, a message being prepared below another's turn:
    /// the lower is the chat's last row, whichever came last.
    @Test func theLowestEndingRowIsTheChatsEnd() throws {
        let guessed = chat(height: 1535, rowBottom: 935)
        let lower = try #require(guessed.row)
        let upper = NSView(frame: NSRect(x: 18, y: 500, width: 60, height: 35))
        guessed.scroll.documentView?.addSubview(upper)
        let keeper = ChatScrollEndKeeper.keeper(for: guessed.scroll)
        keeper.addEndingRow(lower)
        keeper.addEndingRow(upper)
        #expect(keeper.endingRow === lower)
        keeper.rowGone(lower)
        #expect(keeper.endingRow === upper)
        // One standing past the list, not yet placed, is passed over rather
        // than hiding the one that is.
        let unplaced = NSView(frame: NSRect(x: 18, y: 1600, width: 60, height: 35))
        guessed.scroll.documentView?.addSubview(unplaced)
        keeper.addEndingRow(unplaced)
        #expect(keeper.endingRow === upper)
    }
}

/// Whether any display is awake; see `AgentChatSendStaysInViewTests`.
private func aDisplayIsAwake() -> Bool {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
    return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
}

/// The real pane, with a long conversation, sending a message: the waiting
/// dots are in view while the message is prepared. Before, the pane stood at
/// the end of the new rows' guessed height and showed nothing until the
/// reply began.
///
/// Run only where a display is awake. SwiftUI moves a scroll view on a
/// screen's display link, which a sleeping display stops: on a build machine
/// whose displays slept, the pane never left the top of the conversation it
/// opened on, and the test could only time out.
///
/// It catches the blank only where the guess overshoots: on a MacBook's
/// Retina display the old rule left the pane blank every time; on a 5K
/// display at 30 Hz it passed. The rule itself is checked on plain views
/// above, which need no display and fail with the old rule everywhere.
@MainActor
@Suite(.serialized, .enabled(if: aDisplayIsAwake(), "No display is awake to move the scroll view"))
struct AgentChatSendStaysInViewTests {
    private func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }

    private func chatScroll(in root: NSView) -> NSScrollView? {
        allViews(root).compactMap { $0 as? NSScrollView }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Whether the chat stands at its list's own end, insets counted.
    private func standsAtTheEnd(_ root: NSView) -> Bool {
        guard let scroll = chatScroll(in: root), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        var far = clip.bounds
        far.origin.y = document.frame.maxY
        return abs(clip.bounds.origin.y - clip.constrainBoundsRect(far).origin.y) < 1
    }

    /// Whether a view of the kind named is drawn within what the chat shows,
    /// above the message field: in part, or with `whole`, all of it.
    private func shows(_ kind: String, in root: NSView, whole: Bool = false) -> Bool {
        guard let scroll = chatScroll(in: root), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        var shown = clip.bounds
        shown.size.height -= scroll.contentInsets.bottom
        return allViews(document).contains {
            guard String(describing: type(of: $0)).contains(kind) else { return false }
            let frame = $0.convert($0.bounds, to: clip)
            return whole ? shown.contains(frame) : shown.intersects(frame)
        }
    }

    /// Where the chat stands and what it shows, for a wait that never ends.
    private func geometry(_ root: NSView) -> String {
        guard let scroll = chatScroll(in: root), let document = scroll.documentView else { return "no chat" }
        let clip = scroll.contentView
        let pins = allViews(document).filter { String(describing: type(of: $0)).contains("PinView") }
            .map { "\($0.convert($0.bounds, to: clip))" }
        let drawn = allViews(document).filter { $0 is NSTextView || String(describing: type(of: $0)).contains("PinView") }
            .map { "\(type(of: $0))@\(Int($0.convert($0.bounds, to: clip).minY))-\(Int($0.convert($0.bounds, to: clip).maxY))" }
        return "view \(clip.bounds), list \(document.frame.height), inset \(scroll.contentInsets.bottom), dots \(pins), drawn \(drawn)"
    }

    /// Waits until `condition` holds, however long the machine takes; the
    /// time limit is the bound, against a pane that never shows it, and
    /// what the pane showed then is said.
    private func waitUntil(
        _ window: NSWindow, _ stage: String, state: () -> String = { "" }, _ condition: () -> Bool
    ) async throws {
        while !condition() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                Issue.record("Still waiting for \(stage) (\(state())): \(geometry(window.contentView!))")
                throw error
            }
        }
    }

    /// Five minutes, as for the other hosted panes.
    @Test(.timeLimit(.minutes(5)))
    func theWaitingDotsAreInViewAsAMessageIsPrepared() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-end-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Ten turns, each reply longer than the pane: rows far above are
        // put away and given guessed heights.
        var messages: [AgentChatTranscript.Message] = []
        var date = Date().addingTimeInterval(-100_000)
        let paragraph = String(repeating: "A long reply about the writing and the passages it quotes. ", count: 12)
        for index in 0..<10 {
            messages.append(.init(role: .user, text: "Question \(index) about this section?", date: date))
            date += 1
            messages.append(.init(role: .assistant, text: "\(paragraph)\n\n\(paragraph)\n\n- one\n- two\n\n\(paragraph)", date: date))
            date += 1
        }
        let provider = AIProviderCLI.antigravity
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(conversationID: UUID(), startedAt: date, messages: messages),
            providerID: provider.rawValue, in: workspace
        )
        NativeAgentChatView.connectionForTesting = .connected
        defer { NativeAgentChatView.connectionForTesting = nil }
        let model = KeptAgentChats.model(provider: provider, workspace: workspace, mode: .writing)
        defer { KeptAgentChats.release(provider: provider, workspace: workspace) }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 640),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NativeAgentChatView(provider: provider, workspace: workspace)
            .identityShownByHost()
            .frame(width: 420, height: 640))
        window.showOffScreen()
        defer { window.close() }
        // At the conversation's end, the last reply's prose in view: the
        // first reply's is prose too, at the top.
        let state = { "messages \(model.messages.count), sending \(model.sendingPlaceholder.count), running \(model.isRunning)" }
        try await waitUntil(window, "the last reply", state: state) {
            model.messages.count == 20 && standsAtTheEnd(window.contentView!) && shows("TextView", in: window.contentView!)
        }
        let token = try #require(model.showSending("Tighten this paragraph"))
        defer { model.clearSending(token) }
        // The dots carry `ChatEndPin`, whose view is the whole bubble. Judged
        // once the view has stood still past SwiftyChat's scroll and the
        // pin's second look, not as a scroll passes over the dots.
        var last: CGFloat = -1
        var still = 0
        try await waitUntil(window, "the dots", state: state) {
            let y = chatScroll(in: window.contentView!)?.contentView.bounds.origin.y ?? -1
            still = y == last ? still + 1 : 0
            last = y
            return still >= 20 && shows("PinView", in: window.contentView!, whole: true)
        }
    }

    /// How thick each line across the top of `view` is, in points, down a
    /// column left of everything else drawn there.
    private func lines(in view: NSView, savedAs name: String) throws -> [CGFloat] {
        view.layoutSubtreeIfNeeded()
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let folder = AgentChatControlRenderTests.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
        let scale = CGFloat(picture.pixelsHigh) / view.bounds.height
        func gray(_ y: Int) -> CGFloat { picture.colorAt(x: Int(3 * scale), y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 0 }
        let ground = gray(Int(10 * scale))
        var lines: [CGFloat] = [], thickness = 0
        for y in Int(10 * scale)..<Int(100 * scale) {
            if abs(gray(y) - ground) > 0.01 {
                thickness += 1
            } else if thickness > 0 {
                lines.append(CGFloat(thickness) / scale)
                thickness = 0
            }
        }
        return lines
    }

    /// The host draws a line above the chat. The chat draws one of its own
    /// only under something it shows there itself.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theChatAddsNoLineToItsHosts(appearance: NSAppearance.Name) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-line-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        NativeAgentChatView.connectionForTesting = .connected
        defer { NativeAgentChatView.connectionForTesting = nil }
        let provider = AIProviderCLI.antigravity
        defer { KeptAgentChats.release(provider: provider, workspace: workspace) }
        for namedByHost in [true, false] {
            let chat = NativeAgentChatView(provider: provider, workspace: workspace)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 640),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
                Color.clear.frame(height: 36)
                Divider()
                if namedByHost {
                    // As a writing's assistant hosts it.
                    chat.identityShownByHost()
                        .newChatShownByHost(asked: .constant(false)) { _ in }
                        .fullAccessShownByHost(asked: .constant(false)) { _, _, _ in }
                        .noticesShownByHost { _ in }
                } else {
                    chat
                }
            }
            .frame(width: 420, height: 640)
            .background(Color(nsColor: .windowBackgroundColor)))
            window.showOffScreen()
            defer { window.close() }
            let lines = try lines(in: #require(window.contentView), savedAs: "chat-line-\(namedByHost)-\(appearance.rawValue)")
            #expect(lines == (namedByHost ? [1] : [1, 1]))
        }
    }
}
