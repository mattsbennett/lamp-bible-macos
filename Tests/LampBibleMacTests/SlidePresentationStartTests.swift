import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// Play presents from the slide chosen in Slide Studio, not the deck's first.
@MainActor
struct SlidePresentationStartTests {
    private func slides(hidden: Set<String>) -> [LampPresentationSlide] {
        ["a", "b", "c", "d", "e"].map { id in
            LampPresentationSlide(
                id: id, layout: .title, blocks: [.init(kind: .title, text: id)], isHidden: hidden.contains(id)
            )
        }
    }

    @Test func aShownSlideChosenIsWhereThePresentationBegins() {
        let deck = slides(hidden: [])
        #expect(SlidePresentationStart.index(of: "a", in: deck) == 0)
        #expect(SlidePresentationStart.index(of: "c", in: deck) == 2)
        #expect(SlidePresentationStart.index(of: "e", in: deck) == 4)
    }

    /// The index is among the slides shown, which is how the presenter and
    /// the remote count them.
    @Test func slidesSkippedBeforeItAreNotCounted() {
        let deck = slides(hidden: ["a", "b"])
        #expect(SlidePresentationStart.index(of: "c", in: deck) == 0)
        #expect(SlidePresentationStart.index(of: "d", in: deck) == 1)
    }

    @Test func aSkippedSlideChosenBeginsAtTheNextShown() {
        let deck = slides(hidden: ["b", "c"])
        // b and c skipped: d, the next shown, is the second slide shown.
        #expect(SlidePresentationStart.index(of: "b", in: deck) == 1)
        #expect(SlidePresentationStart.index(of: "c", in: deck) == 1)
        #expect(SlidePresentationStart.index(of: "a", in: deck) == 0)
    }

    @Test func withNoneShownAfterTheChosenItBeginsAtTheFirst() {
        let deck = slides(hidden: ["d", "e"])
        #expect(SlidePresentationStart.index(of: "d", in: deck) == 0)
        #expect(SlidePresentationStart.index(of: "e", in: deck) == 0)
        // A shown slide before them is still its own start.
        #expect(SlidePresentationStart.index(of: "c", in: deck) == 2)
    }

    @Test func noSlideOfTheDecksChosenBeginsAtTheFirst() {
        let deck = slides(hidden: ["a"])
        #expect(SlidePresentationStart.index(of: nil, in: deck) == 0)
        #expect(SlidePresentationStart.index(of: "gone", in: deck) == 0)
        #expect(SlidePresentationStart.index(of: "b", in: []) == 0)
    }

    /// The window is still asked for by its deck alone, so a presenter open
    /// on the deck is the one Play brings forward, and a request coded
    /// before this decodes as it did.
    @Test func thePresentersRequestNamesTheDeckAlone() throws {
        let coded = try JSONEncoder().encode(SlidePresentationRequest(deckID: "deck"))
        let object = try #require(try JSONSerialization.jsonObject(with: coded) as? [String: String])
        #expect(object == ["deckID": "deck"])
        let old = try JSONDecoder().decode(SlidePresentationRequest.self, from: Data(#"{"deckID":"deck"}"#.utf8))
        #expect(old == SlidePresentationRequest(deckID: "deck"))
    }

    /// Play presents the cued slide from its start, as arriving at a new
    /// slide does, whatever the presenter shows: the same slide at the same
    /// place, the same slide partway through, or another slide an edit put
    /// in its place. Nothing of the screen before carries over: no
    /// blackout, no paused clip, and the slide's view made anew (Codex,
    /// rounds 1 to 3).
    @Test func playPresentsTheCuedSlideFromItsStart() {
        let fresh = SlidePresentationStart.Cued(
            position: .init(slide: 2, step: 0), isBlack: false, isClipPaused: false, arrivesAfresh: true
        )
        let deck = slides(hidden: [])
        // The same slide, where it was, blacked out with its clip paused.
        #expect(SlidePresentationStart.cued(
            "c", in: deck, from: .init(slide: 2, step: 0), isBlack: true, isClipPaused: true
        ) == fresh)
        // The same slide, partway through its reveal.
        #expect(SlidePresentationStart.cued(
            "c", in: deck, from: .init(slide: 2, step: 3), isBlack: false, isClipPaused: true
        ) == fresh)
        // Another slide in the place of the one shown: the cue reads the
        // deck as it is now, and the position compares equal.
        var edited = deck
        edited[2] = LampPresentationSlide(id: "new", layout: .title, blocks: [.init(kind: .title, text: "new")])
        #expect(SlidePresentationStart.cued(
            "new", in: edited, from: .init(slide: 2, step: 0), isBlack: false, isClipPaused: true
        ) == fresh)
        // From another slide.
        #expect(SlidePresentationStart.cued(
            "c", in: deck, from: .init(slide: 4, step: 1), isBlack: true, isClipPaused: false
        ) == fresh)
    }

    /// Each Play is a cue of its own, so pressing it again on the same
    /// slide moves an open presenter back there.
    @Test func eachPlayIsANewCue() {
        let cues = SlidePresenterCues.shared
        cues.cue("b", for: "cue-test-deck")
        let first = cues.cues["cue-test-deck"]
        cues.cue("b", for: "cue-test-deck")
        #expect(cues.cues["cue-test-deck"]?.slideID == "b")
        #expect(cues.cues["cue-test-deck"] != first)
    }
}
