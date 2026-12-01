import Foundation
@testable import LampBibleMacSupport
import LampCore
import MCP
@testable import LampMCPServer
import Testing

/// The deck tools read a deck from its file in the session's workspace, in
/// place of its text, and only from inside the workspace (record 0101).
struct DeckToolPathTests {
    /// A one-slide deck, its slide set to a missing picture behind it so the
    /// survey has a slide to refuse by name.
    private static let deck = """
    {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0",
     "title":"Living Hope","aspectRatio":"widescreen",
     "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827",
              "foregroundColor":"#F9FAFB"},
     "source":{"id":"60910124-99b3-48ca-9310-11c63ed118c1","kind":"writing"},
     "slides":[{"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"title",
       "isHidden":false,"speakerNotes":"","blocks":[
         {"id":"b1","kind":"title","text":"Living Hope"}]}]}
    """

    /// A library folder, a workspace holding the deck in it, and a folder
    /// beside the workspace, outside it.
    private struct Fixture {
        var root: URL
        var workspace: URL
        var outside: URL
        var handler: LampMCPToolHandler
    }

    private func fixture(workspace hasWorkspace: Bool = true) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-path-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        for folder in [workspace, outside] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data(Self.deck.utf8).write(to: workspace.appendingPathComponent("presentation.lampdeck"))
        return Fixture(root: root, workspace: workspace, outside: outside, handler: LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: root),
            workspaceURL: hasWorkspace ? workspace : nil
        ))
    }

    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { if case .text(let text, _, _) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    /// Each deck tool reads the file as it reads the text: the same report
    /// for validate, the deck back from build, a picture from render, and
    /// the survey's refusal naming the deck's one slide.
    @Test func everyDeckToolReadsTheWorkspacesDeckFile() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let path: [String: Value] = ["path": .string("presentation.lampdeck")]

        let byPath = try await fixture.handler.call(name: "validate_deck", arguments: path)
        let byText = try await fixture.handler.call(name: "validate_deck", arguments: ["deck": .string(Self.deck)])
        #expect(text(byPath) == text(byText))
        #expect(text(byPath).contains("Living Hope"))

        let built = try await fixture.handler.call(name: "build_deck", arguments: path)
        #expect(text(built).contains("3b184129-31c5-48c8-962e-fe79e2862cc8"))

        let drawn = try await fixture.handler.call(
            name: "render_deck", arguments: path.merging(["width": .int(320)]) { $1 }
        )
        #expect(drawn.content.contains { if case .image = $0 { true } else { false } })

        await #expect(throws: LampDeckTools.ToolError.noSuchSlide(2, 1)) {
            try await fixture.handler.call(name: "survey_backdrop", arguments: path.merging(["slide": .int(2)]) { $1 })
        }
    }

    /// Nothing outside the workspace is read: not by a path that leaves it,
    /// not through a link at the file or at a folder on the way, not from a
    /// file that has a second name outside it, and not from a folder.
    @Test func aPathOutOfTheWorkspaceIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // Two files outside: one reached by links and paths, with one name,
        // so only the walk refuses it; the other given a second name inside.
        let secret = fixture.outside.appendingPathComponent("secret.lampdeck")
        let shared = fixture.outside.appendingPathComponent("shared.lampdeck")
        try Data(Self.deck.utf8).write(to: secret)
        try Data(Self.deck.utf8).write(to: shared)
        let manager = FileManager.default
        try manager.createSymbolicLink(at: fixture.workspace.appendingPathComponent("linked.lampdeck"), withDestinationURL: secret)
        try manager.createSymbolicLink(at: fixture.workspace.appendingPathComponent("away"), withDestinationURL: fixture.outside)
        try manager.linkItem(at: shared, to: fixture.workspace.appendingPathComponent("hard.lampdeck"))
        try manager.createDirectory(at: fixture.workspace.appendingPathComponent("folder.lampdeck"), withIntermediateDirectories: true)

        let refused = [
            "../outside/secret.lampdeck", secret.path, "linked.lampdeck", "away/secret.lampdeck",
            "hard.lampdeck", "folder.lampdeck", "missing.lampdeck", "./presentation.lampdeck", "",
        ]
        for path in refused {
            for tool in ["validate_deck", "build_deck", "render_deck"] {
                do {
                    _ = try await fixture.handler.call(name: tool, arguments: ["path": .string(path)])
                    Issue.record("\(tool) read ‘\(path)’")
                } catch let LampMCPToolError.invalidArgument(name, message) {
                    #expect(name == "path")
                    #expect(path != "hard.lampdeck" || message.contains("hard link"), "\(message)")
                }
            }
            await #expect(throws: LampMCPToolError.self, "survey_backdrop read ‘\(path)’") {
                try await fixture.handler.call(name: "survey_backdrop", arguments: ["path": .string(path), "slide": .int(1)])
            }
        }
        // The same file read by its one name is read.
        try manager.removeItem(at: fixture.workspace.appendingPathComponent("hard.lampdeck"))
        try manager.copyItem(at: shared, to: fixture.workspace.appendingPathComponent("hard.lampdeck"))
        let read = try await fixture.handler.call(name: "validate_deck", arguments: ["path": .string("hard.lampdeck")])
        #expect(text(read).contains("Living Hope"))
    }

    @Test func aFileReadIsTheFileAndNotPastItsLimit() throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        #expect(try LampDeckTools.deckFile("presentation.lampdeck", in: fixture.workspace) == Data(Self.deck.utf8))
        let large = fixture.workspace.appendingPathComponent("large.lampdeck")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(LampDeckTools.largestDeckFile + 1))
        try handle.close()
        #expect(throws: LampDeckTools.DeckFileRefusal.tooLarge("large.lampdeck", bytes: Int64(LampDeckTools.largestDeckFile + 1))) {
            try LampDeckTools.deckFile("large.lampdeck", in: fixture.workspace)
        }
    }

    /// A path needs a workspace, the deck is one or the other, and a call
    /// with neither says what to pass.
    @Test func theDeckIsItsTextOrItsFileAndOneIsNeeded() async throws {
        let bare = try fixture(workspace: false)
        defer { try? FileManager.default.removeItem(at: bare.root) }
        await #expect(throws: LampMCPToolError.deckPathNeedsWorkspace) {
            try await bare.handler.call(name: "validate_deck", arguments: ["path": .string("presentation.lampdeck")])
        }
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await #expect(throws: LampMCPToolError.noDeck) {
            try await fixture.handler.call(name: "render_deck", arguments: [:])
        }
        await #expect(throws: LampMCPToolError.self) {
            try await fixture.handler.call(
                name: "validate_deck",
                arguments: ["path": .string("presentation.lampdeck"), "deck": .string(Self.deck)]
            )
        }
        #expect(LampMCPToolError.noDeck.localizedDescription.contains("`path`"))
    }

    /// In a workspace session each deck tool offers `path` and asks for one
    /// of it and `deck` (`anyOf`, as clients already take; never a top-level
    /// `oneOf`); in any other it offers no `path` and asks for `deck`
    /// (Codex, round 1 on 0101).
    @Test func theDeckToolsOfferAPathOnlyInAWorkspace() throws {
        let anyOf: Value = .array([
            .object(["required": .array([.string("deck")])]),
            .object(["required": .array([.string("path")])]),
        ])
        for workspace in [true, false] {
            let tools = LampMCPToolCatalog.tools(workspace: workspace)
                .filter { ["validate_deck", "build_deck", "render_deck", "survey_backdrop"].contains($0.name) }
            #expect(tools.count == 4)
            for tool in tools {
                let schema = try #require(tool.inputSchema.objectValue)
                let properties = try #require(schema["properties"]?.objectValue)
                let required = schema["required"]?.arrayValue ?? []
                #expect(properties["deck"] != nil, "\(tool.name)")
                #expect(schema["oneOf"] == nil, "\(tool.name)")
                if workspace {
                    #expect(properties["path"] != nil, "\(tool.name)")
                    #expect(schema["anyOf"] == anyOf, "\(tool.name)")
                    #expect(!required.contains(.string("deck")) && !required.contains(.string("path")), "\(tool.name)")
                } else {
                    #expect(properties["path"] == nil, "\(tool.name)")
                    #expect(schema["anyOf"] == nil, "\(tool.name)")
                    #expect(required.contains(.string("deck")), "\(tool.name)")
                }
                #expect(required.contains(.string("slide")) == (tool.name == "survey_backdrop"), "\(tool.name)")
            }
        }
    }

    /// A workspace that is itself a link is not read through: the link
    /// could lead anywhere (Codex, round 1 on 0101).
    @Test func aWorkspaceThatIsALinkIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let linked = fixture.root.appendingPathComponent("linked-workspace")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: fixture.workspace)
        #expect(throws: LampDeckTools.DeckFileRefusal.notReachable("presentation.lampdeck")) {
            try LampDeckTools.deckFile("presentation.lampdeck", in: linked)
        }
        let handler = LampMCPToolHandler(library: LampAgentLibrary(libraryRootURL: fixture.root), workspaceURL: linked)
        await #expect(throws: LampMCPToolError.self) {
            try await handler.call(name: "validate_deck", arguments: ["path": .string("presentation.lampdeck")])
        }
        // The folder it leads to is read as itself.
        #expect(try LampDeckTools.deckFile("presentation.lampdeck", in: fixture.workspace) == Data(Self.deck.utf8))
    }

    /// A deck whose second name, outside, is all that is left of it by the
    /// time it is checked, or whose name is replaced under the open, is not
    /// read: its name is looked at again in the folder held, and must be the
    /// file opened with one name (Codex, round 1 on 0101). The swap is made
    /// between the open and that look, where the race would land.
    @Test(arguments: [false, true])
    func aDeckFileChangedUnderTheOpenIsRefused(replaced: Bool) throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let outside = fixture.outside.appendingPathComponent("secret.lampdeck")
        try Data(#"{"secret":true}"#.utf8).write(to: outside)
        let inside = fixture.workspace.appendingPathComponent("race.lampdeck")
        try FileManager.default.linkItem(at: outside, to: inside)
        let fresh = fixture.workspace.appendingPathComponent("fresh.lampdeck")
        try Data(Self.deck.utf8).write(to: fresh)
        let swap: @Sendable () -> Void = {
            // Rename and unlink, as an agent's own shell could, leaving the
            // open file with its one name outside.
            if replaced { _ = rename(fresh.path, inside.path) } else { _ = unlink(inside.path) }
        }
        #expect(throws: LampDeckTools.DeckFileRefusal.changed("race.lampdeck")) {
            try LampDeckTools.$afterOpeningADeckFile.withValue(swap) {
                try LampDeckTools.deckFile("race.lampdeck", in: fixture.workspace)
            }
        }
    }
}
