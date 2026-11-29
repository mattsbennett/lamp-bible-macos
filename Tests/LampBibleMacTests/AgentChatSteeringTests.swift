import Foundation
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A waiting message's one button while a reply runs: Stop and Send.
struct AgentChatSteeringTests {
    @Test func offeredOnlyWhileTheReplyCanBeStoppedForIt() {
        let open = AgentChatSteering.Conditions(
            running: true, stopping: false, quitting: false, aiFeaturesOn: true, heldByTerminal: false,
            sameConversation: true, anotherBeingSent: false
        )
        #expect(AgentChatSteering.isOffered(provider: .codex, open))
        #expect(AgentChatSteering.label == "Stop and Send")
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

/// Stop and Send against a fake Codex app-server, with no pane open: the
/// reply is interrupted, as Stop interrupts it, nothing is written into the
/// running turn, and the chosen message waits at the front of the queue, not
/// lost and not sent without a pane, until the chat is next opened, which
/// sends it first.
@MainActor
@Suite(.serialized)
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
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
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
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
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
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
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
