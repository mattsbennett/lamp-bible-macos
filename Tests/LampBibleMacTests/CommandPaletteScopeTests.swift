import AppKit
import LampBibleMacSupport
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct CommandPaletteScopeTests {
    private static let items = [
        CommandPaletteItem(id: "w", group: .open, title: "Morning prayer", systemImage: "pencil", scope: .writings),
        CommandPaletteItem(id: "t", group: .commands, title: "World English Bible", systemImage: "book", scope: .translations),
        CommandPaletteItem(id: "s", group: .sections, title: "Writing", systemImage: "pencil"),
        CommandPaletteItem(id: "c", group: .commands, title: "New Writing", systemImage: "pencil"),
        CommandPaletteItem(id: "p", group: .settings, title: "Writing", systemImage: "gear"),
    ]

    @Test func scopesLimitBothTheInitialListAndMatches() {
        for (scope, id, words) in [(CommandPaletteScope.writings, "w", "morning"), (.translations, "t", "english")] {
            #expect(scope.matches(Self.items, words: "").map(\.id) == [id])
            #expect(scope.matches(Self.items, words: words).map(\.id) == [id])
            #expect(scope.matches(Self.items, words: "writing").isEmpty)
        }
    }

    @Test func choosingATranslationKeepsTheVerse() throws {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.translations = LampMenuBar.translations(
            [.init(id: "B", name: "World English Bible", abbreviation: "WEB", language: "English")],
            current: nil, recent: []
        )
        let workspace = ReaderWorkspace()
        workspace.openReference(43_003_016, translationID: "A")
        var shown = false
        let item = try #require(CommandPaletteItem.translation(
            id: "B", abbreviation: "WEB", row: LampMenuBar.rows(context)["passage.translation.B"],
            workspace: workspace, showReader: { shown = true }
        ))
        let rows = CommandPaletteScope.translations.matches([item], words: "WEB")
        try #require(rows.first).perform(.here)
        #expect(shown && workspace.selectedTranslationID == "B")
        #expect(workspace.selectedVerseReference == 43_003_016)
    }

    @Test func theFieldNamesItsScope() throws {
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.compactMap { field(in: $0) }.first
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (scope, label) in [(CommandPaletteScope.writings, "Search writings"), (.translations, "Search translations")] {
                let window = Self.host(scope: scope, appearance: appearance)
                defer { window.contentView = nil; window.close() }
                let content = try #require(window.contentView)
                let search = try #require(field(in: content))
                #expect(search.placeholderAttributedString?.string == label)
                #expect(search.accessibilityLabel() == label)
            }
        }
    }

    static func host(scope: CommandPaletteScope, appearance: NSAppearance.Name) -> NSWindow {
        let host = NSHostingView(rootView: CommandPaletteView(
            scope: scope, typedItems: { _ in [] }, namedItems: items, recentItems: [],
            searchLibrary: { _, _ in [] }, close: {}
        ))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 640, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.setContentSize(host.intrinsicContentSize)
        host.layoutSubtreeIfNeeded()
        return window
    }
}
