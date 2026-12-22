import AppKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// What becomes of the keyboard as the ⌘K palette goes.
@MainActor
struct CommandPaletteKeyboardTests {
    private func palette() -> NSView {
        NSHostingView(rootView: CommandPaletteView(
            typedItems: { _ in [] }, namedItems: [], writingsState: .ready, recentItems: [], searchLibrary: { _, _ in [] }, close: {}
        ))
    }

    /// Off-screen, with a text view that has the keyboard.
    private func window() throws -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 700, height: 500),
                              styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        try #require(window.contentView).addSubview(text)
        #expect(window.makeFirstResponder(text))
        return (window, text)
    }

    private func open(_ palette: NSView, in window: NSWindow) throws {
        palette.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        try #require(window.contentView).addSubview(palette)
        palette.layoutSubtreeIfNeeded()
        #expect((window.firstResponder as? NSTextView)?.isFieldEditor == true)
    }

    private func turn() async {
        for _ in 0..<3 { await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } } }
    }

    @Test func changingScopeKeepsOneFieldAndReturnsTheKeyboard() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMac/Library/LibraryRootView.swift")
        let root = try String(contentsOf: file, encoding: .utf8)
        #expect(!root.contains(".id(scope)"))
        let (window, text) = try window()
        defer { window.close() }
        func view(_ scope: CommandPaletteScope) -> some View {
            OwnObservationScope {
                CommandPaletteView(scope: scope, typedItems: { _ in [] }, namedItems: [], writingsState: .ready, recentItems: [],
                                   searchLibrary: { _, _ in [] }, close: {})
            }
        }
        let palette = NSHostingView(rootView: view(.writings))
        try open(palette, in: window)
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        editor.insertText("morning", replacementRange: editor.selectedRange())
        await turn()
        #expect(field.stringValue == "morning")
        palette.rootView = view(.translations)
        palette.layoutSubtreeIfNeeded()
        await turn()
        palette.layoutSubtreeIfNeeded()
        #expect(field.currentEditor() === window.firstResponder)
        #expect(field.accessibilityLabel() == "Search translations")
        #expect(field.stringValue.isEmpty)
        palette.removeFromSuperview()
        await turn()
        #expect(window.firstResponder === text)
    }

    @Test func switchingFromLongWritingListStartsAtTop() async throws {
        let (window, _) = try window()
        defer { window.close() }
        let rows = (0..<80).map { index in
            CommandPaletteItem(id: String(index), group: .open, title: "Writing \(index)",
                               systemImage: "pencil", scope: .writings)
        }
        let sections = (0..<24).map { index in
            CommandPaletteItem(id: "section-\(index)", group: .sections, title: "Section \(index)", systemImage: "book")
        }
        func view(_ scope: CommandPaletteScope) -> CommandPaletteView {
            CommandPaletteView(scope: scope, typedItems: { _ in [] }, namedItems: rows + sections,
                               writingsState: .ready, recentItems: [], searchLibrary: { _, _ in [] }, close: {})
        }
        func list(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentVisibleRect.height > 200 { return scroll }
            return view.subviews.compactMap { list(in: $0) }.first
        }
        let host = NSHostingView(rootView: view(.writings))
        try open(host, in: window)
        await turn()
        let scroll = try #require(list(in: host))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
        scroll.reflectScrolledClipView(scroll.contentView)
        await turn()
        try #require(scroll.documentVisibleRect.minY > 600)
        host.rootView = view(.everything)
        host.layoutSubtreeIfNeeded()
        await turn()
        host.layoutSubtreeIfNeeded()
        let everything = try #require(list(in: host))
        #expect(everything.documentVisibleRect.minY == 0)
    }

    @Test func whatHadTheKeyboardGetsItBack() async throws {
        let (window, text) = try window()
        let palette = palette()
        try open(palette, in: window)
        palette.removeFromSuperview()
        await turn()
        #expect(window.firstResponder === text)
    }

    @Test func aWindowClosedWithThePaletteOpenIsLetGo() async throws {
        weak var gone: NSWindow?
        try autoreleasepool {
            let (window, _) = try window()
            try open(palette(), in: window)
            gone = window
            window.close()
        }
        await turn()
        #expect(gone == nil)
    }
}
