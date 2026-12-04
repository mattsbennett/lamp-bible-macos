import Foundation
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Antigravity's session modes: those it reports, offered where every edit
/// and command still reaches Lamp's rules, and the chosen one sent on every
/// turn and kept with the chat.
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
        // Those that would act without asking are held back.
        #expect(catalogue.offeredModes.map(\.value) == ["default", "plan"])
        #expect(catalogue.modeName("plan") == "Plan")
        // Read from the mode option where `modes` is missing.
        var optionOnly = try opened()
        optionOnly["modes"] = nil
        #expect(AgentACPCatalogue.modes(in: optionOnly).map(\.value) == ["default", "accept-edits", "auto", "plan"])
        // A mode Lamp hasn't met is held back too.
        #expect(!AgentChatModeChoice.isOffered("yolo"))
    }

    /// An Antigravity that reports no mode Lamp offers, or none at all,
    /// still has the asking one to go back to.
    @Test func theAskingModeIsOfferedWhereNoneIsReported() throws {
        var bare = try opened()
        bare["modes"] = nil
        bare["configOptions"] = nil
        let none = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: AgentACPCatalogue.modes(in: bare))
        #expect(none.offeredModes.map(\.value) == ["default"])
        let onlyHeld = AgentACPCatalogue(models: [], defaultModel: nil, levels: [:], modes: [.init(value: "auto", name: "Auto")])
        #expect(onlyHeld.offeredModes.map(\.value) == ["default"])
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
        func mode(_ chosen: String?) -> String? {
            AgentACPRun.configuration(sessionID: "s1", model: nil, effort: nil, mode: chosen).first?.params["modeId"] as? String
        }
        #expect(mode("plan") == "plan")
        #expect(mode(" plan ") == "plan")
        for held in [nil, "", " ", "accept-edits", "auto", "yolo", "default", "Plan"] as [String?] {
            #expect(mode(held) == "default", "\(String(describing: held))")
        }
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
    /// `refusesMode`, and ends the turn with a reply.
    private func fake(refusesMode: Bool = false) throws -> Fake {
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
        // A held-back mode written into the chat's choices by hand is not
        // sent: the turn asks for the asking mode.
        choices.set("auto", for: AgentChatModeChoice.defaultsKey(.antigravity))
        try AgentChatChoicesStore.save(choices, in: fake.workspace)
        try? FileManager.default.removeItem(at: fake.log)
        #expect(await model.send("Now write it", contextualPrompt: "Now write it", inConversation: model.conversationID))
        #expect(modesSent(fake) == ["default"])
    }

    /// Refused the mode, a writing's turn goes no further: the session may
    /// still be in a mode that acts without asking.
    @Test func aWritingTurnStopsWhereTheModeIsRefused() async throws {
        let fake = try fake(refusesMode: true)
        defer { try? FileManager.default.removeItem(at: fake.folder) }
        let result = await AgentCLIProcessRunner().runACP(
            executableName: fake.script.path, workingDirectory: fake.workspace, mode: .writing,
            sessionID: nil, model: nil, effort: nil, sessionMode: "plan", prompt: "Plan the talk"
        )
        #expect(modesSent(fake) == ["plan"])
        #expect(methodsSent(fake) == ["initialize", "session/new", "session/set_mode"])
        #expect(result.exitCode != 0)
        #expect(result.launchError?.contains("wouldn’t switch to a mode that asks") == true)
    }
}
