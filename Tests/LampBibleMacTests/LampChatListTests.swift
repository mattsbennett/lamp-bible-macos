import AppKit
import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The real pane, off screen, on any display or none: where the chat stands
/// after Send, as a reply arrives and as its turn ends, judged by the window,
/// which is what the reader sees. Only a wheel's scroll needs a display that
/// is awake, as AppKit eases it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .leavesNoChatRunning)
struct LampChatListTests {
    private typealias Pane = ChatPaneHost

    enum Reply: String, CaseIterable {
        case long, twoLines, longWithSteps, twoLinesWithSteps
        var text: String {
            isLong ? ChatPaneHost.longReply : "Newest. A short reply, which says that the paragraph is tightened."
        }
        var isLong: Bool { self == .long || self == .longWithSteps }
        var usesATool: Bool { self == .longWithSteps || self == .twoLinesWithSteps }
    }

    /// Sends a message and has the whole of `reply` arrive, its turn still
    /// open.
    private func arrive(_ reply: String, usesATool: Bool = false, pieces: Int = 6, in pane: Pane,
                        each: () -> Void = {}) async throws {
        try pane.fakeCodex(usesATool: usesATool)
        try await pane.send("Tighten this paragraph")
        try await more(reply, pieces: pieces, in: pane, each: each)
    }

    private func more(_ reply: String, pieces: Int = 6, in pane: Pane, each: () -> Void = {}) async throws {
        let characters = Array(reply), size = (characters.count + pieces - 1) / pieces
        for start in stride(from: 0, to: characters.count, by: size) {
            try await pane.arrives(String(characters[start..<min(characters.count, start + size)]))
            await pane.pass(2)
            each()
        }
    }

    private func near(_ left: CGFloat?, _ right: CGFloat?) -> Bool {
        guard let left, let right else { return false }
        return abs(left - right) <= 1
    }

    // MARK: What is typed

    @MainActor private final class Remakes: ObservableObject { @Published var count = 0 }

    private struct Remade: View {
        @ObservedObject var remakes: Remakes
        let chat: NativeAgentChatView
        var body: some View {
            chat.identityShownByHost().id(remakes.count)
        }
    }

    /// The message field's words and an unfinished edit of a waiting message
    /// are there when the pane is made again, as for another provider; the
    /// edit until Done, or until its message has gone.
    @Test func whatIsTypedOutlivesItsPane() async throws {
        let remakes = Remakes()
        let pane = try Pane(Pane.conversation(turns: 1), wrap: { chat, _ in AnyView(Remade(remakes: remakes, chat: chat)) })
        defer { pane.close() }
        try await pane.open()
        pane.model.holdQueue()
        let first = try #require(pane.model.enqueue("Then the second")), second = try #require(pane.model.enqueue("And the third"))
        func fields() -> [NSTextField] {
            pane.views.compactMap { $0 as? NSTextField }.filter { $0.isEditable && !$0.isDescendant(of: pane.list) }
        }
        func type(_ text: String, over words: String) throws {
            let field = try #require(fields().first { $0.stringValue == words })
            #expect(pane.window.makeFirstResponder(field))
            let editor = try #require(pane.window.firstResponder as? NSTextView)
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        /// What a click on the message does, which AppKit gives no window
        /// out of sight.
        func edit(_ message: UUID, _ words: String) async throws {
            pane.typed.edits[message] = words
            try await pane.drawn("its field") { fields().contains { $0.stringValue == words } }
        }
        try await edit(first, "Then the second")
        try type("Then the second verse", over: "Then the second")
        try type("Shorten it", over: "")
        await pane.pass(3)
        #expect(pane.typed.words == "Shorten it" && pane.typed.edits == [first: "Then the second verse"])

        let before = fields()
        remakes.count += 1
        try await pane.drawn("the pane made again") { fields().count == 2 && !fields().contains { before.contains($0) } }
        await pane.pass(3)
        #expect(Set(fields().map(\.stringValue)) == ["Shorten it", "Then the second verse"])
        #expect(pane.model.queued.map(\.text) == ["Then the second", "And the third"])

        try type("Then the second verse again", over: "Then the second verse")
        try #require(pane.window.firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await pane.drawn("the message as edited") { pane.model.queued.first?.text == "Then the second verse again" }
        #expect(pane.typed.edits.isEmpty)

        try await edit(second, "And the third")
        #expect(pane.typed.edits == [second: "And the third"])
        pane.model.clearConversation()
        try await pane.drawn("no messages waiting") { pane.typed.edits.isEmpty }
    }

    // MARK: Send

    /// The owner's first complaint: nothing in view after Send.
    @Test func theMessageAndItsDotsAreInViewOnceSent() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let pane = try Pane(Pane.conversation(turns: 10), prepare: { _ in
            for await _ in gate { break }
            throw CancellationError()
        })
        defer { pane.close() }
        try await pane.open()
        try await pane.send("Tighten this paragraph")
        await pane.pass(3)
        let dots = try #require(pane.row { $0 == .waiting }, "\(pane.state)")
        let question = try #require(pane.row { $0 == .person("Tighten this paragraph") })
        #expect(question.minY >= 0 && question.maxY < dots.minY && dots.minY - question.maxY < 40, "\(pane.state)")
        #expect(dots.maxY <= pane.shownHeight && dots.maxY > pane.shownHeight - 20, "\(pane.state)")
        open.finish()
        try await pane.wait(for: "the message to go back") { pane.model.sendingPlaceholder.isEmpty }
    }

    @Test func aSendBringsBackAReaderWhoHasScrolledAway() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let pane = try Pane(Pane.conversation(turns: 10), prepare: { _ in
            for await _ in gate { break }
            throw CancellationError()
        })
        defer { pane.close() }
        try await pane.open()
        pane.readerMoves(to: pane.offset - 1500)
        await pane.pass(2)
        #expect(pane.stands("Reply 9.") != .top)
        try await pane.send("Tighten this paragraph")
        await pane.pass(3)
        let dots = try #require(pane.row { $0 == .waiting }, "\(pane.state)")
        #expect(dots.minY > 0 && dots.maxY <= pane.shownHeight, "\(pane.state)")
        open.finish()
        try await pane.wait(for: "the message to go back") { pane.model.sendingPlaceholder.isEmpty }
    }

    /// A trackpad's scroll runs on after the fingers leave it, and Return is
    /// quicker.
    @Test func aSendWinsOverAScrollStillRunning() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let pane = try Pane(Pane.conversation(turns: 10), prepare: { _ in
            for await _ in gate { break }
            throw CancellationError()
        })
        defer { pane.close() }
        try await pane.open()
        pane.trackpad(NSScrollView.willStartLiveScrollNotification)
        pane.readerMoves(to: pane.offset - 600)
        await pane.pass()
        try await pane.send("Tighten this paragraph")
        func dotsAreInView() throws {
            let dots = try #require(pane.row { $0 == .waiting }, "\(pane.state)")
            #expect(dots.minY > 0 && dots.maxY <= pane.shownHeight, "\(pane.state)")
        }
        for _ in 0..<4 {
            pane.readerMoves(to: pane.offset - 40)
            await pane.pass()
            try dotsAreInView()
        }
        pane.trackpad(NSScrollView.didEndLiveScrollNotification)
        await pane.pass(2)
        try dotsAreInView()
        open.finish()
        try await pane.wait(for: "the message to go back") { pane.model.sendingPlaceholder.isEmpty }
    }

    /// Two windows on one chat: a message sent while the other's is still on
    /// its way isn't shown, and moves nothing.
    @Test func aMessageThatIsNotShownMovesNothing() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let pane = try Pane(Pane.conversation(turns: 10), prepare: { _ in
            for await _ in gate { break }
            throw CancellationError()
        })
        defer { pane.close() }
        try await pane.open()
        let other = try #require(pane.model.showSending("From another window"))
        await pane.pass(2)
        pane.readerMoves(to: pane.offset - 1500)
        await pane.pass(2)
        let was = pane.offset
        try await pane.send("Tighten this paragraph")
        await pane.pass(3)
        #expect(pane.offset == was, "\(pane.state)")
        pane.model.clearSending(other)
        await pane.pass(3)
        #expect(pane.offset == was, "\(pane.state)")
        open.finish()
        await pane.pass(3)
    }

    /// Another conversation is shown from its own end, with none of the last
    /// one's rows, its turn or the reader's place in it.
    @Test func anotherConversationOpensAtItsEnd() async throws {
        let actions = ChatMessageActions(), date = Date(timeIntervalSince1970: 1_760_000_000)
        func contents(_ count: Int) -> LampChatContents {
            LampChatContents(messages: (0..<count).map {
                NativeAgentChatMessage(id: UUID(), content: $0 % 2 == 0 ? .person("Question \($0)?") : .reply("Reply \($0). \(Pane.paragraph(4))"),
                                       isSender: $0 % 2 == 0, date: date)
            }, conversation: UUID())
        }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func list(_ contents: LampChatContents) -> LampChatList<some View> {
            LampChatList(contents: contents, cell: {
                ChatMessageCell(turn: $0.id, content: $0.content, text: $0.text, actions: actions)
            }) { Color.clear.frame(height: 40) }
        }
        let host = NSHostingView(rootView: list(contents(80)))
        window.contentView = host
        window.showOffScreen()
        func pass() async {
            for _ in 0..<5 {
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                host.layoutSubtreeIfNeeded()
            }
        }
        await pass()
        func scrollView(_ view: NSView) -> LampChatScrollView? {
            view as? LampChatScrollView ?? view.subviews.lazy.compactMap(scrollView).first
        }
        let scroll = try #require(scrollView(host)), opening = scroll.rows.count
        for _ in 0..<12 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 400))
            await pass()
        }
        #expect(scroll.rows.count > 2 * opening)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        host.rootView = list(contents(80))
        await pass()
        #expect(scroll.rows.count == opening)
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    // MARK: Opening

    @Test func aChatOpensAtItsLastRepliesFirstLineOrAtItsEnd() async throws {
        let long = try Pane(Pane.conversation(turns: 4))
        defer { long.close() }
        try await long.open()
        #expect(long.stands("Reply 3.") == .top, "\(long.state)")
        let short = try Pane(Pane.conversation(turns: 4) { $0 == 3 ? "Reply 3. Yes." : "Reply \($0). \(Pane.paragraph(30))" })
        defer { short.close() }
        try await short.open()
        #expect(short.stands("Reply 3.") == .end, "\(short.state)")
        // One shorter than the pane stands on the message field.
        let one = try Pane(Pane.conversation(turns: 1) { _ in "Reply 0. Yes." })
        defer { one.close() }
        try await one.open()
        #expect(one.stands("Reply 0.") == .end, "\(one.state)")
        #expect(one.reply("Reply 0.").map { $0.minY > 400 } == true, "\(one.state)")
        // By the view's own limits too, so a scroll there springs back to it.
        let clip = one.list.contentView
        for y in [one.offset, 0] {
            let asked = NSRect(origin: NSPoint(x: 0, y: y - one.offset + clip.bounds.minY), size: clip.bounds.size)
            #expect(near(clip.constrainBoundsRect(asked).minY, clip.bounds.minY), "\(y)")
        }
    }

    // MARK: A reply arriving, and its turn's end

    /// The owner's second complaint: standing part-way through a finished
    /// reply. A long one is shown from its first line, which stays where it
    /// is as the rest fills in and as the turn ends; a short one ends in view.
    @Test(.serialized, arguments: Reply.allCases)
    func aFinishedReplyIsNotLeftPartWay(_ reply: Reply) async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        // Once the reply is longer than the pane, where its first line is.
        var tops: [CGFloat] = []
        try await arrive(reply.text, usesATool: reply.usesATool, pieces: 12, in: pane) {
            let stands = pane.stands("Newest")
            #expect(stands == .top || stands == .end && tops.isEmpty, "\(pane.state)")
            if stands == .top, let top = pane.topInWindow("Newest") { tops.append(top) }
        }
        #expect(tops.isEmpty != reply.isLong)
        if let low = tops.min(), let high = tops.max() { #expect(high - low <= 1, "\(tops)") }
        let top = pane.topInWindow("Newest")
        try await pane.finishes(reply.text)
        #expect(pane.stands("Newest") == (reply.isLong ? .top : .end), "\(pane.state)")
        #expect(pane.list.rows.contains { if case .steps = $0.cell.content { true } else { false } } == reply.usesATool)
        if reply.isLong { #expect(near(pane.topInWindow("Newest"), top), "\(pane.state)") }
        await pane.pass(5)
        #expect(pane.stands("Newest") == (reply.isLong ? .top : .end), "\(pane.state)")
    }

    @Test func aReaderWhoGoesToTheEndOfALongReplyFollowsItToItsLastLine() async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        let half = Pane.longReply.count / 2
        try await arrive(String(Pane.longReply.prefix(half)), in: pane)
        #expect(pane.stands("Newest.") == .top)
        pane.readerMoves(to: pane.list.places.layout.end)
        await pane.pass(2)
        #expect(pane.stands("Newest.") == .end, "\(pane.state)")
        try await more(String(Pane.longReply.dropFirst(half)), in: pane) {
            #expect(pane.stands("Newest.") == .end, "\(pane.state)")
        }
        try await pane.finishes(Pane.longReply)
        #expect(pane.stands("Newest.") == .end, "\(pane.state)")
    }

    enum Place: String, CaseIterable { case earlierReply, inTheReply, earlierReplyWithSteps, inTheReplyWithSteps }

    /// What a reader has scrolled up to, in an earlier reply or part-way up
    /// the one arriving, stays exactly where it is.
    @Test(.serialized, arguments: Place.allCases)
    func aReaderWhoHasScrolledUpIsLeftThere(_ place: Place) async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        let half = Pane.longReply.count / 2, words = place.rawValue.hasPrefix("inTheReply") ? "Newest." : "Reply 9."
        try await arrive(String(Pane.longReply.prefix(half)), usesATool: place.rawValue.hasSuffix("Steps"), in: pane)
        let from = try #require(pane.reply(words), "\(pane.state)")
        pane.readerMoves(to: pane.offset + (words == "Newest." ? from.minY + 300 : from.maxY - 200))
        await pane.pass(2)
        let top = try #require(pane.topInWindow(words))
        #expect(pane.stands(words) == .partWay)
        try await more(String(Pane.longReply.dropFirst(half)), in: pane) {
            #expect(near(pane.topInWindow(words), top), "\(pane.state)")
        }
        try await pane.finishes(Pane.longReply)
        #expect(near(pane.topInWindow(words), top), "\(pane.state)")
        await pane.pass(5)
        #expect(near(pane.topInWindow(words), top), "\(pane.state)")
    }

    /// The row is the list's own: the conversation, its transcript and the
    /// phone know the finished reply by the id it is saved under.
    @Test func aFinishedReplyKeepsItsRowUnderTheIdItIsSavedWith() async throws {
        let pane = try Pane(Pane.conversation(turns: 2))
        defer { pane.close() }
        try await pane.open()
        try await arrive("Newest. A short reply.", pieces: 2, in: pane)
        let arriving = try #require(pane.model.messages.last), row = try #require(pane.list.rows.last)
        #expect(row.id == arriving.id)
        try await pane.finishes("Newest. A short reply.")
        let finished = try #require(pane.model.messages.last), shown = try #require(pane.list.rows.last)
        #expect(finished.id != arriving.id && finished.text == "Newest. A short reply.")
        #expect(shown.id == row.id && shown.cell.turn == finished.id)
        let saved = AgentChatTranscriptStore.load(providerID: AIProviderCLI.codex.rawValue, in: pane.workspace)
        #expect(saved.events?.last { $0.role == .assistant }?.id == finished.id)
    }

    @Test(.enabled(if: Pane.isADisplayAwake, "AppKit eases a wheel's scroll only while a display is awake"))
    func aWheelIsTheReaders() async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        try await arrive(Pane.longReply, in: pane)
        let from = pane.offset
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 100, wheel2: 0, wheel3: 0))
        pane.list.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        await pane.scrolled { pane.offset <= from - 100 }
        #expect(near(pane.offset, from - 100), "\(pane.state)")
        let top = pane.topInWindow("Newest.")
        try await pane.finishes(Pane.longReply)
        #expect(near(pane.topInWindow("Newest."), top), "\(pane.state)")
    }

    enum Nudge: CaseIterable { case notch, upArrow, pageUp, selection, voiceOver }

    /// Every move there is but a trackpad's, each reported by AppKit in its
    /// own way: a wheel's notch as a scroll that begins and ends, and a key,
    /// a selection dragged past the top or a row brought into view as none.
    @Test(.serialized, arguments: Nudge.allCases.filter { $0 != .notch || Pane.isADisplayAwake })
    func aReaderWhoMovesUpFromTheEndIsLeftThere(_ nudge: Nudge) async throws {
        let pane = try Pane(Pane.conversation(turns: 10) { "Reply \($0). \(Pane.paragraph(3))" })
        defer { pane.close() }
        try await pane.open()
        try await arrive("Newest. Yes.", pieces: 1, in: pane)
        #expect(pane.stands("Newest.") == .end)
        let from = pane.offset
        #expect(pane.window.makeFirstResponder(pane.prose.first { $0.string.contains("Reply 9.") }))
        switch nudge {
        case .notch:
            let notch = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
            var ends = NotificationCenter.default.notifications(named: NSScrollView.didEndLiveScrollNotification, object: pane.list)
                .map { _ in () }.makeAsyncIterator()
            pane.list.scrollWheel(with: try #require(NSEvent(cgEvent: notch)))
            await ends.next()
        case .upArrow: try pane.press(126, NSUpArrowFunctionKey)
        case .pageUp: try pane.press(116, NSPageUpFunctionKey)
        case .selection:
            let above = pane.list.convert(NSPoint(x: 100, y: pane.list.isFlipped ? -10 : pane.list.bounds.height + 10), to: nil)
            let drag = try #require(NSEvent.mouseEvent(
                with: .leftMouseDragged, location: above, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: pane.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            #expect(pane.prose.first { $0.string.contains("Reply 9.") }?.autoscroll(with: drag) == true)
        case .voiceOver:
            // What it asks of the view that holds the row it has come to.
            let row = try #require(pane.prose.first { $0.string.contains("Reply 5.") })
            row.scrollToVisible(row.bounds)
        }
        var last = CGFloat.nan
        for _ in 0..<400 where last != pane.offset || pane.offset == from {
            last = pane.offset
            await pane.pass(3)
        }
        #expect(pane.offset < from && (![.notch, .upArrow].contains(nudge) || pane.offset > from - 24), "\(from), \(pane.state)")
        let top = try #require(pane.topInWindow("Reply 9."))
        let rest = " " + Pane.paragraph(6).trimmingCharacters(in: .whitespaces)
        try await more(rest, in: pane) {
            #expect(near(pane.topInWindow("Reply 9."), top), "\(pane.state)")
        }
        try await pane.finishes("Newest. Yes." + rest)
        #expect(near(pane.topInWindow("Reply 9."), top), "\(pane.state)")
    }

    /// The strip of waiting messages takes room above the chat, and the first
    /// line goes with the chat's top. Sent when the reply ends, the message
    /// leaves a reader who has scrolled away where they are.
    @Test func aMessageThatWaitedLeavesAReaderWhoHasScrolledAway() async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        try await arrive(Pane.longReply, in: pane)
        let first = pane.reply("Newest."), inWindow = try #require(pane.topInWindow("Newest."))
        #expect(pane.model.enqueue("And the next one") != nil)
        await pane.pass(3)
        #expect(near(pane.reply("Newest.")?.minY, first?.minY), "\(pane.state)")
        #expect(try #require(pane.topInWindow("Newest.")) > inWindow + 20)
        pane.readerMoves(to: pane.offset + 600)
        await pane.pass(2)
        let row = pane.list.follower.place
        try await pane.finishes(Pane.longReply, thenRuns: true)
        await pane.pass(3)
        #expect(pane.list.rows.last?.cell.content == .waiting)
        guard case .held(let was, _) = row, case .held(let now, _) = pane.list.follower.place else {
            Issue.record("\(pane.state)")
            return
        }
        #expect(was == now)
        #expect(pane.stands("Newest.") == .partWay, "\(pane.state)")
    }

    /// Nor does it move one who hasn't scrolled, but reads a long reply from
    /// its first line.
    @Test func aMessageThatWaitedLeavesAReaderAtTheFirstLineOfALongReply() async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        try await arrive(Pane.longReply, usesATool: true, in: pane)
        #expect(pane.model.enqueue("And the next one") != nil)
        await pane.pass(3)
        #expect(pane.stands("Newest.") == .top)
        let top = try #require(pane.topInWindow("Newest."))
        try await pane.finishes(Pane.longReply, thenRuns: true)
        await pane.pass(3)
        #expect(pane.list.rows.last?.cell.content == .waiting)
        // The strip loses its button just before the reply ends, and the
        // first line goes with the chat's top by those few points. The turn
        // that begins then, and the strip's going, move it no further.
        let now = try #require(pane.topInWindow("Newest."), "\(pane.state)")
        #expect(now <= top + 1 && now > top - 12, "\(top) to \(now), \(pane.state)")
    }

    @Test func aReaderAtTheEndFollowsEachMessageThatWaited() async throws {
        let pane = try Pane(Pane.conversation(turns: 10))
        defer { pane.close() }
        try await pane.open()
        try await arrive("Reply A, a short one.", pieces: 1, in: pane)
        #expect(pane.model.enqueue("The second") != nil && pane.model.enqueue("The third") != nil)
        await pane.pass(3)
        for (name, isLast) in [("A", false), ("B", false), ("C", true)] {
            let words = "Reply \(name), a short one."
            if name != "A" { try await pane.arrives(words) }
            await pane.pass(2)
            #expect(pane.stands(words) == .end, "\(pane.state)")
            try await pane.finishes(words, thenRuns: !isLast)
            await pane.pass(3)
            if isLast {
                #expect(pane.stands(words) == .end, "\(pane.state)")
            } else {
                let dots = try #require(pane.row { $0 == .waiting }, "\(pane.state)")
                #expect(dots.maxY <= pane.shownHeight && dots.maxY > pane.shownHeight - 20, "\(pane.state)")
            }
        }
    }

    /// The reply ending and the next turn beginning in one update of the
    /// list, with no layout between.
    @Test(.serialized, arguments: [true, false])
    func aTurnThatBeginsAsTheReplyEndsMovesOnlyAReaderAtTheEnd(isLong: Bool) async throws {
        let actions = ChatMessageActions(), date = Date(timeIntervalSince1970: 1_760_000_000)
        func message(_ content: NativeAgentChatContent, sent: Bool = false, id: UUID = UUID()) -> NativeAgentChatMessage {
            NativeAgentChatMessage(id: id, content: content, isSender: sent, date: date)
        }
        let words = isLong ? Pane.longReply : "Newest. A short reply.", arriving = UUID(), finished = UUID()
        let before = [message(.person("One?"), sent: true), message(.reply(Pane.longReply)), message(.person("Two?"), sent: true)]
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func list(_ contents: LampChatContents) -> LampChatList<some View> {
            LampChatList(contents: contents, cell: {
                ChatMessageCell(turn: $0.id, content: $0.content, text: $0.text, actions: actions)
            }) { Color.clear.frame(height: 40) }
        }
        let host = NSHostingView(rootView: list(LampChatContents(
            messages: before + [message(.arriving(StreamingAgentMessage(markdown: words)), id: arriving)], isReplying: true
        )))
        window.contentView = host
        window.showOffScreen()
        func pass() async {
            for _ in 0..<5 {
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                host.layoutSubtreeIfNeeded()
            }
        }
        await pass()
        func scrollView(_ view: NSView) -> LampChatScrollView? {
            view as? LampChatScrollView ?? view.subviews.lazy.compactMap(scrollView).first
        }
        let scroll = try #require(scrollView(host))
        func top() -> CGFloat? { scroll.places.layout.rows[arriving].map { $0.minY - scroll.offset } }
        let was = top()
        host.rootView = list(LampChatContents(
            messages: before + [message(.steps(["Command"])), message(.reply(words), id: finished),
                                message(.person("Three?"), sent: true), message(.waiting)],
            replyRows: [finished: arriving], isReplying: true
        ))
        await pass()
        #expect(scroll.rows.last?.cell.content == .waiting)
        if isLong {
            #expect(near(was, ChatEndFollower.aboveAReply) && near(top(), was))
        } else {
            #expect(near(scroll.offset, scroll.places.layout.end))
        }
    }

    /// As a writing's window hosts the chat, its header holds Stop alone, and
    /// stands there only while there is a reply to stop.
    @Test(.serialized, arguments: [true, false])
    func aHeaderThatGoesAsTheReplyFinishesMovesNothing(following: Bool) async throws {
        let pane = try Pane(Pane.conversation(turns: 10), wrap: { chat, _ in
            AnyView(VStack(spacing: 0) {
                Color.clear.frame(height: 36)
                Divider()
                chat.identityShownByHost()
                    .newChatShownByHost(asked: .constant(false)) { _ in }
                    .fullAccessShownByHost(asked: .constant(false)) { _, _, _ in }
                    .noticesShownByHost { _ in }
                    .headerRowShownBesideHost(1)
            }
            .sharesWritingPaneRows())
        })
        defer { pane.close() }
        try await pane.open()
        let resting = pane.list.frame.height
        try await arrive(Pane.longReply, usesATool: true, in: pane)
        #expect(pane.list.frame.height < resting - 30)
        if !following {
            pane.readerMoves(to: pane.offset + 500)
            await pane.pass(2)
        }
        let top = pane.topInWindow("Newest.")
        try await pane.finishes(Pane.longReply)
        #expect(pane.list.frame.height == resting)
        #expect(near(pane.topInWindow("Newest."), top), "\(pane.state)")
    }

    /// Beside its other buttons, the header keeps Stop's height.
    @Test func theHeaderIsOneHeightWhetherOrNotAReplyIsArriving() async throws {
        let pane = try Pane(Pane.conversation(turns: 2))
        defer { pane.close() }
        try await pane.open()
        let resting = pane.list.frame.height
        try await arrive("Newest.", pieces: 1, in: pane)
        #expect(pane.list.frame.height == resting)
        try await pane.finishes("Newest.")
        #expect(pane.list.frame.height == resting)
    }

    // MARK: What it costs

    /// The same work at 40 rows and at 600, as the chat opens and for each
    /// piece of a reply.
    @Test func theWorkIsTheSameHoweverLongTheConversation() async throws {
        struct Work: Equatable { var rows = 0, drawn = 0, read = 0, measured = 0 }
        var opening: [Work] = [], arriving: [[Work]] = []
        for turns in [20, 300] {
            let pane = try Pane(Pane.conversation(turns: turns))
            defer { pane.close() }
            func work(since start: Work = Work()) -> Work {
                let places = pane.list.places
                return Work(rows: pane.list.rows.count, drawn: places.rowsDrawnForTesting - start.drawn,
                            read: places.messagesReadForTesting - start.read,
                            measured: pane.prose.map(\.timesMeasuredForTesting).reduce(0, +) - start.measured)
            }
            try await pane.open()
            opening.append(work())
            try pane.fakeCodex()
            try await pane.send("Tighten this paragraph")
            try await pane.arrives("Newest.")
            await pane.pass(3)
            var pieces: [Work] = []
            for _ in 0..<8 {
                let start = work()
                try await pane.arrives(" " + Pane.paragraph(6))
                await pane.pass(2)
                pieces.append(work(since: start))
            }
            arriving.append(pieces)
        }
        #expect(opening[0].rows == LampChatScrollView.page)
        #expect(opening[0].rows == opening[1].rows && opening[0].drawn == opening[1].drawn && opening[0].measured == opening[1].measured)
        #expect(arriving[0] == arriving[1])
        // The arriving reply draws itself; no row is built or drawn again.
        #expect(arriving[1].allSatisfy { $0.drawn == 0 && $0.rows == arriving[1][0].rows })
    }

    /// Rows a line tall: what fills two pane heights is built once, and kept
    /// as pieces arrive.
    @Test func manyShortMessagesAreNotBuiltAgainForEachPiece() async throws {
        let pane = try Pane(Pane.conversation(turns: 100) { "Reply \($0)." })
        defer { pane.close() }
        try await pane.open()
        #expect(pane.list.rows.count > LampChatScrollView.page)
        #expect(pane.offset >= 2 * pane.list.contentView.bounds.height)
        try pane.fakeCodex()
        try await pane.send("Tighten this paragraph")
        try await pane.arrives("Newest.")
        await pane.pass(3)
        let drawn = pane.list.places.rowsDrawnForTesting, rows = pane.list.rows.map(\.id)
        for _ in 0..<8 {
            try await pane.arrives(" A few more words.")
            await pane.pass(2)
        }
        #expect(pane.list.places.rowsDrawnForTesting == drawn)
        #expect(pane.list.rows.map(\.id) == rows)
        #expect(pane.offset >= 2 * pane.list.contentView.bounds.height)
        try await pane.finishes("Newest. Done.")
        // The turn's end draws its own rows again, whose menus change, and
        // no other's words.
        #expect(pane.stands("Newest.") == .end, "\(pane.state)")
    }

    /// Up through a long conversation, each step moves what is in view by
    /// just that, rows coming in above it or not; and a new turn lets go of
    /// those far above.
    @Test func rowsComeInAboveAReaderWithoutMovingThem() async throws {
        let pane = try Pane(Pane.conversation(turns: 60))
        defer { pane.close() }
        try await pane.open()
        for step in 0..<80 {
            let inView = pane.prose.map { String($0.string.prefix(9)) }.filter { words in
                guard let frame = pane.reply(words) else { return false }
                return frame.maxY > 0 && frame.minY < pane.shownHeight
            }
            let words = try #require(inView.first, "\(pane.state)")
            let was = try #require(pane.reply(words)).minY
            pane.readerMoves(to: pane.offset - 300)
            await pane.pass(2)
            #expect(near(pane.reply(words)?.minY, was + 300), "step \(step): \(pane.state)")
        }
        let many = pane.list.rows.count
        #expect(many > 3 * LampChatScrollView.page)
        try pane.fakeCodex()
        try await pane.send("Tighten this paragraph")
        await pane.pass(3)
        #expect(pane.list.rows.count < many / 2 && pane.list.rows.count >= LampChatScrollView.page)
        #expect(pane.offset >= 2 * pane.list.contentView.bounds.height)
    }

    /// The words at the top of the view, and where they stand.
    private func inView(_ pane: Pane) throws -> (words: String, y: CGFloat) {
        var first: (words: String, y: CGFloat)?
        for view in pane.prose {
            let words = String(view.string.prefix { $0 != "." }) + "."
            guard let y = pane.reply(words)?.minY, y >= 0, y < first?.y ?? pane.shownHeight else { continue }
            first = (words, y)
        }
        return try #require(first, "\(pane.state)")
    }

    /// An undo takes the row the reader is at, and all below it. They are at
    /// the end of what is left, with no more of it built than they were near.
    @Test func undoingTheTurnAReaderIsAtLeavesThemWhereItWas() async throws {
        let pane = try Pane(Pane.conversation(turns: 300) { "Reply \($0)." })
        defer { pane.close() }
        try await pane.open()
        for _ in 0..<6 {
            pane.readerMoves(to: pane.offset - 500)
            await pane.pass(2)
        }
        guard case .held(let row, _) = pane.list.follower.place else { Issue.record("\(pane.state)"); return }
        let at = try #require(pane.model.messages.firstIndex { $0.id == row })
        let turn = pane.model.messages[...at].last { $0.isSender }, before = pane.model.messages[..<at].last { !$0.isSender }
        let question = try #require(turn), left = try #require(before)
        let rows = pane.list.rows.count, read = pane.list.places.messagesReadForTesting
        #expect(pane.model.revert(turns: pane.model.turnsUndoneBy(question.id)))
        await pane.pass(3)
        #expect(pane.model.messages.count > 400 && pane.model.messages.last?.id == left.id)
        #expect(pane.list.rows.count <= rows, "\(rows) before, \(pane.state)")
        #expect(pane.list.places.messagesReadForTesting - read < 1000)
        let words = try #require(left.text)
        #expect(pane.stands(words) == .end && pane.list.follower.place == .following, "\(pane.state)")
    }

    /// Scrolled up from the end in a list just past the height at which more
    /// is built: one page comes in, and the words stay under the fingers.
    @Test func aScrollBegunNearTheEndBuildsOnePageAndMovesNothingElse() async throws {
        let pane = try Pane(Pane.conversation(turns: 300) { "Reply \($0)." })
        defer { pane.close() }
        try await pane.open()
        // A pane so tall that the view is 12 points from needing more rows.
        let clip = pane.list.contentView
        let spare = pane.offset - 2 * clip.bounds.height
        #expect(spare >= 0)
        pane.window.setContentSize(NSSize(width: 420, height: pane.window.contentView!.bounds.height + ((spare - 12) / 3).rounded(.down)))
        await pane.pass(3)
        let rows = pane.list.rows.count, near2 = pane.offset - 2 * clip.bounds.height
        #expect(near2 > 0 && near2 < 24, "\(near2), \(pane.state)")
        pane.trackpad(NSScrollView.willStartLiveScrollNotification)
        var (words, y) = try inView(pane)
        for step in [6, 14, 3, 200, 300, 400] as [CGFloat] {
            pane.readerMoves(to: pane.offset - step)
            await pane.pass(2)
            #expect(near(pane.reply(words)?.minY, y + step), "\(step): \(words) from \(y), \(pane.state)")
            (words, y) = try inView(pane)
            if step == 14 { #expect(pane.list.rows.count == rows + LampChatScrollView.page, "\(rows), \(pane.state)") }
        }
        #expect(pane.list.rows.count <= rows + 3 * LampChatScrollView.page, "\(rows), \(pane.state)")
        pane.trackpad(NSScrollView.didEndLiveScrollNotification)
        await pane.pass(2)
        #expect(near(pane.reply(words)?.minY, y), "\(pane.state)")
        // And one that comes down to rest near the end is at it.
        pane.trackpad(NSScrollView.willStartLiveScrollNotification)
        pane.readerMoves(to: pane.list.places.layout.end - 20)
        await pane.pass()
        #expect(near(pane.offset, pane.list.places.layout.end - 20))
        pane.trackpad(NSScrollView.didEndLiveScrollNotification)
        await pane.pass(2)
        #expect(near(pane.offset, pane.list.places.layout.end), "\(pane.state)")
        // One that goes up from there, and no further than that, has left it.
        pane.trackpad(NSScrollView.willStartLiveScrollNotification)
        pane.readerMoves(to: pane.offset - 20)
        await pane.pass()
        pane.trackpad(NSScrollView.didEndLiveScrollNotification)
        await pane.pass(2)
        #expect(near(pane.offset, pane.list.places.layout.end - 20), "\(pane.state)")
    }

    /// The list alone, off screen, with messages of the test's own.
    @MainActor
    private final class ListHost {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let arriving = StreamingAgentMessage(markdown: "Newest.")
        private let actions = ChatMessageActions()
        private(set) var messages: [NativeAgentChatMessage]
        private let conversation = UUID()
        private var sent = 0
        private(set) var scroll: LampChatScrollView!

        init(turns: Int) {
            func message(_ content: NativeAgentChatContent, sent: Bool) -> NativeAgentChatMessage {
                NativeAgentChatMessage(id: UUID(), content: content, isSender: sent, date: Date(timeIntervalSince1970: 1_760_000_000))
            }
            messages = (0..<turns).flatMap { [message(.person("Question \($0)?"), sent: true), message(.reply("Reply \($0). \(Pane.paragraph(2))"), sent: false)] }
            messages += [message(.person("The last?"), sent: true), message(.arriving(arriving), sent: false)]
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: list)
            window.showOffScreen()
        }

        private var list: LampChatList<Color> {
            LampChatList(contents: LampChatContents(messages: messages, conversation: conversation, isReplying: true, sent: sent), cell: { [actions] in
                ChatMessageCell(turn: $0.id, content: $0.content, text: $0.text, actions: actions)
            }) { Color.clear }
        }

        func keep(first count: Int) {
            messages = Array(messages.prefix(count))
            show()
        }

        func send() {
            sent += 1
            show()
        }

        private func show() {
            (window.contentView as! NSHostingView<LampChatList<Color>>).rootView = list
        }

        func pass() async {
            for _ in 0..<5 {
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                window.contentView?.layoutSubtreeIfNeeded()
            }
            func find(_ view: NSView) -> LampChatScrollView? { view as? LampChatScrollView ?? view.subviews.lazy.compactMap(find).first }
            scroll = window.contentView.flatMap(find) ?? scroll
        }

        func moves(by step: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + step))
        }
    }

    /// Words SwiftUI has laid out, and the list not yet: the reader's move is
    /// judged on the list they moved over.
    @Test func aMoveIsJudgedByTheListItWasMadeOn() async throws {
        let host = ListHost(turns: 10)
        defer { host.window.close() }
        await host.pass()
        host.moves(by: -40)
        await host.pass()
        let scroll = try #require(host.scroll), end = scroll.places.layout.end
        #expect(near(scroll.offset, end - 40))
        host.arriving.markdown += " " + Pane.paragraph(3)
        // With no turn of the run loop, in which the list would settle.
        scroll.documentView?.layoutSubtreeIfNeeded()
        #expect(scroll.places.layout.end > end + 24 && near(scroll.offset, end - 40))
        host.moves(by: 40)
        await host.pass()
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    /// Lamp writes nothing over a live scroll, so one whose end is never
    /// heard would leave the chat where it is.
    @Test func aScrollEndsWhereTheChatLeavesItsWindow() async throws {
        let host = ListHost(turns: 10)
        defer { host.window.close() }
        await host.pass()
        let scroll = try #require(host.scroll), place = try #require(scroll.superview)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.removeFromSuperview()
        place.addSubview(scroll)
        host.arriving.markdown += " " + Pane.paragraph(3)
        await host.pass()
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    /// A scroll begun as the one a message ended leaves off, before the list
    /// is laid out again, is over the chat's end, and the reader's. So is one
    /// begun without word of the other's end.
    @Test(arguments: [true, false])
    func aScrollBegunBeforeTheChatIsPlacedIsTheReaders(otherIsHeardToEnd: Bool) async throws {
        let host = ListHost(turns: 10)
        defer { host.window.close() }
        await host.pass()
        let scroll = try #require(host.scroll), end = scroll.offset
        func post(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: scroll) }
        post(NSScrollView.willStartLiveScrollNotification)
        host.moves(by: -300)
        await host.pass()
        #expect(near(scroll.offset, end - 300))
        host.send()
        await host.pass()
        #expect(near(scroll.offset, end))
        host.moves(by: -200)
        if otherIsHeardToEnd { post(NSScrollView.didEndLiveScrollNotification) }
        post(NSScrollView.willStartLiveScrollNotification)
        #expect(near(scroll.offset, end))
        host.moves(by: -50)
        await host.pass()
        post(NSScrollView.didEndLiveScrollNotification)
        await host.pass()
        #expect(near(scroll.offset, end - 50), "\(scroll.offset) of \(end), \(scroll.follower.place)")
    }

    /// Down at the end already, as words come in.
    @Test func aSwipeDownAtTheEndIsNotLeavingIt() async throws {
        let host = ListHost(turns: 10)
        defer { host.window.close() }
        await host.pass()
        let scroll = try #require(host.scroll), end = scroll.offset
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        host.moves(by: 5)
        host.arriving.markdown += " " + Pane.paragraph(3)
        await host.pass()
        #expect(scroll.places.layout.end > end + 5 + ChatEndFollower.nearTheEnd && scroll.offset < end + 6)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await host.pass()
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    /// Down from further up to the end of a reply still coming, by a scroll
    /// that rests only after more of it has.
    @Test func aScrollDownToTheEndStaysThereAsWordsCome() async throws {
        let host = ListHost(turns: 10)
        defer { host.window.close() }
        await host.pass()
        host.moves(by: -300)
        await host.pass()
        let scroll = try #require(host.scroll), end = scroll.places.layout.end
        #expect(near(scroll.offset, end - 300))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        host.moves(by: 300)
        for drift in [-5, -10] as [CGFloat] {
            host.arriving.markdown += " " + Pane.paragraph(3)
            await host.pass()
            host.moves(by: drift)
        }
        await host.pass()
        #expect(near(scroll.offset, end - 15) && scroll.places.layout.end > end + 2 * ChatEndFollower.nearTheEnd)
        // The view is placed at once, with no layout to wait for.
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
        host.arriving.markdown += " " + Pane.paragraph(3)
        await host.pass()
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    /// Another window's undo, of a turn older than any built here.
    @Test func aReaderWithNoRowLeftGoesToTheEnd() async throws {
        let host = ListHost(turns: 60)
        defer { host.window.close() }
        await host.pass()
        host.moves(by: -300)
        await host.pass()
        let scroll = try #require(host.scroll)
        #expect(!scroll.follower.place.isAttached)
        host.keep(first: 40)
        await host.pass()
        #expect(scroll.follower.place == .following)
        #expect(near(scroll.offset, scroll.places.layout.end), "\(scroll.offset) of \(scroll.places.layout.end), \(scroll.follower.place)")
    }

    /// An animated scroll, as Page Up is in a window on screen, writes the
    /// places it set out with whatever Lamp does meanwhile. Rows that come in
    /// above it take nothing from its way.
    @Test func rowsComeInAboveAnAnimatedScrollWithoutMovingIt() async throws {
        let pane = try Pane(Pane.conversation(turns: 300) { "Reply \($0)." })
        defer { pane.close() }
        try await pane.open()
        pane.readerMoves(to: pane.offset - 200)
        await pane.pass(2)
        let rows = pane.list.rows.count, clip = pane.list.contentView
        for page in 0..<3 {
            let (words, y) = try inView(pane)
            // Its places are the view's own, worked out as it begins.
            let start = clip.bounds.minY
            for frame in 1...10 {
                clip.scroll(to: NSPoint(x: 0, y: start - 40 * CGFloat(frame)))
                await pane.pass()
            }
            #expect(near(pane.reply(words)?.minY, y + 400), "\(page): \(words) from \(y), \(pane.state)")
        }
        #expect(pane.list.rows.count > rows && pane.list.rows.count <= rows + 3 * LampChatScrollView.page, "\(rows), \(pane.state)")
    }

    // MARK: What stands round it

    /// The strips, the attachment and the field's own margins have no ground:
    /// under them is what is there with no message near.
    @Test(.serialized, arguments: [NSAppearance.Name.aqua, .darkAqua])
    func nothingBeingReadShowsThroughWhatIsOverTheField(appearance: NSAppearance.Name) async throws {
        let pane = try Pane.withEveryStrip(appearance)
        defer { pane.close() }
        try await pane.open()
        await pane.pass(5)
        #expect(pane.model.handOffToShow != nil && pane.model.fullAccessStrip(settingOn: pane.model.isFullAccessOn) != nil)
        #expect(pane.stands("Reply 9.") == .top)
        let content = try #require(pane.window.contentView)
        let field = content.convert(NSPoint(x: 0, y: pane.list.contentView.bounds.minY + pane.shownHeight + 8), from: pane.list.contentView)
        let height = content.isFlipped ? content.bounds.height - field.y : field.y
        #expect(height > 140, "\(height)")
        func overTheField() throws -> [NSColor?] {
            let picture = try pane.picture(), scale = CGFloat(picture.pixelsHigh) / content.bounds.height
            return stride(from: picture.pixelsHigh - Int(height * scale), to: picture.pixelsHigh, by: 2).flatMap { y in
                stride(from: 0, to: picture.pixelsWide, by: 3).map { picture.colorAt(x: $0, y: y) }
            }
        }
        let underAReply = try overTheField()
        pane.readerMoves(to: pane.list.places.layout.end)
        await pane.pass(3)
        #expect(pane.stands("Reply 9.") == .end)
        #expect(try overTheField() == underAReply)
        // Nor is it there to be clicked.
        for y in stride(from: 4, to: height - 1, by: 12) {
            let hit = content.hitTest(content.convert(NSPoint(x: 5, y: content.isFlipped ? content.bounds.height - y : y), to: content.superview))
            #expect(hit?.isDescendant(of: pane.list) != true, "\(y) up")
        }
    }

    /// The header's buttons stand side by side with nothing between them,
    /// and Connect takes a press over all of its width.
    @Test func theHeaderAtRestLeavesNoRoomForStop() async throws {
        let pane = try Pane(Pane.conversation(turns: 2), wrap: { chat, _ in
            NativeAgentChatView.connectionForTesting = .notConnected
            return AnyView(chat.identityShownByHost())
        })
        defer { pane.close() }
        try await pane.open()
        await pane.pass(5)
        let height = try #require(pane.window.contentView).bounds.height, middle: CGFloat = 16
        // Connect is the one filled button there, and the next is an icon.
        let picture = try pane.picture(), scale = CGFloat(picture.pixelsHigh) / height
        func shade(_ x: Int, _ y: CGFloat) -> NSColor? { picture.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.deviceRGB) }
        func isDrawn(_ x: Int) -> Bool {
            stride(from: middle - 8, to: middle + 8, by: 1).contains { y in
                guard let color = shade(x, y), let ground = shade(4, 3) else { return false }
                return abs(color.brightnessComponent - ground.brightnessComponent) > 0.1
            }
        }
        let filled = (0..<picture.pixelsWide).filter { (shade($0, middle)?.saturationComponent ?? 0) > 0.3 }
        let first = try #require(filled.first), last = try #require(filled.last)
        let icon = (last + 8..<picture.pixelsWide).first(where: isDrawn)
        let next = try #require(icon)
        let left = CGFloat(first) / scale, right = CGFloat(last) / scale
        #expect(right - left > 50 && CGFloat(next) / scale - right < 14, "\(left) to \(right), then \(CGFloat(next) / scale)")
        func press(_ x: CGFloat) async throws -> Bool {
            func mouse(_ type: NSEvent.EventType, _ at: NSPoint) throws {
                pane.window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: pane.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            let resting = try pane.picture().tiffRepresentation
            try mouse(.leftMouseDown, NSPoint(x: x, y: height - middle))
            await pane.pass(3)
            let pressed = try pane.picture().tiffRepresentation
            // Let go elsewhere, which does nothing.
            try mouse(.leftMouseDragged, NSPoint(x: 210, y: 300))
            try mouse(.leftMouseUp, NSPoint(x: 210, y: 300))
            await pane.pass(3)
            return pressed != resting
        }
        #expect(try await press(left + 5))
        #expect(try await press(right - 5))
    }

    /// What the suite's own trait looks for, seen to be there first.
    @Test func aPaneThatClosesLeavesNothingRunning() async throws {
        let pane = try Pane(Pane.conversation(turns: 2))
        try await pane.open()
        #expect(try pane.running() == Pane.Running())
        try await arrive("Newest.", pieces: 1, in: pane)
        #expect(pane.model.enqueue("And the next one") != nil)
        let running = try pane.running()
        #expect(running.turn && running.turnsInHand == 1 && running.processes > 0, "\(running)")
        pane.close()
        #expect(try await pane.ended() == Pane.Running())
    }

    // MARK: The cells

    /// Each kind of row, where and how large it is at 420 points wide.
    @Test func eachCellHasItsPlaceAndSize() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let pane = try Pane(Pane.everyKind(), height: 1300, prepare: { _ in
            for await _ in gate { break }
            throw CancellationError()
        })
        defer { pane.close() }
        try await pane.open()
        try await pane.send("Tighten this paragraph")
        await pane.pass(3)
        let expected: [(String, x: CGFloat, width: CGFloat, height: CGFloat, gap: CGFloat)] = [
            ("copied", 12, 394, 25.5, 28), ("person", 14, 394, 43, 16), ("steps", 12, 93.5, 22, 16), ("fullAccess", 12, 157, 21, 16),
            ("handOff", 12, 394, 39.5, 16), ("reply", 12, 394, 29, 16), ("restored", 12, 195, 21, 16), ("openWriting", 12, 394, 53, 16),
            ("person", 14, 394, 138, 16), ("reply", 12, 394, 270.5, 16), ("person", 14, 394, 43, 40), ("reply", 12, 394, 69, 16),
            ("person", 14, 394, 43, 40), ("waiting", 12, 394, 35, 16),
        ]
        let layout = pane.list.places.layout
        try #require(pane.list.rows.count == expected.count, "\(pane.list.rows.map(\.cell.content))")
        var last: CGFloat = 0
        for (row, cell) in zip(pane.list.rows, expected) {
            let frame = try #require(layout.rows[row.id])
            #expect("\(row.cell.content)".hasPrefix(cell.0))
            #expect(near(frame.minX, cell.x) && near(frame.width, cell.width) && near(frame.height, cell.height), "\(cell): \(frame)")
            #expect(near(frame.minY - last, cell.gap), "\(cell): \(frame.minY - last)")
            last = frame.maxY
        }
        #expect(near(layout.height - last, 4.1))
        open.finish()
        try await pane.wait(for: "the message to go back") { pane.model.sendingPlaceholder.isEmpty }
    }

    /// A row draws what it holds now, under the id it had.
    @Test func eachKindOfRowIsDrawnAgainWhenWhatItShowsChanges() async throws {
        let actions = ChatMessageActions(), id = UUID(), arriving = StreamingAgentMessage(markdown: "First words")
        let changes: [(String, NativeAgentChatContent, String?, NativeAgentChatContent, String?)] = [
            ("dots to an arriving reply", .waiting, nil, .arriving(arriving), nil),
            ("an arriving reply to a finished one", .arriving(arriving), nil, .reply("Other words, finished"), nil),
            ("a reply", .reply("One"), nil, .reply("Two of them"), nil),
            ("a question", .person("One"), nil, .person("Two of them"), nil),
            ("steps", .steps(["Command"]), nil, .steps(["Command", "Search"]), nil),
            ("a copy's date", .copied(at: .distantPast), nil, .copied(at: Date(timeIntervalSince1970: 0)), nil),
            ("what was restored", .restored("One"), nil, .restored("Two of them"), nil),
            ("a note", .handOff("One", fromWritingFolder: "w"), "a chat", .handOff("Two of them", fromWritingFolder: "w"), "a chat"),
            ("who left a note", .handOff("One", fromWritingFolder: "w"), "another chat", .handOff("One", fromWritingFolder: "w"), "Ruth"),
            ("a writing's title", .openWriting("w", note: nil), nil, .openWriting("w", note: nil), "Ruth"),
        ]
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func show(_ content: NativeAgentChatContent, _ name: String?) async throws -> Data {
            let message = NativeAgentChatMessage(id: id, content: content,
                                                 isSender: false, date: Date(timeIntervalSince1970: 1_760_000_000))
            let list = LampChatList(contents: LampChatContents(messages: [message]), cell: {
                ChatMessageCell(turn: $0.id, content: $0.content, text: $0.text, name: name, actions: actions)
            }) { Color.clear.frame(height: 20) }
            if let host = window.contentView as? NSHostingView<AnyView> {
                host.rootView = AnyView(list)
            } else {
                window.contentView = NSHostingView(rootView: AnyView(list))
                window.showOffScreen()
            }
            for _ in 0..<3 {
                await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                window.contentView?.layoutSubtreeIfNeeded()
            }
            let view = try #require(window.contentView), picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: picture)
            return try #require(picture.tiffRepresentation)
        }
        for (what, before, name, after, newName) in changes {
            let was = try await show(before, name)
            #expect(try await show(after, newName) != was, "\(what) was not drawn again")
        }
    }

    /// What a cell does stays inside the list's own hosting view: its links go
    /// through the handlers the pane was given, its words are hit and selected
    /// where they are drawn, and its menu is the message's.
    @Test func theCellsKeepTheirLinksTheirSelectionAndTheirMenu() async throws {
        var opened: [URL] = [], places: [String] = []
        let opener = WritingChatPlaceOpener()
        opener.open = { place, _ in places.append(place.relativePath) }
        let turn = UUID(), date = Date(timeIntervalSince1970: 1_760_000_000)
        typealias Event = AgentChatTranscript.Event
        let events = [
            Event(id: turn, turn: turn, date: date, kind: Event.said, role: .user, text: "A question for the menu"),
            Event(turn: turn, date: date.addingTimeInterval(1), kind: Event.said, role: .assistant,
                  text: "Reply 0. First paragraph.\n\n- an item\n\n[A site](https://lamp.invalid/x) and [draft.md](draft.md) here.\n\nThe last paragraph."),
        ]
        let pane = try Pane(
            AgentChatTranscript(conversationID: UUID(), startedAt: date, messages: AgentChatTranscript.messages(from: events), events: events),
            fork: { _ in }, wrap: { chat, workspace in
            AnyView(chat.identityShownByHost()
                .environment(\.writingChatDocuments, WritingChatDocuments(workspace: workspace, tabs: ["draft.md": "Main Prose"]))
                .environment(\.writingChatPlaceOpener, opener)
                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled }))
        })
        defer { pane.close() }
        try await pane.open()
        let prose = try #require(pane.prose.first)
        let text = prose.string as NSString
        #expect(text.contains("Main Prose"), "The writing's documents did not reach the reply")
        for words in ["A site", "Main Prose"] {
            let at = text.range(of: words).location
            let link = try #require(prose.textStorage?.attribute(.link, at: at, effectiveRange: nil))
            #expect(prose.delegate?.textView?(prose, clickedOnLink: link, at: at) == true)
        }
        #expect(opened.map(\.absoluteString) == ["https://lamp.invalid/x"])
        #expect(places == ["draft.md"])

        let content = try #require(pane.window.contentView)
        func hit(_ point: NSPoint) -> NSView? { content.hitTest(content.superview?.convert(point, from: nil) ?? point) }
        #expect(hit(prose.convert(NSPoint(x: 20, y: prose.bounds.midY), to: nil)) === prose)
        // One view holds the reply's paragraphs and list, so a drag runs on
        // from one into the next.
        #expect(text.contains("First paragraph") && text.contains("an item") && text.contains("The last paragraph"))
        #expect(prose.isSelectable)

        // Beside the question's words, in its bubble.
        let question = try #require(pane.row { $0 == .person("A question for the menu") })
        let edge = pane.list.contentView.convert(NSPoint(x: question.maxX - 14 - 5, y: question.midY + pane.list.contentView.bounds.minY), to: nil)
        let press = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: edge, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: pane.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        var view = hit(edge), menu: NSMenu?
        while let at = view, menu == nil { menu = at.menu(for: press); view = at.superview }
        #expect(menu?.items.map(\.title) == ["Copy Message", "Fork From Here"])
    }

    /// Page Up, Page Down and End from a reply that was clicked in.
    @Test func theKeyboardScrollsTheChat() async throws {
        let pane = try Pane(Pane.conversation(turns: 20))
        defer { pane.close() }
        try await pane.open()
        func press(_ code: UInt16, _ character: Int, from words: String) async throws -> (CGFloat, CGFloat) {
            #expect(pane.window.makeFirstResponder(pane.prose.first { $0.string.contains(words) }))
            let before = pane.offset, row = try #require(pane.reply(words))
            try pane.press(code, character)
            var last = CGFloat.nan
            // Each scroll runs on for some turns of the run loop.
            for _ in 0..<400 where last != pane.offset || pane.offset == before {
                last = pane.offset
                await pane.pass(3)
            }
            return (before, (pane.reply(words)?.minY ?? .nan) - row.minY)
        }
        let page = pane.list.contentView.bounds.height - 20
        let up = try await press(116, NSPageUpFunctionKey, from: "Reply 19.")
        #expect(near(up.1, page), "\(up)")
        let down = try await press(121, NSPageDownFunctionKey, from: "Reply 19.")
        #expect(near(down.1, -page), "\(down)")
        _ = try await press(119, NSEndFunctionKey, from: "Reply 19.")
        #expect(pane.stands("Reply 19.") == .end, "\(pane.state)")
    }

    /// The messages in order, then the field.
    @Test func voiceOverReadsTheMessagesInOrderThenTheField() async throws {
        // As VoiceOver sets on an app it reads: SwiftUI has no elements to
        // give until then.
        let reading = "AXEnhancedUserInterface", set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        _ = NSApplication.shared.perform(set, with: true as NSNumber, with: reading)
        defer { _ = NSApplication.shared.perform(set, with: false as NSNumber, with: reading) }
        let pane = try Pane(Pane.conversation(turns: 3) { "Reply \($0)." })
        defer { pane.close() }
        try await pane.open()
        var said: [String] = [], seen = Set<ObjectIdentifier>()
        func walk(_ element: Any) {
            guard seen.insert(ObjectIdentifier(element as AnyObject)).inserted, let element = element as? NSAccessibilityProtocol else { return }
            for words in [element.accessibilityValue() as? String, element.accessibilityLabel(), element.accessibilityPlaceholderValue()] {
                guard let words, !words.isEmpty else { continue }
                said.append(words)
                break
            }
            (element.accessibilityChildren() ?? []).forEach(walk)
        }
        walk(try #require(pane.window.contentView))
        let messages = (0..<3).flatMap { ["Question \($0) about this section?", "Reply \($0)."] }
        #expect(said == messages + ["Message Codex"])
    }

    // MARK: The line above it

    /// How thick each line across the top of `view` is, in points, down a
    /// column left of everything else drawn there.
    private func lines(in view: NSView) throws -> [CGFloat] {
        view.layoutSubtreeIfNeeded()
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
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
    @Test(.serialized, arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func theChatAddsNoLineToItsHosts(appearance: NSAppearance.Name, namedByHost: Bool) async throws {
        let empty = AgentChatTranscript(conversationID: UUID(), startedAt: Date(), messages: [])
        let pane = try Pane(empty, appearance: appearance, wrap: { chat, _ in
            AnyView(VStack(spacing: 0) {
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
            })
        })
        defer { pane.close() }
        #expect(try lines(in: #require(pane.window.contentView)) == (namedByHost ? [1] : [1, 1]))
    }
}
