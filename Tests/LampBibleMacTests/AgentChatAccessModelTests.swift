import Foundation
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// Full access and steering on the chat model itself, driven as a pane
/// drives it.
@MainActor
struct AgentChatAccessModelTests {
    /// A writing's workspace by its path, `…/AgentWorkspaces/Writing/<id>`,
    /// in the temporary folder.
    private func writingWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-access-\(UUID().uuidString)/AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func remove(_ workspace: URL) {
        try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
    }

    /// The confirmation grants the chat it asked about, never one that
    /// replaced it while it was up: New Chat in another window, or another
    /// Mac's conversation arriving through sync.
    @Test func confirmingGrantsOnlyTheChatItAskedAbout() throws {
        let workspace = try writingWorkspace()
        defer { remove(workspace) }
        let model = NativeAgentChatModel(provider: .claude, workspace: workspace, mode: .writing)
        model.load()
        #expect(model.offersFullAccess)

        // New Chat in another window while the question is up.
        let asked = try #require(model.chatGrantKey)
        model.clearConversation()
        #expect(!model.turnOnFullAccess(askedFor: asked))
        #expect(!model.isFullAccessOn)

        // Another Mac's conversation arriving through sync.
        let before = try #require(model.chatGrantKey)
        let other = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date().addingTimeInterval(60),
            messages: [.init(role: .user, text: "From the other Mac", date: Date().addingTimeInterval(60))]
        )
        try AgentChatTranscriptStore.save(other, providerID: AIProviderCLI.claude.rawValue, in: workspace)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(120)],
            ofItemAtPath: AgentChatTranscriptStore.url(providerID: AIProviderCLI.claude.rawValue, in: workspace).path
        )
        model.reloadIfChangedOnDisk()
        #expect(model.chatGrantKey != before)
        #expect(!model.turnOnFullAccess(askedFor: before))
        #expect(!model.isFullAccessOn)

        // The chat as it is now is granted.
        let now = try #require(model.chatGrantKey)
        #expect(model.turnOnFullAccess(askedFor: now))
        #expect(model.isFullAccessOn)
        model.turnOffFullAccess()
        #expect(!model.isFullAccessOn)
    }
}

/// The chat model driving a fake OpenCode through a whole turn sent with
/// full access: one decision at send, ended by Turn Off or a conversation
/// replaced, which stop the turn; the mark saved with the question.
@MainActor
@Suite(.serialized)
struct AgentChatFullAccessTurnTests {
    private func writingWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-turn-\(UUID().uuidString)/AgentWorkspaces/Writing/w1", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func root(of workspace: URL) -> URL {
        workspace.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    private func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// A fake `opencode`: `run --help` after `helpDelay` seconds, listing
    /// `--auto` or not; a turn logs its arguments, copies the chat's saved
    /// transcript as it stands at launch, says it began, and works for
    /// `workSeconds`.
    private func fakeOpenCode(
        in folder: URL, helpListsAuto: Bool = true, helpDelay: Double = 0, workSeconds: Double = 0
    ) throws -> (script: URL, launched: URL, savedAtLaunch: URL) {
        let launched = folder.appendingPathComponent("launched.log")
        let savedAtLaunch = folder.appendingPathComponent("saved-at-launch.json")
        let script = folder.appendingPathComponent("opencode")
        let lines = [
            "#!/bin/sh",
            "log=\(quoted(launched.path)); saved=\(quoted(savedAtLaunch.path))",
            #"if [ "$1" = "--version" ]; then echo "opencode 2.0.32"; exit 0; fi"#,
            #"if [ "$1" = "run" ] && [ "$2" = "--help" ]; then sleep \#(helpDelay); echo "  --format choice"; \#(helpListsAuto ? #"echo "  --auto                  Auto-approve permissions";"# : "") exit 0; fi"#,
            #"printf '%s\n' "$*" >> "$log""#,
            #"cp .lamp/native-chat-openCode.json "$saved" 2>/dev/null"#,
            #"echo '{"type":"step_start","timestamp":1,"sessionID":"s1"}'"#,
            "sleep \(workSeconds)",
            #"echo '{"type":"text","timestamp":2,"sessionID":"s1","part":{"text":"Done."}}'"#,
            "exit 0",
        ]
        try lines.joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, launched, savedAtLaunch)
    }

    private func chat(in workspace: URL, running script: URL) throws -> NativeAgentChatModel {
        let model = NativeAgentChatModel(provider: .openCode, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        #expect(model.turnOnFullAccess(askedFor: try #require(model.chatGrantKey)))
        return model
    }

    private func send(_ model: NativeAgentChatModel, in workspace: URL) -> Task<Bool, Never> {
        KeptAgentChats.noteOpenCodeChecked(in: workspace, at: KeptAgentChats.turnsBegun(in: workspace))
        return Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
    }

    /// Turn Off pressed while a turn sent with full access is still being
    /// prepared (OpenCode's `run --help` asked for the first time) stops it:
    /// it is never launched, rather than launched with less.
    @Test func turnOffWhileATurnIsPreparedStopsItNeverLaunched() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeOpenCode(in: root(of: workspace), helpDelay: 1.5)
        let model = try chat(in: workspace, running: fake.script)
        let sending = send(model, in: workspace)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.isRunning)
        #expect(model.turnOffStopsTheReply)
        model.turnOffFullAccess()
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .stopping)
        #expect(await sending.value)
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == nil)
    }

    /// Turn Off during a running reply sent with full access stops it, and
    /// the strip says it is stopping until it has.
    @Test func turnOffDuringARunningTurnStopsIt() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeOpenCode(in: root(of: workspace), workSeconds: 30)
        let model = try chat(in: workspace, running: fake.script)
        let started = Date()
        let sending = send(model, in: workspace)
        for _ in 0..<100 where read(fake.launched).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(read(fake.launched).contains("--auto"))
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .on)
        model.turnOffFullAccess()
        #expect(model.isStopping)
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .stopping)
        #expect(await sending.value)
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == nil)
        #expect(model.stoppedNotice != nil)
    }

    /// Another Mac's newer conversation, arriving as the turn is sent (its
    /// file rewritten with the old date, as sync can), replaces this one at
    /// the turn's first save: the grant goes with the conversation, and the
    /// turn sent with it is stopped before it starts.
    @Test func aConversationReplacedAsTheTurnIsSentStopsIt() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeOpenCode(in: root(of: workspace))
        let provider = AIProviderCLI.openCode.rawValue
        let here = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(timeIntervalSince1970: 1_000),
            messages: [.init(role: .user, text: "Outline it", date: Date(timeIntervalSince1970: 1_000)),
                       .init(role: .assistant, text: "Here.", date: Date(timeIntervalSince1970: 1_001))]
        )
        try AgentChatTranscriptStore.save(here, providerID: provider, in: workspace)
        let file = AgentChatTranscriptStore.url(providerID: provider, in: workspace)
        // A whole second, which a file's date keeps exactly when set again.
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let model = try chat(in: workspace, running: fake.script)
        let oldKey = try #require(model.chatGrantKey)
        // Replaced on disk, keeping the file's date.
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date().addingTimeInterval(3_600),
            messages: [.init(role: .user, text: "A new chat", date: Date().addingTimeInterval(3_600))]
        )
        try AgentChatTranscriptStore.save(there, providerID: provider, in: workspace)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)

        #expect(await send(model, in: workspace).value)
        #expect(model.conversationID == there.conversationID)
        #expect(!AgentChatFullAccess.shared.isOn(for: oldKey))
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
    }

    /// The mark is what Lamp asked for, saved with the question in the
    /// turn's first save: on disk before the provider starts.
    @Test func theMarkIsSavedWithTheQuestionBeforeTheTurnStarts() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeOpenCode(in: root(of: workspace))
        let model = try chat(in: workspace, running: fake.script)
        #expect(await send(model, in: workspace).value)
        let saved = try AgentChatTranscriptStore.decode(Data(contentsOf: fake.savedAtLaunch))
        let question = try #require(saved.events?.first { $0.kind == AgentChatTranscript.Event.said && $0.role == .user })
        #expect(question.text == "Build the deck")
        let mark = try #require(saved.events?.first { $0.kind == AgentChatTranscript.Event.fullAccess })
        #expect(mark.turn == question.turn)
        model.turnOffFullAccess()
    }

    /// An OpenCode without `--auto` is not started for a turn sent with full
    /// access, and says why: never run with less than was asked.
    @Test func anOpenCodeWithoutAutoFailsTheTurn() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeOpenCode(in: root(of: workspace), helpListsAuto: false)
        let model = try chat(in: workspace, running: fake.script)
        #expect(await send(model, in: workspace).value)
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(model.errorMessage?.contains("--auto") == true, "\(String(describing: model.errorMessage))")
        model.turnOffFullAccess()
    }
}
