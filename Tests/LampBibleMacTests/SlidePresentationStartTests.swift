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

    /// Play cues a presenter only once the library holds the deck as
    /// edited: after a save that failed, or a deck kept as a draft, a
    /// presenter already open stays where it was (Codex, round 4).
    @Test func playCuesOnlyOnceTheDeckIsStored() {
        #expect(SlideStudioSave.stored.letsPlayCue)
        #expect(!SlideStudioSave.failed.letsPlayCue)
        #expect(!SlideStudioSave.heldAsDraft.letsPlayCue)
        #expect(!SlideStudioSave.noDeck.letsPlayCue)
    }

    /// Each Play is a cue of its own, so pressing it again on the same
    /// slide moves an open presenter back there.
    @Test func eachPlayIsANewCue() {
        let cues = SlidePresenterCues.shared
        let deck = LampPresentationDeck(title: "Cued", slides: slides(hidden: []))
        cues.cue("b", in: deck)
        let first = cues.cues[deck.id]
        cues.cue("b", in: deck)
        #expect(cues.cues[deck.id]?.slideID == "b")
        #expect(cues.cues[deck.id]?.deck == deck)
        #expect(cues.cues[deck.id] != first)
    }

    /// The presenter presents the deck Studio stored and showed as Play was
    /// pressed, not a revision written to disk since by sync or another
    /// window, which could have lost the slide chosen (Codex, round 5).
    @Test func aCuePresentsTheDeckStudioStored() {
        let shown = LampPresentationDeck(title: "Shown", slides: slides(hidden: []))
        var since = shown
        since.slides.removeAll { $0.id == "c" }
        let cue = SlidePresenterCues.Cue(slideID: "c", deck: shown)
        let outcome = SlidePresentationStart.outcome(
            of: cue, onDisk: { since }, showing: true, from: .init(slide: 0, step: 0), isBlack: false, isClipPaused: false
        )
        #expect(outcome == .present(shown, .init(position: .init(slide: 2, step: 0))))
        // A cue naming no deck reads the library's.
        let bare = SlidePresenterCues.Cue(slideID: "d", deck: nil)
        #expect(SlidePresentationStart.outcome(
            of: bare, onDisk: { since }, showing: true, from: .init(), isBlack: false, isClipPaused: false
        ) == .present(since, .init(position: .init(slide: 2, step: 0))))
    }

    /// A presenter opened on a deck with every slide hidden shows nothing,
    /// and can be blacked out meanwhile. Play once a slide is shown again
    /// presents it from its start with the screen lit, as any cue does
    /// (Codex, round 5); with still nothing to show it says so again, and
    /// one already showing a deck stays as it was.
    @Test func playRecoveringADeckLightsTheScreen() {
        let deck = LampPresentationDeck(title: "Recovered", slides: slides(hidden: []))
        let cue = SlidePresenterCues.Cue(slideID: "a", deck: deck)
        let recovered = SlidePresentationStart.outcome(
            of: cue, onDisk: { nil }, showing: false, from: .init(), isBlack: true, isClipPaused: true
        )
        #expect(recovered == .present(deck, .init(position: .init(slide: 0, step: 0))))
        let hidden = LampPresentationDeck(title: "Hidden", slides: slides(hidden: ["a", "b", "c", "d", "e"]))
        let none = SlidePresenterCues.Cue(slideID: "a", deck: hidden)
        #expect(SlidePresentationStart.outcome(
            of: none, onDisk: { nil }, showing: false, from: .init(), isBlack: true, isClipPaused: false
        ) == .unavailable)
        #expect(SlidePresentationStart.outcome(
            of: none, onDisk: { nil }, showing: true, from: .init(), isBlack: false, isClipPaused: false
        ) == .stay)
    }
}
