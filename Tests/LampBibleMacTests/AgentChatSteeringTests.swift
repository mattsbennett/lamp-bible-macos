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

/// Stop and Send against a fake Codex app-server: the reply is interrupted,
/// as Stop interrupts it, and nothing is written into the running turn.
@MainActor
@Suite(.serialized)
struct AgentChatStopAndSendTests {
    @Test func stopAndSendWritesNothingToTheRunningProvider() async throws {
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
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":2,"result":{"thread":{"id":"t1"}}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            // Working until interrupted.
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/interrupt"'*) break;; esac; done"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"interrupted"}}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        model.isAIFeaturesOn = { true }
        let first = try #require(model.enqueue("Then check the references"))
        let later = try #require(model.enqueue("Use the blue theme"))
        let sending = Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
        func sent() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        for _ in 0..<100 where !sent().contains("turn/start") { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        let message = try #require(model.queued.first { $0.id == later })
        #expect(model.offersStopAndSend(for: message))
        model.stopAndSend(later)
        #expect(model.queued.map(\.id) == [later, first])
        #expect(await sending.value)
        // Interrupted, as Stop interrupts; nothing else went to the turn.
        #expect(sent().contains(#""method":"turn/interrupt""#))
        #expect(!sent().contains("turn/steer"))
        #expect(!sent().contains("Use the blue theme"))
        #expect(sent().components(separatedBy: #""method":"turn/start""#).count == 2)
        // Nothing said inside the turn but its question.
        #expect(model.events.filter { $0.kind == AgentChatTranscript.Event.said && $0.role == .user }.map(\.text) == ["Build the deck"])
    }
}
