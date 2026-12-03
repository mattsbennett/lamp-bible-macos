import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// How Studio writes a design into a deck when its drawing lands (the slide
/// design layer plan's item 10, commit 1): whole, only while the slide still
/// asks for what was drawn, the page's frames merged with the author's.
struct StudioDesignTests {
    static func frame(_ name: String, x: Double = 0.1, ink: String? = nil, size: Double? = nil) -> LampPresentationFrame {
        var frame = LampPresentationFrame()
        frame.name = name
        frame.x = x
        frame.y = 0.1
        frame.width = 0.3
        frame.height = 0.2
        frame.ink = ink
        frame.size = size
        return frame
    }

    @Test func thePagesGeometryWinsAndTheAuthorsOwnEditsStay() {
        // Drawn before at x 0.1, ink nil; the author has since set ink and
        // moved it; the page now draws it at x 0.2 with size 40.
        let before = [Self.frame("t"), Self.frame("gone"), Self.frame("same", ink: "accent")]
        let current = [Self.frame("t", x: 0.5, ink: "accent"), Self.frame("gone"), Self.frame("same", ink: "accent"),
                       Self.frame("mine", x: 0.7)]
        let page = [Self.frame("t", x: 0.2, size: 40), Self.frame("same", x: 0.3, ink: "foreground"), Self.frame("new")]
        let merged = LampStudioDesign.mergedFrames(page: page, drawnBefore: before, current: current)
        #expect(merged.map(\.name) == ["t", "same", "new", "mine"])
        // Geometry the page's; the author's ink kept; the page's size taken.
        #expect(merged[0].x == 0.2 && merged[0].ink == "accent" && merged[0].size == 40)
        // Unchanged by the author since: the page's own ink.
        #expect(merged[1].ink == "foreground" && merged[1].x == 0.3)
        // A frame the page drew before and no longer does is gone; one the
        // author added stays, after the page's.
        #expect(!merged.contains { $0.name == "gone" })
        #expect(merged[3].x == 0.7)
    }

    /// A frame's sizeWith (core record 0142) is the page's unless the
    /// author changed it, compared by its bytes as core matches it: a
    /// Kelvin sign is not a K (Codex, on the record's Mac half).
    @Test func anAuthorsSizeWithStaysByItsBytes() {
        func frame(_ sizeWith: String?) -> LampPresentationFrame {
            var frame = Self.frame("t")
            frame.sizeWith = sizeWith
            return frame
        }
        let kept = LampStudioDesign.mergedFrames(page: [frame("K")], drawnBefore: [frame("K")], current: [frame("\u{212A}")])
        #expect(kept.first?.sizeWith.map { Array($0.utf8) } == Array("\u{212A}".utf8))
        let page = LampStudioDesign.mergedFrames(page: [frame("cells")], drawnBefore: [frame("K")], current: [frame("K")])
        #expect(page.first?.sizeWith == "cells")
        let cleared = LampStudioDesign.mergedFrames(page: [frame("cells")], drawnBefore: [frame("cells")], current: [frame(nil)])
        #expect(cleared.first?.sizeWith == nil)
    }

    @Test func aFirstDrawingTakesThePagesFramesAsTheyAre() {
        let page = [Self.frame("t", x: 0.2, size: 40)]
        let merged = LampStudioDesign.mergedFrames(page: page, drawnBefore: [], current: [Self.frame("t", ink: "accent")])
        #expect(merged == page)
    }

    static func deck() -> LampPresentationDeck {
        LampPresentationDeck(title: "D", slides: [
            .init(id: "s", layout: .title, blocks: [.init(kind: .title, text: "Heading")]),
        ])
    }

    static func drawing(for deck: LampPresentationDeck, frames: [LampPresentationFrame], still: String = "Assets/cards-1.jpg") -> LampStudioDrawing {
        let (theme, size) = LampDesignTool.theme(of: deck.slides[0], in: deck)
        return LampStudioDrawing(
            slideID: "s", page: "lamp/kit/templates/cards.html", settings: ["columns": .number(3)],
            theme: theme, size: size, still: still, with: "w", frames: frames
        )
    }

    @Test func aDrawingIsWrittenOnlyWhileTheSlideAsksForIt() throws {
        let deck = Self.deck()
        let drawing = Self.drawing(for: deck, frames: [Self.frame("t")])
        let page = drawing.page, settings = drawing.settings
        let written = try #require(LampStudioDesign.applying(drawing, to: deck, asking: page, settings: settings, altText: "A"))
        #expect(written.slides[0].design?.still == "Assets/cards-1.jpg")
        #expect(written.slides[0].design?.drawn?.with == "w")
        #expect(written.slides[0].composition?.frames.map(\.name) == ["t"])
        // Asked for something else since: other settings, another page.
        #expect(LampStudioDesign.applying(drawing, to: deck, asking: page, settings: ["columns": .number(4)], altText: "A") == nil)
        #expect(LampStudioDesign.applying(drawing, to: deck, asking: "lamp/kit/templates/table.html", settings: settings, altText: "A") == nil)
        // The look changed since: another theme, another shape.
        var themed = deck
        themed.theme = .vespers
        #expect(LampStudioDesign.applying(drawing, to: themed, asking: page, settings: settings, altText: "A") == nil)
        var standard = deck
        standard.aspectRatio = standard.aspectRatio == .widescreen ? .standard : .widescreen
        #expect(LampStudioDesign.applying(drawing, to: standard, asking: page, settings: settings, altText: "A") == nil)
        // Asked for the same text, its bytes other: `é` decomposed, which a
        // page may draw apart from `é` composed (Codex, on commit 1).
        var composed = drawing
        composed.settings = ["title": .text("caf\u{E9}")]
        #expect(LampStudioDesign.applying(composed, to: deck, asking: page, settings: ["title": .text("cafe\u{301}")], altText: "A") == nil)
        #expect(LampStudioDesign.applying(composed, to: deck, asking: page, settings: ["title": .text("caf\u{E9}")], altText: "A") != nil)
        // The slide gone.
        var emptied = deck
        emptied.slides[0].id = "other"
        #expect(LampStudioDesign.applying(drawing, to: emptied, asking: page, settings: settings, altText: "A") == nil)
    }

    @Test func aFramelessDrawingGainsTheOldPhonesBlockAndAFramedOneLosesIt() throws {
        let deck = Self.deck()
        let frameless = Self.drawing(for: deck, frames: [], still: "Assets/cards-1.jpg")
        let first = try #require(LampStudioDesign.applying(
            frameless, to: deck, asking: frameless.page, settings: frameless.settings, altText: "Cards"
        ))
        let fallback = first.slides[0].blocks.filter { $0.isBackground && $0.assetPath == "Assets/cards-1.jpg" }
        #expect(fallback.count == 1 && fallback[0].altText == "Cards")
        #expect(first.slides[0].composition == nil)
        let framed = Self.drawing(for: first, frames: [Self.frame("t")], still: "Assets/cards-2.jpg")
        let second = try #require(LampStudioDesign.applying(
            framed, to: first, asking: framed.page, settings: framed.settings, altText: "Cards"
        ))
        #expect(!second.slides[0].blocks.contains { $0.isBackground })
        #expect(second.slides[0].design?.still == "Assets/cards-2.jpg")
    }
}
