import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

struct AgentChatTranscriptTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(
        _ role: AgentChatTranscript.Role,
        _ text: String,
        at offset: TimeInterval
    ) -> AgentChatTranscript.Message {
        AgentChatTranscript.Message(role: role, text: text, date: base.addingTimeInterval(offset))
    }

    @Test func queueStoreFilesAreNotTranscriptFiles() {
        #expect(!AgentChatTranscriptStore.isTranscriptFilename(
            AgentChatQueueStore.url(providerID: "claude", in: URL(fileURLWithPath: "/w")).lastPathComponent
        ))
    }

    /// The chat history's list orders writings by their transcripts' dates
    /// and names their providers; a queue in the same folder, newer than
    /// every transcript, neither moves a writing up nor reads as a provider.
    @Test func theHistoryListIgnoresAQueueFile() throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        func writing(_ id: String, transcriptAt: Double, queueAt: Double? = nil) throws {
            let workspace = LampWritingWorkspace.root(libraryRootURL: library).appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try id.write(to: workspace.appendingPathComponent(LampWritingWorkspace.identifierFilename), atomically: true, encoding: .utf8)
            try AgentChatTranscriptStore.save(
                AgentChatTranscript(messages: [message(.user, "Outline \(id)", at: transcriptAt)]), providerID: "codex", in: workspace
            )
            try FileManager.default.setAttributes(
                [.modificationDate: base.addingTimeInterval(transcriptAt)],
                ofItemAtPath: AgentChatTranscriptStore.url(providerID: "codex", in: workspace).path
            )
            guard let queueAt else { return }
            try AgentChatQueueStore.save(
                AgentChatQueue(messages: [AgentChatQueue.Message(text: "Use the blue theme")]), providerID: "codex", in: workspace
            )
            try FileManager.default.setAttributes(
                [.modificationDate: base.addingTimeInterval(queueAt)],
                ofItemAtPath: AgentChatQueueStore.url(providerID: "codex", in: workspace).path
            )
        }
        try writing("w-a", transcriptAt: 10, queueAt: 100)
        try writing("w-b", transcriptAt: 50)
        #expect(LampAgentChatHistory.list(libraryRootURL: library, kind: "writing", limit: 1).map(\.chatID) == ["writing:w-b"])
        let both = LampAgentChatHistory.list(libraryRootURL: library, kind: "writing")
        #expect(both.map(\.chatID) == ["writing:w-b", "writing:w-a"])
        #expect(both.allSatisfy { $0.providers == ["codex"] })
    }
}

struct AgentChatContinuationTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(
        _ role: AgentChatTranscript.Role,
        _ text: String
    ) -> AgentChatTranscript.Message {
        AgentChatTranscript.Message(role: role, text: text, date: base)
    }

    @Test func aFreshConversationIsSentAsIs() {
        #expect(AgentChatContinuation.prompt(continuing: [], with: "Hello") == "Hello")
    }

    @Test func theRecapCarriesEarlierTurnsInOrderBeforeTheNewMessage() {
        let prompt = AgentChatContinuation.prompt(
            continuing: [message(.user, "Tighten the opening"), message(.assistant, "Done — cut 40 words.")],
            with: "Now add a closing prayer"
        )

        let user = prompt.range(of: "User: Tighten the opening")
        let assistant = prompt.range(of: "Assistant: Done — cut 40 words.")
        let newMessage = prompt.range(of: "Now add a closing prayer")
        #expect(user != nil && assistant != nil && newMessage != nil)
        #expect(user!.lowerBound < assistant!.lowerBound)
        #expect(assistant!.lowerBound < newMessage!.lowerBound)
        #expect(prompt.contains("reread them"))
        #expect(prompt.hasSuffix("Now add a closing prayer"))
    }

    @Test func theOldestTurnsAreDroppedFirstWhenTheBudgetRunsOut() {
        let earlier = (1...10).map { message(.user, "turn \($0) " + String(repeating: "x", count: 80)) }

        let prompt = AgentChatContinuation.prompt(continuing: earlier, with: "next", characterBudget: 300)

        #expect(prompt.contains("turn 10"))
        #expect(!prompt.contains("turn 1 "))
        #expect(prompt.contains("earlier messages omitted]"))
    }

    @Test func anOversizedLatestMessageKeepsItsEnd() {
        let long = "beginning " + String(repeating: "x", count: 1_000) + " ending"

        let prompt = AgentChatContinuation.prompt(
            continuing: [message(.assistant, long)],
            with: "next",
            characterBudget: 200
        )

        #expect(prompt.contains("ending"))
        #expect(!prompt.contains("beginning"))
    }
}

struct AgentChatResumeFailureTests {
    // Captured from each CLI asked to resume a session it doesn't have.
    private let claude = """
    No conversation found with session ID: 0b6f1c2e-0000-4000-8000-000000000001
    {"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":0,"session_id":"0b6f1c2e-0000-4000-8000-000000000001","errors":["No conversation found with session ID: 0b6f1c2e-0000-4000-8000-000000000001"]}
    """
    private let codex = "Error: thread/resume: thread/resume failed: no rollout found for thread id 0b6f1c2e-0000-4000-8000-000000000001 (code -32600)"
    private let openCode = "\u{1B}[91m\u{1B}[1mError: \u{1B}[0mSession not found"

    @Test func eachProvidersMissingSessionIsRecognised() {
        #expect(AgentChatResumeFailure.indicatesMissingSession(in: claude))
        #expect(AgentChatResumeFailure.indicatesMissingSession(in: codex))
        #expect(AgentChatResumeFailure.indicatesMissingSession(in: openCode))
    }

    @Test func otherFailuresKeepTheSession() {
        // These leave the session intact; starting over would discard the
        // provider's fuller record of it for nothing.
        #expect(!AgentChatResumeFailure.indicatesMissingSession(in: "Error: Invalid API key · Please run /login"))
        #expect(!AgentChatResumeFailure.indicatesMissingSession(in: "stream disconnected before completion: error sending request"))
        #expect(!AgentChatResumeFailure.indicatesMissingSession(in: "Rate limit reached"))
    }

    @Test func claudesEarlyFailureIsReportedRatherThanSwallowed() {
        let summary = AgentChatRunSummary.summarize(output: claude, provider: .claude)

        #expect(summary.response.isEmpty)
        #expect(summary.failure == "No conversation found with session ID: 0b6f1c2e-0000-4000-8000-000000000001")
    }
}
