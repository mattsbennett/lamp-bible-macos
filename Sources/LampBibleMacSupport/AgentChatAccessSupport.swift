import Foundation
import LampCore

/// What a chat turn may do without asking.
///
/// `standard` is what every chat has always run with: a reader chat reads,
/// and a writing chat edits its own workspace and asks before anything else.
/// `full` lets a writing chat's agent run commands and change files without
/// asking, for work such as building a deck, which asks for many tools in a
/// row. Off by default, in memory only, for one chat
/// (`AgentChatFullAccess`).
public enum AgentChatAccess: String, Sendable, Equatable {
    case standard
    case full
}

/// Where a turn was asked from: this Mac, or a paired device
/// (`AgentRemoteHost`). A device's turn never runs with full access: the
/// person granting it is at the Mac, and the phone neither shows nor grants it.
public enum AgentChatTurnOrigin: Sendable, Equatable {
    case mac
    case device
}

/// Whether a turn runs with full access, decided once per turn, as it is
/// sent, and constant for it.
public enum AgentChatAccessRule {
    /// Full only where everything says so: the person turned it on for this
    /// chat, the chat is a writing's, the turn was asked on this Mac, and the
    /// folder is a writing's workspace by its path. Anything else is
    /// standard, whatever the flag says.
    public static func access(
        requested: Bool, mode: AgentChatMode, origin: AgentChatTurnOrigin, workspace: URL
    ) -> AgentChatAccess {
        guard requested, mode == .writing, origin == .mac, isWritingWorkspace(workspace) else { return .standard }
        return .full
    }

    /// Whether a writing chat with this provider offers full access. Not
    /// OpenCode: its `opencode run` is a client of a shared OpenCode service
    /// that Lamp leaves running, so stopping the client does not stop the
    /// session's work, and Turn Off could not stop a reply it had let act
    /// unasked. Its own default policy already allows most things.
    public static func isOffered(provider: AgentChatWireProvider) -> Bool {
        switch provider {
        case .claude, .codex, .antigravity: true
        case .openCode: false
        }
    }

    /// `<library>/AgentWorkspaces/Writing/<id>`, as `LampWritingWorkspace`
    /// places a writing's workspace and `WritingChatTurns.mcpConfiguration`
    /// reads it back.
    public static func isWritingWorkspace(_ workspace: URL) -> Bool {
        let folder = workspace.standardizedFileURL
        let id = folder.lastPathComponent
        let writing = folder.deletingLastPathComponent()
        let workspaces = writing.deletingLastPathComponent()
        return !id.isEmpty && id != "/" && id != ".." && writing.lastPathComponent == "Writing"
            && workspaces.lastPathComponent == "AgentWorkspaces"
    }
}

/// What the strip above a writing chat's composer says of full access.
public enum AgentChatFullAccessStrip: Sendable, Equatable {
    /// On for this chat.
    case on
    /// Turned off, or its conversation replaced, while a reply sent with it
    /// runs: that reply is being stopped, and keeps the access until it has.
    case stopping

    public static func shown(settingOn: Bool, running: Bool, runningTurnAccess: AgentChatAccess) -> Self? {
        if settingOn { return .on }
        return running && runningTurnAccess == .full ? .stopping : nil
    }
}

/// The chats running with full access, in memory only: by provider,
/// workspace and conversation (`AgentChatCommandGrants.key`), so New Chat, a
/// conversation replaced by sync, and a quit each end it. Never written
/// anywhere: the chat's own files live in the workspace's `.lamp/`, which
/// the agent can write, and a flag kept there could be set by the agent
/// itself. Locked, as the grants beside it are.
public final class AgentChatFullAccess: @unchecked Sendable {
    public static let shared = AgentChatFullAccess()
    public static let changed = Notification.Name("LampAgentChatFullAccessChanged")

    private let lock = NSLock()
    private var chats: Set<String> = []

    public init() {}

    public func isOn(for key: String?) -> Bool {
        guard let key else { return false }
        lock.lock()
        defer { lock.unlock() }
        return chats.contains(key)
    }

    public func set(_ on: Bool, for key: String) {
        lock.lock()
        let changed = on ? chats.insert(key).inserted : chats.remove(key) != nil
        lock.unlock()
        if changed { announce() }
    }

    private func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
}
