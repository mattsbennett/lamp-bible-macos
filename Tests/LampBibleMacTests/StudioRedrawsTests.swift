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
        drawn += [redraws.landed(for: "s")].compactMap { $0 }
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
}
