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
            writes: writes
        )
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
    /// the last are drawn, the middle never.
    @Test func aDragDrawsItsFirstAndItsLast() async throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-designer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assets) }
        let landed = Landed()
        let (designer, session) = Self.designer(assets, landed)
        defer { session.close() }
        for columns in [2.0, 3, 4] { designer.ask(Self.request(columns)) }
        await designer.settled()
        #expect(designer.drawn == 2)
        #expect(landed.drawings.map(\.1) == [Self.request(2), Self.request(4)])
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
        #expect(designer.schemas[Self.page]?.isEmpty == false)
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
}
