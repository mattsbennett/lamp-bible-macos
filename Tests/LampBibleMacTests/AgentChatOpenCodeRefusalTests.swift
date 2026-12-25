import Foundation
@testable import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// OpenCode's free models refusing a turn, as the chat model shows it: a
/// reader chat says what helps, and a writing chat keeps OpenCode's words.
@MainActor
struct AgentChatOpenCodeRefusalTests {
    private static let refusal = "Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models."

    /// An `opencode` that answers its version and refuses every turn as
    /// OpenCode's gateway refuses a locked-down agent.
    private func fakeOpenCode(in folder: URL) throws -> URL {
        let script = folder.appendingPathComponent("opencode")
        let line = #"{"type":"error","sessionID":"ses_1","error":{"type":"provider.free-limit","message":"\#(Self.refusal)","status":429}}"#
        try """
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo 2.5.1; exit 0; fi
        cat > /dev/null
        printf '%s\\n' '\(line)'
        exit 1
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func refused(_ model: NativeAgentChatModel, running script: URL) async -> String? {
        model.load()
        model.executableForTesting = script.path
        _ = await model.send("What does John 1:1 say?", contextualPrompt: "What does John 1:1 say?", inConversation: model.conversationID)
        return model.errorMessage
    }

    @Test func aReaderChatIsToldWhatHelps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-refusal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = folder.appendingPathComponent("Library", isDirectory: true)
        let reader = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: UUID())
        try FileManager.default.createDirectory(at: reader, withIntermediateDirectories: true)
        let configuration = ReaderChatWorkspaceStore.configuration(
            helperExecutableURL: folder.appendingPathComponent("lamp-mcp"), libraryRootURL: library,
            bundledModulesArchiveURL: nil, policyURL: folder.appendingPathComponent("policy.json"), workspace: reader
        )
        let model = NativeAgentChatModel(provider: .openCode, workspace: reader, mode: .reader(configuration))
        let shown = await refused(model, running: try fakeOpenCode(in: folder))
        #expect(shown == AgentChatWireParser.openCodeFreeReaderRefusal, "\(String(describing: shown))")
    }

    @Test func aWritingChatKeepsOpenCodesWords() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-refusal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = folder.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let model = NativeAgentChatModel(provider: .openCode, workspace: workspace, mode: .writing)
        // Found clear for OpenCode, as the pane checks before each writing turn.
        KeptAgentChats.noteOpenCodeChecked(in: workspace, at: KeptAgentChats.turnsBegun(in: workspace))
        let shown = await refused(model, running: try fakeOpenCode(in: folder))
        #expect(shown?.contains(Self.refusal) == true, "\(String(describing: shown))")
    }
}
