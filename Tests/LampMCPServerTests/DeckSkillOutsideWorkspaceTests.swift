import Foundation
@testable import LampBibleMacSupport
import LampCore
@testable import LampMCPServer
import MCP
import Testing

/// The deck skill, read by an agent with no writing's workspace.
///
/// The import skill tells an agent converting a talk to deliver its deck
/// beside the writing, built to `build-lamp-deck`'s format. That agent works
/// outside Lamp's library, so the deck skill has to reach it through
/// Lamp's skill catalog, and the skill's preface for it has to be true of
/// the tools such a session is given. Each claim the preface makes about them
/// is run here.
struct DeckSkillOutsideWorkspaceTests {
    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap {
            if case .text(let value) = $0 { value.text } else { nil }
        }.joined()
    }

    private func outsideAworkspace() -> (LampMCPToolHandler, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-skill-\(UUID().uuidString)", isDirectory: true)
        return (LampMCPToolHandler(library: LampAgentLibrary(libraryRootURL: root), applicationSupportURL: nil), root)
    }

    /// Served from Lamp's catalog with its references, to a session that has
    /// no workspace to find it in.
    @Test func asessionOutsideAworkspaceReadsTheDeckSkillAndItsFormat() async throws {
        let (handler, root) = outsideAworkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let listing = try await handler.call(name: "read_skill", arguments: nil)
        let names = listing.structuredContent?.objectValue?["available"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(names.contains("build-lamp-deck"))

        let skill = try await handler.call(name: "read_skill", arguments: ["name": .string("build-lamp-deck")])
        #expect(skill.isError != true, "the deck skill was refused: \(text(skill))")
        #expect(text(skill).contains("## Outside a writing's workspace"))

        let format = try await handler.call(
            name: "read_skill",
            arguments: ["name": .string("build-lamp-deck"), "file": .string("references/deck-format.md")]
        )
        #expect(format.isError != true, "the deck format was refused: \(text(format))")
        let guide = try #require(format.structuredContent?.objectValue?["text"]?.stringValue)
        #expect(guide.contains("# Lamp presentation deck format"))
        let writingChanges = try #require(guide.components(separatedBy: "\n## ").first {
            $0.hasPrefix("What has changed in the writing\n")
        })
        let description = try #require(LampMCPToolCatalog.workspaceTools.first { $0.name == "writing_changes" }?.description)
        for source in [LampWritingChanges.Source.editor, .agent, .restoration, .recoveredTyping] {
            #expect(writingChanges.contains("`\(source.rawValue)`"))
            #expect(description.contains(source.rawValue))
        }

        for source in [LampWritingChanges.Source.incomingChange, .conflictAnswer] {
            #expect(!writingChanges.contains("`\(source.rawValue)`"))
            #expect(!description.contains(source.rawValue))
        }

        // Only a skill's Markdown is served, so the sample deck is not.
        await #expect(throws: (any Error).self) {
            try await handler.call(
                name: "read_skill",
                arguments: ["name": .string("build-lamp-deck"), "file": .string("references/example.lampdeck")]
            )
        }
        #expect(text(skill).contains("`read_skill` serves a skill's Markdown files only, so `references/example.lampdeck` is out of reach here"))
    }

    /// Turned off in Settings, it is refused here as everywhere.
    @Test func thedeckSkillTurnedOffIsNotServedOutsideAworkspace() async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-skill-off-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try LampAgentDescriptorStore.write(
            LampAgentDescriptor(
                libraryRootPath: support.path, policyPath: support.appendingPathComponent("p.json").path,
                allowsExternalApps: true, skillsTurnedOff: ["build-lamp-deck"]
            ),
            inApplicationSupport: support
        )
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support), applicationSupportURL: support
        )
        let listing = try await handler.call(name: "read_skill", arguments: nil)
        #expect(!text(listing).contains("build-lamp-deck"))
        await #expect(throws: (any Error).self) {
            try await handler.call(name: "read_skill", arguments: ["name": .string("build-lamp-deck")])
        }
    }

    /// The preface says which tools a session outside a workspace has: the
    /// three it names, and none of the three that make files in a workspace.
    @Test func thetoolsThePrefaceNamesAreTheOnesAsessionOutsideAworkspaceIsGiven() throws {
        let offered = Set(LampMCPToolCatalog.tools(workspace: false).map(\.name))
        for name in ["validate_deck", "build_deck", "render_deck", "plan_writing_import"] {
            #expect(offered.contains(name), "\(name) is not offered outside a workspace")
        }
        for name in ["render_design", "render_animation", "prepare_video"] {
            #expect(!offered.contains(name), "\(name) is offered outside a workspace")
        }
        let deckTools = LampMCPToolCatalog.deckTools(workspace: false)
        for tool in deckTools where ["validate_deck", "build_deck", "render_deck"].contains(tool.name) {
            let properties = tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]
            #expect(properties["deck"] != nil, "\(tool.name) takes no deck text outside a workspace")
            #expect(properties["path"] == nil, "\(tool.name) offers a path outside a workspace")
        }

        let skill = try LampBundledSkills.read(name: "build-lamp-deck")
        #expect(skill.contains("`render_design`, `render_animation` and `prepare_video` are offered only in a writing's workspace"))
    }

    /// Given as text, a deck's pictures are not looked for: a picture named
    /// and missing is no error to the deck validator. The import is what checks
    /// them, which the preface sends the agent to.
    @Test func adeckGivenAsTextIsNotCheckedForItsPictures() async throws {
        let (handler, root) = outsideAworkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let deck = """
            {"schemaVersion": 1, "id": "deck-1", "title": "Talk",
             "source": {"kind": "writing", "id": "talk"}, "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [{"id": "s1", "layout": "image", "speakerNotes": "", "isHidden": false,
               "blocks": [{"id": "b1", "kind": "image", "text": "", "assetPath": "Assets/missing.jpg",
                           "altText": "A map of Galilee"}]}]}
            """
        let checked = try await handler.call(name: "validate_deck", arguments: ["deck": .string(deck)])
        #expect(!text(checked).contains("missing.jpg"), "the picture was looked for: \(text(checked))")
        #expect(checked.structuredContent?.objectValue?["valid"]?.boolValue == true, "\(text(checked))")

        let skill = try LampBundledSkills.read(name: "build-lamp-deck")
        #expect(skill.contains("`validate_deck` does not check that they exist"))
    }
}
