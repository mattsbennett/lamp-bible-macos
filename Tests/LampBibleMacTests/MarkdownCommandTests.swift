import AppKit
import Foundation
import Testing
@testable import LampBibleMac

/// The Markdown view's formatting: the marks each command writes, and the
/// keys that ask for them, which are the visual editor's.
struct MarkdownCommandTests {
    private func press(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: 0
        )
    }

    @Test func strikethroughAndUnderlineWriteTheirMarks() {
        let whole = NSRange(location: 4, length: 3)
        #expect(MarkdownCommand.strikethrough.apply(to: "One two", selection: whole).text == "One ~~two~~")
        #expect(MarkdownCommand.underline.apply(to: "One two", selection: whole).text == "One <u>two</u>")
    }

    @Test func theKeysAreTheVisualEditors() throws {
        #expect(MarkdownCommand(keyEquivalent: try #require(press("b", .command))) == .bold)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("i", .command))) == .italic)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("u", .command))) == .underline)
        // Shift gives the capital, as the key arrives.
        #expect(MarkdownCommand(keyEquivalent: try #require(press("X", [.command, .shift]))) == .strikethrough)
    }

    /// Only the exact keys: ⌘X is Cut, ⇧⌘U and ⌥⌘B are someone else's, and
    /// a key with no ⌘ is typing.
    @Test func noOtherKeyIsTaken() throws {
        #expect(MarkdownCommand(keyEquivalent: try #require(press("x", .command))) == nil)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("U", [.command, .shift]))) == nil)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("b", [.command, .option]))) == nil)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("b", []))) == nil)
        #expect(MarkdownCommand(keyEquivalent: try #require(press("s", [.command, .shift]))) == nil)
    }
}
