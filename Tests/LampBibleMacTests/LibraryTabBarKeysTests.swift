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
        var chosen: CheckedContinuation<UUID, Never>?
        let bar = LibraryTabBar(
            items: ids.map { LibraryTabStripItem(id: $0, title: "John 11", isNamed: false) }, selectedID: ids[0],
            select: { chosen?.resume(returning: $0); chosen = nil },
            close: { _ in }, duplicate: { _ in }, rename: { _, _ in }, move: { _, _ in },
            clearNameTitle: "", newTabHelp: "", newTab: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 60),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: bar)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()

        for (characters, modifiers, expected) in [
            ("\t", NSEvent.ModifierFlags.control, ids[1]), ("\u{19}", [.control, .shift], ids[2]),
        ] {
            let press = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48
            ))
            var isTaken = false
            let opened = await withCheckedContinuation { continuation in
                chosen = continuation
                isTaken = window.performKeyEquivalent(with: press)
                if !isTaken { chosen = nil; continuation.resume(returning: ids[0]) }
            }
            #expect(isTaken)
            #expect(opened == expected)
        }
    }
}
