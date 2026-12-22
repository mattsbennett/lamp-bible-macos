import AppKit
import Foundation
@testable import LampBibleMacSupport
import LampCore
import MCP
@testable import LampMCPServer
import Testing

/// `render_design` (record 0115): a design page drawn in a deck's slide's
/// theme, or a theme given, its still written beside the page and nothing
/// else written, and what to paste into the deck returned.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct DesignToolTests {
    /// A deck at 4:3 whose second slide sets its own accent and ground.
    private static let deck = """
    {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0","title":"Design","aspectRatio":"standard",
     "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827","foregroundColor":"#F9FAFB"},
     "slides":[
      {"id":"s1","layout":"title","isHidden":false,"speakerNotes":"","blocks":[{"id":"b1","kind":"title","text":"One"}]},
      {"id":"s2","layout":"title","isHidden":false,"speakerNotes":"","backgroundColor":"#204060",
       "theme":{"accentColor":"#123456"},"blocks":[{"id":"b2","kind":"title","text":"Two"}]}]}
    """

    /// Frames whose heights say what the page was given: `accent` 300
    /// pixels where the accent is the second slide's, `ground` where the
    /// ground is; and one named as Lamp doesn't keep.
    private static let page = """
    <!doctype html><html><head>
    <script type="application/lamp-settings+json">[{"name": "columns", "kind": "count", "default": 3}]</script>
    </head><body style="margin: 0; background: var(--lamp-ground)">
    <div id="accent" data-lamp-frame="accent" data-lamp-frame-takes="title" data-lamp-frame-scale="2.5"
      data-lamp-frame-ink="accent" data-lamp-frame-rule="leading 8" style="height: 100px; padding: 10px"></div>
    <div id="ground" data-lamp-frame="ground" style="height: 100px"></div>
    <div data-lamp-frame="two words" style="height: 100px"></div>
    <script>
    const token = name => getComputedStyle(document.documentElement).getPropertyValue(name).trim();
    if (token("--lamp-accent") === "#123456") document.getElementById("accent").style.height = "300px";
    if (token("--lamp-ground") === "#204060") document.getElementById("ground").style.height = "300px";
    </script></body></html>
    """

    private struct Fixture {
        var root: URL
        var workspace: URL
        var handler: LampMCPToolHandler
    }

    private func fixture(workspace hasWorkspace: Bool = true) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-design-tool-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try Data(Self.deck.utf8).write(to: workspace.appendingPathComponent("presentation.lampdeck"))
        try Data(Self.page.utf8).write(to: workspace.appendingPathComponent("Assets/cards.html"))
        return Fixture(root: root, workspace: workspace, handler: LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: root), workspaceURL: hasWorkspace ? workspace : nil
        ))
    }

    private func report(_ result: CallTool.Result) throws -> [String: Any] {
        let text = result.content.compactMap { if case .text(let text, _, _) = $0 { text } else { nil } }.joined()
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// Drawn in the second slide's own accent and ground, at the deck's 4:3,
    /// with the settings given: the still alone is written, beside the page
    /// and named by its bytes, and the deck is left as it was. What comes
    /// back pastes into the deck, `takes` beside the frames.
    @Test func aDesignDrawsInItsSlidesThemeAndWritesOnlyItsStill() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let deckBefore = try Data(contentsOf: fixture.workspace.appendingPathComponent("presentation.lampdeck"))
        let arguments: [String: Value] = [
            "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"), "slide": .int(2),
            "settings": .object(["columns": .int(2), "tone": .string("warm")]),
        ]
        let result = try await fixture.handler.call(name: "render_design", arguments: arguments)
        #expect(result.content.contains { if case .image = $0 { true } else { false } })
        let drawn = try report(result)

        let still = try #require(drawn["still"] as? String)
        #expect(still.range(of: #"^Assets/cards-[0-9a-f]{16}\.jpg$"#, options: .regularExpression) != nil, "\(still)")
        let assets = try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
        #expect(Set(assets) == ["cards.html", (still as NSString).lastPathComponent], "\(assets)")
        #expect(try Data(contentsOf: fixture.workspace.appendingPathComponent("presentation.lampdeck")) == deckBefore)
        let picture = try #require(NSBitmapImageRep(data: Data(contentsOf: fixture.workspace.appendingPathComponent(still))))
        #expect(picture.pixelsWide == 1_440 && picture.pixelsHigh == 1_080)
        #expect(drawn["width"] as? Int == 1_440 && drawn["height"] as? Int == 1_080)

        let frames = try #require(drawn["frames"] as? [[String: Any]])
        #expect(frames.map { $0["name"] as? String } == ["accent", "ground"])
        let accent = try #require(frames.first)
        // 300 pixels of content inside 10 of padding, in the slide's accent:
        // its edges at 10 and 310 of 1080, each rounded.
        #expect(accent["height"] as? Double == 0.2777)
        #expect((accent["surface"] as? [String: Any])?["height"] as? Double == 0.2963)
        #expect(frames.last?["height"] as? Double == 0.2778, "the slide's own ground: \(frames)")
        #expect(drawn["takes"] as? [String: [String]] == ["accent": ["title"]])
        #expect((drawn["applied"] as? [String: Any])?["tone"] as? String == "warm")
        #expect(((drawn["settings"] as? [[String: Any]])?.first)?["default"] as? Double == 3)
        #expect((drawn["with"] as? String)?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        let notes = try #require(drawn["notes"] as? [String])
        #expect(notes.contains { $0.contains("‘two words’") }, "\(notes)")
        #expect(notes.contains { $0.contains("no setting ‘tone’") }, "\(notes)")

        // What `use` holds pastes into a deck as it is: the design, written
        // by core's one writer, and no background block, since the page
        // drew frames (core record 0127).
        let use = try #require(drawn["use"] as? [String: Any])
        #expect(use["background"] == nil)
        let design = try JSONDecoder().decode(
            LampPresentationSlideDesign.self, from: JSONSerialization.data(withJSONObject: try #require(use["design"]))
        )
        #expect(design.page == "Assets/cards.html" && design.still == still && design.drawnStill == still)
        #expect(design.settings == ["columns": .number(2), "tone": .text("warm")])
        #expect(design.drawn?.with == drawn["with"] as? String)
        #expect(design.unreadable.isEmpty)
        let composition = try JSONDecoder().decode(
            LampPresentationComposition.self, from: JSONSerialization.data(withJSONObject: try #require(use["composition"]))
        )
        #expect(design.drawn?.frames == composition.frames)
        // Pasted into a slide, it draws the still behind the frames' words.
        var pasted = LampPresentationSlide(layout: .blank, blocks: [.init(kind: .title, text: "Words", frame: "accent")], composition: composition)
        pasted.design = design
        #expect(pasted.plan.background?.assetPath == still)
        #expect(composition.drawnFrames.map(\.name) == ["accent", "ground"])
        #expect(composition.frames.first?.height == 0.2777)
        // A frame's scale, ink and rule, as the page gives them, in the
        // composition's own fields (record 0118); none on a frame that
        // gives none.
        #expect(composition.frames.first?.type?.scale == 2.5, "\(composition.frames)")
        #expect(composition.frames.first?.ink == "accent")
        #expect(composition.frames.first?.rule == LampPresentationFrameRule(edge: "leading", weight: 8))
        #expect(composition.frames.last?.type == nil && composition.frames.last?.ink == nil && composition.frames.last?.rule == nil)
        #expect(accent["scale"] as? Double == 2.5 && accent["ink"] as? String == "accent")
        #expect((accent["rule"] as? [String: Any])?["edge"] as? String == "leading")

        // The same inputs draw the same still, under the same name.
        let again = try report(try await fixture.handler.call(name: "render_design", arguments: arguments))
        #expect(again["still"] as? String == still)
        #expect(again["with"] as? String == drawn["with"] as? String)
    }

    /// A theme given draws widescreen in it; the deck's own theme is drawn
    /// where no slide is named.
    /// A page that draws no frames is used with a background block naming
    /// its still, first, for a Lamp that doesn't know designs (core record
    /// 0127), and a design whose drawn frames are none.
    @Test func aDesignWithNoFramesIsUsedWithABackgroundForAnOlderLamp() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try #"<!doctype html><html><body style="margin: 0; background: #335"></body></html>"#
            .write(to: fixture.workspace.appendingPathComponent("Assets/plain.html"), atomically: true, encoding: .utf8)
        let drawn = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/plain.html"), "deck": .string("presentation.lampdeck"), "slide": .int(1),
        ]))
        let still = try #require(drawn["still"] as? String)
        let use = try #require(drawn["use"] as? [String: Any])
        let background = try JSONDecoder().decode(
            LampPresentationBlock.self, from: JSONSerialization.data(withJSONObject: try #require(use["background"]))
        )
        #expect(background.assetPath == still && background.isBackground && background.kind == .image)
        #expect(background.tint == nil && background.wash == nil && background.focus == nil && background.motion == nil)
        let design = try JSONDecoder().decode(
            LampPresentationSlideDesign.self, from: JSONSerialization.data(withJSONObject: try #require(use["design"]))
        )
        #expect(design.still == still && design.drawn?.frames == [] && !design.drewFrames)
        #expect((use["note"] as? String)?.contains("put background first") == true)
        // No composition, which the validators would warn of, and the
        // note says to remove one the previous design gave the slide
        // (Codex, round 3 on the Mac's item 8).
        #expect(use["composition"] == nil, "\(use.keys.sorted())")
        #expect((use["note"] as? String)?.contains("remove it and the frame each block was given") == true)
    }

    /// `render_deck` in a workspace says a design is stale where its page
    /// now draws another still than the one stored, or isn't there, and
    /// says nothing of one that is current; it draws the still as stored
    /// and writes nothing (core record 0130).
    @Test func renderDeckSaysWhereADesignIsStale() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let drawn = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"), "slide": .int(2),
            "settings": .object(["columns": .int(2)]),
        ]))
        let use = try #require(drawn["use"] as? [String: Any])
        let deckURL = fixture.workspace.appendingPathComponent("presentation.lampdeck")
        var deck = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: deckURL)) as? [String: Any])
        var slides = try #require(deck["slides"] as? [[String: Any]])
        slides[1]["design"] = use["design"]
        slides[1]["composition"] = use["composition"]
        deck["slides"] = slides
        try JSONSerialization.data(withJSONObject: deck).write(to: deckURL)

        func notes(plain: Bool = false) async throws -> [Int: [String]] {
            let result = try await fixture.handler.call(name: "render_deck", arguments: [
                "path": .string("presentation.lampdeck"), "width": .int(320), "plain": .bool(plain),
            ])
            // The report is the first text; the pictures' titles follow it.
            guard case .text(let text, _, _)? = result.content.first else { throw CancellationError() }
            let rendered = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let reports = try #require(rendered["slides"] as? [[String: Any]])
            return Dictionary(uniqueKeysWithValues: reports.compactMap { slide in
                (slide["index"] as? Int).map { ($0, (slide["notes"] as? [String]) ?? []) }
            })
        }
        let stillBefore = try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
        // As drawn: nothing said.
        #expect(try await notes()[2]?.contains { $0.contains("stale") || $0.contains("isn't in the workspace") } == false)
        // The page changed: stale, and nothing written.
        try (Self.page + "<!-- changed -->").write(
            to: fixture.workspace.appendingPathComponent("Assets/cards.html"), atomically: true, encoding: .utf8
        )
        let changed = try await notes()
        #expect(changed[2]?.contains { $0.contains("design is stale") } == true, "\(changed)")
        #expect(changed[1]?.contains { $0.contains("stale") } == false)
        #expect(try await notes(plain: true)[2]?.contains { $0.contains("stale") } == false)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path))
            == Set(stillBefore))
        // The page gone: said.
        try FileManager.default.removeItem(at: fixture.workspace.appendingPathComponent("Assets/cards.html"))
        #expect(try await notes()[2]?.contains { $0.contains("isn't in the workspace") } == true)
    }

    /// A kit page is drawn by render_design from the kit (core record
    /// 0135), its still written into the workspace's Assets, so a stale kit
    /// design's redraw works as a workspace page's does; and render_deck
    /// checks a kit design with no workspace at all, and says where a deck
    /// names a template this Lamp doesn't have (Codex, on item 10's third
    /// commit).
    @Test func aKitDesignIsDrawnAndCheckedWithOrWithoutAWorkspace() async throws {
        let kit = try fixture()
        defer { try? FileManager.default.removeItem(at: kit.root) }
        // A workspace with no Assets yet: one is made for the still.
        try FileManager.default.removeItem(at: kit.workspace.appendingPathComponent("Assets"))
        let drawn = try report(try await kit.handler.call(name: "render_design", arguments: [
            "page": .string("lamp/kit/templates/quote.html"), "deck": .string("presentation.lampdeck"), "slide": .int(1),
        ]))
        let still = try #require(drawn["still"] as? String)
        #expect(still.hasPrefix("Assets/quote-") && still.hasSuffix(".jpg"), "\(still)")
        #expect(FileManager.default.fileExists(atPath: kit.workspace.appendingPathComponent(still).path))
        let use = try #require(drawn["use"] as? [String: Any])
        let design = try JSONDecoder().decode(
            LampPresentationSlideDesign.self, from: JSONSerialization.data(withJSONObject: try #require(use["design"]))
        )
        #expect(design.page == "lamp/kit/templates/quote.html" && design.still == still)

        // With no workspace: the current design is said nothing of, a stale
        // one is, a template the kit lacks is, and a workspace page isn't
        // checked.
        let bare = try self.fixture(workspace: false)
        defer { try? FileManager.default.removeItem(at: bare.root) }
        var deck = try #require(try JSONSerialization.jsonObject(with: Data(Self.deck.utf8)) as? [String: Any])
        var slides = try #require(deck["slides"] as? [[String: Any]])
        func designed(_ slide: [String: Any], _ design: [String: Any]) -> [String: Any] {
            var slide = slide
            slide["design"] = design
            return slide
        }
        let current = try JSONSerialization.jsonObject(with: JSONEncoder().encode(design))
        slides = [
            designed(slides[0], try #require(current as? [String: Any])),
            designed(slides[0], ["page": "lamp/kit/templates/quote.html", "still": still, "drawn": ["with": "w"]]),
            designed(slides[0], ["page": "lamp/kit/templates/missing.html", "still": still, "drawn": ["with": "w"]]),
            designed(slides[0], ["page": "Assets/cards.html", "still": still, "drawn": ["with": "w"]]),
        ].enumerated().map { index, slide in
            var slide = slide
            slide["id"] = "k\(index)"
            return slide
        }
        deck["slides"] = slides
        let text = String(decoding: try JSONSerialization.data(withJSONObject: deck), as: UTF8.self)
        let result = try await bare.handler.call(name: "render_deck", arguments: ["deck": .string(text), "width": .int(320)])
        guard case .text(let reportText, _, _)? = result.content.first else { throw CancellationError() }
        let rendered = try #require(try JSONSerialization.jsonObject(with: Data(reportText.utf8)) as? [String: Any])
        let reports = try #require(rendered["slides"] as? [[String: Any]])
        let notes = Dictionary(uniqueKeysWithValues: reports.compactMap { slide in
            (slide["index"] as? Int).map { ($0, (slide["notes"] as? [String]) ?? []) }
        })
        #expect(notes[1]?.contains { $0.contains("stale") || $0.contains("can't be checked") } == false, "\(notes)")
        #expect(notes[2]?.contains { $0.contains("design is stale") && $0.contains("from a writing's workspace") } == true, "\(notes)")
        #expect(notes[3]?.contains { $0.contains("this Lamp's kit doesn't have") } == true, "\(notes)")
        #expect(notes[4]?.contains { $0.contains("stale") || $0.contains("can't be checked") } == false, "\(notes)")
    }

    @Test func aThemeGivenDrawsWidescreenAndADeckWithNoSlideItsOwn() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let themed = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/cards.html"),
            "theme": .object([
                "backgroundColor": .string("#204060"), "foregroundColor": .string("#FFFFFF"), "accentColor": .string("#123456"),
            ]),
        ]))
        #expect(themed["width"] as? Int == 1_920)
        #expect((themed["frames"] as? [[String: Any]])?.map { $0["height"] as? Double } == [0.2777, 0.2778])
        let decks = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"),
        ]))
        #expect((decks["frames"] as? [[String: Any]])?.map { $0["height"] as? Double } == [0.0926, 0.0926])
    }

    /// `render_animation` opens the page by its own name through its folder
    /// held open, so a page that is a link is refused, though it points at
    /// a page beside it (record 0114; Codex, round 1 on item 6).
    @Test func anAnimationsPageThatIsALinkIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let assets = fixture.workspace.appendingPathComponent("Assets")
        try """
        <!doctype html><html><body><script>window.lamp = { duration: 1, render() {} };</script></body></html>
        """.write(to: assets.appendingPathComponent("real.html"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: assets.appendingPathComponent("link.html"), withDestinationURL: assets.appendingPathComponent("real.html")
        )
        let still: [String: Value] = ["still": .bool(true), "width": .int(256), "height": .int(256)]
        _ = try await fixture.handler.call(name: "render_animation", arguments: still.merging(["page": .string("Assets/real.html")]) { $1 })
        await #expect(throws: (any Error).self) {
            try await fixture.handler.call(name: "render_animation", arguments: still.merging(["page": .string("Assets/link.html")]) { $1 })
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: assets.path)
        #expect(!names.contains { $0.hasPrefix("link-") }, "\(names)")
    }

    private static let skill = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills/build-lamp-deck")

    /// The pages in the deck format's design section draw through the tool
    /// as written: the template's six-line page reports the `cards`
    /// template's frames and what they take, and the canvas page the frames
    /// it places with `lampKit.frame`, each with no note.
    @Test func theDeckFormatsExampleDesignsDraw() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let guide = try String(contentsOf: Self.skill.appendingPathComponent("references/deck-format.md"), encoding: .utf8)
        let start = try #require(guide.range(of: "### A design behind the slide: `render_design`"))
        let end = try #require(guide[start.upperBound...].range(of: "\n### "))
        var rest = guide[start.upperBound..<end.lowerBound]
        var pages: [String] = []
        while let open = rest.range(of: "```html\n"), let close = rest[open.upperBound...].range(of: "```") {
            pages.append(String(rest[open.upperBound..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        #expect(pages.count == 2)
        func draw(_ page: String, _ name: String) async throws -> [String: Any] {
            try page.write(to: fixture.workspace.appendingPathComponent("Assets/\(name).html"), atomically: true, encoding: .utf8)
            return try report(try await fixture.handler.call(name: "render_design", arguments: [
                "page": .string("Assets/\(name).html"), "deck": .string("presentation.lampdeck"), "slide": .int(1),
            ]))
        }
        let template = try await draw(try #require(pages.first), "template")
        #expect((template["frames"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            == ["head", "h0", "c0", "h1", "c1", "h2", "c2"])
        #expect(template["takes"] as? [String: [String]] == [
            "head": ["title"], "h0": ["subtitle"], "h1": ["subtitle"], "h2": ["subtitle"],
            "c0": ["scripture", "citation", "body"], "c1": ["scripture", "citation", "body"], "c2": ["scripture", "citation", "body"],
        ])
        #expect((template["notes"] as? [String])?.isEmpty == true, "\(template["notes"] ?? "")")
        #expect((template["settings"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            == ["columns", "rule", "ground", "glow", "grain"])
        let canvas = try await draw(try #require(pages.last), "canvas")
        #expect((canvas["frames"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["heading", "card"])
        #expect((canvas["notes"] as? [String])?.isEmpty == true, "\(canvas["notes"] ?? "")")
    }

    /// Every template the kit has, and every setting a template offers,
    /// its own and the ground, glow and grain all take, is named in the deck
    /// format, as an agent would write it.
    @Test func everyTemplateAndSettingIsInTheDeckFormat() throws {
        let format = try String(contentsOf: Self.skill.appendingPathComponent("references/deck-format.md"), encoding: .utf8)
        let kit = Self.three.deletingLastPathComponent().appendingPathComponent("kit")
        let templates = try FileManager.default.contentsOfDirectory(atPath: kit.appendingPathComponent("templates").path)
            .filter { $0.hasSuffix(".js") }.sorted()
        #expect(templates.count == 9, "\(templates)")
        let setting = try NSRegularExpression(pattern: #"\{\s*name:\s*"([a-z-]+)",\s*kind:"#)
        func settings(_ text: String) -> [String] {
            setting.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
                String(text[Range($0.range(at: 1), in: text)!])
            }
        }
        let common = settings(try String(contentsOf: kit.appendingPathComponent("kit.js"), encoding: .utf8))
        #expect(common == ["ground", "glow", "grain"])
        for file in templates {
            let name = String(file.dropLast(3))
            #expect(format.contains("`\(name)`"), "the deck format doesn't name the template \(name)")
            let own = settings(try String(contentsOf: kit.appendingPathComponent("templates/\(file)"), encoding: .utf8))
            for entry in own + common {
                #expect(format.contains("`\(entry)`"), "the deck format doesn't name \(name)'s setting \(entry)")
            }
        }
        // Every template offers a setting of its own.
        for file in templates {
            let own = settings(try String(contentsOf: kit.appendingPathComponent("templates/\(file)"), encoding: .utf8))
            #expect(!own.isEmpty, "\(file) offers no setting of its own")
        }
    }

    /// The skill, the deck format and the MCP prompt draw a slide's
    /// structure with `render_design`, frames returned to paste, and no
    /// longer by hand over a canvas page the theme never reached; they paste
    /// the slide's `design`, which Lamp draws as its ground (core record
    /// 0127), say a stale one is noted, and no longer speak of a time
    /// before Lamp drew a design.
    @Test func theDeckGuidanceDrawsStructureWithRenderDesign() throws {
        let skill = try String(contentsOf: Self.skill.appendingPathComponent("SKILL.md"), encoding: .utf8)
        let format = try String(contentsOf: Self.skill.appendingPathComponent("references/deck-format.md"), encoding: .utf8)
        let prompt = LampMCPPromptCatalog.buildDeckInstructions
        for (name, text) in [("skill", skill), ("format", format), ("prompt", prompt)] {
            #expect(text.contains("render_design"), "\(name)")
            #expect(text.contains("data-lamp-frame"), "\(name)")
            #expect(!text.contains("pass the theme to the page"), "\(name)")
            #expect(!text.contains("same fractions"), "\(name)")
        }
        // On a redraw, the old still's block goes before the new design is
        // set (Codex, round 2 on item 8).
        for (name, text) in [("skill", skill), ("format", format), ("note", LampDesignTool.framedNote), ("frameless note", LampDesignTool.framelessNote)] {
            #expect(text.contains("the old `design.still`"), "\(name)")
            // A slide drawn before the key, its still in an ordinary
            // background block, too (Codex, round 3 on item 8).
            #expect(text.contains("earlier render_design with no `design` key") || text.contains("earlier `render_design` with no `design` key"), "\(name)")
        }
        for (name, text) in [("skill", skill), ("format", format), ("prompt", prompt)] {
            #expect(text.contains("`design`"), "\(name)")
            #expect(text.contains("stale"), "\(name)")
            #expect(!text.localizedCaseInsensitiveContains("until Lamp draws a design"), "\(name)")
            #expect(!text.contains("softens"), "\(name)")
        }
    }

    /// Frames with an edge swept half a pixel either way across each of the
    /// slide's edges: every frame `use` offers is one core draws, and lies
    /// inside its surface; one at or inside the edge is kept (Codex, round 2
    /// on item 6).
    @Test func framesAtTheSlidesEdgesAreOnesCoreDraws() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let offsets: [(label: String, pixels: Double)] = [
            ("out50", -0.5), ("out25", -0.25), ("at", 0), ("in25", 0.25), ("in50", 0.5),
        ]
        var boxes: [String] = []
        for (label, pixels) in offsets {
            for (edge, place) in [
                ("left", "left: \(pixels)px; top: 300px"), ("top", "left: 300px; top: \(pixels)px"),
                ("right", "right: \(pixels)px; top: 600px"), ("bottom", "left: 800px; bottom: \(pixels)px"),
            ] {
                boxes.append(#"<div data-lamp-frame="\#(edge)-\#(label)" style="position: absolute; \#(place); width: 200px; height: 80px"></div>"#)
            }
        }
        // A tenth of a pixel past the left edge: under one unit of the slide.
        boxes.append(#"<div data-lamp-frame="left-out10" style="position: absolute; left: -0.1px; top: 400px; width: 200px; height: 80px"></div>"#)
        try """
        <!doctype html><html><body style="margin: 0">\(boxes.joined(separator: "\n"))</body></html>
        """.write(to: fixture.workspace.appendingPathComponent("Assets/edges.html"), atomically: true, encoding: .utf8)
        let drawn = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/edges.html"), "deck": .string("presentation.lampdeck"), "slide": .int(1),
        ]))
        let use = try #require(drawn["use"] as? [String: Any])
        let composition = try JSONDecoder().decode(
            LampPresentationComposition.self, from: JSONSerialization.data(withJSONObject: try #require(use["composition"]))
        )
        for frame in composition.frames {
            #expect(frame.isDrawable, "\(frame.name ?? "") at \(frame.x ?? -1), \(frame.y ?? -1), \(frame.width ?? -1) by \(frame.height ?? -1)")
        }
        let frames = try #require(drawn["frames"] as? [[String: Any]])
        for frame in frames {
            let surface = try #require(frame["surface"] as? [String: Double])
            let x = try #require(frame["x"] as? Double), y = try #require(frame["y"] as? Double)
            let width = try #require(frame["width"] as? Double), height = try #require(frame["height"] as? Double)
            #expect(x >= surface["x"]! && y >= surface["y"]! && x + width <= surface["x"]! + surface["width"]! + 1e-9
                    && y + height <= surface["y"]! + surface["height"]! + 1e-9, "\(frame)")
        }
        let kept = Set(composition.frames.compactMap(\.name))
        // Under a unit past the left edge: snapped onto the slide, and kept.
        #expect(kept.contains("left-out10"), "\(kept.sorted())")
        for edge in ["left", "top", "right", "bottom"] {
            for label in ["at", "in25", "in50"] {
                #expect(kept.contains("\(edge)-\(label)"), "\(edge)-\(label): \(kept.sorted())")
            }
        }
    }

    /// A design page sits directly in Assets: one in a folder inside it is
    /// refused before anything is read or written, since a still beside it
    /// wouldn't sync (Codex, round 5 on item 6).
    @Test func aPageInAFolderInsideAssetsIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let nested = fixture.workspace.appendingPathComponent("Assets/cards", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.workspace.appendingPathComponent("Assets/cards.html"), to: nested.appendingPathComponent("slide.html")
        )
        await #expect(throws: LampDesignTool.ToolError.pageNotInAssets("Assets/cards/slide.html")) {
            try await fixture.handler.call(name: "render_design", arguments: [
                "page": .string("Assets/cards/slide.html"), "deck": .string("presentation.lampdeck"),
            ])
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path) == ["slide.html"])
        let assets = try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
        #expect(Set(assets) == ["cards.html", "cards"], "\(assets)")
    }

    /// A deck in a folder of the workspace finds its pictures beside it,
    /// as the deck format and every other reader of a deck say, so a page
    /// drawn for it is in that folder's Assets, its still is written there,
    /// and `use` names both as the deck does, from its folder. The page is
    /// fingerprinted as the deck names it, so it draws the same still, with
    /// the same `with`, as it does for the same deck at the top.
    @Test func aDeckInAFolderIsDrawnForBesideIt() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let talks = fixture.workspace.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(at: talks.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.workspace.appendingPathComponent("presentation.lampdeck"), to: talks.appendingPathComponent("easter.lampdeck")
        )
        try Data(Self.page.utf8).write(to: talks.appendingPathComponent("Assets/cards.html"))
        let drawn = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("talks/Assets/cards.html"), "deck": .string("talks/easter.lampdeck"), "slide": .int(2),
        ]))
        let still = try #require(drawn["still"] as? String)
        #expect(still.range(of: #"^talks/Assets/cards-[0-9a-f]{16}\.jpg$"#, options: .regularExpression) != nil, "\(still)")
        #expect(FileManager.default.fileExists(atPath: fixture.workspace.appendingPathComponent(still).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
            == ["cards.html"])
        let use = try #require(drawn["use"] as? [String: Any])
        let design = try JSONDecoder().decode(
            LampPresentationSlideDesign.self, from: JSONSerialization.data(withJSONObject: try #require(use["design"]))
        )
        let named = String(still.dropFirst("talks/".count))
        #expect(design.page == "Assets/cards.html" && design.still == named, "\(design)")

        let atTop = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"), "slide": .int(2),
        ]))
        #expect(atTop["with"] as? String == drawn["with"] as? String)
        #expect(atTop["still"] as? String == named)

        // A kit template's still goes into the Assets beside the deck, made
        // where the deck's folder has none.
        let bare = fixture.workspace.appendingPathComponent("bare", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.workspace.appendingPathComponent("presentation.lampdeck"), to: bare.appendingPathComponent("talk.lampdeck")
        )
        let kit = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("lamp/kit/templates/quote.html"), "deck": .string("bare/talk.lampdeck"), "slide": .int(1),
        ]))
        let kitStill = try #require(kit["still"] as? String)
        #expect(kitStill.hasPrefix("bare/Assets/quote-") && kitStill.hasSuffix(".jpg"), "\(kitStill)")
        #expect(FileManager.default.fileExists(atPath: fixture.workspace.appendingPathComponent(kitStill).path))
        let kitDesign = try JSONDecoder().decode(
            LampPresentationSlideDesign.self,
            from: JSONSerialization.data(withJSONObject: try #require((kit["use"] as? [String: Any])?["design"]))
        )
        #expect(kitDesign.page == "lamp/kit/templates/quote.html" && kitDesign.still == String(kitStill.dropFirst("bare/".count)))
    }

    /// For a deck in a folder, a page anywhere but the Assets beside it is
    /// refused before anything is read or written: its still would be where
    /// the deck doesn't look.
    @Test func aPageNotBesideItsDeckIsRefusedAndNothingWritten() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let talks = fixture.workspace.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(at: talks, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixture.workspace.appendingPathComponent("presentation.lampdeck"), to: talks.appendingPathComponent("easter.lampdeck")
        )
        // Nothing else of its folder is taken for the page: not a kit
        // template's name under it, nor a page beside the deck itself.
        for page in [
            "Assets/cards.html", "talksAssets/cards.html", "other/Assets/cards.html",
            "talks/lamp/kit/templates/quote.html", "talks/notes.html",
        ] {
            await #expect(throws: LampDesignTool.ToolError.pageNotBesideDeck(page: page, folder: "talks")) {
                try await fixture.handler.call(name: "render_design", arguments: [
                    "page": .string(page), "deck": .string("talks/easter.lampdeck"), "slide": .int(1),
                ])
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
            == ["cards.html"])
        // A slash under a combining mark, which would hide a folder inside
        // Assets, or a kit template's name with one, is no safe path, beside
        // the deck or at the top, and refused before anything is read.
        for (page, deck) in [
            ("talks/Assets/cards/\u{301}x.html", "talks/easter.lampdeck"), ("Assets/cards/\u{301}x.html", "presentation.lampdeck"),
            ("lamp/kit/templates/nested/\u{301}quote.html", "talks/easter.lampdeck"),
        ] {
            await #expect(throws: LampDesignRenderer.RenderError.notAPage(page)) {
                try await fixture.handler.call(name: "render_design", arguments: [
                    "page": .string(page), "deck": .string(deck), "slide": .int(1),
                ])
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
            == ["cards.html"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: talks.path) == ["easter.lampdeck"])
    }

    /// A slide given that isn't a whole number is refused, not read as no
    /// slide, which would draw the deck's own theme (Codex, round 3 on
    /// item 6).
    @Test func aSlideThatIsntANumberIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for slide in [Value.double(2.5), .string("2"), .bool(true)] {
            await #expect(throws: LampMCPToolError.self) {
                try await fixture.handler.call(name: "render_design", arguments: [
                    "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"), "slide": slide,
                ])
            }
        }
        let assets = try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
        #expect(assets == ["cards.html"], "\(assets)")
    }

    /// A picture given as a setting in a data URL reaches the page as the
    /// text it was sent as, within the same bound as other text (Codex,
    /// round 3 on item 6). The settings are decoded from the wire, as the
    /// SDK decodes a call's arguments.
    @Test func aDataURLSettingIsKeptAsText() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let theme: Value = .object([
            "backgroundColor": .string("#000000"), "foregroundColor": .string("#FFFFFF"), "accentColor": .string("#FF0000"),
        ])
        func settings(_ url: String) throws -> Value {
            try JSONDecoder().decode(Value.self, from: Data(#"{"photo":"\#(url)"}"#.utf8))
        }
        let url = "data:image/png;base64,\(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]).base64EncodedString())"
        #expect(try settings(url) == .object(["photo": .string(url)]))
        let drawn = try report(try await fixture.handler.call(name: "render_design", arguments: [
            "page": .string("Assets/cards.html"), "theme": theme, "settings": try settings(url),
        ]))
        #expect((drawn["applied"] as? [String: Any])?["photo"] as? String == url)
        let long = "data:image/png;base64,\(Data(count: 300).base64EncodedString())"
        await #expect(throws: LampDesignTool.ToolError.badSetting("‘photo’ is over 200 characters.")) {
            try await fixture.handler.call(name: "render_design", arguments: [
                "page": .string("Assets/cards.html"), "theme": theme, "settings": try settings(long),
            ])
        }
    }

    /// A data URL setting is one spelling whichever way it comes: through
    /// MCP and through the command line's function, each as its text. Both draw with the same fingerprint, and both
    /// refuse one past the limit in its one spelling (Codex, round 4 on
    /// item 6).
    @Test func aDataURLSettingIsOneSettingEitherWay() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let theme = LampPresentationTheme(id: "t", backgroundColor: "#000000", foregroundColor: "#FFFFFF", accentColor: "#FF0000")
        let themeValue: Value = .object([
            "backgroundColor": .string("#000000"), "foregroundColor": .string("#FFFFFF"), "accentColor": .string("#FF0000"),
        ])
        func viaMCP(_ url: String) async throws -> [String: Any] {
            // As the SDK decodes a call's arguments.
            let settings = try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: ["s": url]))
            return try report(try await fixture.handler.call(name: "render_design", arguments: [
                "page": .string("Assets/cards.html"), "theme": themeValue, "settings": settings,
            ]))
        }
        func viaCommandLine(_ url: String) async throws -> LampDesignTool.Report {
            let session = await LampDesignRenderer(three: Self.three)
            return try await LampDesignTool.render(
                .init(page: "Assets/cards.html", source: .theme(theme), settings: ["s": .text(url)]),
                in: fixture.workspace, session: session
            ).report
        }
        let url = "data:,Hello%20there"
        let mcp = try await viaMCP(url)
        let command = try await viaCommandLine(url)
        #expect(mcp["with"] as? String == command.with)
        #expect(command.applied["s"] == .text("data:text/plain;base64,SGVsbG8gdGhlcmU="))
        let long = "data:," + String(repeating: "a", count: 150)
        await #expect(throws: LampDesignTool.ToolError.badSetting("‘s’ is over 200 characters.")) { _ = try await viaMCP(long) }
        await #expect(throws: LampDesignTool.ToolError.badSetting("‘s’ is over 200 characters.")) { _ = try await viaCommandLine(long) }
    }

    static let three = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime/three")

    /// A slide number far out of range is refused, not a trap: `Int.min`
    /// can't be made an index (Codex, round 2 on item 6).
    @Test func aSlideFarOutOfRangeIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for number in [Int.min, -1, 0, Int.max] {
            await #expect(throws: LampDeckTools.ToolError.noSuchSlide(number, 2)) {
                try await fixture.handler.call(name: "render_design", arguments: [
                    "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"), "slide": .int(number),
                ])
            }
        }
    }

    /// The page's folder is held from the start, and the still is written
    /// only while the page's path still names it: swapped for another
    /// while the page draws, nothing is written to either (Codex, round 2).
    @Test func aFolderSwappedWhileThePageDrawsGetsNoStill() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let assets = fixture.workspace.appendingPathComponent("Assets")
        let moved = fixture.workspace.appendingPathComponent("Assets-before")
        await #expect(throws: LampDesignTool.ToolError.stillNotWritten("the page's folder was moved or replaced while it was drawn")) {
            try await LampDesignTool.$afterDrawing.withValue({
                try? FileManager.default.moveItem(at: assets, to: moved)
                try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
                try? FileManager.default.copyItem(
                    at: moved.appendingPathComponent("cards.html"), to: assets.appendingPathComponent("cards.html")
                )
            }) {
                try await fixture.handler.call(name: "render_design", arguments: [
                    "page": .string("Assets/cards.html"), "deck": .string("presentation.lampdeck"),
                ])
            }
        }
        for folder in [assets, moved] {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(!names.contains { $0.hasSuffix(".jpg") }, "\(folder.lastPathComponent): \(names)")
        }
    }

    /// What can't be drawn is refused before anything is written.
    @Test func whatCantBeDrawnIsRefused() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let page: [String: Value] = ["page": .string("Assets/cards.html")]
        let theme: Value = .object([
            "backgroundColor": .string("#000000"), "foregroundColor": .string("#FFFFFF"), "accentColor": .string("#FF0000"),
        ])
        let deck: Value = .string("presentation.lampdeck")
        for (label, arguments) in [
            ("neither", page),
            ("both", page.merging(["deck": deck, "theme": theme]) { $1 }),
            ("a slide with a theme", page.merging(["theme": theme, "slide": .int(1)]) { $1 }),
            ("a theme that isn't one", page.merging(["theme": .object(["accentColor": .string("#FF0000")])]) { $1 }),
            ("settings that aren't an object", page.merging(["theme": theme, "settings": .string("x")]) { $1 }),
        ] as [(String, [String: Value])] {
            do {
                _ = try await fixture.handler.call(name: "render_design", arguments: arguments)
                Issue.record("\(label) was drawn")
            } catch is LampMCPToolError {
            } catch is LampDesignTool.ToolError {}
        }
        await #expect(throws: LampDesignTool.ToolError.self) {
            try await fixture.handler.call(name: "render_design", arguments: page.merging([
                "theme": theme, "settings": .object(["two words": .bool(true)]),
            ]) { $1 })
        }
        await #expect(throws: LampDeckTools.ToolError.noSuchSlide(3, 2)) {
            try await fixture.handler.call(name: "render_design", arguments: page.merging(["deck": deck, "slide": .int(3)]) { $1 })
        }
        await #expect(throws: LampDesignRenderer.RenderError.notAPage("cards.html")) {
            try await fixture.handler.call(name: "render_design", arguments: ["page": .string("cards.html"), "theme": theme])
        }
        let none = try self.fixture(workspace: false)
        defer { try? FileManager.default.removeItem(at: none.root) }
        await #expect(throws: LampMCPToolError.animationNeedsWorkspace) {
            try await none.handler.call(name: "render_design", arguments: page.merging(["theme": theme]) { $1 })
        }
        let assets = try FileManager.default.contentsOfDirectory(atPath: fixture.workspace.appendingPathComponent("Assets").path)
        #expect(assets == ["cards.html"], "\(assets)")
    }
}
