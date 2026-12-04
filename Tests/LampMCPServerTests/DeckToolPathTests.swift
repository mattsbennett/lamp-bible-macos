import CoreGraphics
import Foundation
import ImageIO
@testable import LampBibleMacSupport
import LampCore
import MCP
@testable import LampMCPServer
import Testing

/// The deck tools read a deck from its file in the session's workspace, in
/// place of its text, and only from inside the workspace (record 0102).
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

    /// A deck in a folder of the workspace has the files it names found
    /// beside it, in that folder, as the deck format says and as Lamp's
    /// library, Slide Studio, the phone, the skill's validator and
    /// `lamp-mcp --render-deck` find them; reached as any workspace file is,
    /// so not through a link. The same deck given as its text stands at the
    /// top.
    @Test func aDeckInAFolderFindsItsFilesBesideIt() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        func picture(_ id: String, _ path: String) -> String {
            #"{"id":"\#(id)","layout":"image","isHidden":false,"speakerNotes":"","blocks":[{"id":"b\#(id)","kind":"image","text":"","assetPath":"\#(path)","altText":"A picture","placement":"background"}]}"#
        }
        let deck = #"{"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c2","title":"Easter","aspectRatio":"widescreen","#
            + ##""theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},"##
            + #""slides":[\#(picture("s1", "Assets/near.png")),\#(picture("s2", "Assets/far.png")),\#(picture("s3", "Linked/near.png"))]}"#
        let manager = FileManager.default
        let talks = fixture.workspace.appendingPathComponent("talks", isDirectory: true)
        try manager.createDirectory(at: talks.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try manager.createDirectory(at: fixture.workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try Data(deck.utf8).write(to: talks.appendingPathComponent("easter.lampdeck"))
        let png = try Self.png()
        try png.write(to: talks.appendingPathComponent("Assets/near.png"))
        try png.write(to: fixture.workspace.appendingPathComponent("Assets/far.png"))
        try manager.createSymbolicLink(at: talks.appendingPathComponent("Linked"), withDestinationURL: talks.appendingPathComponent("Assets"))
        let byPath: [String: Value] = ["path": .string("talks/easter.lampdeck")]
        let byText: [String: Value] = ["deck": .string(deck)]

        func missing(_ arguments: [String: Value]) async throws -> Set<String> {
            let report = try #require(try JSONSerialization.jsonObject(
                with: Data(text(try await fixture.handler.call(name: "validate_deck", arguments: arguments)).utf8)
            ) as? [String: Any])
            let issues = try #require(report["issues"] as? [[String: Any]])
            return Set(issues.compactMap { issue -> String? in
                guard let path = issue["path"] as? String, path.hasSuffix(".assetPath") else { return nil }
                return path
            })
        }
        #expect(try await missing(byPath) == ["slides[1].blocks[0].assetPath", "slides[2].blocks[0].assetPath"])
        // A `deck` that is no text is no deck, as the file is read.
        #expect(try await missing(byPath.merging(["deck": .null]) { $1 })
            == ["slides[1].blocks[0].assetPath", "slides[2].blocks[0].assetPath"])
        #expect(try await missing(byText) == ["slides[0].blocks[0].assetPath", "slides[2].blocks[0].assetPath"])

        // The report is JSON, its slashes escaped.
        let drawn = text(try await fixture.handler.call(name: "render_deck", arguments: byPath.merging(["width": .int(320)]) { $1 }))
            .replacingOccurrences(of: "\\/", with: "/")
        #expect(drawn.contains("No file at 'Assets/far.png'") && !drawn.contains("No file at 'Assets/near.png'"), "\(drawn)")

        // The picture behind the first slide is surveyed beside the deck,
        // and is missing to the same deck standing at the top.
        let surveyed = text(try await fixture.handler.call(name: "survey_backdrop", arguments: byPath.merging(["slide": .int(1)]) { $1 }))
        #expect(surveyed.contains("Assets/near.png"), "\(surveyed)")
        await #expect(throws: (any Error).self) {
            try await fixture.handler.call(name: "survey_backdrop", arguments: byText.merging(["slide": .int(1)]) { $1 })
        }
    }

    /// The workspace is opened afresh for the files a deck names, after the
    /// deck was read, and refused where it is a link by then, as the deck's
    /// own file is: nothing is found or brought in through it.
    @Test func aWorkspaceThatIsALinkHasNothingFoundThroughIt() throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manager = FileManager.default
        try manager.createDirectory(at: fixture.workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try Self.png().write(to: fixture.workspace.appendingPathComponent("Assets/near.png"))
        let linked = fixture.root.appendingPathComponent("linked")
        try manager.createSymbolicLink(at: linked, withDestinationURL: fixture.workspace)
        #expect(LampWorkspaceFiles.exists("Assets/near.png", in: fixture.workspace))
        #expect(!LampWorkspaceFiles.exists("Assets/near.png", in: linked))
        let into = fixture.root.appendingPathComponent("into", isDirectory: true)
        try manager.createDirectory(at: into, withIntermediateDirectories: true)
        LampWorkspaceFiles.bringIn(pictures: ["Assets/near.png"], movies: [], from: linked, into: into)
        #expect(try manager.subpathsOfDirectory(atPath: into.path).filter { $0.hasSuffix(".png") }.isEmpty)
        LampWorkspaceFiles.bringIn(pictures: ["Assets/near.png"], movies: [], from: fixture.workspace, into: into)
        #expect(try manager.subpathsOfDirectory(atPath: into.path).filter { $0.hasSuffix(".png") } == ["Assets/near.png"])
    }

    /// A small PNG of one colour.
    private static func png() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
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
    /// (Codex, round 1 on 0102).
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
    /// could lead anywhere (Codex, round 1 on 0102).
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
    /// file opened with one name (Codex, round 1 on 0102). The swap is made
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
