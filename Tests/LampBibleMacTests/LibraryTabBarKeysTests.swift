import AppKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// ⌃⇥ and ⌃⇧⇥ are the tab bar's own: no menu row has them, since AppKit's,
/// which step the system's window tabs, are off.
@MainActor
struct LibraryTabBarKeysTests {
    @Test func controlTabStepsThroughTheTabsBothWays() async throws {
        let ids = [UUID(), UUID(), UUID()]
        var chosen: UUID?
        let bar = LibraryTabBar(
            kind: .reader,
            items: ids.map { LibraryTabStripItem(id: $0, title: "John 11", isNamed: false) }, selectedID: ids[0],
            select: { chosen = $0 },
            close: { _ in }, closeInFront: { _ in false }, duplicate: { _ in }, rename: { _, _ in }, move: { _, _ in },
            clearNameTitle: "", newTabHelp: "", newTab: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 60),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: bar)
        window.showOffScreen()
        window.contentView?.layoutSubtreeIfNeeded()

        for (characters, modifiers, expected) in [
            ("\t", NSEvent.ModifierFlags.control, ids[1]), ("\u{19}", [.control, .shift], ids[2]),
        ] {
            let press = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48
            ))
            chosen = nil
            #expect(window.performKeyEquivalent(with: press))
            // SwiftUI may run the button on a later turn: turns are counted, not timed.
            for _ in 0..<200 where chosen == nil {
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
            #expect(chosen == expected)
        }
    }
}
