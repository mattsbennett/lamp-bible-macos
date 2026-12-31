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
    /// The window's part: a tab that goes to the chat it is told to.
    @MainActor private final class Tab: ObservableObject {
        @Published var chat: UUID
        var moves: [UUID?] = []
        init(_ chat: UUID) { self.chat = chat }
    }

    private struct ReaderPane: View {
        @ObservedObject var tab: Tab
        let reader: ReaderWorkspace
        var body: some View {
            ReaderChatSidebarView(
                chatID: tab.chat, isHidden: false, resume: { tab.moves.append($0); tab.chat = $0 ?? UUID() },
                backTo: .tool(.notes), close: {}, reader: reader
            )
        }
    }

    /// A chat something was said in had a header row of its own, under the
    /// pane's two, holding only New Chat, which cleared the conversation.
    /// New Chat is in the pane's header, keeps the conversation, and takes
    /// along what was typed, which then stays with that chat, whoever answers
    /// it, until it is deleted.
    @Test func aReadersNewChatIsInTheHeaderAndKeepsEverything() async throws {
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
        // A chat takes a message only beside an open chapter.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try await model.library.install(from: ModuleMediaFixture.translation(id: "ONE", in: root))
        await model.refreshNow()
        let reader = ReaderWorkspace()
        reader.start(model: model, at: ReaderLocation(
            translationID: "ONE", bookNumber: 43, chapterNumber: 1, verseReference: nil))
        while let read = reader.chapterRead {
            await read.value
            if reader.chapterRead == read { break }
        }

        let chat = UUID()
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: chat)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try AgentChatTranscriptStore.save(
            ChatPaneHost.conversation(turns: 1), providerID: AIProviderCLI.codex.rawValue, in: workspace)

        for dark in [false, true] {
            let tab = Tab(chat)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: ReaderPane(tab: tab, reader: reader)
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
            while list() == nil { try Task.checkCancellation(); await pass() }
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

            // One New Chat, which goes to another chat, with what was typed,
            // and leaves this one as it was.
            func field() -> NSTextField? { all(host).lazy.compactMap { $0 as? NSTextField }.last { $0.isEditable } }
            #expect(window.makeFirstResponder(try #require(field())))
            try #require(window.firstResponder as? NSTextView).insertText("And Romans 9?", replacementRange: NSRange(location: 0, length: 0))
            for _ in 0..<5 { await pass() }
            let buttons = SpokenElement.all(in: host).filter { $0.name == "New Chat" }
            #expect(buttons.count == 1)
            try #require(buttons.first).press()
            for _ in 0..<5 { await pass() }
            #expect(tab.moves == [nil])
            // The new chat, once it is drawn in this one's place.
            while list() != nil || field() == nil { try Task.checkCancellation(); await pass() }
            for _ in 0..<20 { await pass() }
            #expect(field()?.stringValue == "And Romans 9?")
            #expect(AgentChatTranscriptStore.load(providerID: AIProviderCLI.codex.rawValue, in: workspace).messages.count == 2)

            let next = tab.chat, folder = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: next)
            /// The words of the chat gone to, once its field is another's.
            func go(to chat: UUID, _ words: String) async throws {
                let last = field()
                tab.chat = chat
                while field() == nil || field() === last { try Task.checkCancellation(); await pass() }
                for _ in 0..<20 { await pass() }
                #expect(field()?.stringValue == words)
            }
            try await go(to: chat, "")
            try await go(to: next, "And Romans 9?")

            let last = field()
            var choices = AgentChatChoicesStore.load(in: folder)
            choices.set("claude", for: AgentChatChoices.providerKey)
            try AgentChatChoicesStore.save(choices, in: folder)
            AgentChatChoicesStore.announceChange(in: folder)
            while field() == nil || field() === last { try Task.checkCancellation(); await pass() }
            for _ in 0..<20 { await pass() }
            #expect(field()?.stringValue == "And Romans 9?")

            try await go(to: chat, "")
            OpenReaderChats.deleted.send([next])
            try await go(to: next, "")

            // A new chat that can't be made ready leaves the words where they
            // were typed, for no other chat to have; tried again, it has them.
            func newChatThatFails() async throws {
                while list() == nil { try Task.checkCancellation(); await pass() }
                for _ in 0..<5 { await pass() }
                AgentModuleAccessPreferences.helperForTesting = nil
                try #require(SpokenElement.all(in: host).first { $0.name == "New Chat" }).press()
                while field() != nil { try Task.checkCancellation(); await pass() }
                AgentModuleAccessPreferences.helperForTesting = URL(fileURLWithPath: "/usr/bin/true")
            }
            try await go(to: chat, "")
            #expect(window.makeFirstResponder(try #require(field())))
            try #require(window.firstResponder as? NSTextView).insertText("Or 10?", replacementRange: NSRange(location: 0, length: 0))
            for _ in 0..<5 { await pass() }
            try await newChatThatFails()
            try await go(to: next, "")
            try await go(to: chat, "Or 10?")
            try await newChatThatFails()
            let third = tab.chat
            try #require(SpokenElement.all(in: host).first { $0.name == "Try Again" }).press()
            while field() == nil { try Task.checkCancellation(); await pass() }
            for _ in 0..<20 { await pass() }
            #expect(tab.chat == third && field()?.stringValue == "Or 10?")
            try await go(to: chat, "")
        }
    }
}
