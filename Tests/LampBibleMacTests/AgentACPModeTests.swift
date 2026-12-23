import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Antigravity's session modes: those it reports, offered by chat (all four
/// in a writing, the two that ask in a reader chat), and the chosen one sent
/// on every turn and kept with the chat.
struct AgentACPModeTests {
    /// What `agy acp` 1.5.14 answered `session/new` on 2026-12-04, its
    /// models left out.
    static let recorded = #"""
    {"sessionId":"s1","modes":{"currentModeId":"default","availableModes":[{"id":"default","name":"Default","description":"Ask before edits and commands, per your permission settings."},{"id":"accept-edits","name":"Accept edits","description":"Approve file edits in the workspace without asking."},{"id":"auto","name":"Auto","description":"Approve edits and safe commands; ask before irreversible actions."},{"id":"plan","name":"Plan","description":"Plan carefully before executing a task."}]},"configOptions":[{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"default","options":[{"value":"default","name":"Default","description":"Ask before edits and commands, per your permission settings."},{"value":"accept-edits","name":"Accept edits","description":"Approve file edits in the workspace without asking."},{"value":"auto","name":"Auto","description":"Approve edits and safe commands; ask before irreversible actions."},{"value":"plan","name":"Plan","description":"Plan carefully before executing a task."}]}]}
    """#

    private func opened(_ text: String = recorded) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func theModesAreThoseAntigravityReportsAndTheAskingOnesAreOffered() throws {
        let modes = AgentACPCatalogue.modes(in: try opened())
        #expect(modes.map(\.value) == ["default", "accept-edits", "auto", "plan"])
        #expect(modes.map(\.name) == ["Default", "Accept edits", "Auto", "Plan"])
        let catalogue = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: modes)
        // A writing offers all four; a reader chat holds back those that
        // would act without asking.
        #expect(catalogue.offeredModes(on: .writing).map(\.value) == ["default", "accept-edits", "auto", "plan"])
        #expect(catalogue.offeredModes(on: .reader).map(\.value) == ["default", "plan"])
        #expect(catalogue.modeName("plan") == "Plan")
        // Read from the mode option where `modes` is missing.
        var optionOnly = try opened()
        optionOnly["modes"] = nil
        #expect(AgentACPCatalogue.modes(in: optionOnly).map(\.value) == ["default", "accept-edits", "auto", "plan"])
        // A mode Lamp hasn't met is held back everywhere.
        #expect(!AgentChatModeChoice.isOffered("yolo", on: .writing))
        #expect(!AgentChatModeChoice.isOffered("yolo", on: .reader))
    }

    /// An Antigravity that reports no mode Lamp offers, or none at all,
    /// still has the asking one to go back to.
    @Test func theAskingModeIsOfferedWhereNoneIsReported() throws {
        var bare = try opened()
        bare["modes"] = nil
        bare["configOptions"] = nil
        let none = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: AgentACPCatalogue.modes(in: bare))
        #expect(none.offeredModes(on: .writing).map(\.value) == ["default"])
        #expect(none.offeredModes(on: .reader).map(\.value) == ["default"])
        let onlyHeld = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: [.init(value: "auto", name: "Auto")])
        #expect(onlyHeld.offeredModes(on: .reader).map(\.value) == ["default"])
        // A writing offered only modes that act unasked still has one that
        // asks to go back to.
        #expect(onlyHeld.offeredModes(on: .writing).map(\.value) == ["default", "auto"])
        let unasked = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: [
            .init(value: "accept-edits", name: "Accept edits"), .init(value: "auto", name: "Auto"),
        ])
        #expect(unasked.offeredModes(on: .writing).map(\.value) == ["default", "accept-edits", "auto"])
        let withPlan = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: [
            .init(value: "auto", name: "Auto"), .init(value: "plan", name: "Plan"),
        ])
        #expect(withPlan.offeredModes(on: .writing).map(\.value) == ["auto", "plan"])
    }

    /// A pick that could not be saved leaves the pane's copy as it was: a
    /// turn reads the file, so a copy showing Default over a file holding
    /// `auto` would hide what the next turn does.
    @Test func aPickThatCannotBeSavedLeavesThePaneAsItWas() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("choices-\(UUID().uuidString)", isDirectory: true)
        let key = AgentChatModeChoice.defaultsKey(.antigravity)
        var choices = AgentChatChoices()
        choices.set("auto", for: key)
        try AgentChatChoicesStore.save(choices, in: workspace)
        let folder = AgentChatChoicesStore.url(in: workspace).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: workspace)
        }
        let shown = AgentChatChoicesStore.picking("default", for: key, over: choices, in: workspace)
        #expect(AgentChatChoicesStore.load(in: workspace).value(for: key) == "auto", "the save failed")
        #expect(shown.value(for: key) == "auto")
        // With no workspace yet there is no file: the copy is what there is.
        #expect(AgentChatChoicesStore.picking("plan", for: key, over: choices, in: nil).value(for: key) == "plan")
    }

    /// The probe reads the modes from a reply that names no models.
    @Test func aReplyWithModesAndNoModelOptionOffersThoseModes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agy-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The recorded reply, its mode option left out with the models.
        var reply = try opened()
        reply["configOptions"] = nil
        let line = String(decoding: try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 2, "result": reply]), as: UTF8.self)
        let script = folder.appendingPathComponent("agy")
        try [
            "#!/bin/sh",
            #"read -r l; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'"#,
            "read -r l; echo '\(line)'",
            #"read -r l; echo '{"jsonrpc":"2.0","id":3,"result":{}}'"#,
            "while read -r l; do :; done",
        ].joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let probed = AIProviderCommandRunner.probeAntigravity(at: script, readingCatalogue: true)
        #expect(probed.state == .connected)
        let catalogue = try #require(probed.catalogue)
        #expect(catalogue.models.isEmpty)
        #expect(catalogue.modes.map(\.value) == ["default", "accept-edits", "auto", "plan"])
        #expect(catalogue.offeredModes(on: .reader).map(\.value) == ["default", "plan"])
        #expect(catalogue.offeredModes(on: .writing).count == 4)
    }

    /// The two that act without asking: held back in a reader chat, each
    /// with its reason, and never sent there; offered in a writing, each
    /// with its warning.
    @Test func theModesThatActUnaskedAreWarnedOfInAWritingAndHeldBackInTheReader() {
        #expect(Set(AgentChatModeChoice.heldBack(on: .reader).keys) == ["accept-edits", "auto"])
        #expect(AgentChatModeChoice.heldBack(on: .writing).isEmpty)
        for mode in ["accept-edits", "auto"] {
            #expect(!AgentChatModeChoice.isOffered(mode, on: .reader))
            #expect(AgentChatModeChoice.sessionMode(for: mode, on: .reader) == "default")
            #expect(AgentChatModeChoice.heldBackReason(mode, on: .reader).contains("without asking"))
            #expect(AgentChatModeChoice.warning(mode, on: .reader) == nil)
            #expect(AgentChatModeChoice.isOffered(mode, on: .writing))
            #expect(AgentChatModeChoice.sessionMode(for: mode, on: .writing) == mode)
            let warning = AgentChatModeChoice.warning(mode, on: .writing)
            #expect(warning != nil)
            #expect(warning?.contains("without asking Lamp") == true)
            #expect(warning?.contains("instructions") == true)
        }
        #expect(AgentChatModeChoice.warning("auto", on: .writing)?.contains("terminal commands") == true)
        #expect(AgentChatModeChoice.warning("accept-edits", on: .writing)?.contains("terminal") == false)
        for asking in ["default", "plan"] {
            #expect(AgentChatModeChoice.warning(asking, on: .writing) == nil)
        }
    }

    /// Every pick a pane makes, its provider included, is set on what the
    /// file holds: two panes on one chat, each picking something else, and
    /// both picks survive.
    @Test func twoPanesPickingDifferentChoicesKeepBoth() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("choices-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        var opened = AgentChatChoices()
        opened.set("antigravity", for: AgentChatChoices.providerKey)
        try AgentChatChoicesStore.save(opened, in: workspace)
        // Both panes hold the copy they opened with.
        let first = AgentChatChoicesStore.load(in: workspace)
        let second = AgentChatChoicesStore.load(in: workspace)
        try AgentChatChoicesStore.setting("plan", for: AgentChatModeChoice.defaultsKey(.antigravity), over: first, in: workspace)
        try AgentChatChoicesStore.setting("claude", for: AgentChatChoices.providerKey, over: second, in: workspace)
        let saved = AgentChatChoicesStore.load(in: workspace)
        #expect(saved.value(for: AgentChatModeChoice.defaultsKey(.antigravity)) == "plan")
        #expect(saved.value(for: AgentChatChoices.providerKey) == "claude")
    }

    /// No pane saves its whole copy: its provider, model, effort and mode
    /// pickers all set their own key through the store.
    @Test func noPaneSavesItsWholeCopyOfTheChoices() throws {
        let library = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library")
        for (file, allowed) in [
            ("DevotionalAgentWorkspaceView.swift", 0),
            ("ReaderChatSidebarView.swift", 0),
            // Only the pin, which works on what it has just read.
            ("AgentChatProviderChoice.swift", 1),
        ] {
            let source = try String(contentsOf: library.appendingPathComponent(file), encoding: .utf8)
            let saves = source.components(separatedBy: "AgentChatChoicesStore.save(").count - 1
            #expect(saves == allowed, "\(file) saves the choices \(saves) times")
        }
    }

    /// A pick in one pane is set on what the file holds, so it leaves
    /// another pane's pick of something else where it was.
    @Test func aChoiceIsSetOnWhatTheFileHolds() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("choices-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let modeKey = AgentChatModeChoice.defaultsKey(.antigravity)
        let effortKey = AgentChatEffortChoice.defaultsKey(.antigravity)
        let stale = AgentChatChoices()
        // No file yet: the pane's copy is what there is.
        var pinned = stale
        pinned.set("antigravity", for: AgentChatChoices.providerKey)
        try AgentChatChoicesStore.setting("high", for: effortKey, over: pinned, in: workspace)
        #expect(AgentChatChoicesStore.load(in: workspace).value(for: AgentChatChoices.providerKey) == "antigravity")
        // The first pane picks Plan; the second, still holding its old copy,
        // picks an effort.
        var first = AgentChatChoicesStore.load(in: workspace)
        first = try AgentChatChoicesStore.setting("plan", for: modeKey, over: first, in: workspace)
        let saved = try AgentChatChoicesStore.setting("low", for: effortKey, over: pinned, in: workspace)
        #expect(saved.value(for: modeKey) == "plan")
        #expect(AgentChatChoicesStore.load(in: workspace).value(for: modeKey) == "plan")
        #expect(AgentChatChoicesStore.load(in: workspace).value(for: effortKey) == "low")
    }

    @Test func aTurnAsksForTheChosenModeOnlyWhereLampOffersIt() {
        func mode(_ chosen: String?, on surface: AgentChatModeChoice.Surface) -> String? {
            AgentACPRun.configuration(sessionID: "s1", model: nil, effort: nil, mode: chosen, surface: surface)
                .first?.params["modeId"] as? String
        }
        for surface in [AgentChatModeChoice.Surface.reader, .writing] {
            #expect(mode("plan", on: surface) == "plan")
            #expect(mode(" plan ", on: surface) == "plan")
            for held in [nil, "", " ", "yolo", "default", "Plan", "Auto"] as [String?] {
                #expect(mode(held, on: surface) == "default", "\(String(describing: held))")
            }
        }
        for unasked in ["accept-edits", "auto"] {
            #expect(mode(unasked, on: .reader) == "default")
            #expect(mode(unasked, on: .writing) == unasked)
        }
        // Unsaid, the reader's.
        #expect(AgentACPRun.configuration(sessionID: "s1", model: nil, effort: nil, mode: "auto").first?.params["modeId"] as? String == "default")
        #expect(AgentACPRun.configuration(sessionID: "s1", model: nil, effort: nil, mode: "plan").first?.method == "session/set_mode")
    }

    /// Pinned with the model and the effort, the first time a chat is shown,
    /// so a pick in another window leaves it where it was; only for
    /// Antigravity, the one provider with modes.
    @Test func theModeIsPinnedIntoAnAntigravityChat() {
        let key = AgentChatModeChoice.defaultsKey(.antigravity)
        let pinned = AgentChatChoicesPin.pinning(
            AgentChatChoices(), providerID: "antigravity", provider: .antigravity, model: "", effort: "", mode: "plan"
        )
        #expect(pinned.choices.value(for: key) == "plan")
        let again = AgentChatChoicesPin.pinning(
            pinned.choices, providerID: "antigravity", provider: .antigravity, model: "", effort: "", mode: "default"
        )
        #expect(again.choices.value(for: key) == "plan")
        let claude = AgentChatChoicesPin.pinning(
            AgentChatChoices(), providerID: "claude", provider: .claude, model: "", effort: "", mode: "plan"
        )
        #expect(claude.choices.value(for: AgentChatModeChoice.defaultsKey(.claude)) == nil)
    }
}

/// The chosen mode against a fake `agy acp`, through the chat's own run.
@MainActor
@Suite(.serialized)
struct AgentACPModeRunTests {
    struct Fake {
        let folder: URL
        var workspace: URL { folder.appendingPathComponent("AgentWorkspaces/Writing/w1", isDirectory: true) }
        var script: URL { folder.appendingPathComponent("agy") }
        var log: URL { folder.appendingPathComponent("sent.log") }
        var sent: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    }

    /// Answers each request in turn, the mode with an error where
    /// `refusesMode`, and ends the turn with a reply. `writesDraft`: what the
    /// turn writes to the writing's draft before replying, asking nobody, as
    /// a mode that acts unasked does.
    private func fake(refusesMode: Bool = false, writesDraft: String? = nil) throws -> Fake {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agy-mode-\(UUID().uuidString)", isDirectory: true)
        let fake = Fake(folder: folder)
        try FileManager.default.createDirectory(at: fake.workspace, withIntermediateDirectories: true)
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let modeAnswer = refusesMode
            ? #"echo '{"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"unknown mode"}}'"#
            : #"echo '{"jsonrpc":"2.0","id":3,"result":{}}'"#
        try [
            "#!/bin/sh",
            #"[ "$1" = "acp" ] || exit 0"#,
            "log=\(quoted(fake.log.path))",
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s1"}}'"#,
            #"read -r l; printf '%s\n' "$l" >> "$log"; "# + modeAnswer,
            #"read -r l || exit 0; printf '%s\n' "$l" >> "$log""#,
            writesDraft.map {
                "printf '%s' \(quoted($0)) > \(quoted(fake.workspace.appendingPathComponent(DevotionalAgentWorkspaceStore.draftFilename).path))"
            } ?? ":",
            #"echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done."}}}}'"#,
            #"echo '{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}'"#,
            #"while read -r l; do printf '%s\n' "$l" >> "$log"; done; exit 0"#,
        ].joined(separator: "\n").write(to: fake.script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.script.path)
        return fake
    }

    /// The requests sent, read as JSON: written out, a method's slash is
    /// escaped.
    private func requests(_ fake: Fake) -> [[String: Any]] {
        fake.sent.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    private func methodsSent(_ fake: Fake) -> [String] {
        requests(fake).compactMap { $0["method"] as? String }
    }

    private func modesSent(_ fake: Fake) -> [String] {
        requests(fake).compactMap { request in
            guard request["method"] as? String == "session/set_mode" else { return nil }
            return (request["params"] as? [String: Any])?["modeId"] as? String
        }
    }

    /// The chat's own choice, as its menu saves it, is sent on its turn, and
    /// is still the chat's afterwards, for the next turn too.
    @Test func theChosenModeIsSentAndKept() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        var choices = AgentChatChoices()
        choices.set("plan", for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        let model = NativeAgentChatModel(provider: .antigravity, workspace: fake.workspace, mode: .writing)
        model.load()
        model.executableForTesting = fake.script.path
        #expect(await model.send("Plan the talk", contextualPrompt: "Plan the talk", inConversation: model.conversationID))
        #expect(modesSent(fake) == ["plan"])
        #expect(methodsSent(fake).contains("session/prompt"))
        #expect(AgentChatChoicesStore.load(in: fake.workspace).value(for: AgentChatModeChoice.defaultsKey(.antigravity)) == "plan")
        // A mode Lamp has not met, written into the chat's choices by hand,
        // is not sent: the turn asks for the asking mode.
        choices.set("yolo", for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        try? FileManager.default.removeItem(at: fake.log)
        #expect(await model.send("Now write it", contextualPrompt: "Now write it", inConversation: model.conversationID))
        #expect(modesSent(fake) == ["default"])
    }

    /// A writing's chat chosen to act unasked asks its session for that mode.
    @Test(arguments: ["accept-edits", "auto"])
    func aWritingTurnIsSentTheModeThatActsUnasked(_ chosen: String) async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        var choices = AgentChatChoices()
        choices.set(chosen, for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        let model = NativeAgentChatModel(provider: .antigravity, workspace: fake.workspace, mode: .writing)
        model.load()
        model.executableForTesting = fake.script.path
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        #expect(modesSent(fake) == [chosen])
        #expect(methodsSent(fake).last == "session/prompt")
    }

    /// A reader chat's choices file edited by hand to ask for `auto` is sent
    /// the asking mode: the reader never offers it, and never sends it.
    @Test func aReaderAskedForAutoByHandIsSentDefault() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        let reader = fake.folder.appendingPathComponent("AgentWorkspaces/Reader/r1", isDirectory: true)
        try FileManager.default.createDirectory(at: reader, withIntermediateDirectories: true)
        var choices = AgentChatChoices()
        choices.set("auto", for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: reader)
        let configuration = LampAgentMCPConfiguration(
            helperExecutableURL: fake.folder.appendingPathComponent("lamp-mcp"),
            libraryRootURL: fake.folder.appendingPathComponent("Library", isDirectory: true),
            policyURL: reader.appendingPathComponent(".lamp/module-policy.json")
        )
        let model = NativeAgentChatModel(provider: .antigravity, workspace: reader, mode: .reader(configuration))
        model.load()
        model.executableForTesting = fake.script.path
        #expect(await model.send("Explain John 1", contextualPrompt: "Explain John 1", inConversation: model.conversationID))
        #expect(modesSent(fake) == ["default"])
        #expect(methodsSent(fake).last == "session/prompt")
    }

    /// What Lamp does after a turn holds in a mode that acts unasked: the
    /// assistant writes the draft with no permission request, and the
    /// draft, compared with the writing, is taken in and its change marked
    /// for review under the turn.
    @Test(arguments: ["accept-edits", "auto"])
    func aDraftWrittenUnaskedIsStillMarkedForReview(_ chosen: String) async throws {
        let fake = try fake(writesDraft: "One deux three.")
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        try await DevotionalAgentWorkspaceStore.writeDraftContent("One two three.", to: fake.workspace)
        let reconciler = DevotionalAgentDraftReconciler(workspace: fake.workspace, writingID: "writing-1", applicationSupportURL: nil)
        _ = try await reconciler.synchronize(writing: "One two three.")
        var choices = AgentChatChoices()
        choices.set(chosen, for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        let model = NativeAgentChatModel(provider: .antigravity, workspace: fake.workspace, mode: .writing)
        model.load()
        model.executableForTesting = fake.script.path
        #expect(await model.send("Translate one word", contextualPrompt: "Translate one word", inConversation: model.conversationID))
        #expect(modesSent(fake) == [chosen])
        // Nothing was asked of Lamp: no answer to a permission request went
        // back.
        #expect(!requests(fake).contains { $0["method"] == nil && $0["result"] != nil })

        let store = LampWritingReviewStore(rootURL: fake.folder.appendingPathComponent("library", isDirectory: true))
        let turn = UUID()
        let taking = try await DevotionalAgentDraftReconciler(
            workspace: fake.workspace, writingID: "writing-1", applicationSupportURL: nil
        ).reconcile(writing: "One two three.", turnID: turn)
        #expect(taking.outcome == .take("One deux three."))
        WritingReviewChanges(writingID: "writing-1", store: store).make(taking.reviewChanges)
        await WritingReviewWork.shared.drained()
        let text = "One deux three."
        let marked = try store.review(writingID: "writing-1").highlightedRanges(in: text).map { (text as NSString).substring(with: $0) }
        #expect(marked == ["deux"])
        #expect(try store.review(writingID: "writing-1").marks.first?.turnID == turn)
    }

    /// A new chat in a writing starts in a mode that asks, as its grants and
    /// full access end with the old one, and a pane showing it is told to
    /// read its choices again. One that asks is kept.
    @Test func aNewChatEndsTheModeThatActsUnasked() async throws {
        let fake = try fake()
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        let key = AgentChatModeChoice.defaultsKey(.antigravity)
        var choices = AgentChatChoices()
        choices.set("auto", for: key)
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        let model = NativeAgentChatModel(provider: .antigravity, workspace: fake.workspace, mode: .writing)
        model.load()
        model.executableForTesting = fake.script.path
        #expect(await model.send("Write it", contextualPrompt: "Write it", inConversation: model.conversationID))
        final class Count: @unchecked Sendable { var told = 0 }
        let count = Count()
        let workspace = fake.workspace
        let observer = NotificationCenter.default.addObserver(
            forName: AgentChatChoicesStore.changedElsewhere, object: nil, queue: nil
        ) { note in
            if AgentChatChoicesStore.isChange(note, in: workspace) { count.told += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        model.clearConversation()
        #expect(AgentChatChoicesStore.load(in: fake.workspace).value(for: key) == "default")
        #expect(count.told == 1)
        try? FileManager.default.removeItem(at: fake.log)
        #expect(await model.send("Again", contextualPrompt: "Again", inConversation: model.conversationID))
        #expect(modesSent(fake) == ["default"])

        choices.set("plan", for: key)
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        model.clearConversation()
        #expect(AgentChatChoicesStore.load(in: fake.workspace).value(for: key) == "plan")
        #expect(count.told == 1)
    }

    /// Refused the mode, a writing's turn goes no further: the session may
    /// still be in a mode that acts without asking.
    @Test func aWritingTurnStopsWhereTheModeIsRefused() async throws {
        let fake = try fake(refusesMode: true)
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        let result = await AgentCLIProcessRunner().runACP(
            helperTurn: UUID(),
            executableName: fake.script.path, workingDirectory: fake.workspace, mode: .writing,
            sessionID: nil, model: nil, effort: nil, sessionMode: "plan", prompt: "Plan the talk"
        )
        #expect(modesSent(fake) == ["plan"])
        #expect(methodsSent(fake) == ["initialize", "session/new", "session/set_mode"])
        #expect(result.exitCode != 0)
        #expect(result.launchError?.contains("wouldn’t switch to the mode this chat is set to") == true)
    }
}
