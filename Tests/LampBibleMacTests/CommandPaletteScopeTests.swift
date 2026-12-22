import AppKit
import LampCore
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

    @Test func layoutIncludesOnlyTheScopesRows() {
        let recent = CommandPaletteItem(id: "recent", group: .recent, title: "Recent", systemImage: "clock")
        let search = CommandPaletteItem(id: "search", group: .search, title: "Search", systemImage: "book")
        for (scope, initial, matches) in [
            (CommandPaletteScope.writings, ["w"], ["w"]),
            (.translations, ["t"], []),
            (.everything, ["recent", "s"], ["w", "search"]),
        ] {
            let palette = CommandPaletteView(
                scope: scope, typedItems: { _ in [search] }, namedItems: Self.items, recentItems: [recent],
                searchLibrary: { _, _ in [] }, close: {}
            )
            #expect(palette.layout(trimmed: "").rows.map(\.id) == initial)
            #expect(palette.layout(trimmed: "morning").rows.map(\.id) == matches)
            let height = CommandPaletteView.estimatedHeight(of: [recent], scope: scope)
            #expect(height == (scope == .everything ? 72 : 52))
        }
    }

    @Test func onlyEverythingSearchesTheLibrary() async {
        for scope in [CommandPaletteScope.writings, .translations, .everything] {
            var calls = 0
            let palette = CommandPaletteView(
                scope: scope, typedItems: { _ in [] }, namedItems: [], recentItems: [],
                searchLibrary: { _, _ in calls += 1; return [] }, close: {}
            )
            _ = await palette.search(words: "morning", level: nil, pause: {})
            #expect(calls == (scope == .everything ? 1 : 0))
        }
    }

    @Test func anEmptyWritingListExplainsItsReadState() async throws {
        let writings = LibraryWritings()
        func check(_ message: String) {
            let palette = CommandPaletteView(
                scope: .writings, typedItems: { _ in [] }, namedItems: [], writingsState: writings.readState, recentItems: [],
                searchLibrary: { _, _ in [] }, close: {}
            )
            #expect(palette.emptyMessage == message)
        }
        check("Reading your writings…")
        do {
            try await writings.read(quiet: false) { throw CocoaError(.fileReadUnknown) }
        } catch is CocoaError {}
        check("Couldn’t read your writings.")
        try await writings.read(quiet: true) { [] }
        check("No writings.")
    }

    @Test func choosingTheSecondWritingOpensItsModule() async throws {
        let writings = ["first", "second"].map {
            LampDevotional(id: "shared", moduleID: $0, moduleName: $0, title: "Morning", content: $0)
        }
        var opened: WritingDestination?
        let items = writings.map { LibraryRootView.writingItem($0) { opened = $0 } }
        let temporary = TemporaryDefaults("lamp.palette.writings.")
        defer { temporary.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        try await model.writings.read(quiet: false) { writings }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        let palette = NSHostingView(rootView: CommandPaletteView(
            scope: .writings, typedItems: { _ in [] }, namedItems: items, recentItems: [],
            searchLibrary: { _, _ in [] }, close: {}
        ))
        window.contentView = palette
        palette.layoutSubtreeIfNeeded()
        let editor = try #require(window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        func key(_ selector: Selector) async {
            let handled = field.delegate?.control?(field, textView: editor, doCommandBy: selector)
            #expect(handled == true)
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            palette.layoutSubtreeIfNeeded()
        }
        await key(#selector(NSResponder.moveDown(_:)))
        await key(#selector(NSResponder.insertNewline(_:)))
        let destination = try #require(opened)
        #expect(destination.module?.string == "second")
        var requested: String? = destination.id.string
        var selected: LampDevotional?
        let pane = DevotionalsView(
            initialDevotionalID: Binding(get: { requested }, set: { requested = $0 }), initialModule: destination.module,
            requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in },
            paneProbe: .init(editor: { _ in AnyView(EmptyView()) }, committed: { _, _ in },
                             selected: { selected = $0 }, choiceTime: .now - WritingChoiceSettle.quietPeriod)
        ).environmentObject(model).defaultAppStorage(temporary.defaults)
        window.contentView = NSHostingView(rootView: pane.transaction { $0.disablesAnimations = true })
        window.orderBack(nil)
        for _ in 0..<20 where selected == nil {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        #expect(selected?.content == "second")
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
