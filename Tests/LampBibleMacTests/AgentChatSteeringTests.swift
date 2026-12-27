import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A waiting message's one button while a reply runs: Steer, or Stop and
/// Send.
struct AgentChatSteeringTests {
    @Test func offeredOnlyWhileTheReplyCanBeStoppedForIt() {
        let open = AgentChatSteering.Conditions(
            running: true, stopping: false, quitting: false, aiFeaturesOn: true, heldByTerminal: false,
            sameConversation: true, anotherBeingSent: false
        )
        #expect(AgentChatSteering.isOffered(provider: .codex, open))
        #expect(AgentChatSteering.Way.stopAndSend.label == "Stop and Send")
        #expect(AgentChatSteering.Way.steer.label == "Steer")
        let closing: [WritableKeyPath<AgentChatSteering.Conditions, Bool>: Bool] = [
            \.running: false, \.stopping: true, \.quitting: true, \.aiFeaturesOn: false,
            \.heldByTerminal: true, \.sameConversation: false, \.anotherBeingSent: true,
            // A pane that couldn't send the message (a reader with no
            // chapter) would stop the reply for nothing.
            \.paneCanSend: false,
        ]
        for (path, value) in closing {
            var shut = open
            shut[keyPath: path] = value
            #expect(!AgentChatSteering.isOffered(provider: .codex, shut), "\(path)")
        }
    }

    /// Not for OpenCode, whose Stop ends only `opencode run` while its shared
    /// service can go on with the turn: the message would reach a session
    /// still at work. Its waiting messages wait, as they always have.
    @Test func notOfferedForOpenCode() {
        let open = AgentChatSteering.Conditions(
            running: true, stopping: false, quitting: false, aiFeaturesOn: true, heldByTerminal: false,
            sameConversation: true, anotherBeingSent: false
        )
        #expect(!AgentChatSteering.isOffered(provider: .openCode, open))
        for provider in [AgentChatWireProvider.claude, .codex, .antigravity] {
            #expect(AgentChatSteering.isOffered(provider: provider, open), "\(provider)")
        }
    }

    /// A pane still preparing a message can't send another, so it doesn't
    /// offer to stop the reply for one.
    @Test func aPanePreparingAMessageCantSendAnother() {
        #expect(NativeAgentChatView.paneCanSend(canSend: true, connected: true, preparing: false))
        #expect(!NativeAgentChatView.paneCanSend(canSend: true, connected: true, preparing: true))
        #expect(!NativeAgentChatView.paneCanSend(canSend: false, connected: true, preparing: false))
        #expect(!NativeAgentChatView.paneCanSend(canSend: true, connected: false, preparing: false))
    }

    @Test func stopAndSendPutsTheMessageFirst() {
        var queue = AgentChatQueue()
        queue.add("one")
        queue.add("two")
        queue.add("three")
        let three = queue.messages[2].id
        queue.sendFirst(three)
        #expect(queue.messages.map(\.text) == ["three", "one", "two"])
        queue.sendFirst(UUID())
        #expect(queue.messages.map(\.text) == ["three", "one", "two"])
    }
}

/// Waits for something a turn does, however long its fake takes to start on
/// a busy Mac. The suite's time limit ends one that never comes.
@MainActor
func waitUntil(_ happened: () -> Bool) async throws {
    while !happened() { try await Task.sleep(for: .milliseconds(10)) }
}

/// Stop and Send against a fake Codex app-server, with no pane open: the
/// reply is interrupted, as Stop interrupts it, nothing is written into the
/// running turn, and the chosen message waits at the front of the queue, not
/// lost and not sent without a pane, until the chat is next opened, which
/// sends it first.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct AgentChatStopAndSendTests {
    @Test func stopAndSendWithNoPaneLeavesTheMessageFirstForWhenTheChatOpens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stop-send-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.log")
        let next = root.appendingPathComponent("next.log")
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let script = root.appendingPathComponent("codex")
        try [
            "#!/bin/sh",
            #"[ "$1" = "app-server" ] || exit 0"#,
            // The first turn works until interrupted; the next answers at once.
            "if [ -f \(quoted(first.path)) ]; then log=\(quoted(next.path)); works=0; else log=\(quoted(first.path)); works=1; fi",
            #"touch "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
            #"if [ $works = 1 ]; then while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/interrupt"'*) break;; esac; done; fi"#,
            #"echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Done.","phase":"final_answer"}}}'"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        let providerID = AIProviderCLI.codex.rawValue

        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        model.isAIFeaturesOn = { true }
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        // The runner has the turn's id once the reply's first words come,
        // read after the turn's start.
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let message = try #require(model.queued.first { $0.id == chosen })
        #expect(model.offersStopAndSend(for: message))
        model.stopAndSend(chosen)
        #expect(await sending.value)
        // Interrupted, as Stop interrupts; nothing else went to that turn.
        #expect(read(first).contains(#""method":"turn/interrupt""#))
        #expect(!read(first).contains("turn/steer"))
        #expect(!read(first).contains("Use the blue theme"))
        #expect(read(first).components(separatedBy: #""method":"turn/start""#).count == 2)
        // With no pane, nothing more is sent: the message waits first, kept
        // on disk, and nothing was said inside the stopped turn.
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: next.path))
        #expect(model.queued.map(\.id) == [chosen, earlier])
        #expect(AgentChatQueueStore.load(providerID: providerID, in: workspace).messages.map(\.id) == [chosen, earlier])
        #expect(model.events.filter { $0.kind == AgentChatTranscript.Event.said && $0.role == .user }.map(\.text) == ["Build the deck"])
        // The chat opened again (a pane, or the next launch) sends it first,
        // as a pane's drain does.
        let reopened = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        reopened.load()
        reopened.executableForTesting = script.path
        let reserved = try #require(reopened.reserveNextQueued())
        #expect(reserved.id == chosen)
        #expect(await reopened.send(reserved.text, contextualPrompt: reserved.text, messageID: reserved.id, inConversation: reopened.conversationID))
        #expect(read(next).contains("Use the blue theme"))
        #expect(reopened.queued.map(\.id) == [earlier])
    }

    /// A new order that can't be saved doesn't stop the reply: a quit would
    /// bring back the old order and send another message first. The reply
    /// goes on, the order stays as it was, and it is said.
    @Test func stopAndSendThatCantSaveTheOrderLeavesTheReplyRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stop-send-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("sent.log")
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let script = root.appendingPathComponent("codex")
        try [
            "#!/bin/sh",
            #"[ "$1" = "app-server" ] || exit 0"#,
            "log=\(quoted(log.path))",
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/interrupt"'*) break;; esac; done"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"interrupted"}}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        model.isAIFeaturesOn = { true }
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        // The chat's folder can't be written now.
        let folder = AgentChatTranscriptStore.directory(in: workspace)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        model.stopAndSend(chosen)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        #expect(!model.isStopping)
        #expect(model.isRunning)
        #expect(model.queued.map(\.id) == [earlier, chosen])
        #expect(model.errorMessage?.contains("order") == true, "\(String(describing: model.errorMessage))")
        model.cancel()
        _ = await sending.value
    }

    /// Stop and Send compares the chat's saved copy as it is: another Mac's
    /// legacy copy, with no conversation id, has replaced the chat as surely
    /// as one with an id, and the reply goes on; a copy that can't be read
    /// can't say whose the message is, and the reply goes on too.
    @Test func stopAndSendAgainstALegacyOrUnreadableCopyLeavesTheReplyRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stop-send-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("sent.log")
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let script = root.appendingPathComponent("codex")
        try [
            "#!/bin/sh",
            #"[ "$1" = "app-server" ] || exit 0"#,
            "log=\(quoted(log.path))",
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/interrupt"'*) break;; esac; done"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"interrupted"}}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let providerID = AIProviderCLI.codex.rawValue

        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        model.isAIFeaturesOn = { true }
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")

        // Another Mac's legacy copy, with no conversation id.
        let legacy = AgentChatTranscript(messages: [.init(role: .user, text: "Another Mac's", date: Date())])
        try AgentChatTranscriptStore.save(legacy, providerID: providerID, in: workspace)
        model.stopAndSend(chosen)
        #expect(!model.isStopping)
        #expect(model.queued.map(\.id) == [earlier, chosen])
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")

        // A copy that can't be read.
        try Data("not a transcript".utf8).write(to: AgentChatTranscriptStore.url(providerID: providerID, in: workspace))
        model.stopAndSend(chosen)
        #expect(!model.isStopping)
        #expect(model.queued.map(\.id) == [earlier, chosen])
        #expect(model.errorMessage?.contains("couldn’t read") == true, "\(String(describing: model.errorMessage))")

        model.cancel()
        _ = await sending.value
    }
}

/// Which button a waiting message offers while a reply runs: Steer only in a
/// Codex writing chat, for a turn the Mac started, and not for a full-access
/// turn whose grant has ended since; Stop and Send everywhere else.
struct AgentChatSteerWayTests {
    @Test func onlyACodexWritingTurnFromTheMacIsSteered() {
        #expect(AgentChatSteering.way(provider: .codex, mode: .writing, origin: .mac) == .steer)
        #expect(AgentChatSteering.way(provider: .codex, mode: .writing, origin: .device) == .stopAndSend)
        #expect(AgentChatSteering.way(provider: .codex, mode: .writing, origin: .mac, fullAccessLapsed: true) == .stopAndSend)
        for provider in [AgentChatWireProvider.claude, .antigravity, .openCode] {
            #expect(AgentChatSteering.way(provider: provider, mode: .writing, origin: .mac) == .stopAndSend, "\(provider)")
        }
    }

    /// While a turn runs, a paired device following it sees the
    /// conversation only up to that turn's own question: neither a steer put
    /// into it nor a newer turn from another Mac merged in as the steer was
    /// saved, either of which would read as the running turn and refuse the
    /// device's answer to an approval still waiting in the real one. What
    /// waited is told at the end, except the steer, which is never told: the
    /// device sees the question, its reply, and the turn's end.
    @MainActor
    @Test func aFollowerSeesNothingAfterTheRunningTurnsQuestionUntilItEnds() throws {
        func said(_ id: UUID, _ text: String, _ at: Double, user: Bool = true) -> NativeAgentChatMessage {
            NativeAgentChatMessage(
                id: id, content: user ? .person(text) : .reply(text),
                isSender: user, date: Date(timeIntervalSince1970: at)
            )
        }
        let earlier = UUID(), answer = UUID(), running = UUID(), steer = UUID(), merged = UUID(), mergedAnswer = UUID()
        let messages = [
            said(earlier, "Outline it", 10), said(answer, "Here is an outline.", 11, user: false),
            said(running, "Build the deck", 20), said(steer, "Use the blue theme", 30),
            // A newer turn from another Mac, merged in as the steer was saved.
            said(merged, "Add a map", 40), said(mergedAnswer, "Added.", 41, user: false),
        ]
        func state(_ shown: [NativeAgentChatMessage], isRunning: Bool, approvals: [AgentToolApprovalRequest] = []) -> LampAgentRemoteChatState {
            LampAgentRemoteHosting.state(
                messages: shown.compactMap { message in
                    message.text.map { AgentChatTranscript.Message(id: message.id, role: message.isSender ? .user : .assistant, text: $0, date: message.date) }
                },
                arriving: "", activity: nil, isRunning: isRunning, failure: nil, approvals: approvals, provider: "codex"
            )
        }
        let followed = AgentRemoteHost.followerMessages(messages, isRunning: true, runningTurn: running, steers: [steer])
        #expect(followed.map(\.id) == [earlier, answer, running])

        // An approval the device was shown for the real turn is still taken.
        let request = AgentToolApprovalRequest(id: "codex-0", toolName: AgentCodexRun.commandToolName, toolInputJSON: #"{"command":"blender -b","cwd":"/w"}"#)
        let now = state(followed, isRunning: true, approvals: [request])
        #expect(now.runningTurn == running)
        let shown = try #require(now.approvals.first)
        let outcome = LampAgentRemoteApprovalAnswer.decide(
            decision: LampAgentRemoteApprovalAnswer.deny, approvalID: shown.id,
            digest: LampAgentRemoteApproval.digest(chatID: "writing:w", turnID: running, approval: shown),
            shownTurn: running, chatID: "writing:w", currentTurn: now.runningTurn, waiting: now.approvals
        )
        #expect(outcome == .deny)

        // Ended: what waited is told, the steer never.
        #expect(AgentRemoteHost.followerMessages(messages, isRunning: false, runningTurn: running, steers: [steer]).map(\.id)
            == [earlier, answer, running, merged, mergedAnswer])

        // A steered turn ending, as the device is told it: one reply, under
        // the real question, and the turn's end; no turn made up for the
        // steer, and no notice dropped for a question that isn't one.
        let reply = UUID()
        let steered = [
            said(earlier, "Outline it", 10), said(answer, "Here is an outline.", 11, user: false),
            said(running, "Build the deck", 20), said(steer, "Use the blue theme", 30),
            said(reply, "Built, in the blue theme.", 40, user: false),
        ]
        let before = state(AgentRemoteHost.followerMessages(Array(steered.prefix(4)), isRunning: true, runningTurn: running, steers: [steer]), isRunning: true)
        let after = state(AgentRemoteHost.followerMessages(steered, isRunning: false, runningTurn: nil, steers: [steer]), isRunning: false)
        #expect(!LampAgentRemoteChatUpdates.needsSnapshot(from: before, to: after))
        let told = LampAgentRemoteChatUpdates.events(chatID: "writing:w", from: before, to: after)
        let replies = told.filter { $0.kind == LampAgentRemoteChatEvent.reply }
        #expect(replies.map(\.message?.id) == [reply])
        #expect(replies.map(\.turnID) == [running])
        #expect(told.filter { $0.kind == LampAgentRemoteChatEvent.turnEnded }.count == 1)
        #expect(!told.contains { $0.kind == LampAgentRemoteChatEvent.turnStarted }, "\(told.map(\.kind))")
        #expect(!told.contains { $0.message?.id == steer })
    }
}

/// A Codex writing chat's waiting message steered into the running turn,
/// through the chat model and a fake Codex app-server: said inside that
/// turn, saved, and taken off the queue; and the turn's session kept at its
/// end only if the conversation is still the one it was launched with, plus
/// what the turn added (`AgentChatSessionContinuity`).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct AgentChatSteerTurnTests {
    struct Fake {
        let root: URL
        let workspace: URL
        let script: URL
        let log: URL
        var sent: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    }

    /// One turn that works until a steer (answered at once, or only after
    /// the turn has ended) or an interrupt; with `holdsAfterTheSteer`, until
    /// `go` appears after the steer is answered too. With
    /// `holdsPreparation`, `--version` (asked while the turn is prepared)
    /// answers only once `let-preparation-go` appears.
    /// With `answersByItemOnly`, Codex never answers the steer: it says the
    /// steer's `userMessage` item, under the steer's own `clientId`, and the
    /// turn completes.
    /// With `endsUnsteered`, the turn takes no steer and ends once `go`
    /// appears.
    func fake(
        answerAfterTheTurnEnds: Bool = false, holdsAfterTheSteer: Bool = false, holdsPreparation: Bool = false,
        holdsTheTurnStart: Bool = false, answersByItemOnly: Bool = false, endsUnsteered: Bool = false
    ) throws -> Fake {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("steer-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("sent.log")
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let script = root.appendingPathComponent("codex")
        let answer = answersByItemOnly
            ? #"cid=$(printf '%s' "$l" | sed -E 's/.*"clientUserMessageId":"([^"]*)".*/\1/'); echo "{\"method\":\"item/started\",\"params\":{\"item\":{\"type\":\"userMessage\",\"id\":\"um1\",\"clientId\":\"$cid\",\"content\":[]},\"threadId\":\"t1\",\"turnId\":\"u1\"}}""#
            : #"echo "{\"id\":$sid,\"result\":{\"turnId\":\"u1\"}}""#
        try ([
            "#!/bin/sh",
            #"if [ "$1" = "--version" ]; then \#(holdsPreparation ? #"n=0; while [ ! -f \#(quoted(root.appendingPathComponent("let-preparation-go").path)) ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done"# : ":"); echo "codex-cli 0.170.0"; exit 0; fi"#,
            #"[ "$1" = "app-server" ] || exit 0"#,
            "log=\(quoted(log.path)); go=\(quoted(root.appendingPathComponent("go").path)); sid=0",
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite"},"approvalPolicy":"on-request"}}'"#,
            // With `holdsTheTurnStart`, Codex names the turn only once
            // `let-turn-start-go` appears.
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            holdsTheTurnStart ? #"n=0; while [ ! -f \#(quoted(root.appendingPathComponent("let-turn-start-go").path)) ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done"# : ":",
            #"echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
            endsUnsteered ? #"while [ ! -f "$go" ]; do sleep 0.05; done"# :
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/steer"'*) sid=$(printf '%s' "$l" | sed -E 's/.*"id":([0-9]+).*/\1/'); break;; *'"turn/interrupt"'*) break;; esac; done"#,
        ] + (answerAfterTheTurnEnds || endsUnsteered ? [] : [answer])
          + (holdsAfterTheSteer ? [#"while [ ! -f "$go" ]; do sleep 0.05; done"#] : []) + [
            #"echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Done.","phase":"final_answer"}}}'"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}'"#,
        ] + (answerAfterTheTurnEnds ? ["sleep 0.3", answer] : []) + [
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ]).joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Fake(root: root, workspace: workspace, script: script, log: log)
    }

    func chat(_ fake: Fake) -> NativeAgentChatModel {
        let model = NativeAgentChatModel(provider: .codex, workspace: fake.workspace, mode: .writing)
        model.load()
        model.executableForTesting = fake.script.path
        model.isAIFeaturesOn = { true }
        return model
    }

    func saved(_ fake: Fake) -> AgentChatTranscript {
        AgentChatTranscriptStore.load(providerID: AIProviderCLI.codex.rawValue, in: fake.workspace)
    }

    /// Sends the turn and steers `chosen` into it once it is at work, after
    /// `meanwhile`.
    func steer(_ chosen: UUID, in model: NativeAgentChatModel, meanwhile: () throws -> Void = {}) async throws -> (sent: Bool, steered: Bool) {
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let message = try #require(model.queued.first { $0.id == chosen })
        #expect(model.steerWay(for: message) == .steer)
        try meanwhile()
        let (reserved, token) = try #require(model.beginSteer(chosen))
        #expect(model.isReserved(chosen))
        let steered = await model.steer(reserved, token: token, contextualPrompt: reserved.text)
        // Never left waiting on a steer that wasn't written.
        if !steered, model.isRunning { model.cancel() }
        return (await sending.value, steered)
    }

    @Test func aSteerIsSaidInsideItsTurnAndTheSessionIsKept() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let outcome = try await steer(chosen, in: model)
        #expect(outcome == (true, true))
        #expect(fake.sent.contains(#""method":"turn/steer""#))
        #expect(fake.sent.components(separatedBy: #""method":"turn/start""#).count == 2)
        #expect(model.queued.isEmpty)
        let transcript = saved(fake)
        let question = try #require(transcript.messages.first { $0.text == "Build the deck" })
        let steer = try #require(transcript.messages.firstIndex { $0.id == chosen })
        let reply = try #require(transcript.messages.firstIndex { $0.text.contains("Done.") })
        #expect(steer < reply)
        #expect(transcript.events?.contains { $0.id == chosen && $0.turn == question.id && $0.kind == AgentChatTranscript.Event.said } == true)
        // The steer is known as one, and the question isn't: a paired device
        // is told the question, never the steer.
        #expect(model.steerIDs == [chosen])
        #expect(!AgentRemoteHost.followerMessages(model.messages, isRunning: false, runningTurn: nil, steers: model.steerIDs)
            .contains { $0.id == chosen })
        #expect(AgentRemoteHost.followerMessages(model.messages, isRunning: false, runningTurn: nil, steers: model.steerIDs)
            .contains { $0.id == question.id })
        // Nothing came from elsewhere: the session is the conversation.
        #expect(model.sessionIDForTesting == "t1")
        #expect(transcript.sessionID == "t1")
    }

    /// Another Mac's turn, or its undo of an earlier turn, synced in while
    /// a steered turn ran and merged at its end: the session never saw it, so
    /// the turn's end keeps none, and the next message carries on from a
    /// recap.
    @Test(arguments: [false, true])
    func aMergeOrUndoSyncedDuringTheTurnLeavesTheNextMessageARecap(undo: Bool) async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let earlier = UUID(), answer = UUID()
        let start = Date().addingTimeInterval(-600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: UUID(), startedAt: start,
            messages: [
                .init(id: earlier, role: .user, text: "Outline it", date: start),
                .init(id: answer, role: .assistant, text: "Here is an outline.", date: start.addingTimeInterval(1)),
            ],
            events: [
                .init(id: earlier, turn: earlier, date: start, kind: AgentChatTranscript.Event.said, role: .user, text: "Outline it"),
                .init(id: answer, turn: earlier, date: start.addingTimeInterval(1), kind: AgentChatTranscript.Event.said, role: .assistant, text: "Here is an outline."),
            ]
        ), providerID: providerID, in: fake.workspace)
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let outcome = try await steer(chosen, in: model) {
            var onDisk = AgentChatTranscriptStore.load(providerID: providerID, in: fake.workspace)
            if undo {
                onDisk = onDisk.removing(turns: [earlier], at: Date())
            } else {
                let theirs = UUID(), at = Date()
                onDisk.messages.append(.init(id: theirs, role: .user, text: "Add a map", date: at))
                onDisk.events = (onDisk.events ?? []) + [.init(id: theirs, turn: theirs, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Add a map")]
            }
            try AgentChatTranscriptStore.save(onDisk, providerID: providerID, in: fake.workspace)
        }
        #expect(outcome == (true, true))
        #expect(model.queued.isEmpty)
        #expect(model.sessionIDForTesting == nil)
        #expect(saved(fake).sessionID == nil)
    }

    /// A steer still unanswered when its turn completes is missed: it isn't
    /// said in the turn, and it waits again, first, to be the next turn.
    @Test func aSteerUnansweredWhenItsTurnEndsWaitsFirst() async throws {
        let fake = try fake(answerAfterTheTurnEnds: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let outcome = try await steer(chosen, in: model)
        #expect(outcome.sent)
        #expect(!outcome.steered)
        #expect(model.queued.map(\.id) == [chosen, earlier])
        #expect(!model.isReserved(chosen))
        let transcript = saved(fake)
        #expect(!transcript.messages.contains { $0.id == chosen })
        #expect(transcript.events?.contains { $0.id == chosen } != true)
    }

    /// Stop pressed while a steer's prompt is being made: the message goes
    /// back to waiting, first, and nothing is written into the turn.
    @Test func aSteerAfterStopGoesBackToWaitingFirst() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let (reserved, token) = try #require(model.beginSteer(chosen))
        model.cancel()
        #expect(await model.steer(reserved, token: token, contextualPrompt: reserved.text) == false)
        _ = await sending.value
        #expect(!fake.sent.contains("turn/steer"))
        #expect(model.queued.map(\.id) == [chosen, earlier])
    }

    /// A newer conversation from another Mac wins the merge at the turn's
    /// end and carries a session of its own: only the finishing turn's
    /// session is judged, so that one is kept.
    @Test func aReplacementWinningAtTheEndKeepsItsOwnSession() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let model = chat(fake)
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let replacement = UUID(), later = Date().addingTimeInterval(3_600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: replacement, startedAt: later, sessionID: "theirs", sessionInstallID: "another-mac",
            messages: [.init(role: .user, text: "A new chat", date: later)]
        ), providerID: providerID, in: fake.workspace)
        model.cancel()
        _ = await sending.value
        let end = saved(fake)
        #expect(end.conversationID == replacement)
        #expect(end.sessionID == "theirs")
        #expect(end.sessionInstallID == "another-mac")
    }

    /// Another Mac's copy of the conversation, holding a turn made there,
    /// comes in through sync while an ordinary turn runs, one nothing is
    /// steered into. The save at the turn's end takes it in: both Macs' turns
    /// are in the chat and in the file.
    @Test func aCopySyncedInDuringAnUnsteeredTurnIsKeptAtItsEnd() async throws {
        let fake = try fake(endsUnsteered: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let model = chat(fake)
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")

        // The other Mac has the question, asked its own after it, and synced.
        let otherMac = fake.root.appendingPathComponent("Other Mac", isDirectory: true)
        let otherWorkspace = otherMac.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        var copy = saved(fake)
        let theirs = UUID(), at = Date()
        copy.messages.append(.init(id: theirs, role: .user, text: "Add a map", date: at))
        copy.events = (copy.events ?? []) + [.init(id: theirs, turn: theirs, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Add a map")]
        try AgentChatTranscriptStore.save(copy, providerID: providerID, in: otherWorkspace)
        let shared = fake.root.appendingPathComponent("Shared", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: otherMac, to: shared, installID: "another-mac")
        try await LampWorkspaceSync.importPortableWorkspaces(from: shared, into: fake.root)
        try #require(saved(fake).messages.contains { $0.id == theirs })
        #expect(!model.messages.contains { $0.id == theirs }, "the running chat hasn't looked yet")

        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("go").path, contents: nil)
        #expect(await sending.value)
        let end = saved(fake)
        #expect(end.messages.contains { $0.text == "Build the deck" })
        #expect(end.messages.contains { $0.id == theirs })
        #expect(end.messages.contains { $0.text.contains("Done.") })
        #expect(end.events?.contains { $0.id == theirs } == true)
        #expect(model.messages.contains { $0.id == theirs })
        #expect(!fake.sent.contains("turn/steer"))
    }

    /// Codex took the steer, and nothing can be saved (a read-only `.lamp`):
    /// the steer is part of its turn, in the chat, and never waits to be sent
    /// again, whether or not the turn's end can save it.
    @Test func aTakenSteerStaysInTheChatNotWaiting() async throws {
        let fake = try fake(holdsAfterTheSteer: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let lamp = AgentChatTranscriptStore.directory(in: fake.workspace)
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lamp.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lamp.path) }
        let (reserved, token) = try #require(model.beginSteer(chosen))
        #expect(await model.steer(reserved, token: token, contextualPrompt: reserved.text))
        // Mid-run: said in the turn, and off the queue; nothing saved.
        #expect(model.messages.contains { $0.id == chosen })
        #expect(model.queued.isEmpty)
        #expect(!model.isReserved(chosen))
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("go").path, contents: nil)
        _ = await sending.value
        #expect(model.errorMessage != nil)
        #expect(!saved(fake).messages.contains { $0.id == chosen })
        #expect(model.messages.contains { $0.id == chosen })
        #expect(model.queued.isEmpty)
        #expect(!model.queueHeld)
        _ = providerID
    }

    /// While a turn is still being started, before Codex has named it, the
    /// button reads Stop and Send; a Steer pressed as the runner can't take
    /// it is a missed steer, and the message goes first.
    @Test func noSteerBeforeTheRunnerCanTakeIt() async throws {
        let fake = try fake(holdsPreparation: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let earlier = try #require(model.enqueue("Then check the references"))
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { model.isRunning }
        try #require(model.isRunning)
        let message = try #require(model.queued.first { $0.id == chosen })
        #expect(model.steerWay(for: message) == .stopAndSend)
        #expect(model.beginSteer(chosen) == nil)
        #expect(model.queued.map(\.id) == [chosen, earlier])
        #expect(!model.isReserved(chosen))
        model.cancel()
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("let-preparation-go").path, contents: nil)
        _ = await sending.value
    }

    /// A steered turn that used tools has one steps row, under the question
    /// that began it, and every row its own identity.
    @Test func aSteeredTurnHasOneStepsRow() throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let question = UUID(), tool = UUID(), steer = UUID(), reply = UUID()
        let at = Date().addingTimeInterval(-60)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: UUID(), startedAt: at,
            messages: [
                .init(id: question, role: .user, text: "Build the deck", date: at),
                .init(id: steer, role: .user, text: "Use the blue theme", date: at.addingTimeInterval(2)),
                .init(id: reply, role: .assistant, text: "Done.", date: at.addingTimeInterval(3)),
            ],
            events: [
                .init(id: question, turn: question, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Build the deck"),
                .init(id: tool, turn: question, date: at.addingTimeInterval(1), kind: AgentChatTranscript.Event.tool, name: "Read"),
                .init(id: steer, turn: question, date: at.addingTimeInterval(2), kind: AgentChatTranscript.Event.said, role: .user, text: "Use the blue theme"),
                .init(id: reply, turn: question, date: at.addingTimeInterval(3), kind: AgentChatTranscript.Event.said, role: .assistant, text: "Done."),
            ]
        ), providerID: AIProviderCLI.codex.rawValue, in: fake.workspace)
        let model = chat(fake)
        let ids = model.messages.map(\.id)
        #expect(Set(ids).count == ids.count)
        let steps = model.messages.filter { if case .steps = $0.content { true } else { false } }
        #expect(steps.count == 1)
        // Under the question, before the steer.
        let stepsAt = try #require(ids.firstIndex(of: steps[0].id))
        #expect(ids.firstIndex(of: question)! < stepsAt && stepsAt < ids.firstIndex(of: steer)!)
    }

    /// Steer is offered only once Codex has named the running turn: the
    /// runner is in place while the turn starts, but has nowhere to send a
    /// steer until then, and the button reads Stop and Send.
    @Test func steerWaitsForCodexToNameTheTurn() async throws {
        let fake = try fake(holdsTheTurnStart: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        // Asked for the turn, and not yet told its name.
        try await waitUntil { fake.sent.contains(#""method":"turn/start""#) }
        try #require(fake.sent.contains(#""method":"turn/start""#))
        let message = try #require(model.queued.first { $0.id == chosen })
        #expect(model.steerWay(for: message) == .stopAndSend)
        #expect(!model.steeringReady)
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("let-turn-start-go").path, contents: nil)
        try await waitUntil { model.steeringReady }
        #expect(model.steerWay(for: message) == .steer)
        model.cancel()
        _ = await sending.value
        #expect(!model.steeringReady)
    }

    /// Something from another Mac was merged in while the turn ran, so its
    /// session doesn't survive, and the save at its end fails (a read-only
    /// `.lamp`): the next message carries on from a recap all the same.
    @Test func aSessionThatDoesntSurviveIsDroppedThoughTheLastSaveFails() async throws {
        let fake = try fake(holdsAfterTheSteer: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let lamp = AgentChatTranscriptStore.directory(in: fake.workspace)
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        var onDisk = AgentChatTranscriptStore.load(providerID: providerID, in: fake.workspace)
        let theirs = UUID(), at = Date()
        onDisk.messages.append(.init(id: theirs, role: .user, text: "Add a map", date: at))
        onDisk.events = (onDisk.events ?? []) + [.init(id: theirs, turn: theirs, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Add a map")]
        try AgentChatTranscriptStore.save(onDisk, providerID: providerID, in: fake.workspace)
        let (reserved, token) = try #require(model.beginSteer(chosen))
        #expect(await model.steer(reserved, token: token, contextualPrompt: reserved.text))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lamp.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lamp.path) }
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("go").path, contents: nil)
        #expect(await sending.value)
        #expect(model.errorMessage != nil)
        #expect(model.sessionIDForTesting == nil)
    }

    /// A steer Codex answered in its turn, settled by the turn's end before
    /// the steer itself hears, whose merge then takes in another Mac's newer
    /// conversation: the end's save was made, the steer went with its turn,
    /// and it isn't sent again.
    @Test func aSteerSettledByTheTurnsEndIsNotSentAgain() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let model = chat(fake)
        // Written before the chat had a conversation: it has none of its own.
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let replacement = UUID(), later = Date().addingTimeInterval(3_600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: replacement, startedAt: later, messages: [.init(role: .user, text: "A new chat", date: later)]
        ), providerID: providerID, in: fake.workspace)
        // The turn's end settles the steer before the steer itself hears.
        model.steerAnswerHeldForTesting = { [model] in
            while model.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
        }
        let (reserved, token) = try #require(model.beginSteer(chosen))
        _ = await model.steer(reserved, token: token, contextualPrompt: reserved.text)
        _ = await sending.value
        #expect(model.conversationID == replacement)
        #expect(model.queued.isEmpty)
        #expect(!model.isReserved(chosen))
        #expect(AgentChatQueueStore.load(providerID: providerID, in: fake.workspace).messages.isEmpty)
    }

    /// Another Mac writes to the chat after a steer was taken: the turn's
    /// end saves the steer with the reply, and its merge takes the edit in.
    @Test func anEditDuringASteeredTurnIsTakenInAtTheEnd() async throws {
        let fake = try fake(holdsAfterTheSteer: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        let (reserved, token) = try #require(model.beginSteer(chosen))
        #expect(await model.steer(reserved, token: token, contextualPrompt: reserved.text))
        var onDisk = saved(fake)
        let theirs = UUID(), at = Date()
        onDisk.messages.append(.init(id: theirs, role: .user, text: "Add a map", date: at))
        onDisk.events = (onDisk.events ?? []) + [.init(id: theirs, turn: theirs, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Add a map")]
        try AgentChatTranscriptStore.save(onDisk, providerID: providerID, in: fake.workspace)
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("go").path, contents: nil)
        #expect(await sending.value)
        let end = saved(fake)
        #expect(end.messages.contains { $0.id == theirs })
        #expect(end.messages.contains { $0.id == chosen })
        #expect(end.messages.contains { $0.text.contains("Done.") })
        #expect(model.messages.contains { $0.id == theirs })
    }

    /// Codex says a steer's `userMessage` item, under the steer's id and in
    /// this turn, and the turn completes with no answer to the steer: the
    /// item is the receipt. The steer is said in the turn and saved with it,
    /// and isn't sent again as a turn of its own.
    @Test func aSteersItemWithNoAnswerIsTaken() async throws {
        let fake = try fake(answersByItemOnly: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = chat(fake)
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let outcome = try await steer(chosen, in: model)
        #expect(outcome == (true, true))
        #expect(model.queued.isEmpty)
        let transcript = saved(fake)
        let question = try #require(transcript.messages.first { $0.text == "Build the deck" })
        #expect(transcript.events?.contains { $0.id == chosen && $0.turn == question.id } == true)
        #expect(fake.sent.components(separatedBy: #""method":"turn/start""#).count == 2)
    }

    /// A turn stopped with a steer as its last message: the chat list a
    /// paired device reads previews the conversation as the device is told
    /// it, never the steer it can't find there.
    @Test func theDevicesChatListNeverPreviewsASteer() {
        let question = UUID(), steer = UUID(), at = Date(timeIntervalSince1970: 1_800_000_000)
        let transcript = AgentChatTranscript(
            conversationID: UUID(), startedAt: at,
            messages: [
                .init(id: question, role: .user, text: "Build the deck", date: at),
                .init(id: steer, role: .user, text: "Use the blue theme", date: at.addingTimeInterval(5)),
            ],
            events: [
                .init(id: question, turn: question, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Build the deck"),
                .init(id: steer, turn: question, date: at.addingTimeInterval(5), kind: AgentChatTranscript.Event.said, role: .user, text: "Use the blue theme"),
            ]
        )
        #expect(transcript.steerIDs == [steer])
        let codex = LampAgentRemoteHosting.Provider(id: "codex", name: "Codex")
        let summary = LampAgentRemoteHosting.summary(
            chatID: UUID(), transcripts: [.init(provider: codex, transcript: transcript)], continuing: codex, isRunning: false
        )
        #expect(summary?.preview == "Build the deck")
        #expect(summary?.updatedAt == at)
    }

    /// The turn is stopped before any reply, and meanwhile another Mac
    /// carried the conversation on from the saved question: its copy holds
    /// all of this one and its own session, which the merge keeps. Only this
    /// run's own session is judged at the end, so that Mac's is kept.
    @Test func aSessionTheMergeTookFromAnotherMacIsKept() async throws {
        let fake = try fake(holdsTheTurnStart: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let model = chat(fake)
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { fake.sent.contains(#""method":"turn/start""#) }
        try #require(fake.sent.contains(#""method":"turn/start""#))
        var theirs = saved(fake)
        let reply = UUID(), at = Date().addingTimeInterval(1)
        let question = try #require(theirs.messages.first)
        theirs.messages.append(.init(id: reply, role: .assistant, text: "Built on the other Mac.", date: at))
        theirs.events = (theirs.events ?? []) + [.init(id: reply, turn: question.id, date: at, kind: AgentChatTranscript.Event.said, role: .assistant, text: "Built on the other Mac.")]
        theirs.sessionID = "theirs"
        theirs.sessionInstallID = "another-mac"
        try AgentChatTranscriptStore.save(theirs, providerID: providerID, in: fake.workspace)
        model.cancel()
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("let-turn-start-go").path, contents: nil)
        _ = await sending.value
        let end = saved(fake)
        #expect(end.messages.contains { $0.id == reply })
        #expect(end.sessionID == "theirs")
        #expect(end.sessionInstallID == "another-mac")
    }

    /// Another Mac's newer conversation wins the turn's first save: the turn
    /// runs on in the conversation it was sent in, which the chat no longer
    /// shows. A message waiting in the conversation shown was never written
    /// to that turn's, so it isn't steered into it.
    @Test func noSteerIntoATurnOfAConversationNoLongerShown() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let url = AgentChatTranscriptStore.url(providerID: providerID, in: fake.workspace)
        let start = Date().addingTimeInterval(-600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: UUID(), startedAt: start, messages: [.init(role: .user, text: "Outline it", date: start)]
        ), providerID: providerID, in: fake.workspace)
        // A whole second, so the date put back below is the very one known.
        let known = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: known], ofItemAtPath: url.path)
        let model = chat(fake)
        let sentIn = try #require(model.conversationID)
        // Another Mac's replacement, newer, landing unseen before the save:
        // the file's date left as the chat knows it.
        let replacement = UUID(), later = Date().addingTimeInterval(3_600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: replacement, startedAt: later, messages: [.init(role: .user, text: "A new chat", date: later)]
        ), providerID: providerID, in: fake.workspace)
        try FileManager.default.setAttributes([.modificationDate: known], ofItemAtPath: url.path)
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: sentIn) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working", "\(model.errorMessage ?? "-")")
        try #require(model.conversationID == replacement)
        let waiting = try #require(model.enqueue("Use the blue theme"))
        let message = try #require(model.queued.first { $0.id == waiting })
        #expect(model.steerWay(for: message) == .stopAndSend)
        #expect(model.beginSteer(waiting) == nil)
        #expect(model.queued.map(\.id) == [waiting])
        model.cancel()
        _ = await sending.value
        #expect(!fake.sent.contains("turn/steer"))
    }

    /// A turn's end judged its session lost (another Mac's turn merged in),
    /// and its save failed. The copy on disk still names that session; a
    /// reload of it doesn't bring it back, so the next message carries on
    /// from a recap.
    @Test func aLostSessionStaysLostAcrossAReload() async throws {
        let fake = try fake(holdsAfterTheSteer: true)
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let providerID = AIProviderCLI.codex.rawValue
        let lamp = AgentChatTranscriptStore.directory(in: fake.workspace)
        let conversation = UUID(), earlier = UUID(), answer = UUID()
        let start = Date().addingTimeInterval(-600)
        try AgentChatTranscriptStore.save(AgentChatTranscript(
            conversationID: conversation, startedAt: start, sessionID: "t1",
            messages: [
                .init(id: earlier, role: .user, text: "Outline it", date: start),
                .init(id: answer, role: .assistant, text: "Here is an outline.", date: start.addingTimeInterval(1)),
            ],
            events: [
                .init(id: earlier, turn: earlier, date: start, kind: AgentChatTranscript.Event.said, role: .user, text: "Outline it"),
                .init(id: answer, turn: earlier, date: start.addingTimeInterval(1), kind: AgentChatTranscript.Event.said, role: .assistant, text: "Here is an outline."),
            ]
        ), providerID: providerID, in: fake.workspace)
        let model = chat(fake)
        #expect(model.sessionIDForTesting == "t1")
        let chosen = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        try await waitUntil { !model.arrivingReply.isEmpty }
        try #require(model.arrivingReply == "Working")
        #expect(fake.sent.contains(#""method":"thread/resume""#))
        var onDisk = saved(fake)
        let theirs = UUID(), at = Date()
        onDisk.messages.append(.init(id: theirs, role: .user, text: "Add a map", date: at))
        onDisk.events = (onDisk.events ?? []) + [.init(id: theirs, turn: theirs, date: at, kind: AgentChatTranscript.Event.said, role: .user, text: "Add a map")]
        try AgentChatTranscriptStore.save(onDisk, providerID: providerID, in: fake.workspace)
        #expect(saved(fake).sessionID == "t1")
        let (reserved, token) = try #require(model.beginSteer(chosen))
        #expect(await model.steer(reserved, token: token, contextualPrompt: reserved.text))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lamp.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lamp.path) }
        FileManager.default.createFile(atPath: fake.root.appendingPathComponent("go").path, contents: nil)
        _ = await sending.value
        #expect(model.sessionIDForTesting == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lamp.path)
        model.reloadIfChangedOnDisk()
        #expect(model.messages.contains { $0.id == theirs })
        #expect(model.sessionIDForTesting == nil)
    }
}
