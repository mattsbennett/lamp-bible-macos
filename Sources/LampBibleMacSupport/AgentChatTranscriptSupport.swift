import Foundation
import LampCore

public typealias AgentChatTranscript = LampAgentChatTranscript
public typealias AgentChatTranscriptStore = LampAgentChatTranscriptStore
public typealias AgentChatTranscriptMerge = LampAgentChatTranscriptMerge
public typealias AgentChatFileNames = LampAgentChatFileNames

/// Messages written while a reply was still arriving, waiting their turn.
///
/// A thought arrives mid-answer — a verse to check, a follow-up the reply
/// has just prompted. Without somewhere to put it the reader either
/// interrupts the run or holds the thought until the reply lands, and the
/// second is how a question gets lost.
///
/// Kept beside the transcript rather than in memory, because a queued
/// message is something the person wrote and expects to be sent: losing it
/// when the app quits would be losing their words, not their place.
public struct AgentChatQueue: Codable, Equatable, Sendable {
    public struct Message: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public var text: String
        public let written: Date
        /// The conversation it was written in.
        ///
        /// A New Chat here throws away what was waiting — those messages
        /// were written to the conversation being put away, and sending
        /// them into its replacement answers a question nobody asked
        /// there. A New Chat made on **another** Mac arrives as a
        /// different conversation through sync, where there is nothing to
        /// throw anything away, so the same messages were drained into it
        /// after a relaunch. Written down, they can be told apart.
        ///
        /// Missing on anything queued before this was recorded, which
        /// belongs to whatever conversation is open: that is what it meant
        /// then, and reading it any other way would drop someone's words.
        public var conversation: UUID?

        public init(
            id: UUID = UUID(),
            text: String,
            written: Date = Date(),
            conversation: UUID? = nil
        ) {
            self.id = id
            self.text = text
            self.written = written
            self.conversation = conversation
        }
    }

    public var messages: [Message]

    public init(messages: [Message] = []) {
        self.messages = messages
    }

    /// Adds a message, ignoring one that is only whitespace.
    public mutating func add(_ text: String, conversation: UUID? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        messages.append(Message(text: trimmed, conversation: conversation))
    }

    /// Drops what was written to a conversation that is no longer here.
    ///
    /// For a New Chat that arrived from another Mac: the conversation
    /// those messages were written to has been put away, and this is the
    /// same answer the local New Chat gives, reached when the clearing
    /// happened somewhere else.
    public mutating func removeWrittenElsewhere(than conversation: UUID?) {
        guard let conversation else { return }
        messages.removeAll { $0.conversation.map { $0 != conversation } ?? false }
    }

    public mutating func remove(_ id: UUID) {
        messages.removeAll { $0.id == id }
    }

    /// Drops anything the conversation already holds.
    ///
    /// A queued message is sent under **its own id**, so the transcript
    /// carrying that id is what says it was taken. Without this, a quit
    /// between the question reaching the transcript and the queue being
    /// written would leave it waiting, and the next launch would send it
    /// again — a second copy of a question, or for a writing agent a second
    /// run of whatever it was asked to do.
    public mutating func removeAlreadySaid(in transcript: AgentChatTranscript) {
        let said = Set(transcript.messages.map(\.id))
        guard !said.isEmpty else { return }
        messages.removeAll { said.contains($0.id) }
    }

    /// Rewrites a waiting message, or drops it where the rewrite empties it:
    /// clearing the words is how a person takes one back.
    public mutating func update(_ id: UUID, text: String) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            messages.remove(at: index)
        } else {
            messages[index].text = trimmed
        }
    }

    /// Moves one message a place earlier.
    ///
    /// A place at a time rather than a drag: what is waiting was written
    /// during one reply, so the queue is short by nature, and a drag target
    /// in a strip this size is harder to hit than a button.
    public mutating func sendSooner(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }), index > 0 else { return }
        messages.swapAt(index, index - 1)
    }

    /// Moves one message to the front, for Stop and Send: it is the next
    /// one sent when the stopped turn ends.
    public mutating func sendFirst(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }), index > 0 else { return }
        messages.insert(messages.remove(at: index), at: 0)
    }

}

public enum AgentChatQueueStore {
    public static let filenamePrefix = AgentChatFileNames.queuePrefix

    public static func url(providerID: String, in workspace: URL) -> URL {
        AgentChatTranscriptStore.directory(in: workspace)
            .appendingPathComponent("\(filenamePrefix)\(providerID).json")
    }

    /// A missing or unreadable queue reads as nothing waiting, so a damaged
    /// file never stops the chat from opening or from sending.
    public static func load(providerID: String, in workspace: URL) -> AgentChatQueue {
        guard let data = try? Data(contentsOf: url(providerID: providerID, in: workspace)),
              let queue = try? JSONDecoder().decode(AgentChatQueue.self, from: data)
        else { return AgentChatQueue() }
        return queue
    }

    public static func save(
        _ queue: AgentChatQueue, providerID: String, in workspace: URL
    ) throws {
        let url = url(providerID: providerID, in: workspace)
        // Nothing waiting leaves no file, so a queue that has been worked
        // through does not look like one that was never read.
        guard !queue.messages.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(queue)
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }
}

/// Builds the prompt that carries a conversation on in a fresh provider session.
///
/// Used whenever there is earlier conversation but no session to resume: the
/// session lives on another Mac, the provider has pruned it, or two Macs both
/// continued it. The recap is lossy — tool calls and intermediate steps are gone
/// — but for writing, the visible conversation plus the workspace files carry
/// most of what matters, and the agent is told to reread the files.
public enum AgentChatContinuation {
    public static let defaultCharacterBudget = 24_000

    /// A prompt that carries the conversation into a fresh session, for a
    /// provider that can only be given it as part of the user's message.
    public static func prompt(
        continuing earlier: [AgentChatTranscript.Message],
        with newPrompt: String,
        characterBudget: Int = defaultCharacterBudget
    ) -> String {
        guard !earlier.isEmpty else { return newPrompt }
        return """
        \(preamble)

        <earlier_conversation>
        \(recap(of: earlier, characterBudget: characterBudget))
        </earlier_conversation>

        The user's new message follows.

        \(newPrompt)
        """
    }

    /// The same recap as standing instructions for an interactive session, which
    /// receives it before the user has typed anything. Nil when there is nothing
    /// to carry on.
    public static func sessionInstructions(
        continuing earlier: [AgentChatTranscript.Message],
        characterBudget: Int = defaultCharacterBudget
    ) -> String? {
        guard !earlier.isEmpty else { return nil }
        return """
        \(preamble)

        <earlier_conversation>
        \(recap(of: earlier, characterBudget: characterBudget))
        </earlier_conversation>

        The user's next message continues this conversation.
        """
    }

    private static let preamble = """
    You are continuing a conversation that began in an earlier session, which \
    can't be resumed here. The conversation so far is reproduced below for \
    context. The workspace files are current, so reread them rather than \
    relying on any text quoted in it.
    """

    private static func recap(
        of earlier: [AgentChatTranscript.Message],
        characterBudget: Int
    ) -> String {
        // Newest first: when the budget runs out, the oldest turns are the ones
        // left out, since they matter least to what is being asked now.
        var kept: [String] = []
        var used = 0
        var remaining = earlier.count
        while remaining > 0 {
            let message = earlier[remaining - 1]
            let speaker = message.role == .user ? "User" : "Assistant"
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let entry = "\(speaker): \(text)"
            if used + entry.count > characterBudget {
                if kept.isEmpty {
                    // Even the latest message alone overruns. Its end is closest
                    // to the new turn, so that is the part kept.
                    kept.append("\(speaker): […] \(text.suffix(max(characterBudget - 20, 0)))")
                    remaining -= 1
                }
                break
            }
            kept.append(entry)
            used += entry.count + 2
            remaining -= 1
        }

        var transcript = kept.reversed().joined(separator: "\n\n")
        if remaining > 0 {
            let noun = remaining == 1 ? "message" : "messages"
            transcript = "[\(remaining) earlier \(noun) omitted]\n\n" + transcript
        }
        return transcript
    }
}

/// What one provider run produced, read from its JSON event stream.
public struct AgentChatRunSummary: Equatable, Sendable {
    public var sessionID: String?
    public var response: String
    public var failure: String?

    public init(sessionID: String? = nil, response: String = "", failure: String? = nil) {
        self.sessionID = sessionID
        self.response = response
        self.failure = failure
    }

    public static func summarize(
        output: String,
        provider: AgentChatWireProvider,
        readOnly: Bool = false
    ) -> AgentChatRunSummary {
        var summary = AgentChatRunSummary()
        var fragments = ""
        var finalText: String?
        for line in output.split(whereSeparator: \.isNewline) {
            for event in AgentChatWireParser.parse(String(line), provider: provider, readOnly: readOnly) {
                switch event {
                case .sessionStarted(let value): summary.sessionID = value
                case .textFragment(let value): fragments += value
                case .finalText(let value): finalText = value
                case .failure(let value): summary.failure = value
                // What the run was doing while it ran, and the account it
                // ran on. Shown then; a finished run is read for what it said.
                case .activity, .billing, .usageLimit: break
                }
            }
        }
        summary.response = (finalText ?? fragments).trimmingCharacters(in: .whitespacesAndNewlines)
        return summary
    }
}

public enum AgentChatResumeFailure {
    /// Whether a run that asked to resume a session failed because the provider
    /// has no such session.
    ///
    /// Each CLI says so in its own words, and does so immediately, before any
    /// model call:
    ///
    /// - Claude Code: `No conversation found with session ID: …`
    /// - Codex: `no rollout found for thread id …`
    /// - OpenCode: `Session not found`
    ///
    /// Matching the wording rather than treating every failure as a lost session
    /// matters: an authentication or network failure leaves the session intact,
    /// and starting over from a recap would throw away the provider's fuller
    /// record of it for nothing.
    /// Whether a run failed for want of its session. A run whose protocol
    /// says how resuming went (a Codex app server's `thread/resume`) is judged
    /// by that error alone, never by its output, where the words could be a
    /// message said in the turn, a steer among them.
    public static func indicatesMissingSession(resumeError: String?, readByProtocol: Bool, output: String) -> Bool {
        readByProtocol ? resumeError.map { indicatesMissingSession(in: $0) } ?? false : indicatesMissingSession(in: output)
    }

    public static func indicatesMissingSession(in output: String) -> Bool {
        let text = output.lowercased()
        let explicit = [
            "no conversation found with session id",
            "no rollout found",
            "session not found",
            "thread not found",
            "no saved session found",
            // `agy acp` asked to resume a session it doesn't have.
            "failed to read session",
        ]
        return explicit.contains { text.contains($0) }
    }
}
