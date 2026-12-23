import AppKit
import LampCore
import LampModuleKit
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
                scope: scope, typedItems: { _ in [search] }, namedItems: Self.items, writingsState: .ready, recentItems: [recent],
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
                scope: scope, typedItems: { _ in [] }, namedItems: [], writingsState: .ready, recentItems: [],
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
            #expect(palette.emptyMessage(trimmed: "") == message)
        }
        check("Reading your writings…")
        do {
            try await writings.read(quiet: false) { throw CocoaError(.fileReadUnknown) }
        } catch is CocoaError {}
        check("Couldn’t read your writings.")
        try await writings.read(quiet: true) { [] }
        check("No writings.")
    }

    @Test func availableWritingsReportAMissEvenDuringAFailedRefresh() {
        for state in [LibraryWritings.ReadState.reading, .failed] {
            let palette = CommandPaletteView(
                scope: .writings, typedItems: { _ in [] }, namedItems: Self.items, writingsState: state,
                recentItems: [], searchLibrary: { _, _ in [] }, close: {}
            )
            #expect(palette.layout(trimmed: "absent").rows.isEmpty)
            #expect(palette.emptyMessage(trimmed: "absent") == "No writings match “absent”.")
        }
    }

    @Test func searchKeepsTheModuleAndLinksPreferTheEditableCopy() throws {
        let rows = ["installed", "mine"].map {
            LampDevotional(id: "shared", moduleID: $0, moduleName: $0, title: "Morning",
                           content: $0, isEditable: $0 == "mine")
        }
        let hit = LampModuleSearchResult(id: "devotional:installed:shared", kind: .devotional,
                                         moduleID: "installed", moduleName: "Book", title: "Morning", snippet: "")
        let route = LibraryRootView.libraryRoute(for: hit, placement: .here)
        let destination = try #require(LibraryRootView.writingDestination(for: route))
        #expect(destination == WritingDestination(id: LampExactID("shared"), module: LampExactID("installed")))
        var filters = WritingFilters()
        filters.reveal(destination, in: rows, bodyMatches: nil)
        #expect(filters.module == nil)
        filters.reveal(WritingDestination(id: LampExactID("shared")), in: rows, bodyMatches: nil)
        #expect(filters.module == "mine")
    }

    @Test func returningToTheFirstListedTwinKeepsOtherModulesVisible() {
        let rows = ["Zulu", "Alpha"].map {
            LampDevotional(id: "shared", moduleID: $0, moduleName: $0, title: $0, content: "")
        }
        var filters = WritingFilters()
        let target = WritingDestination(id: LampExactID("shared"), module: LampExactID("Alpha"))
        filters.reveal(target, in: rows, bodyMatches: nil, precedes: { $0.title < $1.title })
        #expect(filters.module == nil)
        filters.reveal(target, in: rows, bodyMatches: nil, precedes: { $0.title > $1.title })
        #expect(filters.module == "Alpha")
    }

    @Test func aSeriesFilterGoesWithItsSeriesThoughAnotherIsLeft() {
        var filters = WritingFilters(series: "Romans")
        filters.keepSeries(from: ["Psalms", "ROMANS"])
        #expect(filters.series == "ROMANS")
        filters.keepSeries(from: ["Psalms"])
        #expect(filters.series == nil)
    }

    @Test func movingAWritingLeavesTheOldModulesOtherRowsAlone() {
        let rows = [
            LampDevotional(id: "other", moduleID: "old", moduleName: "Old", title: "Other", content: ""),
            LampDevotional(id: "moved", moduleID: "new", moduleName: "New", title: "Moved", content: ""),
        ]
        let destination = WritingDestination(id: LampExactID("moved"), module: LampExactID("old"))
        var filters = WritingFilters(module: "old")
        filters.reveal(destination, in: rows, bodyMatches: nil)
        #expect(filters.module == nil)
        #expect(filters.includes(rows[1], needle: "", bodies: nil))
    }

    @Test func requestsClearOnlyFiltersHidingTheTarget() {
        let rows = [
            LampDevotional(id: "one", moduleID: "a", moduleName: "A", title: "Morning",
                           category: "Prayer", seriesName: "Week", content: ""),
            LampDevotional(id: "two", moduleID: "b", moduleName: "B", title: "Evening",
                           category: "Notes", seriesName: "Week", content: "Morning"),
        ]
        var filters = WritingFilters(query: " morning ", category: "prayer", series: "week", module: "a")
        let original = filters
        filters.reveal(WritingDestination(id: LampExactID("one"), module: LampExactID("a")), in: rows, bodyMatches: nil)
        #expect(filters == original)
        filters.reveal(WritingDestination(id: LampExactID("two")), in: rows, bodyMatches: [WritingRowSummaries.Key(rows[1])])
        #expect(filters == WritingFilters(query: " morning ", series: "week"))
        filters = WritingFilters(query: "evening", category: "Prayer", series: "Other", module: "b")
        filters.reveal(WritingDestination(id: LampExactID("one"), module: LampExactID("a")), in: rows, bodyMatches: nil)
        #expect(filters == WritingFilters(category: "Prayer"))

        let other = LampDevotional(id: "one", moduleID: "b", moduleName: "B", title: "Other", content: "")
        filters = WritingFilters(module: "b")
        filters.reveal(WritingDestination(id: LampExactID("one")), in: rows + [other], bodyMatches: nil)
        #expect(filters.module == "b")
    }

    @Test(.serialized, arguments: [false, true])
    func choosingTheSecondWritingOpensItsModule(beforeRead: Bool) async throws {
        let writings = ["first", "second"].map {
            LampDevotional(id: "shared", moduleID: $0, moduleName: $0, title: "Morning", content: $0, isEditable: $0 == "first")
        }
        var opened: WritingDestination?
        let items = writings.map { LibraryRootView.writingItem($0) { opened = $0 } }
        let temporary = TemporaryDefaults("lamp.palette.writings.")
        defer { temporary.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        if !beforeRead { try await model.writings.read(quiet: false) { writings } }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 740),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        let palette = NSHostingView(rootView: CommandPaletteView(
            scope: .writings, typedItems: { _ in [] }, namedItems: items, writingsState: .ready, recentItems: [],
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
        var requested: WritingDestination? = destination
        var selected: LampDevotional?
        var mountedList = false
        let places = WritingPlaces()
        // Made anew each time, so that what is asked of it is seen.
        func pane() -> some View { DevotionalsView(
            requestedWriting: Binding(get: { requested }, set: { requested = $0 }),
            requestedNewWriting: .constant(nil), showImporter: {}, openReference: { _ in }, places: places,
            paneProbe: .init(editor: { _ in AnyView(EmptyView()) }, committed: { stage, _ in if stage == .list { mountedList = true } },
                             selected: { selected = $0 }, choiceTime: .now - WritingChoiceSettle.quietPeriod)
        ).environmentObject(model).defaultAppStorage(temporary.defaults) }
        func section(_ section: LibrarySection) -> some View {
            Group {
                if section == .reader { EmptyView() } else { pane() }
            }.transaction { $0.disablesAnimations = true }
        }
        let host = NSHostingView(rootView: section(.devotionals))
        window.contentView = host
        window.showOffScreen()
        func commit() async {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        if beforeRead {
            for _ in 0..<20 where !mountedList { await commit() }
            try #require(mountedList)
            #expect(requested == destination)
            try await model.writings.read(quiet: false) { writings }
        }
        for _ in 0..<20 where selected == nil { await commit() }
        try #require(selected?.content == "second")
        try #require(requested == nil)
        host.rootView = section(.reader)
        await commit()
        #expect(places.left == destination && requested == nil)
        selected = nil
        host.rootView = section(.devotionals)
        for _ in 0..<20 where selected == nil { await commit() }
        #expect(selected?.content == "second")

        // With no filter to tell the two apart, the first is another choice.
        host.rootView = section(.reader)
        await commit()
        places.list.filters = WritingFilters()
        selected = nil
        host.rootView = section(.devotionals)
        for _ in 0..<20 where selected == nil { await commit() }
        #expect(selected?.content == "second")
        requested = WritingDestination(id: LampExactID("shared"), module: LampExactID("first"))
        host.rootView = section(.devotionals)
        for _ in 0..<20 where selected?.content != "first" { await commit() }
        #expect(selected?.content == "first" && requested == nil)

        // Gone meanwhile, the one left gives way to what the list shows, not
        // to the other's copy.
        host.rootView = section(.reader)
        await commit()
        places.left = destination
        places.list.filters.query = "Evening"
        let other = LampDevotional(id: "other", moduleID: "first", moduleName: "first", title: "Evening", content: "third")
        try await model.writings.read(quiet: false) { [writings[0], other] }
        selected = nil
        host.rootView = section(.devotionals)
        for _ in 0..<20 where selected == nil { await commit() }
        #expect(selected?.content == "third")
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
            scope: scope, typedItems: { _ in [] }, namedItems: items, writingsState: .ready, recentItems: [],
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
