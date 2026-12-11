import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

struct SkillChoicesTests {
    private func readerChat(
        choices: LampSkillChoices
    ) throws -> (library: URL, workspace: URL) {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-skill-choices-\(UUID().uuidString)", isDirectory: true)
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: UUID())
        let configuration = ReaderChatWorkspaceStore.configuration(
            helperExecutableURL: URL(fileURLWithPath: "/tmp/lamp-mcp"),
            libraryRootURL: library,
            bundledModulesArchiveURL: nil,
            policyURL: workspace.appendingPathComponent(".lamp/module-policy.json"),
            workspace: workspace
        )
        try ReaderChatWorkspaceStore.prepare(
            workspace: workspace, configuration: configuration,
            bundledSkillsCatalog: shipped, choices: choices
        )
        return (library, workspace)
    }

    private var shipped: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
    }

    private func installed(in workspace: URL) -> [Set<String>] {
        [WorkspaceSkillStore.codexSkillsDirectory(in: workspace),
         WorkspaceSkillStore.claudeSkillsDirectory(in: workspace)].map {
            Set((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [])
        }
    }

    private func told(in workspace: URL) throws -> [String] {
        try ["AGENTS.md", "CLAUDE.md", "opencode.json"].map {
            try String(contentsOf: workspace.appendingPathComponent($0), encoding: .utf8)
        }
    }

    /// Off, or writings only, and a reader chat neither holds the skill nor
    /// names it, in any file a provider reads.
    @Test(arguments: [
        LampSkillChoices(offEverywhere: ["sola-scriptura"]),
        LampSkillChoices(offInReaderChats: ["sola-scriptura"]),
    ])
    func aReaderChatNeitherHoldsNorNamesASkillItIsNotGiven(choices: LampSkillChoices) throws {
        let chat = try readerChat(choices: choices)
        defer { try? FileManager.default.removeItem(at: chat.library) }
        for folder in installed(in: chat.workspace) {
            #expect(!folder.contains("sola-scriptura"))
            #expect(folder.contains("original-languages"))
        }
        for text in try told(in: chat.workspace) {
            #expect(!text.contains("sola-scriptura"))
            #expect(text.contains("original-languages"))
        }
    }

    /// A turn names what the chat's folder holds, which is what Settings
    /// left it: never a skill taken out.
    @Test func aReaderTurnNamesOnlyTheSkillsItsFolderHolds() throws {
        let chat = try readerChat(choices: LampSkillChoices(offInReaderChats: ["sola-scriptura"]))
        defer { try? FileManager.default.removeItem(at: chat.library) }
        let held = ReaderChatWorkspaceStore.installedSkillNames(in: chat.workspace)
        #expect(held == ["original-languages"])
        let prompt = ReaderChatContext(reference: "John 1", translationID: "KJVs", translationName: "KJV")
            .prompt(for: "Explain this", skills: held)
        #expect(prompt.contains("original-languages"))
        #expect(!prompt.contains("sola-scriptura"))
    }

    /// Turned off and on again, a chat's copy is the one the build ships, not
    /// one kept from before.
    @Test func aSkillTurnedBackOnIsTheShippedCopy() throws {
        let chat = try readerChat(choices: LampSkillChoices(offEverywhere: ["sola-scriptura"]))
        defer { try? FileManager.default.removeItem(at: chat.library) }
        let configuration = ReaderChatWorkspaceStore.configuration(
            helperExecutableURL: URL(fileURLWithPath: "/tmp/lamp-mcp"),
            libraryRootURL: chat.library,
            bundledModulesArchiveURL: nil,
            policyURL: chat.workspace.appendingPathComponent(".lamp/module-policy.json"),
            workspace: chat.workspace
        )
        try ReaderChatWorkspaceStore.prepare(
            workspace: chat.workspace, configuration: configuration,
            bundledSkillsCatalog: shipped, choices: LampSkillChoices()
        )
        let bundled = try WorkspaceSkillStore.treeDigest(of: shipped.appendingPathComponent("sola-scriptura"))
        for root in [WorkspaceSkillStore.codexSkillsDirectory(in: chat.workspace),
                     WorkspaceSkillStore.claudeSkillsDirectory(in: chat.workspace)] {
            #expect(try WorkspaceSkillStore.treeDigest(of: root.appendingPathComponent("sola-scriptura")) == bundled)
        }
        for text in try told(in: chat.workspace) {
            #expect(text.contains("sola-scriptura"))
        }
    }

    // MARK: The reader's own skills in reader chats

    /// One of the reader's own skills in the catalog, with a reference, a
    /// script and a link beside its SKILL.md.
    private func libraryWithSkill(_ name: String = "word-study") async throws -> URL {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-reader-own-\(UUID().uuidString)", isDirectory: true)
        try await WorkspaceSkillStore.saveSkill(
            name: name, description: "Studies a word", instructions: "Read references/a.md.",
            in: library
        )
        let skill = WorkspaceSkillStore.catalogDirectory(in: library).appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: skill.appendingPathComponent("references"), withIntermediateDirectories: true
        )
        try "A reference.".write(to: skill.appendingPathComponent("references/a.md"), atomically: true, encoding: .utf8)
        try "echo hi".write(to: skill.appendingPathComponent("run.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: skill.appendingPathComponent("elsewhere.md"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts")
        )
        return library
    }

    private func readerChat(in library: URL, choices: LampSkillChoices) async throws -> URL {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: UUID())
        try await WorkspaceSkillStore.installReaderSkills(
            named: choices.yourSkillsInReaderChats, from: library, intoSkillDirectoriesOf: workspace
        )
        try prepare(workspace, library: library, choices: choices)
        return workspace
    }

    private func prepare(_ workspace: URL, library: URL, choices: LampSkillChoices) throws {
        let configuration = ReaderChatWorkspaceStore.configuration(
            helperExecutableURL: URL(fileURLWithPath: "/tmp/lamp-mcp"),
            libraryRootURL: library,
            bundledModulesArchiveURL: nil,
            policyURL: workspace.appendingPathComponent(".lamp/module-policy.json"),
            workspace: workspace
        )
        try ReaderChatWorkspaceStore.prepare(
            workspace: workspace, configuration: configuration,
            bundledSkillsCatalog: shipped, choices: choices
        )
    }

    @Test func yourSkillIsInNoReaderChatUntilChosen() async throws {
        let library = try await libraryWithSkill()
        defer { try? FileManager.default.removeItem(at: library) }
        let chat = try await readerChat(in: library, choices: LampSkillChoices())
        for folder in installed(in: chat) { #expect(!folder.contains("word-study")) }
        for text in try told(in: chat) { #expect(!text.contains("word-study")) }
    }

    /// Chosen, both folders hold its Markdown and nothing else, and every
    /// file a provider reads names it.
    @Test func yourSkillChosenIsCopiedAsMarkdownAndNamed() async throws {
        let library = try await libraryWithSkill()
        defer { try? FileManager.default.removeItem(at: library) }
        let chat = try await readerChat(in: library, choices: LampSkillChoices(yourSkillsInReaderChats: ["word-study"]))
        for root in [WorkspaceSkillStore.codexSkillsDirectory(in: chat), WorkspaceSkillStore.claudeSkillsDirectory(in: chat)] {
            let skill = root.appendingPathComponent("word-study")
            #expect(FileManager.default.fileExists(atPath: skill.appendingPathComponent("SKILL.md").path))
            #expect(FileManager.default.fileExists(atPath: skill.appendingPathComponent("references/a.md").path))
            #expect(!FileManager.default.fileExists(atPath: skill.appendingPathComponent("run.sh").path))
            #expect((try? FileManager.default.destinationOfSymbolicLink(
                atPath: skill.appendingPathComponent("elsewhere.md").path)) == nil)
            #expect(!FileManager.default.fileExists(atPath: skill.appendingPathComponent("elsewhere.md").path))
        }
        for text in try told(in: chat) { #expect(text.contains("word-study")) }
        #expect(ReaderChatWorkspaceStore.installedSkillNames(in: chat)
            == ["original-languages", "sola-scriptura", "word-study"])
        #expect(try told(in: chat)[0].contains("original-languages, sola-scriptura and word-study"))
    }

    /// Unchosen, or gone from the catalog, it leaves the chat and is not
    /// named again; edited, the copy follows, even at the same length.
    @Test func yourSkillFollowsTheCatalogAndTheChoice() async throws {
        let library = try await libraryWithSkill()
        defer { try? FileManager.default.removeItem(at: library) }
        let chosen = LampSkillChoices(yourSkillsInReaderChats: ["word-study"])
        let chat = try await readerChat(in: library, choices: chosen)
        let reference = WorkspaceSkillStore.catalogDirectory(in: library).appendingPathComponent("word-study/references/a.md")
        try "B reference.".write(to: reference, atomically: true, encoding: .utf8)
        try await WorkspaceSkillStore.installReaderSkills(
            named: chosen.yourSkillsInReaderChats, from: library, intoSkillDirectoriesOf: chat
        )
        let copy = WorkspaceSkillStore.codexSkillsDirectory(in: chat).appendingPathComponent("word-study/references/a.md")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "B reference.")

        try await WorkspaceSkillStore.installReaderSkills(named: [], from: library, intoSkillDirectoriesOf: chat)
        try prepare(chat, library: library, choices: LampSkillChoices())
        for folder in installed(in: chat) { #expect(!folder.contains("word-study")) }
        for text in try told(in: chat) { #expect(!text.contains("word-study")) }

        try await WorkspaceSkillStore.installReaderSkills(
            named: chosen.yourSkillsInReaderChats, from: library, intoSkillDirectoriesOf: chat
        )
        try FileManager.default.removeItem(at: WorkspaceSkillStore.catalogDirectory(in: library).appendingPathComponent("word-study"))
        try await WorkspaceSkillStore.installReaderSkills(
            named: chosen.yourSkillsInReaderChats, from: library, intoSkillDirectoriesOf: chat
        )
        for folder in installed(in: chat) {
            #expect(!folder.contains("word-study"))
            #expect(folder.contains("sola-scriptura"), "Lamp's own were swept with it")
        }
    }

    /// Lamp's own copy goes nowhere through a link either: a provider folder
    /// that is one is refused before anything is removed or copied.
    @Test func lampsOwnSkillsAreNotInstalledThroughALink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-linked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let elsewhere = root.appendingPathComponent("elsewhere/skills/sola-scriptura", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let workspace = root.appendingPathComponent("chat", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent(".agents"), withDestinationURL: root.appendingPathComponent("elsewhere")
        )
        #expect(throws: (any Error).self) {
            try WorkspaceSkillStore.installBundledSkills(
                named: [], from: shipped, intoSkillDirectoriesOf: workspace
            )
        }
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
        #expect(ReaderChatWorkspaceStore.installedSkillNames(in: workspace).isEmpty)
    }

    /// Every reader chat is told to offer a writing for what it can't save.
    @Test func aReaderChatOffersAWritingForWhatItCannotSave() {
        let text = ReaderChatContext.instructionsNaming(skills: [])
        #expect(text.contains("offer to start a writing"))
        #expect(text.contains("only when they ask or agree"))
        #expect(text.contains("Settings ▸ AI & Agents ▸ Reader Chats"))
    }

    /// Only the field is changed: the policy and the switches stand as they
    /// were published, since a whole publish before the modules load would
    /// narrow the allowlist to nothing. No descriptor, nothing written.
    @Test func turningSkillsOffChangesOnlyThatField() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-descriptor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try LampAgentDescriptorStore.updateSkillsTurnedOff(["sola-scriptura"], inApplicationSupport: support)
        #expect(throws: (any Error).self) { try LampAgentDescriptorStore.read(inApplicationSupport: support) }
        let published = LampAgentDescriptor(
            libraryRootPath: "/library", policyPath: "/library/policy.json",
            allowsExternalApps: true, allowsWritingStarts: true
        )
        try LampAgentDescriptorStore.write(published, inApplicationSupport: support)
        try LampAgentDescriptorStore.updateSkillsTurnedOff(["sola-scriptura"], inApplicationSupport: support)
        var expected = published
        expected.skillsTurnedOff = ["sola-scriptura"]
        #expect(try LampAgentDescriptorStore.read(inApplicationSupport: support) == expected)
    }

    /// A descriptor from before the field says nothing is off.
    @Test func anOlderDescriptorTurnsNothingOff() throws {
        let old = #"{"version":1,"libraryRootPath":"/l","policyPath":"/p"}"#
        let descriptor = try JSONDecoder().decode(LampAgentDescriptor.self, from: Data(old.utf8))
        #expect(descriptor.skillsTurnedOff.isEmpty)
        var turnedOff = descriptor
        turnedOff.skillsTurnedOff = ["sola-scriptura"]
        let again = try JSONDecoder().decode(
            LampAgentDescriptor.self, from: JSONEncoder().encode(turnedOff)
        )
        #expect(again.skillsTurnedOff == ["sola-scriptura"])
    }
}
