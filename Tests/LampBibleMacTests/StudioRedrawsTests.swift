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
        if let next = redraws.landed(for: "s") { drawn.append(next) }
        #expect(drawn == [1, 10])
        #expect(redraws.landed(for: "s") == nil)
        #expect(!redraws.isDrawing("s"))
    }

    @Test func aSupersededWaitingAskNeverDraws() {
        var redraws = LampStudioRedraws<String>()
        #expect(redraws.ask("a", for: "s") == "a")
        #expect(redraws.ask("b", for: "s") == nil)
        #expect(redraws.ask("c", for: "s") == nil)
        #expect(redraws.landed(for: "s") == "c")
        #expect(redraws.landed(for: "s") == nil)
    }

    @Test func slidesDrawApartAndAGoneSlideStartsNothing() {
        var redraws = LampStudioRedraws<String>()
        #expect(redraws.ask("a1", for: "a") == "a1")
        #expect(redraws.ask("b1", for: "b") == "b1")
        #expect(redraws.ask("a2", for: "a") == nil)
        redraws.forget("a")
        #expect(redraws.landed(for: "a") == nil)
        #expect(redraws.landed(for: "b") == nil)
    }

    @Test func aThemeEditAsksEveryDesignTheSelectedFirst() {
        var redraws = LampStudioRedraws<String>()
        // One already in flight: its ask waits for it.
        #expect(redraws.ask("c0", for: "c") == "c0")
        let started = redraws.askAll(
            [("a", "a1"), ("b", "b1"), ("c", "c1")], selected: "b"
        )
        #expect(started == ["b1", "a1"])
        #expect(redraws.landed(for: "c") == "c1")
    }
}
