import AppKit
import CloudKit
import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Chats from a paired phone, both ends run here: the Mac's own host over a
/// temporary library, and core's side of the phone, joined by closures. No
/// network, keychain or iCloud, and a Codex that is a script. In the chat
/// list's suite, whose tests run one at a time: both stand a file in for the
/// helper.
extension LampChatListTests {
    /// A phone, paired before, on one connection.
    @MainActor private final class Phone {
        private var link: LampAgentRemoteDeviceConnection
        private let host: AgentRemoteHost
        private var peer: AgentRemoteHost.Peer!
        private(set) var isConnected = false
        private(set) var isCut = false
        private(set) var heard: [LampAgentRemoteMessage] = []

        init(_ host: AgentRemoteHost, as saved: LampAgentRemoteRememberedHost) {
            self.host = host
            link = LampAgentRemoteDeviceConnection(remembered: [saved], hostName: "Mac", clientName: "Phone")
            // Each way on a later turn of the main queue, as a network is.
            peer = host.peer(
                write: { [weak self] data in DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(data) } } },
                cut: { [weak self] in self?.isCut = true }
            )
            host.join(peer)
        }

        private func receive(_ data: Data) { perform(link.receive(data)) }

        private func perform(_ effects: [LampAgentRemoteDeviceConnection.Effect]) {
            for effect in effects {
                switch effect {
                case .send(let data):
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.host.take(data, from: self.peer) } }
                case .connected: isConnected = true
                case .received(let message): heard.append(message)
                default: break
                }
            }
        }

        /// Says these in one go, so the Mac has the last before it has done
        /// anything about the first.
        func say(_ messages: LampAgentRemoteMessage...) {
            var data = Data()
            for message in messages {
                for case .send(let frame) in link.seal(message) { data += frame }
            }
            perform([.send(data)])
        }

        func answers(to request: UUID) -> [LampAgentRemoteMessage] { heard.filter { $0.requestID == request } }

        /// Whether the Mac has said the question arrived.
        func isTold(of request: UUID) -> Bool {
            answers(to: request).contains { $0.snapshot?.askedBy?.contains { $0.requestID == request } == true }
        }
    }

    /// A Mac with one phone paired, its library at `root`.
    @MainActor private final class Mac {
        let host: AgentRemoteHost
        let model: LibraryModel
        let database: FakePushStore
        let push: AgentTurnPush
        private(set) var saved: LampAgentRemoteRememberedHost
        var isSwitchedOn: Bool { get { box.value } set { box.value = newValue } }

        @MainActor private final class Box { var value = true }
        private let box = Box()

        init(root: URL, defaults: UserDefaults, database: FakePushStore = FakePushStore(), isSwitchedOn: Bool = true) async throws {
            self.database = database
            box.value = isSwitchedOn
            let trust = LampAgentRemoteTrustStore(storage: LampPresentationRemoteTrustMemory())
            let paired = trust.pair(name: "Phone")
            saved = LampAgentRemoteRememberedHost(
                id: "mac", name: "Mac", deviceID: paired.credential.deviceID, deviceKey: paired.credential.deviceKey,
                hostSecret: paired.hostSecret, pairedAt: Date())
            push = AgentTurnPush(
                store: database.store, defaults: defaults, isOn: { true }, showsReply: { true },
                now: { Date(timeIntervalSince1970: 1_000_000) }, pause: { _ in })
            host = AgentRemoteHost(
                trust: trust, push: push, usesNetwork: false, isAIOn: { true }, isSwitchedOn: { [box] in box.value })
            model = LibraryModel(library: LampLibrary(rootURL: root), defaults: defaults, agentApplicationSupportURL: nil)
            await model.refreshNow()
            host.attach(model) {}
            if isSwitchedOn { try await waitUntil { !self.host.devices.isEmpty } }
        }

        func phone() async throws -> Phone {
            let phone = Phone(host, as: saved)
            try await waitUntil { phone.isConnected }
            return phone
        }
    }

    /// A Codex that notes each turn it is asked for, and answers it at once,
    /// or once there is a file at `mayEnd`.
    private func fakeCodex(in root: URL, endingOnce mayEnd: URL? = nil) throws -> (path: String, turns: () -> Int) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("turns.log"), script = root.appendingPathComponent("codex")
        try [
            "#!/bin/sh",
            // A reader chat's turn is one command; a writing's is a session.
            "if [ \"$1 $2\" = 'exec --json' ]; then echo turn >> '\(log.path)'",
            #"echo '{"type":"thread.started","thread_id":"t1"}'"#,
            #"echo '{"type":"item.completed","item":{"type":"agent_message","text":"Done."}}'"#,
            #"echo '{"type":"turn.completed"}'; exit 0; fi"#,
            #"[ "$1" = "app-server" ] || exit 0"#,
            #"read -r l; echo '{"id":1,"result":{}}'"#,
            "read -r l",
            #"read -r l; echo '{"id":2,"result":{"thread":{"id":"t1"},"sandbox":{"type":"workspaceWrite","writableRoots":[],"networkAccess":false,"excludeTmpdirEnvVar":false,"excludeSlashTmp":false},"approvalPolicy":"on-request"}}'"#,
            "read -r l; echo turn >> '\(log.path)'",
            #"echo '{"id":3,"result":{"turn":{"id":"u1"}}}'"#,
            #"echo '{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}'"#,
            mayEnd.map { "while [ ! -e '\($0.path)' ]; do sleep 0.05; done" } ?? ":",
            #"echo '{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":"Done.","phase":"final_answer"}}}'"#,
            #"echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed"}}}'"#,
            "while read -r l; do :; done; exit 0",
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script.path, { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count })
    }

    private func withHelper(_ work: (URL, TemporaryDefaults) async throws -> Void) async throws {
        let temporary = TemporaryDefaults("lamp.remote-host.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("remote-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentModuleAccessPreferences.helperForTesting = URL(fileURLWithPath: "/usr/bin/true")
        defer {
            AgentModuleAccessPreferences.helperForTesting = nil
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        try await work(root, temporary)
    }

    /// A question that begins a reader chat, sent again before the Mac has
    /// got it ready, and again once Lamp has been opened anew: asked once,
    /// and each time the phone is told that it arrived.
    @Test func aQuestionAPhoneSendsAgainIsAskedOnce() async throws {
        try await withHelper { base, temporary in
            let root = base.appendingPathComponent("Library")
            let codex = try fakeCodex(in: base)
            let mac = try await Mac(root: root, defaults: temporary.defaults)
            let phone = try await mac.phone()

            let request = UUID()
            // The chat has the request's id, so its model can be given the
            // script before there is a chat.
            let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: request)
            let mode = AgentChatMode.reader(try ReaderChatTurns.prepare(
                workspace: workspace, policy: ReaderChatTurns.currentAccessPolicy(libraryModel: mac.model), libraryRootURL: root))
            let chat = KeptAgentChats.model(provider: .codex, workspace: workspace, mode: mode)
            chat.executableForTesting = codex.path
            chat.isAIFeaturesOn = { true }
            let question = LampAgentRemoteMessage.startChat(
                .init(provider: "codex", firstMessage: "Who wrote Hebrews?"), requestID: request)
            phone.say(question, question)
            try await waitUntil { phone.isTold(of: request) || phone.heard.contains { $0.kind == .failed } }
            try await waitUntil { !chat.isRunning && chat.messages.count == 2 }
            #expect(!phone.heard.contains { $0.kind == .failed }, "\(phone.heard.compactMap(\.errorMessage))")
            #expect(codex.turns() == 1)
            #expect(chat.messages.first?.id == request && chat.messages.last?.text == "Done.")
            #expect(phone.answers(to: request).allSatisfy { $0.snapshot?.summary.id == request.uuidString })

            // The next launch, which no chat is loaded in: the library
            // elsewhere. And its chat has gone over to another provider,
            // whose side of it never had the question.
            let moved = base.appendingPathComponent("Moved")
            try FileManager.default.copyItem(at: root, to: moved)
            let movedChat = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: moved, chatID: request)
            var choices = AgentChatChoicesStore.load(in: movedChat)
            choices.set(AIProviderCLI.claude.rawValue, for: AgentChatChoices.providerKey)
            try AgentChatChoicesStore.save(choices, in: movedChat)
            // Nothing here is to run; a fault that ran it reaches no provider.
            KeptAgentChats.model(provider: .claude, workspace: movedChat, mode: mode).executableForTesting = "/usr/bin/false"
            let next = try await Mac(root: moved, defaults: temporary.defaults)
            let again = try await next.phone()
            again.say(question)
            try await waitUntil { !again.answers(to: request).isEmpty }
            try #require(again.isTold(of: request))
            // Undone since, and sent in the chat, as a phone that has it open
            // sends it.
            var undone = AgentChatTranscriptStore.load(providerID: "codex", in: movedChat)
            undone.messages = []
            undone.events = []
            undone.removedTurns = [request]
            try AgentChatTranscriptStore.save(undone, providerID: "codex", in: movedChat)
            try #require(AgentChatTranscriptStore.load(providerID: "codex", in: movedChat).messages.isEmpty)
            let open = try await next.phone()
            open.say(.send("Who wrote Hebrews?", to: request.uuidString, requestID: request))
            try await waitUntil { open.heard.contains { $0.kind == .snapshot || $0.kind == .failed } }
            #expect(open.isTold(of: request))
            #expect(!KeptAgentChats.isRunning(in: movedChat) && codex.turns() == 1)
        }
    }

    /// A writing whose chat, with Codex, has had `turns`: its id, its
    /// workspace, that chat and one with Claude, which nothing should reach.
    private func writing(
        in mac: Mac, turns: Int, codex: String
    ) async throws -> (id: String, workspace: URL, chat: NativeAgentChatModel, other: NativeAgentChatModel) {
        let id = UUID().uuidString
        _ = try await mac.model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: "personal-devotionals", moduleName: "My Writing", title: "Grace", category: nil,
            seriesName: nil, content: "Grace alone.", mediaJSON: nil, isEditable: true))
        await mac.model.refreshNow()
        let workspace = LampWritingWorkspace.url(libraryRootURL: mac.model.library.rootURL, writingID: id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try AgentChatTranscriptStore.save(ChatPaneHost.conversation(turns: turns), providerID: "codex", in: workspace)
        var choices = AgentChatChoicesStore.load(in: workspace)
        choices.set("codex", for: AgentChatChoices.providerKey)
        try AgentChatChoicesStore.save(choices, in: workspace)
        let chat = WritingChatTurns.model(provider: .codex, workspace: workspace)
        chat.load()
        chat.executableForTesting = codex
        chat.isAIFeaturesOn = { true }
        let other = WritingChatTurns.model(provider: .claude, workspace: workspace)
        other.executableForTesting = "/usr/bin/false"
        return (id, workspace, chat, other)
    }

    /// A writing's chat is with one provider. A phone that names another,
    /// not knowing of the chat, is told whose it is and sent the list that
    /// has it, and nothing is asked. The same where it has opened the chat
    /// since, as one can while its question is made ready.
    @Test(arguments: [false, true]) func aFirstQuestionForAnotherProviderIsRefusedByName(isOpen: Bool) async throws {
        try await withHelper { base, temporary in
            let codex = try fakeCodex(in: base)
            let mac = try await Mac(root: base.appendingPathComponent("Library"), defaults: temporary.defaults)
            let (id, workspace, chat, other) = try await writing(in: mac, turns: 1, codex: codex.path)

            let phone = try await mac.phone()
            func ask(_ provider: String) -> (UUID, LampAgentRemoteMessage) {
                let request = UUID()
                return (request, .startChat(
                    .init(kind: LampAgentRemoteChatSummary.writing, provider: provider, writingID: id, firstMessage: "Shorten it"),
                    requestID: request))
            }
            if isOpen {
                let opened = UUID()
                phone.say(.openChat(LampAgentRemoteHosting.Chat.writing(id).id, requestID: opened))
                try await waitUntil { phone.answers(to: opened).contains { $0.snapshot != nil } }
            }
            let (refused, question) = ask("claude")
            phone.say(question)
            try await waitUntil { !phone.answers(to: refused).isEmpty }
            let answer = try #require(phone.answers(to: refused).first)
            try #require(answer.kind == .failed)
            #expect(answer.errorMessage?.contains("already has a chat with Codex") == true, "\(String(describing: answer.errorMessage))")
            #expect(answer.errorCode == LampAgentRemoteFailure.otherProvider)
            // After the refusal, and not the list a phone asks for as it connects.
            try await waitUntil { phone.heard.last?.kind == .chats }
            #expect(phone.heard.last?.requestID == nil && phone.heard.last?.chats?.map(\.writingID) == [id])
            #expect(chat.messages.count == 2 && other.messages.isEmpty)

            // Naming the one it has goes on in it, and the snapshot that says
            // so names the start, which a phone waits for.
            let (taken, same) = ask("codex")
            phone.say(same)
            try await waitUntil { codex.turns() == 1 && !chat.isRunning || phone.answers(to: taken).contains { $0.kind == .failed } }
            #expect(chat.messages.contains { $0.id == taken }, "\(phone.answers(to: taken).compactMap(\.errorMessage))")
            #expect(phone.answers(to: taken).contains { $0.kind == .snapshot })
            try await waitUntil { KeptAgentChats.turnsInHand(in: workspace) == 0 }
        }
    }

    /// A writing's assistant, as its editor shows it.
    private struct WritingPane: View {
        let id: String
        let root: URL
        @State private var turn: UUID?
        private var focus: WritingEditorFocus { .init(documentPath: "draft.md", documentName: "Main Prose", isVisual: true) }
        var body: some View {
            DevotionalAgentWorkspaceView(
                libraryRootURL: root, bundledModulesArchiveURL: nil, devotionalID: id, editorToken: UUID(),
                setupContentsReady: { false }, draft: WritingProse(),
                recoverySource: .library(root: nil, existingWritingIDs: []), contextDocument: "",
                editorFocus: focus, currentFocus: { focus }, importDraft: { _ in }, readEditorPage: {},
                editorWriting: { "" }, chatTurn: $turn, observeCompanions: { _, _ in }
            )
        }
    }

    /// Words typed in a writing's chat on the Mac and not sent stay in each
    /// window's field, its own, when a phone moves the chat to another
    /// provider; and go when they are sent.
    @Test func wordsTypedOnTheMacOutliveAPhonesPick() async throws {
        try await withHelper { base, temporary in
            let mac = try await Mac(root: base.appendingPathComponent("Library"), defaults: temporary.defaults)
            let (id, workspace, _, claude) = try await writing(in: mac, turns: 0, codex: "/usr/bin/false")
            NativeAgentChatView.connectionForTesting = .connected
            defer { NativeAgentChatView.connectionForTesting = nil }
            let sync = LibrarySyncController(defaults: temporary.defaults, passwords: FakeSyncPasswords().seam)
            let windows = (0..<2).map { _ in
                let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 640),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: WritingPane(id: id, root: mac.model.library.rootURL)
                    .frame(width: 480, height: 640).environmentObject(mac.model).environmentObject(sync)
                    .defaultAppStorage(temporary.defaults))
                window.showOffScreen()
                return window
            }
            defer { windows.forEach { $0.close() } }
            @MainActor func field(_ view: NSView) -> NSTextField? {
                (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first
            }
            @MainActor func fields() -> [NSTextField] {
                windows.compactMap { window in
                    window.contentView?.layoutSubtreeIfNeeded()
                    return window.contentView.flatMap(field)
                }
            }
            try await waitUntil { fields().count == 2 }
            for (window, words) in zip(windows, ["Shorten the first", "Lengthen the last"]) {
                #expect(window.makeFirstResponder(try #require(window.contentView.flatMap(field))))
                try #require(window.firstResponder as? NSTextView)
                    .insertText(words, replacementRange: NSRange(location: 0, length: 0))
            }
            let before = fields()

            let phone = try await mac.phone(), asked = UUID()
            phone.say(.startChat(
                .init(kind: LampAgentRemoteChatSummary.writing, provider: "claude", writingID: id, firstMessage: "Hi"),
                requestID: asked))
            try await waitUntil { !phone.answers(to: asked).isEmpty }
            #expect(AgentChatChoicesStore.load(in: workspace).value(for: AgentChatChoices.providerKey) == "claude")
            // Another field in each window, which is the new pane's.
            try await waitUntil { zip(before, fields()).allSatisfy { $0 !== $1 } && claude.messages.count > 1 }
            try #require(fields().map(\.stringValue) == ["Shorten the first", "Lengthen the last"])

            try await waitUntil { KeptAgentChats.turnsInHand(in: workspace) == 0 }
            #expect(windows[0].makeFirstResponder(fields()[0]))
            try #require(windows[0].firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await waitUntil { claude.messages.contains { $0.content == .person("Shorten the first") } || claude.queued.count == 1 }
            try await waitUntil { fields().map(\.stringValue) == ["", "Lengthen the last"] }
            try await waitUntil { KeptAgentChats.turnsInHand(in: workspace) == 0 && !claude.isRunning }
        }
    }

    /// Chats turned off and on again after a turn has ended, while the Mac
    /// takes in what it wrote: that turn is told to nobody, and the next is.
    @Test func aTurnIsNotToldAcrossBeingTurnedOff() async throws {
        try await withHelper { base, temporary in
            let mayEnd = base.appendingPathComponent("may-end")
            let codex = try fakeCodex(in: base, endingOnce: mayEnd)
            let mac = try await Mac(root: base.appendingPathComponent("Library"), defaults: temporary.defaults)
            mac.database.turnOn([mac.saved.deviceID])
            let (id, workspace, chat, _) = try await writing(in: mac, turns: 1, codex: codex.path)
            let phone = try await mac.phone(), chatID = LampAgentRemoteHosting.Chat.writing(id).id
            @MainActor func ask(_ request: UUID) {
                phone.say(.startChat(
                    .init(kind: LampAgentRemoteChatSummary.writing, provider: "codex", writingID: id, firstMessage: "Shorten it"),
                    requestID: request))
            }
            ask(UUID())
            try await waitUntil { codex.turns() == 1 }
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            holdNow(mac.model.library, until: release)
            try Data().write(to: mayEnd)
            try await waitUntil { chat.lastTurnOutcome != nil && !chat.isRunning }
            // Its outcome is read as its send returns, in a turn or two of
            // the main queue; what follows waits for the library.
            for _ in 0..<50 { await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } } }
            #expect(KeptAgentChats.turnsInHand(in: workspace) > 0)
            mac.push.clear()
            release.signal()
            try await waitUntil { KeptAgentChats.turnsInHand(in: workspace) == 0 }
            await mac.push.tail?.value
            #expect(mac.database.records.isEmpty)

            ask(UUID())
            try await waitUntil { codex.turns() == 2 && KeptAgentChats.turnsInHand(in: workspace) == 0 }
            await mac.push.tail?.value
            #expect(mac.database.records == ["turn.\(mac.saved.deviceID).\(chatID)"])
        }
    }

    /// Holds the library before anything else can reach it.
    private func holdNow(_ library: LampLibrary, until release: DispatchSemaphore) {
        let reached = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { await library.hold(until: release) { reached.signal() } }
        #expect(reached.wait(timeout: .now() + 60) == .success, "The library was never held")
    }

    enum End { case forgotten, turnedOff, foundOff }

    /// Forgetting the phone, or turning chats from devices off, takes its
    /// records out of iCloud; and so does finding them off at launch, where
    /// a quit came first and no device has been read.
    @Test(arguments: [End.forgotten, .turnedOff, .foundOff]) func aPhoneNoLongerServedLeavesNoRecords(_ end: End) async throws {
        try await withHelper { base, temporary in
            let root = base.appendingPathComponent("Library")
            let mac = try await Mac(root: root, defaults: temporary.defaults)
            let phone = try await mac.phone()
            mac.database.turnOn([mac.saved.deviceID, "another"])
            for device in [mac.saved.deviceID, "another"] {
                mac.push.tell(.init(
                    deviceID: device, chat: .writing("a"), turnID: UUID(), title: "Talk", subtitle: "",
                    outcome: .replied("Grace."), endedAt: Date())) { true }
            }
            await mac.push.tail?.value
            #expect(mac.database.records.count == 2)
            switch end {
            case .forgotten:
                mac.host.forget(try #require(mac.host.devices.first))
                #expect(phone.isCut)
            case .turnedOff:
                mac.isSwitchedOn = false
                mac.host.followSettings()
                #expect(phone.isCut)
            case .foundOff:
                let next = try await Mac(root: root, defaults: temporary.defaults, database: mac.database, isSwitchedOn: false)
                await next.push.tail?.value
                #expect(next.host.devices.isEmpty)
            }
            await mac.push.tail?.value
            #expect(mac.database.records == (end == .forgotten ? ["turn.another.writing:a"] : []))
        }
    }

    /// What isn't listed is looked for as the Mac first serves devices, and
    /// not at the next launch that day, which takes away a wait that the last
    /// one was quit in.
    @Test func servingDevicesTakesAwayWhatWasLeft() async throws {
        try await withHelper { base, temporary in
            let root = base.appendingPathComponent("Library")
            let mac = try await Mac(root: root, defaults: temporary.defaults)
            await mac.push.tail?.value
            #expect(mac.database.calls == ["records"])
            mac.database.turnOn(["phone"])
            mac.push.tellWaiting(.init(
                deviceID: "phone", chat: .writing("a"), title: "Talk", providerName: "Codex", began: Date())) { true }
            await mac.push.tail?.value
            #expect(mac.database.records == ["wait.phone.writing:a"])
            let next = try await Mac(root: root, defaults: temporary.defaults, database: mac.database)
            await next.push.tail?.value
            #expect(mac.database.records.isEmpty)
            #expect(mac.database.calls.filter { $0 == "records" }.count == 1)
        }
    }

    /// A long chat's snapshot names its latest questions, and an old one sent
    /// again besides, which is still known for one already asked.
    @Test func aLongChatNamesItsLatestQuestions() async throws {
        try await withHelper { base, temporary in
            let mac = try await Mac(root: base.appendingPathComponent("Library"), defaults: temporary.defaults)
            let (id, _, chat, _) = try await writing(in: mac, turns: 70, codex: "/usr/bin/false")
            let questions = chat.messages.filter(\.isSender).map(\.id)
            let chatID = LampAgentRemoteHosting.Chat.writing(id).id
            let phone = try await mac.phone()
            let opened = UUID(), old = try #require(questions.first)
            phone.say(.openChat(chatID, requestID: opened))
            try await waitUntil { !phone.answers(to: opened).isEmpty }
            #expect(phone.answers(to: opened).first?.snapshot?.askedBy?.map(\.requestID) == Array(questions.suffix(64)))
            phone.say(.send("Question 0 about this section?", to: chatID, requestID: old))
            try await waitUntil { !phone.answers(to: old).isEmpty }
            #expect(phone.answers(to: old).first?.snapshot?.askedBy?.map(\.requestID) == questions.suffix(64) + [old])
            #expect(chat.messages.count == 140)
        }
    }

    /// The switch for the reply's words is for paired devices as much as for
    /// this Mac: it can be changed while either is told of a turn.
    @Test func theSwitchForTheReplyIsOpenWhileADeviceIsTold() async throws {
        for dark in [false, true] {
            for devices in [false, true] {
                let temporary = TemporaryDefaults("lamp.turn-settings.")
                defer { temporary.remove() }
                temporary.defaults.set(devices, forKey: AgentRemoteHost.enabledKey)
                let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 560, height: 300),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: Form { AgentTurnNotificationSettings() }
                    .formStyle(.grouped).defaultAppStorage(temporary.defaults))
                window.contentView = host
                window.setContentSize(NSSize(width: 560, height: 300))
                window.showOffScreen()
                func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
                for _ in 0..<5 {
                    await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                }
                let switches = all(host).compactMap { $0 as? NSControl }.filter { $0 is NSSwitch || $0 is NSButton }
                #expect(switches.map(\.isEnabled) == [true, devices])
                if let folder = ProcessInfo.processInfo.environment["LAMP_TURN_SETTINGS_CAPTURE"] {
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try #require(rep.representation(using: .png, properties: [:])).write(
                        to: URL(fileURLWithPath: folder, isDirectory: true)
                            .appendingPathComponent("turn-settings-\(dark ? "dark" : "light")-\(devices ? "devices" : "neither").png"))
                }
            }
        }
    }
}
