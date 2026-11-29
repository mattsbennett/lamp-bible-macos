import Foundation
import Testing
@testable import LampBibleMacSupport

/// Full access (`AgentChatAccess`): a writing chat's alone, the Mac's alone,
/// and never in a reader chat's arguments.
struct AgentChatAccessTests {
    private let writing = URL(fileURLWithPath: "/Users/x/Lamp/AgentWorkspaces/Writing/w1")

    private var reader: LampAgentMCPConfiguration {
        LampAgentMCPConfiguration(
            helperExecutableURL: URL(fileURLWithPath: "/Applications/Lamp Bible.app/Contents/Helpers/lamp-mcp"),
            libraryRootURL: URL(fileURLWithPath: "/tmp/Lamp Library"),
            policyURL: URL(fileURLWithPath: "/tmp/Reader Chat/.lamp/module-policy.json")
        )
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }

    @Test func fullOnlyWhenAskedInAWritingOnThisMac() {
        #expect(AgentChatAccessRule.access(requested: true, mode: .writing, origin: .mac, workspace: writing) == .full)
        #expect(AgentChatAccessRule.access(requested: false, mode: .writing, origin: .mac, workspace: writing) == .standard)
        #expect(AgentChatAccessRule.access(requested: true, mode: .reader(reader), origin: .mac, workspace: writing) == .standard)
        // A folder that is not a writing's workspace by its path.
        for folder in ["/Users/x/Lamp/AgentWorkspaces/Reader/w1", "/Users/x/Lamp/Writing/w1", "/tmp/w1", "/"] {
            #expect(AgentChatAccessRule.access(
                requested: true, mode: .writing, origin: .mac, workspace: URL(fileURLWithPath: folder)
            ) == .standard, "\(folder)")
        }
    }

    /// A turn a paired device started never runs with full access, whatever
    /// the chat's flag says.
    @Test func aDeviceOriginIsNeverFull() {
        for requested in [true, false] {
            #expect(AgentChatAccessRule.access(requested: requested, mode: .writing, origin: .device, workspace: writing) == .standard)
        }
    }

    /// Byte for byte, for all four providers, new and resumed.
    @Test(arguments: [nil, "s1"] as [String?])
    func readerArgumentsAreTheSameWhateverTheAccessSays(session: String?) {
        for provider in [AgentChatWireProvider.codex, .claude, .openCode, .antigravity] {
            func arguments(_ access: AgentChatAccess) -> [String] {
                AgentChatLaunchArguments.make(
                    provider: provider, prompt: "Explain John 1", sessionID: session, proposedSessionID: "p1",
                    mode: .reader(reader), model: "m", effort: "high", providerMajorVersion: 2, access: access
                )
            }
            #expect(arguments(.full) == arguments(.standard), "\(provider)")
        }
    }

    /// Antigravity's reader chat is held read-only by `decide`, which answers
    /// the same whatever the access says.
    @Test func anAntigravityReaderAnswersTheSameWhateverTheAccessSays() throws {
        let workspace = FileManager.default.temporaryDirectory
        for (kind, path) in [("execute", "/bin"), ("edit", workspace.path + "/x.md"), ("edit", "/etc/hosts"), ("read", "/etc/hosts"), ("fetch", "")] {
            let params: [String: Any] = [
                "toolCall": ["toolCallId": "call_1", "name": "tool", "kind": kind, "locations": path.isEmpty ? [] : [["path": path]]],
                "options": [["optionId": "always", "kind": "allow_always"], ["optionId": "allow", "kind": "allow_once"], ["optionId": "deny", "kind": "reject_once"]],
            ]
            func answer(_ access: AgentChatAccess) -> String? {
                AgentACPRun.decide(permission: params, readOnly: true, workspace: workspace, home: workspace, sessionID: "s1", access: access)
            }
            #expect(answer(.full) == answer(.standard), "\(kind) \(path)")
            #expect(answer(.full) == "deny", "\(kind) \(path)")
        }
    }

    @Test func anAntigravityWritingWithFullAccessAllowsOnceAndNeverAlways() {
        let workspace = FileManager.default.temporaryDirectory
        let options: [[String: Any]] = [["optionId": "always", "kind": "allow_always"], ["optionId": "allow", "kind": "allow_once"], ["optionId": "deny", "kind": "reject_once"]]
        for kind in ["execute", "edit", "fetch"] {
            let params: [String: Any] = ["toolCall": ["toolCallId": "call_1", "kind": kind, "locations": [["path": "/etc/hosts"]]], "options": options]
            #expect(AgentACPRun.decide(permission: params, readOnly: false, workspace: workspace, home: workspace, sessionID: "s1", access: .full) == "allow")
            #expect(AgentACPRun.decide(permission: params, readOnly: false, workspace: workspace, home: workspace, sessionID: "s1") == "deny")
        }
        // A question with set choices is still turned down: nobody is there.
        let question: [String: Any] = ["toolCall": ["toolCallId": "interaction_1", "kind": "other"], "options": options]
        #expect(AgentACPRun.decide(permission: question, readOnly: false, workspace: workspace, home: workspace, sessionID: "s1", access: .full) == "deny")
        // With no once-only allow on offer, nothing is allowed.
        let alwaysOnly: [String: Any] = ["toolCall": ["toolCallId": "call_2", "kind": "execute"], "options": [options[0], options[2]]]
        #expect(AgentACPRun.decide(permission: alwaysOnly, readOnly: false, workspace: workspace, home: workspace, sessionID: "s1", access: .full) == "deny")
    }

    /// OpenCode is not offered full access in this release, and its writing
    /// chat's arguments are the same whatever the access says: stopping
    /// `opencode run` leaves its shared service's work going.
    @Test func anOpenCodeWritingIsNotOfferedFullAccess() {
        #expect(!AgentChatAccessRule.isOffered(provider: .openCode))
        for provider in [AgentChatWireProvider.claude, .codex, .antigravity] {
            #expect(AgentChatAccessRule.isOffered(provider: provider))
        }
        func arguments(_ access: AgentChatAccess) -> [String] {
            AgentChatLaunchArguments.make(
                provider: .openCode, prompt: "Build", sessionID: "s1", proposedSessionID: nil,
                providerMajorVersion: 2, access: access
            )
        }
        #expect(arguments(.full) == arguments(.standard))
        #expect(!arguments(.full).contains("--auto"))
    }

    @Test func aClaudeWritingWithFullAccessBypassesPermissionsAndKeepsLampsSettings() {
        let server = LampAgentMCPConfiguration(
            helperExecutableURL: URL(fileURLWithPath: "/A/lamp-mcp"), libraryRootURL: URL(fileURLWithPath: "/lib"),
            policyURL: URL(fileURLWithPath: "/p.json"), workspaceURL: writing
        )
        func arguments(_ access: AgentChatAccess) -> [String] {
            AgentChatLaunchArguments.make(
                provider: .claude, prompt: "Build the deck", sessionID: nil, proposedSessionID: "p1",
                permissionHookSettings: "/tmp/hook.json", writingServer: server,
                writingInstructionsFile: URL(fileURLWithPath: "/tmp/i.md"), access: access
            )
        }
        let full = arguments(.full)
        let standard = arguments(.standard)
        #expect(value(after: "--permission-mode", in: full) == "bypassPermissions")
        #expect(value(after: "--permission-mode", in: standard) == "acceptEdits")
        for kept in [full, standard] {
            #expect(value(after: "--setting-sources", in: kept) == "user")
            #expect(value(after: "--mcp-config", in: kept) != nil)
            #expect(value(after: "--settings", in: kept) == "/tmp/hook.json")
        }
        // Nothing else differs.
        #expect(full.filter { $0 != "bypassPermissions" } == standard.filter { $0 != "acceptEdits" })
        #expect(!full.contains("--dangerously-skip-permissions"))
    }

    @Test func aCodexThreadWithFullAccessLeavesTheSandboxAndNeverAsks() {
        let workspace = URL(fileURLWithPath: "/tmp/w")
        for threadID in [nil, "t1"] as [String?] {
            let full = AgentCodexRun.open(threadID: threadID, workspace: workspace, model: nil, access: .full)
            #expect(full.params["sandbox"] as? String == "danger-full-access")
            #expect(full.params["approvalPolicy"] as? String == "never")
            #expect(full.params["approvalsReviewer"] as? String == "user")
            let standard = AgentCodexRun.open(threadID: threadID, workspace: workspace, model: nil)
            #expect(standard.params["sandbox"] as? String == "workspace-write")
            #expect(standard.params["approvalPolicy"] as? String == "on-request")
        }
    }

    @Test func theFlagIsHeldPerChatInMemory() {
        let store = AgentChatFullAccess()
        let one = AgentChatCommandGrants.key(provider: "claude", workspace: writing, conversation: UUID())
        let two = AgentChatCommandGrants.key(provider: "codex", workspace: writing, conversation: UUID())
        #expect(!store.isOn(for: one))
        store.set(true, for: one!)
        #expect(store.isOn(for: one))
        #expect(!store.isOn(for: two))
        #expect(!store.isOn(for: nil))
        store.set(false, for: one!)
        #expect(!store.isOn(for: one))
    }

    /// The turn's mark survives a save and is not a message: a recap, and a
    /// Lamp from before it, read the conversation as they did.
    @Test func aTurnsMarkIsKeptAndIsNotAMessage() throws {
        let turn = UUID()
        let date = Date(timeIntervalSince1970: 1_000)
        let transcript = AgentChatTranscript(
            conversationID: UUID(),
            messages: [.init(id: turn, role: .user, text: "Build it", date: date)],
            events: [
                .init(id: turn, turn: turn, date: date, kind: AgentChatTranscript.Event.said, role: .user, text: "Build it"),
                .init(turn: turn, date: date.addingTimeInterval(0.001), kind: AgentChatTranscript.Event.fullAccess),
            ]
        )
        let read = try AgentChatTranscriptStore.decode(AgentChatTranscriptStore.encode(transcript))
        #expect(read.events?.contains { $0.kind == "fullAccess" } == true)
        #expect(AgentChatTranscript.messages(from: read.events ?? []).map(\.text) == ["Build it"])
        #expect(read.turns.count == 1)
        #expect(read.turns.first?.question == "Build it")
    }
}
