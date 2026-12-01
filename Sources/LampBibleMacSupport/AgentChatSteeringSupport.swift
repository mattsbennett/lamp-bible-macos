import Foundation

/// What a waiting message's one button does while a reply runs
/// (`decisions/NNNN`): put into the running turn, which goes on with it
/// (**Steer**), where the provider takes more input as Lamp runs it; else
/// **Stop and Send**: the message goes to the front of the queue and the reply
/// is stopped as Stop stops it, and the queue sends it first when the reply
/// has ended.
public enum AgentChatSteering {
    public enum Way: Sendable, Equatable {
        /// Into the running turn, which goes on with it.
        case steer
        /// The running turn is stopped, and the message goes first.
        case stopAndSend

        /// The button's words: what will happen.
        public var label: String {
            switch self {
            case .steer: "Steer"
            case .stopAndSend: "Stop and Send"
            }
        }

        public var help: String {
            switch self {
            case .steer: "Send this to the reply now: the agent reads it as it works"
            case .stopAndSend: "Stop the reply and send this now"
            }
        }
    }

    /// How a message reaches a running turn. Only a Codex writing chat
    /// steers: it runs `codex app-server`, whose `turn/steer` adds input to
    /// the running turn. A Codex reader chat runs `codex exec`, which has no
    /// input channel; Claude, Antigravity and OpenCode are each one process a
    /// turn with nothing documented to take more input as Lamp runs them. A
    /// turn a paired device started is not steered from the Mac. Nor is a
    /// turn sent with full access whose grant has ended since (its chat's
    /// conversation replaced): the turn runs on as it was decided, but nothing
    /// more goes into it without asking.
    ///
    /// Nor is a turn sent in a conversation the chat no longer shows (another
    /// Mac's replacement won the turn's first save): a message waiting in the
    /// conversation shown was never written to that turn's.
    public static func way(
        provider: AgentChatWireProvider, mode: AgentChatMode, origin: AgentChatTurnOrigin, fullAccessLapsed: Bool = false,
        turnInAnotherConversation: Bool = false
    ) -> Way {
        provider == .codex && mode == .writing && origin == .mac && !fullAccessLapsed && !turnInAnotherConversation
            ? .steer : .stopAndSend
    }

    /// What has to hold for the button to be offered.
    public struct Conditions: Equatable, Sendable {
        public var running: Bool
        /// Stop has been pressed on the running turn.
        public var stopping: Bool
        public var quitting: Bool
        public var aiFeaturesOn: Bool
        /// A Claude Terminal holds the writing.
        public var heldByTerminal: Bool
        /// The message was written in the conversation now running.
        public var sameConversation: Bool
        /// Another message is already being sent.
        public var anotherBeingSent: Bool
        /// The pane could send a message now (a reader pane with no chapter
        /// to send it with can't): stopping the reply for one it would then
        /// refuse would only lose the reply.
        public var paneCanSend: Bool

        public init(
            running: Bool, stopping: Bool, quitting: Bool, aiFeaturesOn: Bool, heldByTerminal: Bool,
            sameConversation: Bool, anotherBeingSent: Bool, paneCanSend: Bool = true
        ) {
            self.running = running
            self.stopping = stopping
            self.quitting = quitting
            self.aiFeaturesOn = aiFeaturesOn
            self.heldByTerminal = heldByTerminal
            self.sameConversation = sameConversation
            self.anotherBeingSent = anotherBeingSent
            self.paneCanSend = paneCanSend
        }
    }

    /// Whether a provider's Stop ends its turn, which Stop and Send needs: the
    /// next message must not reach a session still at work. Not OpenCode's:
    /// Lamp's Stop ends `opencode run`, a client of OpenCode's shared service,
    /// which can go on with the turn. Its waiting messages wait for the reply
    /// to end, as they always have.
    public static func stopEndsTheTurn(_ provider: AgentChatWireProvider) -> Bool {
        provider != .openCode
    }

    /// Whether a waiting message may be steered, or stopped and sent, now.
    public static func isOffered(provider: AgentChatWireProvider, _ conditions: Conditions) -> Bool {
        stopEndsTheTurn(provider) && conditions.running && !conditions.stopping && !conditions.quitting && conditions.aiFeaturesOn
            && !conditions.heldByTerminal && conditions.sameConversation && !conditions.anotherBeingSent
            && conditions.paneCanSend
    }
}

/// Each steer of one running turn, from written to its end. A steer is
/// written only while the turn may still take it (decided under the writer's
/// lock as it is written, never after Stop or the turn's end), then either
/// accepted by the provider or missed. Kept by the runner under its own lock;
/// a missed steer goes back to waiting and is sent as the next turn.
public struct AgentChatSteerLedger: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case written
        case accepted
        case missed
    }

    public private(set) var states: [String: State] = [:]
    /// Set by Stop and by the turn's end: nothing more is written.
    public private(set) var isClosed = false

    public init() {}

    /// Whether a steer may be written now, marking it written: false once
    /// the turn has closed, and for one already written.
    public mutating func write(_ key: String) -> Bool {
        guard !isClosed, states[key] == nil else { return false }
        states[key] = .written
        return true
    }

    /// The provider took it.
    public mutating func accept(_ key: String) {
        guard states[key] == .written else { return }
        states[key] = .accepted
    }

    /// Refused by the provider while the turn runs: no mark is left, so the
    /// same message, changed, may be written again.
    public mutating func forget(_ key: String) {
        guard let state = states[key], state != .accepted else { return }
        states[key] = nil
    }

    /// It never reached the turn: unwritten, or unanswered when the turn
    /// ended.
    public mutating func miss(_ key: String) {
        guard let state = states[key], state != .accepted else { return }
        states[key] = .missed
    }

    /// Stop, or the turn's end: nothing more is written. What was written
    /// waits for its answer, which may still come.
    public mutating func close() { isClosed = true }

    /// The steers the provider took, which the turn's record must hold.
    public var accepted: [String] { states.filter { $0.value == .accepted }.map(\.key).sorted() }
}

/// Whether a provider's session still holds the conversation when a turn
/// ends (`decisions/NNNN`). It does only if the transcript, as merged at the
/// turn's end, holds what it held when the turn was launched and what the
/// turn itself added, and nothing else: the same messages, less this run's
/// own (its question, its steers, its reply), and the same turns removed.
/// Anything another Mac merged in while it ran — its turns, at the turn's
/// first save or at its end, or an undo — is a conversation the session never
/// saw, and the next message carries on from a recap.
public enum AgentChatSessionContinuity {
    public struct Launch: Equatable, Sendable {
        /// The conversation the turn was sent in.
        public let conversationID: UUID?
        public let messageIDs: Set<UUID>
        public let removedTurns: Set<UUID>

        public init(_ transcript: AgentChatTranscript?, conversationID: UUID?) {
            self.conversationID = conversationID
            messageIDs = Set(transcript?.messages.map(\.id) ?? [])
            removedTurns = Set(transcript?.removedTurns ?? [])
        }
    }

    /// Only the finishing turn's own session is judged: a transcript of
    /// another conversation, which won the merge at the end, keeps the
    /// session it carries, which is that conversation's.
    public static func survives(_ launch: Launch, now: AgentChatTranscript, addedThisRun: Set<UUID>) -> Bool {
        guard now.conversationID == launch.conversationID else { return true }
        return Set(now.messages.map(\.id)).subtracting(addedThisRun) == launch.messageIDs
            && Set(now.removedTurns ?? []) == launch.removedTurns
    }
}
