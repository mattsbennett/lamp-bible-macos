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
}
