import Foundation
@testable import LampBibleMacSupport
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

/// The chat model driving a fake Codex app-server through a whole turn sent
/// with full access: one decision at send, ended by Turn Off or a
/// conversation replaced, which stop the turn; the mark saved with the
/// question, and never launched without it.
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

    /// A fake `codex`: `--version` after `versionDelay` seconds; its app
    /// server logs that it was launched and what Lamp sent, copies the chat's
    /// saved transcript as it stands at launch, opens the thread and turn,
    /// says "Working", and, if `works`, keeps working until interrupted.
    private func fakeCodex(
        in folder: URL, versionDelay: Double = 0, works: Bool = false
    ) throws -> (script: URL, launched: URL, savedAtLaunch: URL) {
        let launched = folder.appendingPathComponent("launched.log")
        let savedAtLaunch = folder.appendingPathComponent("saved-at-launch.json")
        let script = folder.appendingPathComponent("codex")
        var lines = [
            "#!/bin/sh",
            "log=\(quoted(launched.path)); saved=\(quoted(savedAtLaunch.path))",
            #"if [ "$1" = "--version" ]; then sleep \#(versionDelay); echo "codex-cli 0.170.0"; exit 0; fi"#,
            #"[ "$1" = "app-server" ] || exit 0"#,
            #"echo "launched $*" >> "$log""#,
            #"cp .lamp/native-chat-codex.json "$saved" 2>/dev/null"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":2,"result":{"thread":{"id":"t1"}}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
        ]
        if works {
            lines.append(#"while read -r l; do printf '%s\n' "$l" >> "$log"; case "$l" in *'"turn/interrupt"'*) break;; esac; done"#)
        }
        lines += [
            #"echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Working","phase":"final_answer"}}}'"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ]
        try lines.joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, launched, savedAtLaunch)
    }

    private func chat(in workspace: URL, running script: URL) throws -> NativeAgentChatModel {
        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.executableForTesting = script.path
        #expect(model.turnOnFullAccess(askedFor: try #require(model.chatGrantKey)))
        return model
    }

    private func send(_ model: NativeAgentChatModel) -> Task<Bool, Never> {
        Task { await model.send("Build the deck", contextualPrompt: "Build the deck", inConversation: model.conversationID) }
    }

    /// Turn Off pressed while a turn sent with full access is still being
    /// prepared (the provider's version asked for the first time) stops it:
    /// it is never launched, rather than launched with less.
    @Test func turnOffWhileATurnIsPreparedStopsItNeverLaunched() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace), versionDelay: 1.5)
        let model = try chat(in: workspace, running: fake.script)
        let sending = send(model)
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
        let fake = try fakeCodex(in: root(of: workspace), works: true)
        let model = try chat(in: workspace, running: fake.script)
        let sending = send(model)
        // The runner has the turn's id once the reply's first words come.
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.arrivingReply == "Working")
        #expect(read(fake.launched).contains(#""sandbox":"danger-full-access""#))
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .on)
        model.turnOffFullAccess()
        #expect(model.isStopping)
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .stopping)
        #expect(await sending.value)
        #expect(read(fake.launched).contains(#""method":"turn/interrupt""#))
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == nil)
        #expect(model.stoppedNotice != nil)
    }

    /// Another Mac's newer conversation, arriving as the turn is sent (its
    /// file rewritten with the old date, as sync can), replaces this one at
    /// the turn's first save, which succeeds without the question or its
    /// mark: the grant goes with the conversation, the turn is never
    /// launched, and the send is taken back and said, for the person to send
    /// again.
    @Test func aConversationReplacedAsTheTurnIsSentStopsIt() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let provider = AIProviderCLI.codex.rawValue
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

        #expect(await send(model).value == false)
        #expect(model.conversationID == there.conversationID)
        #expect(!AgentChatFullAccess.shared.isOn(for: oldKey))
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(!model.isRunning)
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")
    }

    /// A replacement that looks older than this chat with its new question,
    /// and so would lose the merge and be overwritten, still refuses the
    /// turn: the grant is the conversation's by its identity, checked before
    /// anything is written. The replacement stays on disk, and is shown.
    @Test func aReplacementThatWouldLoseTheMergeStillRefusesFullAccess() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let provider = AIProviderCLI.codex.rawValue
        let here = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(timeIntervalSince1970: 1_000),
            messages: [.init(role: .user, text: "Outline it", date: Date(timeIntervalSince1970: 1_000)),
                       .init(role: .assistant, text: "Here.", date: Date(timeIntervalSince1970: 1_001))]
        )
        try AgentChatTranscriptStore.save(here, providerID: provider, in: workspace)
        let file = AgentChatTranscriptStore.url(providerID: provider, in: workspace)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let model = try chat(in: workspace, running: fake.script)
        let oldKey = try #require(model.chatGrantKey)
        // Older than anything here: the old chat with its new question would
        // win a merge.
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(timeIntervalSince1970: 500),
            messages: [.init(role: .user, text: "An old chat", date: Date(timeIntervalSince1970: 500))]
        )
        try AgentChatTranscriptStore.save(there, providerID: provider, in: workspace)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)

        #expect(await send(model).value == false)
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(!AgentChatFullAccess.shared.isOn(for: oldKey))
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")
        #expect(AgentChatTranscriptStore.load(providerID: provider, in: workspace).conversationID == there.conversationID)
        #expect(model.conversationID == there.conversationID)
        #expect(model.unsentPrompt == "Build the deck")
    }

    /// Sync writing another conversation while the turn is prepared (here,
    /// during the provider's version check) stops it before it starts: the
    /// last look before launch compares the conversation on disk with the one
    /// the turn was sent in, by its identity.
    @Test func aReplacementWrittenWhileTheTurnIsPreparedStopsItBeforeLaunch() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace), versionDelay: 1.5)
        let model = try chat(in: workspace, running: fake.script)
        let oldKey = try #require(model.chatGrantKey)
        let sending = send(model)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.isRunning)
        // Written as sync writes it, with no word to the chat.
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date().addingTimeInterval(3_600),
            messages: [.init(role: .user, text: "A new chat", date: Date().addingTimeInterval(3_600))]
        )
        try AgentChatTranscriptStore.save(there, providerID: AIProviderCLI.codex.rawValue, in: workspace)
        _ = await sending.value
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")
        #expect(!AgentChatFullAccess.shared.isOn(for: oldKey))
    }

    /// Sync replacing the chat while a reply sent with full access runs, and
    /// no pane is open, stops the reply: sync tells the chat. The chat adopts
    /// the replacement at once, and the stopped reply's words, newer than the
    /// replacement, are dropped rather than written back over it.
    @Test func aReplacementBySyncMidReplyStopsTheTurnWithNoPane() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace), works: true)
        let model = try chat(in: workspace, running: fake.script)
        let oldKey = try #require(model.chatGrantKey)
        let sending = send(model)
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.arrivingReply == "Working")
        // Another Mac's conversation, arriving through sync's import: newer
        // than the question, older than the reply's end would be.
        let staged = root(of: workspace).appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(),
            messages: [.init(role: .user, text: "A new chat", date: Date())]
        )
        try AgentChatTranscriptStore.encode(there).write(to: staged.appendingPathComponent("native-chat-codex.json"))
        try LampWorkspaceSync.importConversations(from: staged, into: workspace, fileManager: .default)
        for _ in 0..<200 where model.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!model.isRunning)
        #expect(read(fake.launched).contains(#""method":"turn/interrupt""#))
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")
        #expect(!AgentChatFullAccess.shared.isOn(for: oldKey))
        // The replacement stands, on disk and on screen.
        let saved = AgentChatTranscriptStore.load(providerID: AIProviderCLI.codex.rawValue, in: workspace)
        #expect(saved.conversationID == there.conversationID)
        #expect(saved.messages.map(\.text) == ["A new chat"])
        #expect(model.conversationID == there.conversationID)
        #expect(model.messages.compactMap(\.text) == ["A new chat"])
        if model.isRunning { model.cancel() }
        _ = await sending.value
    }

    /// A chat saved before conversations had ids is given one when it is
    /// sent to with full access, so sync replacing it mid-reply (here with
    /// another such chat, which has none) is known, and stops the reply.
    @Test func aLegacyChatReplacedMidReplyStops() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace), works: true)
        let provider = AIProviderCLI.codex.rawValue
        let legacy = AgentChatTranscript(
            messages: [.init(role: .user, text: "Outline it", date: Date(timeIntervalSince1970: 1_000)),
                       .init(role: .assistant, text: "Here.", date: Date(timeIntervalSince1970: 1_001))]
        )
        try AgentChatTranscriptStore.save(legacy, providerID: provider, in: workspace)
        let model = try chat(in: workspace, running: fake.script)
        #expect(model.conversationID == nil)
        let sending = send(model)
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.arrivingReply == "Working")
        #expect(model.conversationID != nil)
        #expect(AgentChatTranscriptStore.load(providerID: provider, in: workspace).conversationID == model.conversationID)
        // Another Mac's copy, still without an id, and newer.
        let staged = root(of: workspace).appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let there = AgentChatTranscript(
            startedAt: Date().addingTimeInterval(3_600),
            messages: [.init(role: .user, text: "Another Mac's", date: Date().addingTimeInterval(3_600))]
        )
        try AgentChatTranscriptStore.encode(there).write(to: staged.appendingPathComponent("native-chat-codex.json"))
        try LampWorkspaceSync.importConversations(from: staged, into: workspace, fileManager: .default)
        for _ in 0..<200 where model.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!model.isRunning)
        #expect(read(fake.launched).contains(#""method":"turn/interrupt""#))
        #expect(model.errorMessage?.contains("replaced") == true, "\(String(describing: model.errorMessage))")
        if model.isRunning { model.cancel() }
        _ = await sending.value
    }

    /// Consent given after sync has replaced the chat grants nothing: told,
    /// the chat has adopted the replacement; written unannounced, the chat on
    /// disk is checked as the answer is taken.
    @Test func confirmingAfterAReplacementGrantsNothing() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let provider = AIProviderCLI.codex.rawValue
        let here = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(timeIntervalSince1970: 1_000),
            messages: [.init(role: .user, text: "Outline it", date: Date(timeIntervalSince1970: 1_000))]
        )
        try AgentChatTranscriptStore.save(here, providerID: provider, in: workspace)
        let file = AgentChatTranscriptStore.url(providerID: provider, in: workspace)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()

        // Told by sync while the question is up.
        let asked = try #require(model.chatGrantKey)
        let staged = root(of: workspace).appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(),
            messages: [.init(role: .user, text: "A new chat", date: Date())]
        )
        try AgentChatTranscriptStore.encode(there).write(to: staged.appendingPathComponent("native-chat-codex.json"))
        try LampWorkspaceSync.importConversations(from: staged, into: workspace, fileManager: .default)
        for _ in 0..<40 where model.conversationID != there.conversationID { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.conversationID == there.conversationID)
        #expect(!model.turnOnFullAccess(askedFor: asked))
        #expect(!model.isFullAccessOn)

        // Written unannounced, keeping the file's date.
        let askedAgain = try #require(model.chatGrantKey)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let third = AgentChatTranscript(
            conversationID: UUID(), startedAt: Date(),
            messages: [.init(role: .user, text: "And another", date: Date())]
        )
        try AgentChatTranscriptStore.save(third, providerID: provider, in: workspace)
        #expect(!model.turnOnFullAccess(askedFor: askedAgain))
        #expect(!AgentChatFullAccess.shared.isOn(for: askedAgain))
        #expect(model.conversationID == third.conversationID)
    }

    /// A refused full-access message kept waiting in the queue is the one
    /// copy to send again: the copy kept on the chat for a reopened pane
    /// goes, or it would be put in the field as well and sent twice.
    @Test func aRefusedMessageKeptInTheQueueIsNotAlsoKeptForTheField() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let model = try chat(in: workspace, running: fake.script)
        // The transcript can't be written; the queue can.
        try FileManager.default.createDirectory(
            at: AgentChatTranscriptStore.url(providerID: AIProviderCLI.codex.rawValue, in: workspace),
            withIntermediateDirectories: true
        )
        #expect(await send(model).value == false)
        #expect(model.unsentPrompt == "Build the deck")
        // As the pane keeps it, refused with a reason.
        // The composer's words, with the space the person left after them.
        #expect(model.keepRefusedMessage("Build the deck  "))
        #expect(model.queued.map(\.text) == ["Build the deck"])
        #expect(model.unsentPrompt == nil)
        model.turnOffFullAccess()
    }

    /// The mark is what Lamp asked for, saved with the question in the
    /// turn's first save: on disk before the provider starts.
    @Test func theMarkIsSavedWithTheQuestionBeforeTheTurnStarts() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let model = try chat(in: workspace, running: fake.script)
        #expect(await send(model).value)
        let saved = try AgentChatTranscriptStore.decode(Data(contentsOf: fake.savedAtLaunch))
        let question = try #require(saved.events?.first { $0.kind == AgentChatTranscript.Event.said && $0.role == .user })
        #expect(question.text == "Build the deck")
        let mark = try #require(saved.events?.first { $0.kind == AgentChatTranscript.Event.fullAccess })
        #expect(mark.turn == question.turn)
        model.turnOffFullAccess()
    }

    /// A turn sent with full access whose first save fails (the chat's folder
    /// can't be written) is never launched: it is taken back, said, and the
    /// message is left to send again.
    @Test func aFullAccessTurnWhoseFirstSaveFailsIsNotLaunched() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let model = try chat(in: workspace, running: fake.script)
        let folder = AgentChatTranscriptStore.directory(in: workspace)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        #expect(await send(model).value == false)
        #expect(read(fake.launched).isEmpty, "\(read(fake.launched))")
        #expect(!model.isRunning)
        #expect(model.errorMessage?.contains("full access") == true, "\(String(describing: model.errorMessage))")
        #expect(!model.messages.contains { $0.text == "Build the deck" })
        #expect(model.events.isEmpty)
        // Kept on the chat, for a pane opened again if this one has gone.
        #expect(model.unsentPrompt == "Build the deck")
        model.turnOffFullAccess()
    }
}
