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

    /// A refused message's words belong to one place: a live pane takes them
    /// into its draft, after any newer words, and the copy kept on the chat
    /// goes; with no pane showing the chat, the copy stays for the next one.
    @Test func aLivePaneTakesARefusedMessageAndTheChatKeepsNoCopy() throws {
        let workspace = try writingWorkspace()
        defer { remove(workspace) }
        let model = NativeAgentChatModel(provider: .codex, workspace: workspace, mode: .writing)
        model.load()
        model.unsentPrompt = "Build the deck"
        let pane = UUID()
        // No pane showing the chat: kept.
        #expect(model.takeRefusedPrompt(into: "", pane: pane) == nil)
        #expect(model.unsentPrompt == "Build the deck")
        // A pane showing it takes it, after newer words, once.
        model.showsIn(PaneVisibility(), for: pane)
        #expect(model.takeRefusedPrompt(into: "Newer words", pane: pane) == "Newer words\n\nBuild the deck")
        #expect(model.unsentPrompt == nil)
        #expect(model.takeRefusedPrompt(into: "", pane: pane) == nil)
        model.stopShowing(for: pane)
        #expect(NativeAgentChatModel.merging("Build the deck", into: "  ") == "Build the deck")
        #expect(NativeAgentChatModel.merging("Build the deck", into: "Build the deck, please") == "Build the deck, please")
    }
}

/// The chat model driving a fake Codex app-server through a whole turn sent
/// with full access: one decision at send; stopped only by Turn Off; the
/// merge deciding at the end whether its grant stands; the mark saved with
/// the question, and never launched without it.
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

    /// A fake `codex`: its app server logs that it was launched and what Lamp
    /// sent, copies the chat's saved transcript as it stands at launch, opens
    /// the thread and turn, says "Working", and, if `works`, keeps working
    /// until interrupted. With `holdsPreparation`, `--version` (asked while
    /// the turn is prepared) answers only once the test calls `let go(_:)`
    /// with `.preparation`; with `holdsTurn`, the turn ends only once it is
    /// let go with `.turn`. Nothing waits on a clock, so a loaded machine
    /// can't end either before the test has looked.
    private func fakeCodex(
        in folder: URL, holdsPreparation: Bool = false, works: Bool = false, holdsTurn: Bool = false
    ) throws -> (script: URL, launched: URL, savedAtLaunch: URL) {
        let launched = folder.appendingPathComponent("launched.log")
        let savedAtLaunch = folder.appendingPathComponent("saved-at-launch.json")
        let script = folder.appendingPathComponent("codex")
        // Bounded, so a test that fails before letting go doesn't hang.
        func waitFor(_ hold: Hold) -> String {
            #"n=0; while [ ! -f \#(quoted(folder.appendingPathComponent(hold.rawValue).path)) ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done"#
        }
        var lines = [
            "#!/bin/sh",
            "log=\(quoted(launched.path)); saved=\(quoted(savedAtLaunch.path))",
            #"if [ "$1" = "--version" ]; then \#(holdsPreparation ? waitFor(.preparation) : ":"); echo "codex-cli 0.170.0"; exit 0; fi"#,
            #"[ "$1" = "app-server" ] || exit 0"#,
            #"echo "launched $*" >> "$log""#,
            #"cp .lamp/native-chat-codex.json "$saved" 2>/dev/null"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":1,"result":{}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log""#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; case "$l" in *'"danger-full-access"'*) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"dangerFullAccess"},"approvalPolicy":"never"}}';; *) echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}';; esac"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"}}}'"#,
            #"echo '{"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"Working"}}'"#,
        ]
        if holdsTurn { lines.append(waitFor(.turn)) }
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

    enum Hold: String {
        case preparation = "let-preparation-go"
        case turn = "let-turn-go"
    }

    /// Lets a held fake go on.
    private func letGo(_ hold: Hold, in folder: URL) {
        FileManager.default.createFile(atPath: folder.appendingPathComponent(hold.rawValue).path, contents: nil)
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
        let fake = try fakeCodex(in: root(of: workspace), holdsPreparation: true)
        let model = try chat(in: workspace, running: fake.script)
        let sending = send(model)
        for _ in 0..<200 where !model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isRunning)
        #expect(model.turnOffStopsTheReply)
        model.turnOffFullAccess()
        #expect(model.fullAccessStrip(settingOn: model.isFullAccessOn) == .stopping)
        // Only now may preparation finish: it can't have before Turn Off.
        letGo(.preparation, in: root(of: workspace))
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

    /// A first save that loses the question launches nothing: here another
    /// Mac's newer conversation, arriving as the turn is sent (its file
    /// rewritten with the old date, as sync can), wins the save's merge. The
    /// chat takes it in, its grant going with the old conversation, and the
    /// send is taken back and said, for the person to send again.
    @Test func aFirstSaveThatLosesTheQuestionLaunchesNothing() async throws {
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
        #expect(model.errorMessage?.contains("wasn’t started with full access") == true, "\(String(describing: model.errorMessage))")
        #expect(model.unsentPrompt == "Build the deck")
    }

    /// Another conversation written to the chat's file mid-turn changes
    /// nothing until the turn ends: the reply runs on, its access as sent.
    /// Then the merge decides, as for any turn. Where the old conversation
    /// wins (another Mac's New Chat, older than the reply), it is the chat
    /// and its grant stands; where the replacement wins, the chat takes it
    /// in and the grant goes.
    @Test(arguments: [true, false])
    func aTranscriptReplacedMidTurnChangesNothingUntilTheTurnEnds(replacementIsOlder: Bool) async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace), holdsTurn: true)
        let provider = AIProviderCLI.codex.rawValue
        let model = try chat(in: workspace, running: fake.script)
        let sending = send(model)
        for _ in 0..<200 where model.arrivingReply.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.arrivingReply == "Working")
        let sentIn = try #require(model.conversationID)
        let key = try #require(model.chatGrantKey)
        let date = replacementIsOlder ? Date(timeIntervalSince1970: 500) : Date().addingTimeInterval(3_600)
        let there = AgentChatTranscript(
            conversationID: UUID(), startedAt: date, messages: [.init(role: .user, text: "A new chat", date: date)]
        )
        try AgentChatTranscriptStore.save(there, providerID: provider, in: workspace)
        // Mid-turn: nothing changes, though the chat looks, as an open pane
        // does when the file changes. The turn is held, so this is a look at
        // the turn still running, however long that took.
        model.reloadIfChangedOnDisk()
        #expect(model.isRunning)
        #expect(!model.isStopping)
        #expect(model.conversationID == sentIn)
        #expect(AgentChatFullAccess.shared.isOn(for: key))
        letGo(.turn, in: root(of: workspace))
        #expect(await sending.value)
        #expect(!read(fake.launched).contains("turn/interrupt"))
        let saved = AgentChatTranscriptStore.load(providerID: provider, in: workspace)
        if replacementIsOlder {
            // The reply's conversation won: it is the chat, its grant stands.
            #expect(saved.conversationID == sentIn)
            #expect(model.conversationID == sentIn)
            #expect(model.isFullAccessOn)
        } else {
            // The replacement won: the chat takes it in, the grant goes.
            #expect(saved.conversationID == there.conversationID)
            #expect(model.conversationID == there.conversationID)
            #expect(!AgentChatFullAccess.shared.isOn(for: key))
            #expect(!model.isFullAccessOn)
        }
        model.turnOffFullAccess()
    }

    /// A chat saved before conversations had ids keeps none through a send
    /// with full access, its grant held, as Allow for This Chat's is, under
    /// the name the chat goes by in memory.
    @Test func aLegacyChatKeepsItsNilIdAndItsGrant() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let fake = try fakeCodex(in: root(of: workspace))
        let provider = AIProviderCLI.codex.rawValue
        let legacy = AgentChatTranscript(
            messages: [.init(role: .user, text: "Outline it", date: Date(timeIntervalSince1970: 1_000)),
                       .init(role: .assistant, text: "Here.", date: Date(timeIntervalSince1970: 1_001))]
        )
        try AgentChatTranscriptStore.save(legacy, providerID: provider, in: workspace)
        let model = try chat(in: workspace, running: fake.script)
        #expect(model.conversationID == nil)
        let key = try #require(model.chatGrantKey)
        #expect(await send(model).value)
        #expect(read(fake.launched).contains(#""sandbox":"danger-full-access""#))
        #expect(model.conversationID == nil)
        #expect(AgentChatTranscriptStore.load(providerID: provider, in: workspace).conversationID == nil)
        #expect(model.chatGrantKey == key)
        #expect(model.isFullAccessOn)
        #expect(model.events.contains { $0.kind == AgentChatTranscript.Event.fullAccess })
        model.turnOffFullAccess()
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

    @Test func aRefusedQueuedSendCannotVerifyItsRetry() async throws {
        let workspace = try writingWorkspace()
        defer { try? FileManager.default.removeItem(at: root(of: workspace)) }
        let f = try ObservationFixture(workspace: workspace)
        let fake = try fakeCodex(in: root(of: workspace))
        let model = try chat(in: workspace, running: fake.script)
        defer { model.turnOffFullAccess() }
        let id = try #require(model.enqueue("Build the deck"))
        var retrying = false
        var starts: [UUID] = [], ends: [UUID] = []
        model.observeTurn(for: "pane", boundary: { ending, starting in
            if let starting { starts.append(starting) }
            if let ending { ends.append(ending) }
            if retrying && ending != nil { f.observer.invalidateTurn() }
            do { try f.editor.turnBoundary(in: workspace, ending: ending, starting: starting) }
            catch { Issue.record(error) }
        }) { _ in }
        defer { model.stopObservingTurn(for: "pane") }
        func attempt() async -> Bool {
            await model.send("Build the deck", contextualPrompt: "Build the deck", messageID: id,
                             inConversation: model.conversationID, notifiesWhenDone: false)
        }
        let transcript = AgentChatTranscriptStore.url(providerID: AIProviderCLI.codex.rawValue, in: workspace)
        try FileManager.default.createDirectory(at: transcript, withIntermediateDirectories: true)
        #expect(await !attempt())
        #expect(read(fake.launched).isEmpty && model.queued.map(\.id) == [id])
        #expect(starts.isEmpty && ends.isEmpty)
        #expect(await f.observer.history.refusal(for: [id]) != nil)

        try FileManager.default.removeItem(at: transcript)
        retrying = true
        #expect(await attempt())
        #expect(!read(fake.launched).isEmpty && model.queued.isEmpty)
        #expect(starts == [id] && ends == [id])
        #expect(await f.observer.history.refusal(for: [id]) != nil)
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
