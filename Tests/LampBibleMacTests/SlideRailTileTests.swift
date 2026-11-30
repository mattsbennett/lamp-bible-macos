import SwiftUI
import Testing
@testable import LampBibleMac

/// The slide rail shows where the arrow keys move from: the chosen slide's
/// tile in the link blue, edged, while the rail has the keyboard, with no
/// ring round the whole rail (Codex, round 1 on the Studio fixes).
struct SlideRailTileTests {
    @Test func theChosenSlideShowsTheRailHasTheKeyboard() {
        #expect(SlideRailTile.edge(isSelected: true, railHasKeyboard: true) == Color.lampLink)
        #expect(SlideRailTile.fill(isSelected: true, railHasKeyboard: true) == Color.lampLink.opacity(0.16))
        // Without the keyboard, the soft tile alone.
        #expect(SlideRailTile.edge(isSelected: true, railHasKeyboard: false) == nil)
        #expect(SlideRailTile.fill(isSelected: true, railHasKeyboard: false) == Color.primary.opacity(0.1))
        // Other slides are unmarked either way.
        #expect(SlideRailTile.edge(isSelected: false, railHasKeyboard: true) == nil)
        #expect(SlideRailTile.fill(isSelected: false, railHasKeyboard: true) == .clear)
    }
}

/// A key the rail takes acts on the chosen slide only where its tile is in
/// view; scrolled out of sight, the first press brings it back and does
/// nothing else, so Delete never removes a slide no one can see (Codex,
/// round 3 on the Studio fixes).
struct SlideRailKeysTests {
    @Test func aKeyActsOnlyOnAChosenSlideInView() {
        #expect(SlideRailKeys.response(selected: "b", inView: ["a", "b", "c"]) == .act)
        #expect(SlideRailKeys.response(selected: "z", inView: ["a", "b", "c"]) == .reveal("z"))
        #expect(SlideRailKeys.response(selected: "b", inView: []) == .reveal("b"))
        // Nothing chosen: an arrow chooses the first slide.
        #expect(SlideRailKeys.response(selected: nil, inView: ["a"]) == .act)
    }

    /// Tabbing into the rail brings the chosen slide into view where it is
    /// scrolled out of sight; one in view stays put (Codex, round 5).
    @Test func takingTheKeyboardRevealsAChosenSlideOutOfView() {
        #expect(SlideRailKeys.revealOnFocus(selected: "z", inView: ["a", "b"]) == "z")
        #expect(SlideRailKeys.revealOnFocus(selected: "a", inView: ["a", "b"]) == nil)
        #expect(SlideRailKeys.revealOnFocus(selected: nil, inView: []) == nil)
    }
}
