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
        #expect(AgentChatSteering.isOffered(open))
        #expect(AgentChatSteering.label == "Stop and Send")
        let closing: [WritableKeyPath<AgentChatSteering.Conditions, Bool>: Bool] = [
            \.running: false, \.stopping: true, \.quitting: true, \.aiFeaturesOn: false,
            \.heldByTerminal: true, \.sameConversation: false, \.anotherBeingSent: true,
        ]
        for (path, value) in closing {
            var shut = open
            shut[keyPath: path] = value
            #expect(!AgentChatSteering.isOffered(shut), "\(path)")
        }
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
/// running turn, and the chosen message goes as the next turn when the reply
/// has ended, sent by the chat itself.
@MainActor
@Suite(.serialized)
struct AgentChatStopAndSendTests {
    @Test func stopAndSendWritesNothingToTheRunningTurnAndSendsTheMessageNext() async throws {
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
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":2,"result":{"thread":{"id":"t1"}}}'"#,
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
        #expect(model.queued.map(\.id) == [chosen, earlier])
        #expect(await sending.value)
        // Interrupted, as Stop interrupts; nothing else went to that turn.
        #expect(read(first).contains(#""method":"turn/interrupt""#))
        #expect(!read(first).contains("turn/steer"))
        #expect(!read(first).contains("Use the blue theme"))
        #expect(read(first).components(separatedBy: #""method":"turn/start""#).count == 2)
        // And with no pane open, the chat sends the chosen message next.
        for _ in 0..<200 where !read(next).contains("Use the blue theme") || model.isRunning {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(read(next).contains("Use the blue theme"))
        #expect(model.queued.map(\.id) == [earlier])
        // Each question its own turn: none said inside another.
        let questions = model.events.filter { $0.kind == AgentChatTranscript.Event.said && $0.role == .user }
        #expect(questions.map(\.text) == ["Build the deck", "Use the blue theme"])
        #expect(Set(questions.map(\.turn)).count == 2)
    }
}
