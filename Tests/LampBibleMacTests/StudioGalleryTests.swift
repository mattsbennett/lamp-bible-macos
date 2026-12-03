import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// Studio's gallery (the slide design layer plan's item 10, commit 7; core
/// record 0139): the kit's templates drawn small in the deck's look, in
/// memory, and one inserted drawn whole as one step of undo.
@MainActor @Suite(.serialized, .timeLimit(.minutes(10)))
struct StudioGalleryTests {
    static let kit = StudioDesignerTests.three.deletingLastPathComponent().appendingPathComponent("kit")

    static func deck() -> LampPresentationDeck {
        var deck = LampPresentationDeck(
            title: "D", theme: .vespers,
            slides: [
                LampPresentationSlide(id: "a", layout: .titleAndBody, blocks: [.init(kind: .title, text: "A")]),
                LampPresentationSlide(id: "b", layout: .titleAndBody, blocks: [.init(kind: .title, text: "B")]),
            ]
        )
        deck.id = "d"
        return deck
    }

    /// A row for every template the kit lists, and none it doesn't.
    @Test func theTableHasARowForEveryTemplateTheKitLists() throws {
        let pages = try FileManager.default.contentsOfDirectory(atPath: Self.kit.appendingPathComponent("templates").path)
            .filter { $0.hasSuffix(".html") }.map { String($0.dropLast(".html".count)) }
        #expect(Set(LampStudioGallery.templates.map(\.name)) == Set(pages))
        #expect(LampStudioGallery.templates.count == 9)
        let manifest = try String(contentsOf: Self.kit.appendingPathComponent("MANIFEST.json"), encoding: .utf8)
        for template in LampStudioGallery.templates {
            #expect(manifest.contains("\"templates/\(template.name).html\""), "\(template.name)")
            #expect(LampDesignRenderer.isKitPage(template.page))
        }
    }

    /// A drawn template makes one slide, after the one chosen: a block in
    /// each frame, of the first kind it takes, holding placeholder words and
    /// naming the frame; the template's plain layout; the design written
    /// whole, its frames the page's. One step: one undo takes it back.
    @Test func aDrawnTemplateIsInsertedWhole() throws {
        let frames = [
            LampPresentationFrame(name: "head", x: 0.06, y: 0.04, width: 0.88, height: 0.155),
            LampPresentationFrame(name: "h0", x: 0.06, y: 0.256, width: 0.28, height: 0.075),
            LampPresentationFrame(name: "c0", x: 0.06, y: 0.375, width: 0.28, height: 0.525),
        ]
        let drawn = LampStudioTemplateDrawing(
            drawing: LampStudioDrawing(
                slideID: "", page: "lamp/kit/templates/cards.html", settings: [:], theme: .vespers, size: .widescreen,
                still: "Assets/cards-0123456789abcdef.jpg", with: "w", frames: frames
            ),
            takes: ["head": ["title"], "h0": ["subtitle"], "c0": ["scripture", "citation", "body"]]
        )
        let cards = try #require(LampStudioGallery.templates.first { $0.name == "cards" })
        let before = Self.deck()
        let (deck, slideID) = try #require(LampStudioGallery.inserting(cards, drawn: drawn, into: before, after: "a"))
        #expect(deck.slides.map(\.id) == ["a", slideID, "b"])
        let slide = deck.slides[1]
        #expect(slide.layout == .titleAndBody)
        #expect(slide.blocks.map(\.kind) == [.title, .subtitle, .body])
        #expect(slide.blocks.map(\.text) == ["Title", "Subtitle", "Words"])
        #expect(slide.blocks.map(\.frame) == ["head", "h0", "c0"])
        #expect(slide.design?.page == cards.page && slide.design?.still == drawn.drawing.still)
        #expect(slide.design?.drawn?.with == "w" && slide.composition?.frames.compactMap(\.name) == ["head", "h0", "c0"])
        #expect(LampStudioGallery.inserting(cards, drawn: drawn, into: before, after: nil)?.deck.slides.last?.design != nil)

        let history = LampDeckEditHistory()
        history.noteInteraction(.choice)
        history.record(before)
        #expect(history.undo(from: deck) == before && !history.canUndo)

        // Drawn in a look the deck no longer has: not inserted.
        var rethemed = before
        rethemed.theme.backgroundColor = "#202A44"
        #expect(LampStudioGallery.inserting(cards, drawn: drawn, into: rethemed, after: "a") == nil)
    }

    /// A tile is drawn in memory and writes nothing; a template drawn for
    /// inserting writes its still, held until let go, and says what each
    /// frame takes.
    @Test func tilesWriteNothingAndATemplateIsDrawnWhole() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-gallery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = StudioDesignerTests.designer(assets, StudioDesignerTests.Landed())
        defer { session.close() }
        let deck = Self.deck()
        let look = LampStudioLook(of: LampPresentationSlide(layout: .blank), in: deck)
        let tile = try #require(await designer.tile("lamp/kit/templates/quote.html", in: look))
        #expect(tile.width == 640 && tile.height == 360)
        #expect(!FileManager.default.fileExists(atPath: assets.path))

        let hold = LampPresentationAssetHolds.hold()
        let drawn = try await designer.drawTemplate("lamp/kit/templates/cards.html", in: deck, holding: hold)
        let name = String(drawn.drawing.still.dropFirst("Assets/".count))
        #expect(FileManager.default.fileExists(atPath: assets.appendingPathComponent(name).path))
        #expect(LampPresentationAssetHolds.held().contains(name))
        hold.release()
        #expect(drawn.takes["head"] == ["title"] && drawn.drawing.size == .widescreen)
        let cards = try #require(LampStudioGallery.templates.first { $0.name == "cards" })
        #expect(LampStudioGallery.inserting(cards, drawn: drawn, into: deck, after: "b") != nil)
    }

    /// A template overtaken as it draws, by an undo, a redo, another deck
    /// or the window closing, writes no still (Codex, round 9 on item 10's
    /// seventh commit).
    @Test func aTemplateOvertakenAsItDrawsWritesNoStill() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-gallery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = StudioDesignerTests.designer(assets, StudioDesignerTests.Landed())
        defer { session.close() }
        // Another slide's controls hold the session, so the template waits
        // its turn: started, and not yet drawn.
        designer.ask(StudioDesignerTests.request(3, writes: false))
        let hold = LampPresentationAssetHolds.hold()
        defer { hold.release() }
        let drawing = Task { try await designer.drawTemplate("lamp/kit/templates/cards.html", in: Self.deck(), holding: hold) }
        while session.waitingCount < 1 { await Task.yield() }
        designer.forgetAll()
        await #expect(throws: CancellationError.self) { try await drawing.value }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: assets.path)) ?? []).isEmpty)
    }
}
