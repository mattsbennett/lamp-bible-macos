import Foundation
@testable import LampBibleMacSupport
import LampCore
@testable import LampMCPServer
import MCP
import Testing

/// A skill turned off in Settings is neither listed nor served by the
/// helper, whoever asks: an app outside Lamp, or an agent in a workspace
/// prepared before it was turned off.
struct SkillsTurnedOffTests {
    private func support(turningOff names: [String]) throws -> URL {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-skills-off-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try LampAgentDescriptorStore.write(
            LampAgentDescriptor(
                libraryRootPath: support.path, policyPath: support.appendingPathComponent("p.json").path,
                allowsExternalApps: true, skillsTurnedOff: names
            ),
            inApplicationSupport: support
        )
        return support
    }

    private func names(_ result: CallTool.Result) -> Set<String> {
        Set(result.structuredContent?.objectValue?["available"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    @Test func anOutsideAppIsNotServedASkillTurnedOff() async throws {
        let support = try support(turningOff: ["sola-scriptura"])
        defer { try? FileManager.default.removeItem(at: support) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support), applicationSupportURL: support
        )
        let listing = try await handler.call(name: "read_skill", arguments: nil)
        #expect(names(listing) == LampBundledSkills.externalSkillNames.subtracting(["sola-scriptura"]))
        await #expect(throws: (any Error).self) {
            try await handler.call(name: "read_skill", arguments: ["name": .string("sola-scriptura")])
        }
        #expect(await handler.skillsTurnedOff == ["sola-scriptura"])
    }

    /// A workspace prepared before the skill was turned off still holds a
    /// copy, and the helper refuses that too.
    @Test func aStaleWorkspaceCopyIsRefusedToo() async throws {
        let support = try support(turningOff: ["original-languages"])
        defer { try? FileManager.default.removeItem(at: support) }
        let workspace = support.appendingPathComponent("chat", isDirectory: true)
        let shipped = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
        try WorkspaceSkillStore.installBundledSkills(
            named: LampBundledSkills.names(for: .readerChat), from: shipped, intoSkillDirectoriesOf: workspace
        )
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support), applicationSupportURL: support,
            skillsURL: workspace
        )
        let listing = try await handler.call(name: "read_skill", arguments: nil)
        #expect(names(listing) == ["sola-scriptura"])
    }

    @Test func aPromptTurnedOffIsNotOfferedToAnOutsideApp() async throws {
        let support = try support(turningOff: ["build-lamp-deck"])
        defer { try? FileManager.default.removeItem(at: support) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support), applicationSupportURL: support
        )
        #expect(await handler.offeredPromptNames
            == Set(LampMCPPromptCatalog.prompts.map(\.name)).subtracting(["build-lamp-deck"]))
    }

    /// A reader chat is offered the prompts of the skills its folder holds:
    /// not the deck's, and not a study skill set to writings only, though
    /// nothing is off everywhere.
    @Test func aReaderChatIsOfferedOnlyThePromptsOfItsOwnSkills() async throws {
        let support = try support(turningOff: [])
        defer { try? FileManager.default.removeItem(at: support) }
        let workspace = support.appendingPathComponent("chat", isDirectory: true)
        let shipped = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
        try WorkspaceSkillStore.installBundledSkills(
            named: LampSkillChoices(offInReaderChats: ["sola-scriptura"]).bundledSkillNames(for: .readerChat),
            from: shipped, intoSkillDirectoriesOf: workspace
        )
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support), applicationSupportURL: support,
            skillsURL: workspace
        )
        #expect(await handler.offeredPromptNames == ["original-languages"])
    }

    /// One of the reader's own, chosen for reader chats, is read through the
    /// chat's helper as Lamp's are: its SKILL.md and its reference.
    @Test func aReaderChatReadsYourSkillChosenForIt() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-own-read-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        try await WorkspaceSkillStore.saveSkill(
            name: "word-study", description: "Studies a word", instructions: "Read references/a.md.", in: library
        )
        let references = WorkspaceSkillStore.catalogDirectory(in: library)
            .appendingPathComponent("word-study/references", isDirectory: true)
        try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
        try "A reference.".write(to: references.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        let chat = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library, chatID: UUID())
        try await WorkspaceSkillStore.installReaderSkills(
            named: ["word-study"], from: library, intoSkillDirectoriesOf: chat
        )
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: library), applicationSupportURL: nil, skillsURL: chat
        )
        let skill = try await handler.call(name: "read_skill", arguments: ["name": .string("word-study")])
        #expect(skill.isError != true)
        let reference = try await handler.call(
            name: "read_skill", arguments: ["name": .string("word-study"), "file": .string("references/a.md")]
        )
        #expect(reference.structuredContent?.objectValue?["text"]?.stringValue == "A reference.")
    }

    /// A writing's own session reads its study skills from its folders, not
    /// Lamp's catalog: one the writing turned off is gone. The import's
    /// format, which no writing holds, still comes from the catalog.
    @Test func aWritingTurnedOffItsOwnSkill() async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-writing-off-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let shipped = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
        try WorkspaceSkillStore.installBundledSkills(
            named: LampBundledSkills.names(for: .writing, offOnSurface: ["sola-scriptura"]),
            from: shipped, intoSkillDirectoriesOf: workspace
        )
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: workspace), applicationSupportURL: nil, workspaceURL: workspace
        )
        let listing = try await handler.call(name: "read_skill", arguments: nil)
        #expect(!names(listing).contains("sola-scriptura"))
        #expect(names(listing).contains("original-languages"))
        #expect(names(listing).contains("import-lamp-writing"))
    }

    /// With no descriptor, nothing is off: a helper Lamp started with nowhere
    /// to read settings from serves what it always did.
    @Test func withNoDescriptorNothingIsOff() async {
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: FileManager.default.temporaryDirectory),
            applicationSupportURL: nil
        )
        #expect(await handler.skillsTurnedOff.isEmpty)
    }
}
