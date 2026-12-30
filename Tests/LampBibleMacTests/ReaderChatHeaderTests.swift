import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The reader's own chat pane, off screen, over a temporary library. In the
/// chat list's suite, whose tests run one at a time: both say that the
/// provider is connected.
extension LampChatListTests {
    /// A chat something was said in had a header row of its own, under the
    /// pane's two, holding only New Chat, which cleared the conversation.
    @Test func aChatSaidInHasNoHeaderRowOfItsOwn() async throws {
        let temporary = TemporaryDefaults("lamp.chat-header.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        NativeAgentChatView.connectionForTesting = .connected
        AgentModuleAccessPreferences.helperForTesting = URL(fileURLWithPath: "/usr/bin/true")
        defer {
            NativeAgentChatView.connectionForTesting = nil
            AgentModuleAccessPreferences.helperForTesting = nil
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let chat = UUID()
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: chat)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try AgentChatTranscriptStore.save(
            ChatPaneHost.conversation(turns: 1), providerID: AIProviderCLI.codex.rawValue, in: workspace)

        for dark in [false, true] {
            var moved: [UUID?] = []
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: ReaderChatSidebarView(
                chatID: chat, isHidden: false, resume: { moved.append($0) }, backTo: .tool(.notes), close: {},
                reader: ReaderWorkspace()
            )
            .environmentObject(model)
            .defaultAppStorage(temporary.defaults)
            .environment(\.accessibilityEnabled, true))
            window.contentView = host
            window.setContentSize(NSSize(width: 480, height: 640))
            window.showOffScreen()

            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            func pass() async {
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            /// The transcript, once its reply is drawn.
            func list() -> LampChatScrollView? {
                let views = all(host)
                guard views.contains(where: { ($0 as? ProseTextView)?.string.contains("Reply 0") == true }) else { return nil }
                return views.lazy.compactMap { $0 as? LampChatScrollView }.first
            }
            // The transcript is read on another thread, so there is no
            // number of passes it comes within: the time limit is the bound.
            while list() == nil { await pass() }
            for _ in 0..<5 { await pass() }

            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            if let folder = ProcessInfo.processInfo.environment["LAMP_CHAT_HEADER_CAPTURE"] {
                try #require(rep.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: folder, isDirectory: true)
                        .appendingPathComponent("chat-header-\(dark ? "dark" : "light").png"))
            }

            let shown = try #require(list())
            let frame = shown.convert(shown.bounds, to: host)
            let above = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
            // The pane's header, the way back and their rules; a row of
            // controls is 30 points more.
            #expect(above > LampMetrics.paneHeaderHeight && above < LampMetrics.paneHeaderHeight + 45, "\(above)")

            // One New Chat, which goes to another chat and leaves this one
            // as it was.
            let buttons = SpokenElement.all(in: host).filter { $0.name == "New Chat" }
            #expect(buttons.count == 1)
            try #require(buttons.first).press()
            for _ in 0..<5 { await pass() }
            #expect(moved == [nil])
            #expect(AgentChatTranscriptStore.load(providerID: AIProviderCLI.codex.rawValue, in: workspace).messages.count == 2)
        }
    }
}
