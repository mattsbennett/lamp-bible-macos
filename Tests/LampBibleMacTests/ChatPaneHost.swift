import AppKit
import Combine
import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A chat's real pane in a window off screen, over a conversation of its own
/// and a Codex the test speaks for.
@MainActor
final class ChatPaneHost {
    let root: URL
    let workspace: URL
    let model: NativeAgentChatModel
    let window: NSWindow
    /// Something the chat shows has changed.
    private let changes: AsyncStream<Void>
    private let watching: AnyCancellable
    /// What the fake Codex reads its lines from, held open at both ends so
    /// that neither waits for the other to open it.
    private var lines: FileHandle?

    init(
        _ transcript: AgentChatTranscript, height: CGFloat = 640, appearance: NSAppearance.Name = .aqua,
        prepare: @escaping (String) async throws -> NativeAgentChatView.PreparedPrompt = { ($0, nil) },
        fork: ((UUID) -> Void)? = nil,
        wrap: (NativeAgentChatView, URL) -> AnyView = { chat, _ in AnyView(chat.identityShownByHost()) }
    ) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-pane-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("AgentWorkspaces/Writing/\(root.lastPathComponent)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try AgentChatTranscriptStore.save(transcript, providerID: AIProviderCLI.codex.rawValue, in: workspace)
        // Named, as the app names it: a chat busy in a folder no one can name
        // counts as every writing's, for the suites running beside this one.
        WritingActivity.identify(workspace, as: root.lastPathComponent)
        NativeAgentChatView.connectionForTesting = .connected
        model = KeptAgentChats.model(provider: .codex, workspace: workspace, mode: .writing)
        model.isAIFeaturesOn = { true }
        var changed: AsyncStream<Void>.Continuation!
        changes = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { changed = $0 }
        watching = model.objectWillChange.sink { [changed] in changed!.yield() }
        window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: height),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let chat = NativeAgentChatView(provider: .codex, workspace: workspace, preparePrompt: prepare, forkFromTurn: fork)
        window.contentView = NSHostingView(rootView: wrap(chat, workspace)
            .frame(width: 420).frame(maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.setContentSize(NSSize(width: 420, height: height))
        window.showOffScreen()
    }

    func close() {
        try? lines?.close()
        window.close()
        KeptAgentChats.drop(model)
        NativeAgentChatView.connectionForTesting = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Waiting

    /// One turn of the run loop and one layout: what SwiftUI and AppKit put
    /// off to the end of the turn is done after it.
    func pass(_ count: Int = 1) async {
        for _ in 0..<count {
            await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    /// Waits for the chat to come to `happened`, looking each time it changes.
    /// The test's time limit is the bound.
    func wait(for what: String, _ happened: () -> Bool) async throws {
        var next = changes.makeAsyncIterator()
        while true {
            await pass()
            if happened() { return }
            guard await next.next() != nil else {
                Issue.record("Still waiting for \(what): \(state)")
                throw CancellationError()
            }
        }
    }

    /// Passes until what the chat already holds is drawn, which SwiftUI does
    /// in a few turns of the run loop: a count, and never a time.
    func drawn(_ what: String, _ isDrawn: () -> Bool) async throws {
        for _ in 0..<200 where !isDrawn() { await pass() }
        try #require(isDrawn(), "\(what) not drawn: \(state)")
    }

    /// The conversation loaded and drawn.
    func open() async throws {
        try await wait(for: "the conversation") { !model.messages.isEmpty }
        await pass(3)
    }

    // MARK: What it shows

    private func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    var views: [NSView] { all(window.contentView!) }
    var list: LampChatScrollView { views.lazy.compactMap { $0 as? LampChatScrollView }.first! }
    var prose: [ProseTextView] { all(list.documentView!).compactMap { $0 as? ProseTextView } }
    var offset: CGFloat { list.contentView.bounds.origin.y }
    /// The part of the list over the message field.
    var shownHeight: CGFloat { list.contentView.bounds.height - list.contentInsets.bottom }

    /// Where the reply holding `words` stands: 0 is the chat's top, and
    /// `shownHeight` the top of the message field.
    func reply(_ words: String) -> NSRect? {
        guard let view = prose.first(where: { $0.string.contains(words) }) else { return nil }
        return view.convert(view.bounds, to: list.contentView).offsetBy(dx: 0, dy: -offset)
    }

    /// How far below the window's top the reply holding `words` begins, which
    /// is what the reader sees.
    func topInWindow(_ words: String) -> CGFloat? {
        prose.first { $0.string.contains(words) }
            .map { window.contentView!.bounds.height - $0.convert($0.bounds, to: nil).maxY }
    }

    /// Where the last row of a kind stands, measured as `reply(_:)` is.
    func row(_ kind: (NativeAgentChatContent) -> Bool) -> NSRect? {
        list.rows.last { kind($0.cell.content) }.flatMap { list.places.layout.rows[$0.id] }?.offsetBy(dx: 0, dy: -offset)
    }

    enum Stand: String { case end, top, partWay, notDrawn }

    /// Where the view stands against the reply holding `words`.
    func stands(_ words: String) -> Stand {
        guard let frame = reply(words) else { return .notDrawn }
        if frame.maxY <= shownHeight + 1, frame.maxY >= shownHeight - 40 { return .end }
        return frame.minY >= -1 && frame.minY <= 40 ? .top : .partWay
    }

    var state: String {
        "view \(offset) of \(list.places.layout.height), showing \(shownHeight), \(list.follower.place), rows \(list.rows.count), drawn "
            + prose.map { "\($0.string.prefix(9)) \(reply(String($0.string.prefix(9))).map { "\(Int($0.minY)) to \(Int($0.maxY))" } ?? "")" }.joined(separator: ", ")
            + ", error \(model.errorMessage ?? "none")"
    }

    /// Scrolls as a reader does: a move that is not Lamp's.
    func readerMoves(to y: CGFloat) {
        list.contentView.scroll(to: NSPoint(x: 0, y: y))
        list.reflectScrolledClipView(list.contentView)
    }

    /// Waits for a scroll that AppKit carries on with by itself to be where
    /// `isThere` says, looking as the view moves.
    func scrolled(until isThere: () -> Bool) async {
        var moves = NotificationCenter.default.notifications(named: NSView.boundsDidChangeNotification, object: list.contentView)
            .map { _ in () }.makeAsyncIterator()
        while !isThere() { guard await moves.next() != nil else { return } }
        await pass(2)
    }

    // MARK: Sending

    /// Types a message into the field and presses Return.
    func send(_ text: String) async throws {
        let field = try #require(views.compactMap { $0 as? NSTextField }.last { !$0.isDescendant(of: list) })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        await pass()
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Codex's app-server, faked: it begins the turn, then says each line
    /// `says` gives it, when it does.
    func fakeCodex(usesATool: Bool = false) throws {
        let pipe = root.appendingPathComponent("lines")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let end = Darwin.open(pipe.path, O_RDWR)
        try #require(end >= 0)
        lines = FileHandle(fileDescriptor: end, closeOnDealloc: true)
        let tool = usesATool ? [
            #"echo '{"method":"item/started","params":{"item":{"type":"commandExecution","id":"c1","command":"ls"}}}'"#,
            #"echo '{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"c1","command":"ls","status":"completed"}}}'"#,
        ] : []
        let script = root.appendingPathComponent("codex")
        try ([
            "#!/bin/sh",
            #"[ "$1" = "app-server" ] || exit 0"#,
            #"read -r l; echo '{"id":1,"result":{}}'"#,
            "read -r l",
            #"read -r l; echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}'"#,
            #"read -r l; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
        ] + tool + [
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            "while IFS= read -r line; do printf '%s\\n' \"$line\"; [ \"${line#*turn/completed}\" = \"$line\" ] || break; done < '\(pipe.path)'",
            "while read -r l; do :; done; exit 0",
        ]).joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        model.executableForTesting = script.path
    }

    private func say(_ object: [String: Any]) throws {
        try #require(lines).write(contentsOf: JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) + Data("\n".utf8))
    }

    /// The next piece of the reply, waited for until the chat has taken it.
    func arrives(_ piece: String) async throws {
        let before = model.arrivingReply
        // A pipe holds 64 KB, and a line of it a piece.
        try say(["method": "item/agentMessage/delta", "params": ["itemId": "m1", "delta": piece]])
        try await wait(for: "a piece of the reply") { model.arrivingReply != before }
        func words(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
        let reply = words(model.arrivingReply)
        try await drawn("the reply's words") { prose.contains { words($0.string) == reply } }
    }

    /// The reply in full, and the turn's end: once the chat is still, or once
    /// a message that waited has begun the next turn.
    func finishes(_ reply: String, thenRuns: Bool = false) async throws {
        try say(["method": "item/completed", "params": ["item": ["type": "agentMessage", "id": "m1", "text": reply, "phase": "final_answer"]]])
        try say(["method": "turn/completed", "params": ["threadId": "t1", "turn": ["id": "u1", "status": "completed"]]])
        try await wait(for: "the turn's end") { model.messages.contains { $0.content == .reply(reply) } && model.isRunning == thenRuns }
        try await drawn("the finished reply") { list.rows.contains { $0.cell.content == .reply(reply) } }
        await pass(2)
    }

    // MARK: Conversations

    nonisolated static let sentence = "A long reply about the writing and the passages it quotes. "
    nonisolated static func paragraph(_ sentences: Int = 12) -> String { String(repeating: sentence, count: sentences) }
    /// About 3,000 points of it at this width.
    nonisolated static let longReply = ("Newest. " + Array(repeating: paragraph(), count: 11).joined(separator: "\n\n")).trimmingCharacters(in: .whitespaces)

    /// `turns` questions, each reply longer than the pane and beginning with
    /// its own number.
    static func conversation(turns: Int, reply: (Int) -> String = {
        "Reply \($0). \(paragraph())\n\n\(paragraph())\n\n- one\n- two\n\n\(paragraph())"
    }) -> AgentChatTranscript {
        var messages: [AgentChatTranscript.Message] = []
        var date = Date().addingTimeInterval(-100_000)
        for index in 0..<turns {
            messages.append(.init(role: .user, text: "Question \(index) about this section?", date: date))
            messages.append(.init(role: .assistant, text: reply(index), date: date.addingTimeInterval(1)))
            date += 2
        }
        return AgentChatTranscript(conversationID: UUID(), startedAt: date, messages: messages)
    }

    /// Every kind of row a transcript can hold.
    static func everyKind() -> AgentChatTranscript {
        typealias Event = AgentChatTranscript.Event
        var events: [Event] = []
        var date = Date(timeIntervalSince1970: 1_760_000_000)
        func add(_ turn: UUID, _ kind: String, id: UUID = UUID(), role: AgentChatTranscript.Role? = nil, name: String? = nil, text: String? = nil) {
            events.append(Event(id: id, turn: turn, date: date, kind: kind, role: role, name: name, text: text))
            date += 1
        }
        let one = UUID(), two = UUID(), three = UUID()
        add(one, ReaderChatWritingCopy.copiedEventKind)
        add(one, Event.said, id: one, role: .user, text: "A short question?")
        add(one, Event.fullAccess)
        add(one, LampWritingHandOffs.eventKind, name: "w2", text: "A note handed on from another writing.")
        add(one, Event.tool, name: "Command", text: "ls")
        add(one, Event.said, role: .assistant, text: "Reply 0. Two words.")
        add(one, Event.lampRestored, text: "Lamp put back the skills folder.")
        add(one, LampWritingOpens.eventKind, name: "w3", text: "It is about Ruth.")
        add(two, Event.said, id: two, role: .user, text: String(repeating: "A long question that wraps. ", count: 10))
        add(two, Event.said, role: .assistant, text: "Reply 1. \(paragraph(4))\n\n```swift\nlet lamp = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter it.")
        date += 7200
        add(three, Event.said, id: three, role: .user, text: "Later?")
        add(three, Event.said, role: .assistant, text: "Reply 2. \(paragraph(2))")
        return AgentChatTranscript(conversationID: UUID(), startedAt: date, messages: AgentChatTranscript.messages(from: events), events: events)
    }
}
