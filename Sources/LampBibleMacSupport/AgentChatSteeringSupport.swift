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

        public init(
            running: Bool, stopping: Bool, quitting: Bool, aiFeaturesOn: Bool, heldByTerminal: Bool,
            sameConversation: Bool, anotherBeingSent: Bool
        ) {
            self.running = running
            self.stopping = stopping
            self.quitting = quitting
            self.aiFeaturesOn = aiFeaturesOn
            self.heldByTerminal = heldByTerminal
            self.sameConversation = sameConversation
            self.anotherBeingSent = anotherBeingSent
        }
    }

    /// Whether a waiting message may be stopped and sent now.
    public static func isOffered(_ conditions: Conditions) -> Bool {
        conditions.running && !conditions.stopping && !conditions.quitting && conditions.aiFeaturesOn
            && !conditions.heldByTerminal && conditions.sameConversation && !conditions.anotherBeingSent
    }
}
