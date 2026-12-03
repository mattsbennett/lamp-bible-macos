import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// Studio's drawings (the slide design layer plan's item 10, commit 5): a
/// kit page drawn latest-wins, its still written into the library and the
/// drawing handed back to be written into the deck; a drawing asked only
/// for the page's controls writes nothing.
@MainActor @Suite(.serialized, .timeLimit(.minutes(10)))
struct StudioDesignerTests {
    static let three = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AnimationRuntime/three")
    static let page = "lamp/kit/templates/cards.html"

    final class Landed { var drawings: [(LampStudioDrawing, LampStudioDesigner.Request)] = [] }

    static func designer(_ assets: URL, _ landed: Landed) -> (LampStudioDesigner, LampDesignRenderer) {
        let session = LampDesignRenderer(three: three, options: .waitingOut)
        let designer = LampStudioDesigner(assets: assets, session: { session })
        designer.landed = { landed.drawings.append(($0, $1)) }
        return (designer, session)
    }

    static func request(_ columns: Double, writes: Bool = true) -> LampStudioDesigner.Request {
        .init(
            deckID: "d", slideID: "s", page: page, settings: ["columns": .number(columns)], theme: .vespers, size: .widescreen,
            design: nil, writes: writes
        )
    }

    /// Deck "d" of one slide, "s", holding `design`.
    static func deck(_ design: LampPresentationSlideDesign? = nil, title: String = "D") -> LampPresentationDeck {
        var slide = LampPresentationSlide(id: "s", layout: .titleAndBody, blocks: [.init(kind: .title, text: "T")])
        slide.design = design
        var deck = LampPresentationDeck(title: title, theme: .vespers, slides: [slide])
        deck.id = "d"
        return deck
    }

    @Test func aDrawingIsWrittenIntoTheLibraryAndHandedBack() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        designer.ask(Self.request(2))
        await designer.settled()
        #expect(designer.failures.isEmpty, "\(designer.failures)")
        let (drawing, request) = try #require(landed.drawings.first)
        #expect(request == Self.request(2) && drawing.settings == ["columns": .number(2)])
        #expect(drawing.still.hasPrefix("Assets/cards-") && !drawing.frames.isEmpty)
        #expect(FileManager.default.fileExists(atPath: assets.appendingPathComponent(String(drawing.still.dropFirst(7))).path))
        #expect(designer.schemas[Self.page]?.contains { $0.name == "columns" } == true)
        #expect(designer.timings.count == 1)
    }

    /// Three steps of a drag asked while the first draws: the first and
    /// the last are drawn, the middle never; and only the last writes a
    /// still and is handed back, the first superseded as it drew (Codex,
    /// round 3 on item 10's fifth commit).
    @Test func aDragDrawsItsFirstAndItsLast() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        for columns in [2.0, 3, 4] { designer.ask(Self.request(columns)) }
        await designer.settled()
        #expect(designer.drawn == 2)
        #expect(landed.drawings.map(\.1) == [Self.request(4)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: assets.path).count == 1)
        #expect(!designer.isDrawing("s"))
    }

    /// Asked only for the controls: learnt, and nothing written or handed
    /// back.
    @Test func aDrawingForTheControlsWritesNothing() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        designer.ask(Self.request(3, writes: false))
        await designer.settled()
        // A fresh session's first drawing, and its controls all there.
        #expect(designer.schemas[Self.page]?.map(\.name) == ["columns", "rule", "ground", "glow", "grain"])
        #expect(landed.drawings.isEmpty && designer.timings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: assets.path))
    }

    /// A drawing lands only in the deck it was asked in, and nowhere once
    /// what was asked is forgotten, as an undo forgets it; and the slide's
    /// drawing is seen the moment it is asked (Codex, on item 10's fifth
    /// commit).
    @Test func aDrawingLandsOnlyWhereItWasAsked() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        var seen = false
        withObservationTracking { _ = designer.isDrawing("s") } onChange: { seen = true }
        designer.ask(Self.request(2))
        #expect(seen && designer.isDrawing("s"))
        await designer.settled()
        #expect(!designer.isDrawing("s"))
        let (drawing, request) = try #require(landed.drawings.first)
        let slide = LampPresentationSlide(id: "s", layout: .titleAndBody, blocks: [.init(kind: .title, text: "T")])
        var deck = LampPresentationDeck(title: "D", theme: .vespers, slides: [slide])
        deck.id = "d"
        var other = deck
        other.id = "e"
        #expect(designer.applying(drawing, for: request, to: deck, altText: "A") != nil)
        #expect(designer.applying(drawing, for: request, to: other, altText: "A") == nil)
        designer.forgetAll()
        #expect(designer.applying(drawing, for: request, to: deck, altText: "A") == nil)
    }

    /// A deck reloaded or brought in with the same slide holding another
    /// design: the drawing asked over the design before lands nowhere, and
    /// once one is written, the next lands only over it (Codex, on item 10's
    /// fifth commit).
    @Test func aDrawingLandsOnlyOverTheDesignItWasAskedOver() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        designer.ask(Self.request(2))
        await designer.settled()
        let (drawing, request) = try #require(landed.drawings.first)
        let reloaded = Self.deck(LampPresentationSlideDesign(
            page: Self.page, settings: ["columns": .number(4)], still: "Assets/cards-0123456789abcdef.jpg"
        ))
        #expect(designer.applying(drawing, for: request, to: reloaded, altText: "A") == nil)
        let written = try #require(designer.applying(drawing, for: request, to: Self.deck(), altText: "A"))
        #expect(written.slides.first?.design?.still == drawing.still)
        #expect(designer.applying(drawing, for: request, to: Self.deck(), altText: "A") == nil)
        #expect(designer.applying(drawing, for: request, to: written, altText: "A") != nil)
    }

    /// An undo taken while a drawing is in flight, and a redo while
    /// another is: neither drawing is handed back or lands in either deck,
    /// though each deck holds the design its drawing was asked over, and
    /// neither writes a still (Codex, on item 10's fifth commit).
    @Test func aDrawingInFlightAcrossAnUndoLandsNowhere() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        let history = LampDeckEditHistory()
        history.record(Self.deck(title: "Before"))
        let current = Self.deck(title: "After")
        designer.ask(Self.request(2))
        #expect(designer.isDrawing("s") && landed.drawings.isEmpty)
        let undone = try #require(history.undo(from: current, forgetting: designer))
        await designer.settled()
        designer.ask(Self.request(3))
        let redone = try #require(history.redo(from: undone, forgetting: designer))
        await designer.settled()
        // Each forgotten before its drawing started: neither drawn.
        #expect(designer.drawn == 0)
        #expect(landed.drawings.isEmpty && designer.failures.isEmpty)
        for (drawing, request) in landed.drawings {
            for deck in [undone, redone] { #expect(designer.applying(drawing, for: request, to: deck, altText: "A") == nil) }
        }
        #expect(!FileManager.default.fileExists(atPath: assets.path))
    }

    /// The settings a slide's controls show while its drawing is on the
    /// way: those asked, while the slide holds the design they were asked
    /// over; none once a reload brings another, so the next edit starts
    /// from the slide's own (Codex, round 3 on item 10's fifth commit).
    @Test func pendingSettingsHoldOnlyOverTheDesignTheyWereAskedOver() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        let held = LampPresentationSlideDesign(page: Self.page, settings: ["columns": .number(3)], still: "Assets/cards-a.jpg")
        let reloaded = LampPresentationSlideDesign(page: Self.page, settings: ["columns": .number(4)], still: "Assets/cards-b.jpg")
        var asked = Self.request(2)
        asked.design = held
        designer.ask(asked)
        let slide = try #require(Self.deck(held).slides.first)
        #expect(designer.pendingSettings(for: slide) == ["columns": .number(2)])
        #expect(designer.pendingSettings(for: try #require(Self.deck(reloaded).slides.first)) == nil)
        await designer.settled()
        #expect(designer.pendingSettings(for: slide) == nil)
    }

    /// A drawing already started when what was asked is forgotten, as an
    /// undo forgets it, and the same settings asked again: it is drawn, but
    /// writes no still and isn't handed back; only the drawing asked since
    /// is (Codex, rounds 4 and 6 on item 10's fifth commit).
    @Test func aForgottenDrawingStaysForgottenThoughItsSettingsAreAskedAgain() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        // Another slide's controls hold the session, so slide s's drawing,
        // once started, waits its turn: started, and not yet drawn.
        var other = Self.request(3, writes: false)
        other.slideID = "t"
        designer.ask(other)
        designer.ask(Self.request(2))
        while session.waitingCount < 1 { await Task.yield() }
        designer.forgetAll()
        designer.ask(Self.request(2))
        await designer.settled()
        #expect(designer.drawn == 3)
        #expect(landed.drawings.map(\.1.epoch) == [1])
        let (drawing, request) = try #require(landed.drawings.first)
        #expect(designer.applying(drawing, for: request, to: Self.deck(), altText: "A") != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: assets.path).count == 1)
    }

    /// A prune between a still's writing and Studio taking it keeps the
    /// still, which its hold covers from before it was written; once Studio
    /// has let it go and no deck names it, the next prune takes it (core
    /// record 0137).
    @Test func aStillBeingTakenIsKeptFromAPruneUntilItIsLetGo() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        let assets = LampPresentationDeckStore(rootURL: library).assetsDirectoryURL
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        var keptThrough = false
        designer.landed = { drawing, request in
            let file = assets.appendingPathComponent(String(drawing.still.dropFirst("Assets/".count)))
            try? LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
            keptThrough = FileManager.default.fileExists(atPath: file.path)
            landed.drawings.append((drawing, request))
        }
        designer.ask(Self.request(2))
        await designer.settled()
        let (drawing, _) = try #require(landed.drawings.first)
        let file = assets.appendingPathComponent(String(drawing.still.dropFirst("Assets/".count)))
        #expect(keptThrough)
        #expect(LampPresentationAssetHolds.held().contains(file.lastPathComponent) == false)
        try LampPresentationDeckSync.pruneUnreferencedAssets(in: library)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// A design whose still another Mac's prune took is said to be missing,
    /// and drawn again as the deck holds it, its still written back (core
    /// record 0137; the slide design layer plan's item 10).
    @Test func aDesignWhoseStillIsGoneIsDrawnAgain() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        designer.ask(Self.request(2))
        await designer.settled()
        let (drawing, request) = try #require(landed.drawings.first)
        let deck = try #require(designer.applying(drawing, for: request, to: Self.deck(), altText: "A"))
        let slide = try #require(deck.slides.first)
        let file = assets.appendingPathComponent(String(drawing.still.dropFirst("Assets/".count)))
        #expect(!designer.stillIsMissing(slide))
        try FileManager.default.removeItem(at: file)
        #expect(designer.stillIsMissing(slide))

        designer.drawAgain(slide, in: deck)
        await designer.settled()
        let (again, asked) = try #require(landed.drawings.last)
        #expect(landed.drawings.count == 2 && again.settings == ["columns": .number(2)])
        let redrawn = try #require(designer.applying(again, for: asked, to: deck, altText: "A"))
        #expect(redrawn.slides.first?.design?.still == slide.design?.still)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!designer.stillIsMissing(slide))
    }

    /// Warmed, the session draws nothing and writes nothing, and its first
    /// drawing then draws as any other (record 0130).
    @Test func warmingDrawsNothing() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        await designer.warm()
        #expect(designer.drawn == 0 && designer.schemas.isEmpty && landed.drawings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: assets.path))
        designer.ask(Self.request(3))
        await designer.settled()
        #expect(designer.failures.isEmpty && landed.drawings.count == 1)
    }

    /// A drawing's failure is said of what was asked: forgotten with it, as
    /// on moving to another deck whose slides may share its IDs (Codex,
    /// round 7 on item 10's fifth commit).
    @Test func aFailureIsForgottenWithWhatWasAsked() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        var missing = Self.request(2)
        missing.page = "lamp/kit/templates/none.html"
        designer.ask(missing)
        await designer.settled()
        #expect(designer.failures["s"] != nil)
        designer.forgetAll()
        #expect(designer.failures.isEmpty)
    }

    /// A read of a page's controls asked while the slide's drawing of that
    /// page is on its way, as the inspector asks on opening it, doesn't take
    /// the waiting drawing's place; one of another page, as after a reload
    /// changed the slide's page, is asked (Codex, on item 10's sixth commit).
    @Test func aReadOfTheControlsDoesntDisplaceADrawing() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        designer.ask(Self.request(2))
        designer.ask(Self.request(3))
        designer.ask(Self.request(3, writes: false))
        await designer.settled()
        #expect(landed.drawings.map(\.1) == [Self.request(3)])
        designer.ask(Self.request(2))
        var other = Self.request(2, writes: false)
        other.page = "lamp/kit/templates/quote.html"
        designer.ask(other)
        await designer.settled()
        #expect(designer.schemas["lamp/kit/templates/quote.html"] != nil)
    }

    // MARK: - Redraw Designs (core record 0138)

    /// Deck "d": slides s and u holding the cards design, drawn some time
    /// ago (`with` no drawing gives), and t holding none.
    static func themedDeck() -> LampPresentationDeck {
        func slide(_ id: String, designed: Bool) -> LampPresentationSlide {
            var slide = LampPresentationSlide(id: id, layout: .titleAndBody, blocks: [.init(kind: .title, text: id)])
            if designed {
                slide.design = LampPresentationSlideDesign(
                    page: page, settings: ["columns": .number(3)], still: "Assets/cards-\(id).jpg", drawn: .init(with: "old")
                )
            }
            return slide
        }
        var deck = LampPresentationDeck(
            title: "D", theme: .vespers, slides: [slide("s", designed: true), slide("t", designed: false), slide("u", designed: true)]
        )
        deck.id = "d"
        return deck
    }

    final class Batches { var landed: [LampStudioBatch] = [] }

    /// A theme, ground or shape edit asks for nothing: it names the kit
    /// designs it left in the old look, for Studio to say so, and the
    /// designer draws nothing.
    @Test func aThemeEditQueuesNothing() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = Self.designer(assets, Landed())
        defer { session.close() }
        let before = Self.themedDeck()
        var themed = before
        themed.theme.accentColor = "#22AA88"
        #expect(LampStudioDesign.designsInOldLook(from: before, to: themed) == ["s", "u"])
        var shaped = before
        shaped.aspectRatio = .standard
        #expect(LampStudioDesign.designsInOldLook(from: before, to: shaped) == ["s", "u"])
        var grounded = before
        grounded.slides[2].backgroundColor = "#000000"
        #expect(LampStudioDesign.designsInOldLook(from: before, to: grounded) == ["u"])
        var retitled = before
        retitled.slides[0].blocks[0].text = "S"
        #expect(LampStudioDesign.designsInOldLook(from: before, to: retitled).isEmpty)
        await designer.settled()
        #expect(designer.drawn == 0 && designer.batch == nil && !designer.isDrawing("s") && !designer.isDrawing("u"))
    }

    /// Redraw Designs draws every kit design and is written as one step:
    /// one undo puts every old still back. Asked again with nothing
    /// changed, it writes no still and makes no step.
    @Test func redrawDesignsIsOneStepAndNoneWhereNothingChanged() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = Self.designer(assets, Landed())
        defer { session.close() }
        let batches = Batches()
        designer.batchLanded = { batches.landed.append($0) }
        var themed = Self.themedDeck()
        themed.theme.backgroundColor = "#202A44"

        designer.redrawAll(themed)
        #expect(designer.batch == .init(drawn: 0, total: 2))
        await designer.settled()
        #expect(designer.batch == nil && designer.failures.isEmpty)
        let drawings = try #require(batches.landed.first)
        #expect(drawings.deckID == "d" && Set(drawings.looks.keys) == ["s", "u"])
        #expect(drawings.drawings.map(\.drawing.slideID) == ["s", "u"])
        #expect(drawings.drawings.map(\.over) == [themed.slides[0].design, themed.slides[2].design])
        let redrawn = try #require(LampStudioDesign.applyingBatch(drawings, to: themed, skipping: { _ in false }, altText: { _ in "A" }))
        #expect(redrawn.slides[0].design?.still != themed.slides[0].design?.still)
        #expect(redrawn.slides[2].design?.still != themed.slides[2].design?.still)
        #expect(redrawn.slides[1] == themed.slides[1])

        // One step: one undo restores every still.
        let history = LampDeckEditHistory()
        history.noteInteraction(.choice)
        history.record(themed)
        #expect(history.undo(from: redrawn) == themed)
        #expect(!history.canUndo)

        // A slide skipped, as one whose setting is on its way, keeps its own.
        let skipping = try #require(LampStudioDesign.applyingBatch(drawings, to: themed, skipping: { $0 == "s" }, altText: { _ in "A" }))
        #expect(skipping.slides[0] == themed.slides[0] && skipping.slides[2] != themed.slides[2])

        // A slide whose design a reload replaced keeps the one it holds; a
        // look changed since, as by a theme edit landing with the batch,
        // drops the whole batch.
        var reloaded = themed
        reloaded.slides[0].design?.still = "Assets/cards-reloaded.jpg"
        let overReload = try #require(LampStudioDesign.applyingBatch(drawings, to: reloaded, skipping: { _ in false }, altText: { _ in "A" }))
        #expect(overReload.slides[0] == reloaded.slides[0] && overReload.slides[2] != reloaded.slides[2])
        var rethemed = themed
        rethemed.slides[2].backgroundColor = "#000000"
        #expect(LampStudioDesign.applyingBatch(drawings, to: rethemed, skipping: { _ in false }, altText: { _ in "A" }) == nil)

        // Never another deck's, though it shares the slides' IDs; and a
        // design drawn unchanged, its look since changed, drops it all.
        var copy = themed
        copy.id = "e"
        #expect(LampStudioDesign.applyingBatch(drawings, to: copy, skipping: { _ in false }, altText: { _ in "A" }) == nil)
        var onlyU = drawings
        onlyU.drawings.removeFirst()
        var sGrounded = themed
        sGrounded.slides[0].backgroundColor = "#000000"
        #expect(LampStudioDesign.applyingBatch(onlyU, to: themed, skipping: { _ in false }, altText: { _ in "A" }) != nil)
        #expect(LampStudioDesign.applyingBatch(onlyU, to: sGrounded, skipping: { _ in false }, altText: { _ in "A" }) == nil)

        // Nothing changed since: nothing drawn differently, no step.
        designer.redrawAll(redrawn)
        await designer.settled()
        #expect(batches.landed.count == 2 && batches.landed[1].drawings.isEmpty)
        #expect(batches.landed[1].confirmed == [
            "s": .init(still: redrawn.slides[0].design?.still ?? "", with: redrawn.slides[0].design?.drawn?.with),
            "u": .init(still: redrawn.slides[2].design?.still ?? "", with: redrawn.slides[2].design?.drawn?.with),
        ])
        #expect(LampStudioDesign.applyingBatch(batches.landed[1], to: redrawn, skipping: { _ in false }, altText: { _ in "A" }) == nil)
    }

    /// A read of a page's controls is no write: Redraw Designs passes over
    /// only a slide whose setting's drawing is on its way (Codex, on item
    /// 10's sixth commit).
    @Test func aReadOfTheControlsIsNoWrite() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = Self.designer(assets, Landed())
        defer { session.close() }
        designer.ask(Self.request(3, writes: false))
        #expect(designer.isDrawing("s") && !designer.isWriting("s"))
        await designer.settled()
        designer.ask(Self.request(2))
        #expect(designer.isWriting("s"))
        await designer.settled()
        #expect(!designer.isWriting("s"))
        // Asked in a look the slide no longer has, it can't land: no write
        // a batch should give way to.
        designer.ask(Self.request(5))
        var deck = Self.deck()
        #expect(designer.isWriting("s", in: deck))
        deck.theme.backgroundColor = "#202A44"
        #expect(!designer.isWriting("s", in: deck))
        await designer.settled()
        // Forgotten, as by an undo, it is no write, though still on its way.
        designer.ask(Self.request(4))
        designer.forgetAll()
        #expect(designer.isDrawing("s") && !designer.isWriting("s"))
        await designer.settled()
    }

    /// A setting edited on one slide while Redraw Designs draws wins for
    /// that slide: the batch's drawing of it, made with the settings before,
    /// is dropped by the same check, and the other slides are redrawn.
    @Test func aSettingEditMidBatchWinsForItsSlide() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        var deck = Self.themedDeck()
        deck.theme.backgroundColor = "#202A44"
        designer.landed = { drawing, request in
            if let edited = designer.applying(drawing, for: request, to: deck, altText: "A") { deck = edited }
        }
        designer.batchLanded = { batch in
            if let edited = LampStudioDesign.applyingBatch(
                batch, to: deck, skipping: { designer.isWriting($0) }, altText: { _ in "A" }
            ) { deck = edited }
        }
        let before = deck
        designer.redrawAll(deck)
        let (theme, size) = LampDesignTool.theme(of: deck.slides[0], in: deck)
        designer.ask(.init(
            deckID: "d", slideID: "s", page: Self.page, settings: ["columns": .number(2)], theme: theme, size: size,
            design: deck.slides[0].design
        ))
        await designer.settled()
        #expect(deck.slides[0].design?.settings == ["columns": .number(2)])
        #expect(deck.slides[2].design?.still != before.slides[2].design?.still)
    }

    /// A theme or shape edit while Redraw Designs draws cancels it, as
    /// Studio cancels it on such an edit: nothing it drew is handed over.
    @Test func aThemeEditMidBatchCancelsIt() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = Self.designer(assets, Landed())
        defer { session.close() }
        let batches = Batches()
        designer.batchLanded = { batches.landed.append($0) }
        let deck = Self.themedDeck()
        var themed = deck
        themed.theme.backgroundColor = "#202A44"
        // Before it starts, and midway, its first design drawn.
        designer.redrawAll(deck)
        if !LampStudioDesign.designsInOldLook(from: deck, to: themed).isEmpty { designer.cancelBatch() }
        #expect(designer.batch == nil)
        await designer.settled()
        designer.redrawAll(deck)
        let first = designer.drawn
        while (designer.batch?.drawn ?? .max) < 1 { await Task.yield() }
        #expect(designer.batch != nil && designer.drawn == first + 1, "cancelled midway, one design drawn")
        if !LampStudioDesign.designsInOldLook(from: deck, to: themed).isEmpty { designer.cancelBatch() }
        await designer.settled()
        #expect(batches.landed.isEmpty && designer.batch == nil)
        // Its stills are written only once all are drawn: none here.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: assets.path)) ?? []).isEmpty)
    }

    /// Which designs are drawn in an old look is the deck's alone, read
    /// from the look each still was seen drawn in: after a theme edit, a
    /// redraw of one slide, a copy of a slide, an undo and a redo alike
    /// (Codex, round 2 on item 10's sixth commit).
    @Test func theOldLookIsReadFromTheDeck() {
        var looks = LampStudioLooks()
        let opened = Self.themedDeck()
        looks.noteUnseen(in: opened)
        #expect(looks.oldLook(in: opened).isEmpty)

        var themed = opened
        themed.theme.accentColor = "#22AA88"
        looks.noteUnseen(in: themed)
        #expect(looks.oldLook(in: themed) == ["s", "u"])

        // s drawn again in the new look.
        var redrawn = themed
        redrawn.slides[0].design?.still = "Assets/cards-new.jpg"
        redrawn.slides[0].design?.drawn = .init(with: "new")
        looks.note("Assets/cards-new.jpg", with: "new", drawnIn: LampStudioLook(of: redrawn.slides[0], in: redrawn))
        looks.noteUnseen(in: redrawn)
        #expect(looks.oldLook(in: redrawn) == ["u"])

        // u copied: the copy holds u's old still.
        var copied = redrawn
        var copy = redrawn.slides[2]
        copy.id = "u2"
        copied.slides.append(copy)
        looks.noteUnseen(in: copied)
        #expect(looks.oldLook(in: copied) == ["u", "u2"])

        // A copy whose drawing paints the same bytes under another
        // fingerprint keeps its own look.
        var twin = copied
        var s2 = twin.slides[0]
        s2.id = "s2"
        s2.design?.drawn = .init(with: "twin")
        s2.theme = LampPresentationSlideTheme(headingTypeface: "Georgia")
        twin.slides.append(s2)
        looks.note("Assets/cards-new.jpg", with: "twin", drawnIn: LampStudioLook(of: s2, in: twin))
        #expect(looks.oldLook(in: twin) == ["u", "u2"])

        // Undone to the deck before the theme, and redone.
        looks.noteUnseen(in: opened)
        #expect(looks.oldLook(in: opened).isEmpty)
        #expect(looks.oldLook(in: themed) == ["s", "u"])
    }

    /// Two looks that draw alike are one, though their themes differ in
    /// what no page reads, as a slide's type tokens (Codex, round 4 on item
    /// 10's sixth commit).
    @Test func aLookIsWhatThePageDraws() {
        let deck = Self.themedDeck()
        var typed = deck
        typed.slides[0].theme = LampPresentationSlideTheme(type: LampPresentationTypeTokens(body: LampPresentationTypeStyle(weight: "semibold")))
        #expect(LampStudioLook(of: typed.slides[0], in: typed).same(as: LampStudioLook(of: deck.slides[0], in: deck)))
        #expect(LampStudioDesign.designsInOldLook(from: deck, to: typed).isEmpty)
        // A drawing lands across such an edit, too.
        let drawing = LampStudioDrawing(
            slideID: "s", page: Self.page, settings: ["columns": .number(3)], theme: .vespers, size: .widescreen,
            still: "Assets/cards-x.jpg", with: "x", frames: []
        )
        #expect(LampStudioDesign.applying(drawing, to: typed, asking: Self.page, settings: ["columns": .number(3)], altText: "A") != nil)
        // A highlight a frame may name as its ink is part of the look.
        var inked = deck
        inked.theme.highlights = ["call out": "#22AA88"]
        var reinked = deck
        reinked.theme.highlights = ["call out": "#AA2288"]
        #expect(!LampStudioLook(of: inked.slides[0], in: inked).same(as: LampStudioLook(of: reinked.slides[0], in: reinked)))
        var accented = deck
        accented.slides[0].theme = LampPresentationSlideTheme(accentColor: "#22AA88")
        #expect(LampStudioDesign.applying(drawing, to: accented, asking: Self.page, settings: ["columns": .number(3)], altText: "A") == nil)
        #expect(!LampStudioLook(of: accented.slides[0], in: accented).same(as: LampStudioLook(of: deck.slides[0], in: deck)))
    }

    /// A design Redraw Designs couldn't draw is said by the batch itself,
    /// apart from what a setting's drawing says (Codex, round 6 on item
    /// 10's sixth commit).
    @Test func aBatchSaysWhatItCouldntDraw() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let (designer, session) = Self.designer(assets, Landed())
        defer { session.close() }
        let batches = Batches()
        designer.batchLanded = { batches.landed.append($0) }
        var deck = Self.themedDeck()
        deck.slides[2].design?.page = "lamp/kit/templates/none.html"
        designer.redrawAll(deck)
        await designer.settled()
        let batch = try #require(batches.landed.first)
        #expect(batch.failed == ["u"] && batch.drawings.map(\.drawing.slideID) == ["s"])
    }

    /// What the old look reads changes with a deck's theme or shape, or a
    /// slide's design, theme or ground, and not with a typed word (Codex,
    /// round 7 on item 10's sixth commit).
    @Test func theOldLookIsReadAgainOnlyWhereItsInputsChange() {
        let deck = Self.themedDeck()
        var typed = deck
        typed.slides[1].blocks[0].text = "Typed"
        typed.slides[0].speakerNotes = "Notes"
        #expect(!LampStudioLooks.inputsChanged(from: deck, to: typed))
        var themed = deck
        themed.theme.accentColor = "#22AA88"
        var grounded = deck
        grounded.slides[2].backgroundColor = "#000000"
        var redesigned = deck
        redesigned.slides[0].design?.still = "Assets/cards-x.jpg"
        var added = deck
        added.slides.append(LampPresentationSlide(layout: .blank))
        for changed in [themed, grounded, redesigned, added] { #expect(LampStudioLooks.inputsChanged(from: deck, to: changed)) }
        #expect(LampStudioLooks.inputsChanged(from: nil, to: deck))
    }
}
