import Foundation
import LampBibleMacSupport
import Testing

/// Forking a reader chat on disk.
struct ReaderChatForkTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-fork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aForkIsItsOwnChatAndLeavesTheOriginalAlone() throws {
        let library = try root()
        defer { try? FileManager.default.removeItem(at: library) }
        let original = UUID()
        let workspace = ReaderChatWorkspaceStore.workspaceURL(
            libraryRootURL: library, chatID: original
        )
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let first = UUID(), second = UUID()
        func said(_ turn: UUID, _ at: Double, _ role: AgentChatTranscript.Role, _ text: String)
            -> AgentChatTranscript.Event
        {
            AgentChatTranscript.Event(
                turn: turn, date: Date(timeIntervalSince1970: at),
                kind: AgentChatTranscript.Event.said, role: role, text: text
            )
        }
        let transcript = AgentChatTranscript(
            conversationID: UUID(), sessionID: "session-1", sessionInstallID: "install-1",
            events: [
                said(first, 10, .user, "Who wrote Hebrews?"),
                said(first, 11, .assistant, "Nobody knows."),
                said(second, 20, .user, "And Priscilla?"),
            ]
        )
        try AgentChatTranscriptStore.save(transcript, providerID: "claude", in: workspace)

        let forkID = try #require(try ReaderChatWorkspaceStore.fork(
            chat: original, at: first, providerID: "claude", libraryRootURL: library
        ))
        let forked = AgentChatTranscriptStore.load(
            providerID: "claude",
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: forkID)
        )
        #expect(forked.turns.map(\.question) == ["Who wrote Hebrews?"])
        #expect(forked.sessionID == nil, "a provider session cannot be in two conversations")

        let untouched = AgentChatTranscriptStore.load(providerID: "claude", in: workspace)
        #expect(untouched.turns.count == 2)
        #expect(untouched.sessionID == "session-1")

        // And it is a chat the reader can see and take up, not a loose file.
        #expect(
            ReaderChatWorkspaceStore.chats(libraryRootURL: library).map(\.id).contains(forkID)
        )

        #expect(
            try ReaderChatWorkspaceStore.fork(
                chat: original, at: UUID(), providerID: "claude", libraryRootURL: library
            ) == nil,
            "a turn the conversation does not have"
        )
    }
}

/// Messages written while a reply was still arriving.
///
/// A thought arrives mid-answer, usually *because* of the answer. With
/// nowhere to put it the reader either interrupts the run or holds it until
/// the reply lands, and the second is how a question gets lost.
struct AgentChatQueueTests {
    @Test func whitespaceIsNotAMessage() {
        var queue = AgentChatQueue()
        queue.add("Check Romans 8:1")
        queue.add("   ")
        queue.add("And the Greek for 'condemnation'")
        #expect(queue.messages.map(\.text) == ["Check Romans 8:1", "And the Greek for 'condemnation'"])
    }

    @Test func aWaitingMessageCanBeRewordedOrTakenBack() throws {
        var queue = AgentChatQueue()
        queue.add("Waht about Apollos")
        let id = try #require(queue.messages.first?.id)

        queue.update(id, text: "What about Apollos?")
        #expect(queue.messages.first?.text == "What about Apollos?")

        // Clearing the words is how a person takes one back.
        queue.update(id, text: "   ")
        #expect(queue.messages.isEmpty)
    }

    @Test func oneCanBeSentSooner() throws {
        var queue = AgentChatQueue()
        queue.add("first")
        queue.add("second")
        let second = try #require(queue.messages.last?.id)

        queue.sendSooner(second)
        #expect(queue.messages.map(\.text) == ["second", "first"])
        queue.sendSooner(second)
        #expect(queue.messages.map(\.text) == ["second", "first"], "already first, and stays")
    }

    /// A queued message is something the person wrote and expects to be
    /// sent, so it outlives the app rather than the pane.
    @Test func whatIsWaitingSurvivesTheApp() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        var queue = AgentChatQueue()
        queue.add("Check Romans 8:1")
        try AgentChatQueueStore.save(queue, providerID: "claude", in: workspace)
        #expect(
            AgentChatQueueStore.load(providerID: "claude", in: workspace).messages.map(\.text)
                == ["Check Romans 8:1"]
        )

        // Worked through, it leaves no file — so a queue that has been
        // emptied does not read as one that was never written.
        queue.remove(try #require(queue.messages.first).id)
        try AgentChatQueueStore.save(queue, providerID: "claude", in: workspace)
        #expect(!FileManager.default.fileExists(
            atPath: AgentChatQueueStore.url(providerID: "claude", in: workspace).path
        ))
        #expect(AgentChatQueueStore.load(providerID: "claude", in: workspace).messages.isEmpty)
    }
}

/// Finding a conversation again.
///
/// "What did I conclude about Romans 8 last month?" — the chat list is read
/// by its opening line, which answers that only when the conversation began
/// with it.
struct ReaderChatSearchTests {
    private func library() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func chat(
        _ id: UUID, in library: URL, _ exchanges: [(AgentChatTranscript.Role, String, Double)]
    ) throws {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let messages = exchanges.map {
            AgentChatTranscript.Message(
                role: $0.0, text: $0.1, date: Date(timeIntervalSince1970: $0.2)
            )
        }
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(conversationID: UUID(), messages: messages),
            providerID: "claude", in: workspace
        )
    }

    @Test func bothSidesOfTheConversationAreSearched() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let asked = UUID(), answered = UUID(), unrelated = UUID()

        try chat(asked, in: library, [(.user, "What is Romans 8 about?", 10), (.assistant, "Life in the Spirit.", 11)])
        // Here the words are the agent's: a search that found only the
        // reader's own would make them remember how they had asked.
        try chat(answered, in: library, [(.user, "Say more", 20), (.assistant, "Paul turns to Romans 8 next.", 21)])
        try chat(unrelated, in: library, [(.user, "Who wrote Hebrews?", 30)])

        let found = ReaderChatWorkspaceStore.search("romans 8", libraryRootURL: library)
        #expect(Set(found.map(\.id)) == [asked, answered], "case does not matter")
        #expect(!found.map(\.id).contains(unrelated))

        let byReader = try #require(found.first { $0.id == asked })
        #expect(byReader.saidByReader)
        #expect(byReader.snippet == "What is Romans 8 about?")
        let byAgent = try #require(found.first { $0.id == answered })
        #expect(!byAgent.saidByReader)
        #expect(byAgent.snippet == "Paul turns to Romans 8 next.")
    }

    /// The line it was said in, not the whole reply: showing paragraphs to
    /// say where one word is buries the answer in the evidence.
    @Test func theSnippetIsTheLineTheWordsAreIn() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let id = UUID()
        try chat(id, in: library, [
            (.assistant, "First, some background.\nGethsémané is across the Kidron.\nThen the arrest.", 10),
        ])

        // Accents do not matter either.
        let found = ReaderChatWorkspaceStore.search("gethsemane", libraryRootURL: library)
        #expect(found.map(\.snippet) == ["Gethsémané is across the Kidron."])
    }

    @Test func nothingIsSearchedForNothing() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        try chat(UUID(), in: library, [(.user, "Anything", 10)])
        #expect(ReaderChatWorkspaceStore.search("   ", libraryRootURL: library).isEmpty)
    }
}

/// What a Codex review of the chat work found, held so it stays found.
struct AgentChatRecordFixTests {
    /// A fork takes the chat's choices with it. Without them it opens
    /// against whatever the app currently defaults to — and a conversation
    /// forked from a Claude thread shown against OpenCode is an empty pane,
    /// because the conversation it holds is Claude's.
    @Test func aForkKeepsTheProviderItWasHeldBy() throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("fork-choices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }

        let original = UUID()
        let workspace = ReaderChatWorkspaceStore.workspaceURL(
            libraryRootURL: library, chatID: original
        )
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let turn = UUID()
        try AgentChatTranscriptStore.save(
            AgentChatTranscript(
                conversationID: UUID(),
                events: [AgentChatTranscript.Event(
                    id: turn, turn: turn, date: Date(timeIntervalSince1970: 10),
                    kind: AgentChatTranscript.Event.said, role: .user, text: "Ask"
                )]
            ),
            providerID: "claude", in: workspace
        )
        var choices = AgentChatChoices()
        choices.set("claude", for: AgentChatChoices.providerKey)
        try AgentChatChoicesStore.save(choices, in: workspace)

        let forkID = try #require(try ReaderChatWorkspaceStore.fork(
            chat: original, at: turn, providerID: "claude", libraryRootURL: library
        ))
        let forked = AgentChatChoicesStore.load(
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: forkID)
        )
        #expect(forked.value(for: AgentChatChoices.providerKey) == "claude")
    }
}

/// What a review of the fixes found, held so it stays found.
struct AgentChatQueueDurabilityTests {
    /// A queued message is sent under **its own id**, so the transcript
    /// carrying that id is what says it was taken.
    ///
    /// Without this, a quit between the question reaching the transcript
    /// and the queue being rewritten left it waiting, and the next launch
    /// sent it again — a second copy of a question, or for a writing agent
    /// a second run of whatever it was asked to do.
    @Test func aMessageAlreadyInTheConversationStopsWaiting() throws {
        var queue = AgentChatQueue()
        queue.add("Check Romans 8:1")
        queue.add("And the Greek")
        let sent = try #require(queue.messages.first)
        let stillWaiting = try #require(queue.messages.last)

        let transcript = AgentChatTranscript(messages: [
            AgentChatTranscript.Message(
                id: sent.id, role: .user, text: "Check Romans 8:1",
                date: Date(timeIntervalSince1970: 10)
            ),
        ])
        queue.removeAlreadySaid(in: transcript)
        #expect(queue.messages.map(\.id) == [stillWaiting.id])

        // A conversation that holds nothing of the queue leaves it alone,
        // rather than reading an empty transcript as "all sent".
        var untouched = AgentChatQueue()
        untouched.add("Nothing has been sent")
        untouched.removeAlreadySaid(in: AgentChatTranscript())
        #expect(untouched.messages.count == 1)
    }
}
