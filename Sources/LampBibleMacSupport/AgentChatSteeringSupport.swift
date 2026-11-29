import Foundation

/// What a waiting message's one button does while a reply runs: **Stop and
/// Send**. The message goes to the front of the queue and the reply is
/// stopped as Stop stops it; the queue sends it first when the reply has
/// ended. Nothing is written into a running turn, no message is added inside
/// one, and nothing is saved while it runs (`decisions/NNNN`; native steering
/// into a running turn is a later release).
public enum AgentChatSteering {
    /// The button's words: what will happen.
    public static let label = "Stop and Send"
    public static let help = "Stop the reply and send this now"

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

    /// Whether a waiting message may be stopped and sent now.
    public static func isOffered(provider: AgentChatWireProvider, _ conditions: Conditions) -> Bool {
        stopEndsTheTurn(provider) && conditions.running && !conditions.stopping && !conditions.quitting && conditions.aiFeaturesOn
            && !conditions.heldByTerminal && conditions.sameConversation && !conditions.anotherBeingSent
            && conditions.paneCanSend
    }
}
