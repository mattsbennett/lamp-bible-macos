import Testing
@testable import LampBibleMacSupport

/// Studio's redraws are latest-wins, with no clock (the slide design layer
/// plan's item 10, commit 2).
struct StudioRedrawsTests {
    @Test func tenAsksInOneFlightDrawTwiceFirstAndLast() {
        var redraws = LampStudioRedraws<Int>()
        var drawn: [Int] = []
        for step in 1...10 {
            if let now = redraws.ask(step, for: "s") { drawn.append(now) }
        }
        #expect(drawn == [1])
        #expect(redraws.isDrawing("s"))
        drawn += redraws.landed(for: "s")
        #expect(drawn == [1, 10])
        #expect(redraws.landed(for: "s").isEmpty)
        #expect(!redraws.isDrawing("s"))
    }

    @Test func aSupersededWaitingAskNeverDraws() {
        var redraws = LampStudioRedraws<String>()
        #expect(redraws.ask("a", for: "s") == "a")
        #expect(redraws.ask("b", for: "s") == nil)
        #expect(redraws.ask("c", for: "s") == nil)
        #expect(redraws.landed(for: "s") == ["c"])
        #expect(redraws.landed(for: "s").isEmpty)
    }

    @Test func slidesDrawApartAndAGoneSlideStartsNothing() {
        var redraws = LampStudioRedraws<String>()
        #expect(redraws.ask("a1", for: "a") == "a1")
        #expect(redraws.ask("b1", for: "b") == "b1")
        #expect(redraws.ask("a2", for: "a") == nil)
        #expect(redraws.forget("a").isEmpty)
        #expect(redraws.landed(for: "a").isEmpty)
        #expect(redraws.landed(for: "b").isEmpty)
    }

    @Test func aThemeEditAsksEveryDesignTheSelectedFirst() {
        var redraws = LampStudioRedraws<String>()
        // One already in flight: its ask waits for it.
        #expect(redraws.ask("c0", for: "c") == "c0")
        let started = redraws.askAll(
            [("a", "a1"), ("b", "b1"), ("c", "c1")], selected: "b"
        )
        #expect(started == ["b1", "a1"])
        #expect(redraws.landed(for: "c") == ["c1"])
    }

    /// The selected slide already drawing as a theme edit asks for every
    /// design: its redraw waits for that drawing, and the rest wait with
    /// it, so its own is still the first to start (Codex, on commit 2).
    @Test func theSelectedSlideStaysFirstThoughItIsAlreadyDrawing() {
        var redraws = LampStudioRedraws<String>()
        #expect(redraws.ask("b0", for: "b") == "b0")
        #expect(redraws.askAll([("a", "a1"), ("b", "b1"), ("c", "c1")], selected: "b").isEmpty)
        #expect(redraws.landed(for: "b") == ["b1", "a1", "c1"])
        // Forgotten instead, the held batch starts without it.
        var gone = LampStudioRedraws<String>()
        _ = gone.ask("b0", for: "b")
        _ = gone.askAll([("a", "a1"), ("b", "b1")], selected: "b")
        #expect(gone.forget("b") == ["a1"])
        #expect(gone.landed(for: "b").isEmpty)
    }
}
