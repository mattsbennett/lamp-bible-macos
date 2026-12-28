import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Dictionaries & Lexicons as the library window shows it, off screen, over a
/// library of its own.
@MainActor
final class DictionariesPageHost {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dictionaries-\(UUID().uuidString)")
    let temporary = TemporaryDefaults("lamp.dictionaries.page.")
    let library: LampLibrary
    let model: LibraryModel
    let browser = DictionaryBrowser()
    let window: NSWindow
    let commands = CommandPaletteWindows.Host(kind: .library)
    let requests = Requests()

    /// Able to be the key window, as the library's is, and off screen, where
    /// a window with a title bar would not stay.
    private final class Window: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    /// What the library window asks of the page.
    @Observable final class Requests {
        var article: DictionaryArticlePage?
        /// Kept behind another place, as the Reader is.
        var isBehind = false
    }

    private struct Page: View {
        let host: DictionariesPageHost
        @Bindable var requests: Requests

        var body: some View {
            DictionariesView(browser: host.browser, requestedArticle: $requests.article, search: { _ in },
                             pinBesideReader: { _ in })
                .opacity(requests.isBehind ? 0 : 1)
                .disabled(requests.isBehind)
                .environment(\.isPlaceShown, !requests.isBehind)
        }
    }

    static func headwords(_ id: String = "words", named name: String = "Example Dictionary") -> String {
        let entries = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".flatMap { letter in
            (1...6).map { n -> String in
                let word = "\(letter)word \(n)"
                let body = (1...4).map { #"{"type":"paragraph","content":{"text":"\#(word), paragraph \#($0) of \#(name)."}}"# }
                return #"{"key":"word-\#(letter)\#(n)","lemma":"\#(word)","blocks":[\#(body.joined(separator: ","))]}"#
            }
        }
        return #"""
        {"meta":{"schemaVersion":"3.1","id":"\#(id)","type":"dictionary","name":"\#(name)","keyType":"headword","language":"english"},
         "entries":[\#(entries.joined(separator: ","))]}
        """#
    }

    /// Two runs of numbers, as a lexicon of Hebrew and then Aramaic has.
    static func lexicon() -> String {
        let letters = ["אָב", "בַּיִת", "גָּדוֹל", "דָּבָר", "הַר", "וָו", "זָהָב", "חֶסֶד", "טוֹב", "יוֹם", "כֹּהֵן", "לֵב",
                       "מֶלֶךְ", "נֶפֶשׁ", "סֵפֶר", "עַיִן", "פֶּה", "צֶדֶק", "קֹדֶשׁ", "רוּחַ", "שָׁלוֹם", "תּוֹרָה"]
        let entries = [1, 5_000].flatMap { first in
            letters.enumerated().flatMap { at, word in
                (0..<4).map { n in
                    #"{"key":"H\#(first + at * 4 + n)","lemma":"\#(word)","senses":[{"id":"1","definition":"Sense of \#(word), \#(n)."}]}"#
                }
            }
        }
        return #"""
        {"meta":{"schemaVersion":"3.0","id":"hebrew","type":"dictionary","name":"Example Hebrew Lexicon","keyType":"strongs","language":"hebrew"},
         "entries":[\#(entries.joined(separator: ","))]}
        """#
    }

    func install(_ json: String, id: String) async throws {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "\(id).json",
                                                   destinationURL: folder.appendingPathComponent("\(id).lamp"))
        _ = try await library.install(from: file.outputURL)
    }

    /// `bundled` is the archive of an app's own modules, if it has any.
    init(
        scope: String = "", dark: Bool = false, size: CGSize = CGSize(width: 900, height: 640), bundled: URL? = nil
    ) async throws {
        library = LampLibrary(rootURL: root.appendingPathComponent("Library"), bundledModulesArchiveURL: bundled)
        model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        temporary.defaults.set(scope, forKey: "dictionaries.scope")
        window = Window(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                        styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    func show() async {
        await model.refreshNow()
        let page = Page(host: self, requests: requests)
            .environmentObject(model).environment(StudyPaneState(defaults: temporary.defaults))
            .environment(\.commandHost, commands).defaultAppStorage(temporary.defaults)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: page)
        // The window keeps the size it is given.
        host.sizingOptions = []
        window.contentView = host
        window.showOffScreen()
    }

    func close() {
        window.contentView = nil
        window.close()
        temporary.remove()
        try? FileManager.default.removeItem(at: root)
    }

    func turn(_ count: Int = 1) async {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
    }

    func settle(_ what: String, until isDone: () -> Bool) async throws {
        for _ in 0..<2_000 where !isDone() { await turn() }
        try #require(isDone(), "\(what)")
        await turn(3)
    }

    static func views<Found: NSView>(_ type: Found.Type, in view: NSView) -> [Found] {
        view.subviews.flatMap { [$0 as? Found].compactMap { $0 } + views(type, in: $0) }
    }

    func views<Found: NSView>(_ type: Found.Type) -> [Found] {
        window.contentView.map { Self.views(type, in: $0) } ?? []
    }

    /// The key of the entry on screen.
    var front: String? { commands.itemInFront?.key.string }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }

    func click(_ point: NSPoint) {
        mouse(.leftMouseDown, at: point)
        mouse(.leftMouseUp, at: point)
    }

    func capture(to url: URL) throws {
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}

@MainActor @Suite(.serialized) struct DictionaryListTests {
    /// The page in both appearances, over every dictionary and over a lexicon,
    /// at the top and on an entry partway down.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_DICTIONARIES_CAPTURE"] != nil))
    func thePageIsCaptured() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LAMP_DICTIONARIES_CAPTURE"]))
        for dark in [false, true] {
            for (name, scope, saved) in [
                ("all", "", ""), ("all-saved", "", "lampbible://dictionary?module=words&entry=word-M3"),
                ("lexicon", "hebrew", ""), ("lexicon-saved", "hebrew", "lampbible://dictionary?module=hebrew&entry=H5021"),
            ] {
                let page = try await DictionariesPageHost(scope: scope, dark: dark)
                defer { page.close() }
                try await page.install(DictionariesPageHost.headwords(), id: "words")
                try await page.install(DictionariesPageHost.headwords("more", named: "Second Dictionary"), id: "more")
                try await page.install(DictionariesPageHost.lexicon(), id: "hebrew")
                page.temporary.defaults.set(saved, forKey: "dictionaries.article")
                await page.show()
                try await page.settle("the entry is shown") { page.commands.itemInFront != nil }
                await page.turn(20)
                try page.capture(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}

extension DictionaryListTests {
    /// The page over both kinds of source, once the entry it opens on shows.
    private func page(scope: String = "", saved: String = "") async throws -> (DictionariesPageHost, DictionaryEntryTable.Table) {
        let page = try await DictionariesPageHost(scope: scope)
        try await page.install(DictionariesPageHost.headwords(), id: "words")
        try await page.install(DictionariesPageHost.lexicon(), id: "hebrew")
        page.temporary.defaults.set(saved, forKey: "dictionaries.article")
        await page.show()
        try await page.settle("the entry is shown") { page.commands.itemInFront != nil }
        return (page, try #require(page.views(DictionaryEntryTable.Table.self).first))
    }

    private func entry(_ row: Int, in table: DictionaryEntryTable.Table) -> DictionaryListing.Row? {
        table.coordinator.flatMap { $0.rows.items.indices.contains(row) ? $0.rows.items[row].entry : nil }
    }

    /// The entries whose rows are lit, of those that have a row.
    private func lit(in table: DictionaryEntryTable.Table) -> [String] {
        var found: [String] = []
        table.enumerateAvailableRowViews { view, _ in
            if let cell = view.view(atColumn: 0) as? DictionaryEntryCell, cell.isChosen { found.append(cell.id?.key.string ?? "") }
        }
        return found
    }

    private func offset(of table: DictionaryEntryTable.Table) throws -> CGFloat {
        try #require(table.enclosingScrollView).contentView.bounds.minY
    }

    /// `row`'s middle, in the window.
    private func middle(of row: Int, in table: DictionaryEntryTable.Table) -> NSPoint {
        let rect = table.rect(ofRow: row)
        return table.convert(NSPoint(x: rect.minX + 60, y: rect.midY), to: nil)
    }

    /// Where a letter of the index beside the list is, in the window. Every
    /// letter shows, and they are the same in each range of numbers.
    private func letter(_ letter: String, in table: DictionaryEntryTable.Table) throws -> NSPoint {
        let rows = try #require(table.coordinator).rows, scroll = try #require(table.enclosingScrollView)
        let letters = rows.groups.filter { $0.block == rows.groups[0].block }.map(\.letter)
        let items = DictionaryIndexItem.fitted(letters, height: scroll.frame.height)
        let at = try #require(items.firstIndex { $0.label == letter })
        let frame = scroll.convert(scroll.bounds, to: nil)
        let top = frame.midY + CGFloat(items.count) * DictionaryIndexItem.rowHeight / 2
        return NSPoint(x: frame.maxX + 10, y: top - (CGFloat(at) + 0.5) * DictionaryIndexItem.rowHeight)
    }

    @Test(arguments: ["", "hebrew"])
    func aClickMovesTheHighlightAndNothingElse(scope: String) async throws {
        let saved = scope.isEmpty ? "lampbible://dictionary?module=words&entry=word-M3" : "lampbible://dictionary?module=hebrew&entry=H40"
        let (page, table) = try await page(scope: scope, saved: saved)
        defer { page.close() }
        let coordinator = try #require(table.coordinator), scroll = try #require(table.enclosingScrollView)
        #expect(lit(in: table) == [scope.isEmpty ? "word-M3" : "H40"])
        for part in [0.2, 0.7, 0.45] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: (table.frame.height * part).rounded()))
            scroll.reflectScrolledClipView(scroll.contentView)
            await page.turn(5)
            let place = try offset(of: table), frame = table.frame, made = coordinator.cellsFilled, loaded = coordinator.reloads
            let row = try #require((0..<table.numberOfRows).first {
                table.rect(ofRow: $0).minY > place + 200 && entry($0, in: table) != nil
            })
            let key = try #require(entry(row, in: table)).id.key.string
            page.click(middle(of: row, in: table))
            try await page.settle("the clicked entry is shown") { page.front == key }
            #expect(lit(in: table) == [key])
            #expect(page.temporary.defaults.string(forKey: "dictionaries.article")?.hasSuffix("entry=\(key)") == true)
            #expect(try offset(of: table) == place)
            #expect(table.frame == frame)
            #expect(coordinator.cellsFilled == made)
            #expect(coordinator.reloads == loaded)
        }
    }

    @Test func aPressLetGoOffItsRowChoosesNothing() async throws {
        let (page, table) = try await page()
        defer { page.close() }
        let first = lit(in: table)
        let down = middle(of: 3, in: table), up = middle(of: 5, in: table)
        page.mouse(.leftMouseDown, at: down)
        page.mouse(.leftMouseDragged, at: up)
        page.mouse(.leftMouseUp, at: up)
        // A heading is not a button.
        page.click(middle(of: 0, in: table))
        await page.turn(5)
        #expect(lit(in: table) == first)
        page.click(up)
        await page.turn(5)
        #expect(lit(in: table) == [entry(5, in: table)?.id.key.string])
    }

    /// A window that can come to the front but hasn't takes a first click
    /// only for views that ask for it.
    @Test func aClickChoosesFromBehindAnotherWindow() async throws {
        let (page, table) = try await page()
        defer { page.close() }
        #expect(page.window.canBecomeKey && !page.window.isKeyWindow)
        let key = try #require(entry(5, in: table)).id.key.string
        #expect(lit(in: table) != [key])
        page.click(middle(of: 5, in: table))
        await page.turn(5)
        #expect(lit(in: table) == [key])
    }

    @Test func theSavedEntryIsCentredInAListOfExactHeight() async throws {
        for (scope, key) in [("", "word-M3"), ("hebrew", "H5021")] {
            let module = scope.isEmpty ? "words" : scope
            let (page, table) = try await page(scope: scope, saved: "lampbible://dictionary?module=\(module)&entry=\(key)")
            defer { page.close() }
            let rows = try #require(table.coordinator).rows
            let heights = rows.items.map(DictionaryRowMetrics.height)
            #expect(table.frame.height == heights.reduce(0, +))
            let row = try #require(rows.items.firstIndex { $0.entry?.id.key.string == key })
            let clip = try #require(table.enclosingScrollView).contentView.bounds
            #expect(clip.height > 400)
            #expect(table.rect(ofRow: row).minY == heights[..<row].reduce(0, +))
            #expect(abs(table.rect(ofRow: row).midY - clip.midY) <= 1)
        }
    }

    @Test func scrollingDrawsTheListAloneAndMovesTheNumberRange() async throws {
        let (page, table) = try await page(scope: "hebrew")
        defer { page.close() }
        let scroll = try #require(table.enclosingScrollView), coordinator = try #require(table.coordinator)
        let blocks = coordinator.rows.blockStarts.map { coordinator.rows.groups[$0].block }
        #expect(blocks.count == 2)
        #expect(coordinator.place?.block == blocks[0])
        await page.turn(10)
        let drawn = page.browser.pageDrawings
        for y in stride(from: 0, to: table.frame.height - scroll.frame.height, by: 90) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            await page.turn()
            let top = coordinator.rows.items[table.row(at: NSPoint(x: 1, y: y + 0.5))]
            #expect(coordinator.place?.block == coordinator.rows.groups[top.group].block)
        }
        #expect(coordinator.place?.block == blocks[1])
        await page.turn(3)
        #expect(page.browser.pageDrawings == drawn)
        // The letters beside the list are now the second range's.
        page.click(try letter("ה", in: table))
        await page.turn(5)
        #expect(lit(in: table) == ["H5016"])
    }

    @Test func aLetterPutsItsHeadingAtTheTopAndChoosesItsFirstEntry() async throws {
        let (page, table) = try await page()
        defer { page.close() }
        let rows = try #require(table.coordinator).rows
        page.click(try letter("K", in: table))
        await page.turn(5)
        #expect(lit(in: table) == ["word-K1"])
        #expect(try offset(of: table) == table.rect(ofRow: rows.tops[10]).minY)
    }

    @Test func aListBehindAnotherPlaceStaysAsItWasWithoutTheKeyboard() async throws {
        let (page, table) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        let coordinator = try #require(table.coordinator), loads = coordinator.reloads
        #expect(table.acceptsFirstResponder == NSApp.isFullKeyboardAccessEnabled)
        table.allowsKeyboard = { true }
        #expect(page.window.makeFirstResponder(table))
        let scroll = try #require(table.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_200))
        scroll.reflectScrolledClipView(scroll.contentView)
        let other = middle(of: table.row(at: NSPoint(x: 1, y: 1_300)), in: table)

        page.requests.isBehind = true
        await page.turn(5)
        #expect(page.window.firstResponder !== table)
        #expect(!table.acceptsFirstResponder)
        page.mouse(.leftMouseDown, at: other)
        page.mouse(.leftMouseUp, at: other)
        table.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber, context: nil,
            characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125)))
        await page.turn(5)

        page.requests.isBehind = false
        await page.turn(5)
        #expect(page.views(DictionaryEntryTable.Table.self) == [table])
        #expect(try offset(of: table) == 1_200)
        #expect(coordinator.reloads == loads)
        #expect(page.front == "word-M3")
        page.click(other)
        try await page.settle("a click chooses again") { page.front != "word-M3" }
    }

    @Test func aFilterThatHidesTheOpenEntryScrollsToNoOther() async throws {
        let (page, table) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        let coordinator = try #require(table.coordinator)
        let fields = page.views(NSTextField.self).filter { $0.isEditable }
        let field = try #require(fields.first)
        func filter(_ text: String) async throws {
            #expect(page.window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await page.settle("the filter is applied") { page.browser.displayed?.filter.string == text && coordinator.rows === page.browser.rows }
        }
        // Keeps the open entry, and centres it as it can.
        try await filter("word 3")
        #expect(lit(in: table) == ["word-M3"])
        let place = try offset(of: table), front = page.commands.itemInFront
        #expect(place > 0)
        // Hides it: the list, as long as before, stays where it was, and the entry stays open.
        try await filter("word 5")
        #expect(coordinator.rows.items.compactMap(\.entry).count == 26)
        #expect(lit(in: table).isEmpty)
        #expect(try offset(of: table) == place)
        #expect(page.commands.itemInFront == front)
        #expect(table.frame.height == coordinator.rows.items.map(DictionaryRowMetrics.height).reduce(0, +))
        try await filter("")
        #expect(lit(in: table) == ["word-M3"])
    }

    /// VoiceOver meets the rows as the buttons and headings they are.
    @Test func rowsAreButtonsAndHeadings() async throws {
        let (page, table) = try await page(scope: "hebrew")
        defer { page.close() }
        let cells = (0..<6).compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: true) }
        #expect(cells.map { $0.accessibilityRole()?.rawValue } == ["AXHeading", "AXHeading"] + Array(repeating: "AXButton", count: 4))
        #expect(cells.map { $0.accessibilityLabel() }.prefix(4) == ["H1–H88", "א", "H1, אָב", "H2, אָב"])
        #expect(cells.map { $0.isAccessibilitySelected() } == [false, false, true, false, false, false])
        #expect(cells[3].accessibilityPerformPress())
        await page.turn(5)
        #expect(cells.map { $0.isAccessibilitySelected() } == [false, false, false, true, false, false])
        // And in the tree, under the table's own rows and cells.
        func reached(_ element: Any) -> [String] {
            if let view = element as? NSView {
                return [view.accessibilityRole()?.rawValue ?? ""] + (view.accessibilityChildren() ?? []).flatMap(reached)
            }
            guard let element = element as? NSObject else { return [] }
            let own = element.accessibilityAttributeValue(.role) as? String ?? ""
            return [own] + (element.accessibilityAttributeValue(.children) as? [Any] ?? []).flatMap(reached)
        }
        let roles = Set(reached(table))
        #expect(roles.isSuperset(of: ["AXHeading", "AXButton"]))
        #expect(!roles.contains("AXStaticText"))
        #expect(!table.acceptsFirstResponder || NSApp.isFullKeyboardAccessEnabled)
    }

    @Test func aLongListFillsNoMoreRowsThanAShortOne() async throws {
        var filled: [Int] = []
        for count in [1_000, 200_000] {
            let words = (0..<count).map { DictionaryListing.Row(title: "Word \($0)", words: [.init(moduleID: "words", key: "\($0)", title: "Word \($0)")]) }
            let group = DictionaryListing.Group(id: 0, block: nil, letter: "W", rows: words)
            let rows = DictionaryEntryRows([group], isLexicon: false), place = DictionaryListPlace()
            place.land(on: words[count / 2].id, inGroup: 0, of: rows)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 240, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            let view = NSHostingView(rootView: DictionaryEntryTable(rows: rows, chosen: words[count / 2].id, place: place, choose: { _ in }))
            view.sizingOptions = []
            window.contentView = view
            window.showOffScreen()
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
            let table = try #require(DictionariesPageHost.views(DictionaryEntryTable.Table.self, in: view).first)
            #expect(table.frame.height == CGFloat(30 + 26 * count))
            #expect(lit(in: table) == ["\(count / 2)"])
            filled.append(try #require(table.coordinator).cellsFilled)
        }
        #expect(filled[1] <= filled[0] + 5 && filled[0] < 200, "\(filled)")
    }
}

/// The entry beside the list: what is on screen while another is read.
extension DictionaryListTests {
    private typealias Row = DictionaryListing.Row

    /// A read that ends when the test lets it.
    @MainActor private final class Slow {
        private var asked: CheckedContinuation<Void, Never>?, answer: CheckedContinuation<DictionaryArticlePage?, Never>?

        func read(_: DictionaryArticlePlace) async -> DictionaryArticlePage? {
            await withCheckedContinuation {
                answer = $0
                asked?.resume()
            }
        }

        func started() async {
            if answer == nil { await withCheckedContinuation { asked = $0 } }
        }

        func end(_ page: DictionaryArticlePage?) { answer?.resume(returning: page) }
    }

    /// Entries of a library's "words", read from it.
    private func entries(_ keys: [String], of page: DictionariesPageHost) async throws -> [(row: Row, page: DictionaryArticlePage)] {
        var found: [(Row, DictionaryArticlePage)] = []
        for key in keys {
            let read = try await DictionaryArticlePage.read(.init(moduleID: "words", key: key), library: page.library)
            let article = try #require(read)
            found.append((Row(title: article.title, words: [.init(moduleID: "words", key: key, title: article.title)]), article))
        }
        return found
    }

    private var first: DictionaryBrowseKey { .init(moduleID: LampExactID("words"), revision: nil) }

    @Test func theEntryOnScreenStaysUntilTheNextIsRead() async throws {
        let host = try await DictionariesPageHost()
        defer { host.close() }
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        let browser = host.browser, all = try await entries(["word-A1", "word-B1", "word-C1"], of: host)
        await browser.read(all[0].row, revision: first) { _ in all[0].page }
        #expect(browser.reading?.row.id == all[0].row.id)

        let slow = Slow()
        let second = Task { await browser.read(all[1].row, revision: first, from: slow.read) }
        await slow.started()
        #expect(browser.reading?.row.id == all[0].row.id)
        // A third is chosen and read first. The second's late page never shows.
        await browser.read(all[2].row, revision: first) { _ in all[2].page }
        #expect(browser.reading?.row.id == all[2].row.id)
        slow.end(all[1].page)
        await second.value
        #expect(browser.reading?.row.id == all[2].row.id)

        // Nor does one given up, whose read comes back with nothing.
        let given = Slow()
        let dropped = Task { await browser.read(all[1].row, revision: first, from: given.read) }
        await given.started()
        dropped.cancel()
        given.end(nil)
        await dropped.value
        #expect(browser.reading?.row.id == all[2].row.id && browser.reading?.page != nil)

        // One that isn't there says so.
        await browser.read(all[1].row, revision: first) { _ in nil }
        #expect(browser.reading?.row.id == all[1].row.id && browser.reading?.page == nil)
    }

    @Test func aRecentEntryIsReadAgainOnlyFromAnotherEdition() async throws {
        let host = try await DictionariesPageHost()
        defer { host.close() }
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        let browser = host.browser, all = try await entries((1...6).map { "word-A\($0)" } + (1...6).map { "word-B\($0)" }, of: host)
        var reads: [String] = []
        func choose(_ index: Int, _ revision: DictionaryBrowseKey) async {
            await browser.read(all[index].row, revision: revision) { place in
                reads.append(place.key.string)
                return all[index].page
            }
            #expect(browser.reading?.page?.place == all[index].page.place)
        }
        await choose(0, first)
        await choose(1, first)
        await choose(0, first)
        #expect(reads == ["word-A1", "word-A2"])
        let changed = LampModuleRevision(size: 42, modified: Date(timeIntervalSince1970: 0), fileNumber: 1)
        await choose(0, .init(moduleID: first.moduleID, revision: changed))
        #expect(reads == ["word-A1", "word-A2", "word-A1"])
        // And few are kept.
        for index in all.indices { await choose(index, first) }
        reads = []
        await choose(0, first)
        #expect(reads == ["word-A1"])
    }

    /// The list's highlight is drawn in the turn of the click, and the article
    /// waits for the next, even one that needn't be read.
    @Test func aRecentEntryWaitsForTheHighlightToBeDrawn() async throws {
        let host = try await DictionariesPageHost()
        defer { host.close() }
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        let browser = host.browser, all = try await entries(["word-A1", "word-B1"], of: host)
        for entry in all { await browser.read(entry.row, revision: first) { _ in entry.page } }
        final class Turn { var isOver = false, wasOver: Bool? }
        let turn = Turn()
        onNextIdle { _ in turn.isOver = true }
        withObservationTracking { _ = browser.reading } onChange: {
            MainActor.assumeIsolated { turn.wasOver = turn.isOver }
        }
        await browser.read(all[0].row, revision: first) { _ in nil }
        #expect(browser.reading?.page?.place == all[0].page.place)
        #expect(turn.wasOver == true)
    }

    @Test func anotherSourceLetsTheEntryGoAndAReadUnderWayWithIt() async throws {
        let host = try await DictionariesPageHost()
        defer { host.close() }
        try await host.install(DictionariesPageHost.headwords(), id: "words")
        let browser = host.browser, all = try await entries(["word-A1", "word-B1"], of: host)
        await browser.read(all[0].row, revision: first) { _ in all[0].page }
        let slow = Slow(), edition = browser.edition
        let read = Task { await browser.read(all[1].row, revision: first, from: slow.read) }
        await slow.started()
        let inventory = DictionaryBrowser.Inventory(revisions: [first], hidden: [])
        await browser.prepare(.init(inventory: inventory, scope: .allDictionaries)) { _ in .dictionaries(LampDictionaryIndex([])) }
        #expect(browser.reading == nil)
        #expect(browser.edition != edition)
        slow.end(all[1].page)
        await read.value
        #expect(browser.reading == nil)
    }

    @Test func noBlankPageComesBetweenTwoEntries() async throws {
        let (page, table) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        var fronts: [String?] = [page.front]
        for step in 1...2 {
            let row = try #require((0..<table.numberOfRows).first { entry($0, in: table)?.id.key.string == "word-M\(3 + step)" })
            page.click(middle(of: row, in: table))
            // The highlight is on screen before the article is.
            await page.turn()
            #expect(lit(in: table) == ["word-M\(3 + step)"])
            for _ in 0..<200 where page.front != "word-M\(3 + step)" {
                if fronts.last != page.front { fronts.append(page.front) }
                await page.turn()
            }
            fronts.append(page.front)
        }
        #expect(fronts == ["word-M3", "word-M4", "word-M5"])
    }

    @Test func aChangedOrHiddenDictionaryIsNeverShownFromBefore() async throws {
        let (page, _) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        func text() -> String? { page.browser.reading?.page?.document.decoded.blocks.first?.content?.text }
        #expect(text() == "Mword 3, paragraph 1 of Example Dictionary.")
        try await page.install(DictionariesPageHost.headwords(named: "Revised Dictionary"), id: "words")
        await page.model.refreshNow()
        try await page.settle("the revised entry is shown") { text() == "Mword 3, paragraph 1 of Revised Dictionary." }
        #expect(page.front == "word-M3")
        page.model.setModuleHidden("words", hidden: true)
        try await page.settle("the entry has gone") { page.browser.reading?.page?.place.moduleID != LampExactID("words") && page.commands.itemInFront?.moduleID != LampExactID("words") }
    }

    @Test func aLinkedEntryStaysUntilTheNextIsRead() async throws {
        let (page, table) = try await page()
        defer { page.close() }
        let linked = try await DictionaryArticlePage.read(.init(moduleID: "words", key: "word-T2"), library: page.library)
        page.requests.article = try #require(linked)
        try await page.settle("the linked entry is shown") { page.front == "word-T2" && lit(in: table) == ["word-T2"] }
        #expect(page.requests.article == nil)
        let row = try #require((0..<table.numberOfRows).first { entry($0, in: table)?.id.key.string == "word-T3" })
        page.click(middle(of: row, in: table))
        var fronts: [String?] = []
        for _ in 0..<200 where page.front != "word-T3" {
            fronts.append(page.front)
            await page.turn()
        }
        #expect(page.front == "word-T3")
        // Not the entry that was open before the link.
        #expect(Set(fronts) == ["word-T2"])
    }
}


/// The keyboard, and a click a long way from the entry that is open.
extension DictionaryListTests {
    private func arrow(_ up: Bool, in page: DictionariesPageHost) throws -> NSEvent {
        let key = up ? "\u{F700}" : "\u{F701}"
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: up ? 126 : 125))
    }

    @Test func upAndDownChooseEntriesWhenTheListHasTheKeyboard() async throws {
        let (page, table) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M5")
        defer { page.close() }
        table.allowsKeyboard = { true }
        #expect(page.window.makeFirstResponder(table))
        let clip = try #require(table.enclosingScrollView).contentView
        // Past a letter's heading and back, and on until the list must scroll.
        let on = ["word-M6", "word-N1", "word-N2"] + (3...6).map { "word-N\($0)" }
            + ["O", "P", "Q"].flatMap { letter in (1...6).map { "word-\(letter)\($0)" } }
        let start = clip.bounds.minY
        for (up, keys) in [(false, on), (true, ["word-Q5", "word-Q4"])] {
            for key in keys {
                page.window.sendEvent(try arrow(up, in: page))
                #expect(page.window.firstResponder === table)
                try await page.settle("\(key) is shown") { page.front == key }
                #expect(lit(in: table) == [key])
                let row = try #require((0..<table.numberOfRows).first { entry($0, in: table)?.id.key.string == key })
                #expect(clip.bounds.minY <= table.rect(ofRow: row).minY && table.rect(ofRow: row).maxY <= clip.bounds.maxY)
            }
        }
        #expect(clip.bounds.minY > start)
    }

    @Test(arguments: ["", "hebrew"])
    func aClickFarFromTheOpenEntryDoesNotMoveTheList(scope: String) async throws {
        let saved = scope.isEmpty ? "lampbible://dictionary?module=words&entry=word-B2" : "lampbible://dictionary?module=hebrew&entry=H2"
        let (page, table) = try await page(scope: scope, saved: saved)
        defer { page.close() }
        let scroll = try #require(table.enclosingScrollView), clip = scroll.contentView
        // Well past where the open entry's row is drawn.
        let away = (table.frame.height * 0.8).rounded()
        #expect(away > clip.bounds.maxY + 1_000)
        clip.scroll(to: NSPoint(x: 0, y: away))
        scroll.reflectScrolledClipView(clip)
        await page.turn(5)
        #expect(lit(in: table).isEmpty)
        // Every move, one put right in the same turn too.
        var moves: [CGFloat] = []
        clip.postsBoundsChangedNotifications = true
        let watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
            MainActor.assumeIsolated { moves.append(clip.bounds.minY) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        for down in [120.0, 400.0] {
            let row = try #require((0..<table.numberOfRows).first {
                table.rect(ofRow: $0).minY > away + down && entry($0, in: table) != nil
            })
            let key = try #require(entry(row, in: table)).id.key.string
            page.click(middle(of: row, in: table))
            try await page.settle("the clicked entry is shown") { page.front == key }
            await page.turn(20)
            #expect(lit(in: table) == [key])
        }
        #expect(moves == [])
        #expect(try offset(of: table) == away)
    }
}

/// A long article, which is drawn a part at a time.
extension DictionaryListTests {
    private static let long = #"""
        {"meta":{"schemaVersion":"3.1","id":"long","type":"dictionary","name":"Long Dictionary","keyType":"headword","language":"english"},
         "entries":[{"key":"brief","lemma":"Brief","blocks":[{"type":"paragraph","content":{"text":"A brief entry."}}]},
                    {"key":"lengthy","lemma":"Lengthy","blocks":[\#((0..<60).map { n -> String in
                        #"{"type":"paragraph","id":"p\#(n)","content":{"text":"Paragraph \#(n). \#(String(repeating: "Words upon words. ", count: 50))"}}"#
                    }.joined(separator: ","))]}]}
        """#

    /// What shows of the article, and how tall it is so far.
    private struct Look: Equatable {
        let height: CGFloat, offset: CGFloat, picture: Data
    }

    private func look(at page: DictionariesPageHost) throws -> Look {
        page.window.contentView?.layoutSubtreeIfNeeded()
        let list = page.views(DictionaryEntryTable.Table.self).first?.enclosingScrollView
        let scroll = try #require(page.views(NSScrollView.self).first { $0 !== list && $0.frame.width > 400 })
        let article = try #require(scroll.documentView)
        // All but the scroller, whose knob shortens as the article grows.
        let shown = article.convert(scroll.contentView.bounds, from: scroll.contentView).insetBy(dx: 20, dy: 0)
        let picture = try #require(article.bitmapImageRepForCachingDisplay(in: shown))
        article.cacheDisplay(in: shown, to: picture)
        return Look(height: article.frame.height, offset: scroll.contentView.bounds.minY, picture: try #require(picture.tiffRepresentation))
    }

    /// Each turn's look from the first that `isShown` finds, until all is
    /// drawn and still.
    private func looks(at page: DictionariesPageHost, once isShown: () throws -> Bool) async throws -> [Look] {
        var isIn = false
        for _ in 0..<2_000 where !isIn {
            await page.turn()
            isIn = try isShown()
        }
        try #require(isIn)
        var looks = [try look(at: page)]
        for _ in 0..<60 {
            await page.turn()
            looks.append(try look(at: page))
        }
        return looks
    }

    @Test func aLongEntryIsDrawnAPartToATurnAndNothingOnScreenMoves() async throws {
        let page = try await DictionariesPageHost(scope: "long")
        defer { page.close() }
        try await page.install(Self.long, id: "long")
        await page.show()
        try await page.settle("the brief entry is shown") { page.front == "brief" }
        let table = try #require(page.views(DictionaryEntryTable.Table.self).first)
        page.click(middle(of: table.numberOfRows - 1, in: table))
        let looks = try await looks(at: page) { page.front == "lengthy" }
        let heights = looks.map(\.height)
        #expect(heights == heights.sorted())
        // The first part fills a window, and the rest comes in many. Two can
        // come between one look and the next.
        #expect(heights[0] > 700)
        let steps = zip(heights, heights.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }
        #expect(steps.count > 8 && steps.allSatisfy { $0 < heights[heights.count - 1] / 6 }, "\(heights[0]) \(steps)")
        #expect(looks.allSatisfy { $0.offset == 0 && $0.picture == looks[0].picture })
        // The last paragraph is in, so all is.
        let end = try await DictionaryArticlePage.read(.init(moduleID: "long", key: "lengthy", anchor: "p59"), library: page.library)
        page.requests.article = try #require(end)
        let last = try await self.looks(at: page) { try look(at: page).offset > 0 }
        #expect(last.allSatisfy { $0.height == heights.last })
    }

    @Test func aBlockIsDrawnOnceHoweverOftenTheArticleIsAskedAgain() async throws {
        let page = try await DictionariesPageHost(scope: "long")
        defer { page.close() }
        try await page.install(Self.long, id: "long")
        await page.show()
        try await page.settle("the brief entry is shown") { page.front == "brief" }
        let table = try #require(page.views(DictionaryEntryTable.Table.self).first)
        let rows = try ["brief", "lengthy"].map { key in
            try #require((0..<table.numberOfRows).first { entry($0, in: table)?.id.key.string == key })
        }
        DictionaryArticleStages.blocksDrawn["long"] = 0
        page.click(middle(of: rows[1], in: table))
        _ = try await looks(at: page) { page.front == "lengthy" }
        // Not again for each part that was added.
        #expect(DictionaryArticleStages.blocksDrawn["long"] == 60)
        // Another choice draws its own, and nothing more of this one.
        page.click(middle(of: rows[0], in: table))
        try await page.settle("the brief entry is back") { page.front == "brief" }
        #expect(DictionaryArticleStages.blocksDrawn["long"] == 61)
        // A larger text is drawn anew.
        page.temporary.defaults.set(LampTextScale.commentaryText.defaultValue + 3, forKey: "commentary.fontSize")
        await page.turn(5)
        #expect(DictionaryArticleStages.blocksDrawn["long"] == 62)
    }

    /// The study pane shows one article after another in the same view.
    @Test func anotherReadInTheSameViewIsDrawnAnew() async throws {
        let page = try await DictionariesPageHost()
        defer { page.close() }
        func show(_ name: String) async throws {
            try await page.install(DictionariesPageHost.headwords("same", named: name), id: "same")
            let read = try await DictionaryArticlePage.read(.init(moduleID: "same", key: "word-A1"), library: page.library)
            let view = AnyView(DictionaryArticleView(page: try #require(read)).environmentObject(page.model)
                .environment(StudyPaneState(defaults: page.temporary.defaults)).defaultAppStorage(page.temporary.defaults))
            if let host = page.window.contentView as? NSHostingView<AnyView> {
                host.rootView = view
            } else {
                page.window.contentView = NSHostingView(rootView: view)
                page.window.showOffScreen()
            }
            await page.turn(5)
        }
        DictionaryArticleStages.blocksDrawn["same"] = 0
        try await show("First")
        #expect(DictionaryArticleStages.blocksDrawn["same"] == 4)
        try await show("Second")
        #expect(DictionaryArticleStages.blocksDrawn["same"] == 8)
    }

    @Test func aLinkFarIntoALongEntryLandsAtOnceAndStaysThere() async throws {
        let page = try await DictionariesPageHost(scope: "long")
        defer { page.close() }
        try await page.install(Self.long, id: "long")
        await page.show()
        try await page.settle("the brief entry is shown") { page.front == "brief" }
        func open(_ anchor: String?) async throws {
            let read = try await DictionaryArticlePage.read(.init(moduleID: "long", key: "lengthy", anchor: anchor), library: page.library)
            page.requests.article = try #require(read)
        }
        // How much was drawn as the page moved. By the next look the rest can
        // be in. The last move counts: where scroll bars always show, the
        // first is made before the bar has narrowed the text.
        var landing: (offset: CGFloat, height: CGFloat)?
        let moves = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: nil, queue: nil
        ) { note in
            MainActor.assumeIsolated {
                guard let clip = note.object as? NSClipView, clip.window === page.window,
                      clip.frame.width > 400, clip.bounds.minY > 0, let article = clip.documentView else { return }
                landing = (clip.bounds.minY, article.frame.height)
            }
        }
        defer { NotificationCenter.default.removeObserver(moves) }
        try await open("p40")
        let landed = try await looks(at: page) { try look(at: page).offset > 0 }
        let first = try #require(landing)
        #expect(first.offset == landed[0].offset && first.height < landed[landed.count - 1].height)
        #expect(landed.allSatisfy { $0.offset == landed[0].offset && $0.picture == landed[0].picture })
        // Over the whole article, the same link lands on the same place.
        try await open("p10")
        let earlier = try await looks(at: page) { try look(at: page).offset < landed[0].offset }
        try await open("p40")
        let again = try await looks(at: page) { try look(at: page).offset > earlier[0].offset }
        #expect(again[0].offset == landed[0].offset && again[0].picture == landed[0].picture)
        // And to its top, nothing drawn is taken away.
        try await open(nil)
        let top = try await looks(at: page) { try look(at: page).offset < earlier[0].offset }
        #expect(top.allSatisfy { $0.height == landed[landed.count - 1].height })
    }

    @Test func aLongArticleIsCutAtBlocksAndALandingIsInTheFirstPart() {
        let costs = Array(repeating: DictionaryArticleStages.size / 4, count: 10)
        #expect(DictionaryArticleStages(costs: costs, landing: -1).ends == [4, 8, 10])
        #expect(DictionaryArticleStages(costs: costs, landing: 0).ends == [10])
        #expect(DictionaryArticleStages(costs: costs + costs, landing: 3).ends == [13, 17, 20])
        // A window's worth below it, though a long block comes next.
        #expect(DictionaryArticleStages(costs: [1, 1, 1, 90_000, 1], landing: 1).ends == [4, 5])
        #expect(DictionaryArticleStages(costs: costs, landing: 9).ends == [10])
        #expect(DictionaryArticleStages(costs: [], landing: -1).ends == [0])
        // One too long for a part has its own.
        #expect(DictionaryArticleStages(costs: [1, 90_000, 1, 1], landing: -1).ends == [1, 2, 4])
        let cut = DictionaryArticleStages(costs: costs, landing: -1)
        #expect([0, 4, 5, 8, 10].map(cut.after) == [8, 8, 8, 10, nil])
    }
}

/// The page kept behind another place, and back in view.
extension DictionaryListTests {
    private func place(_ key: String, _ anchor: String? = nil, in page: DictionariesPageHost) async throws -> DictionaryArticlePage {
        let read = try await DictionaryArticlePage.read(.init(moduleID: "long", key: key, anchor: anchor), library: page.library)
        return try #require(read)
    }

    private func article(in page: DictionariesPageHost) throws -> NSScrollView {
        let list = page.views(DictionaryEntryTable.Table.self).first?.enclosingScrollView
        return try #require(page.views(NSScrollView.self).first { $0 !== list && $0.frame.width > 400 })
    }

    private func scroll(_ view: NSScrollView, to y: CGFloat) {
        view.contentView.scroll(to: NSPoint(x: 0, y: y))
        view.reflectScrolledClipView(view.contentView)
    }

    @Test func aPageOutOfViewReadsNothingUntilItIsBack() async throws {
        let (page, _) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        let before = page.browser.inventory, edition = page.browser.edition
        page.requests.isBehind = true
        await page.turn(5)
        // Another source, chosen in another window.
        page.temporary.defaults.set("hebrew", forKey: "dictionaries.scope")
        await page.turn(100)
        #expect(page.browser.edition == edition && page.browser.displayed?.scope == .allDictionaries)
        page.temporary.defaults.set("", forKey: "dictionaries.scope")
        await page.turn(5)
        try await page.install(DictionariesPageHost.headwords("more", named: "Second Dictionary"), id: "more")
        await page.model.refreshNow()
        #expect(page.model.dictionaryInventory != before)
        await page.turn(100)
        #expect(page.browser.inventory == before && page.browser.edition == edition)
        page.requests.isBehind = false
        try await page.settle("the new dictionary is listed") {
            page.browser.inventory == page.model.dictionaryInventory && page.browser.groups.first?.rows.first?.words.count == 2
        }
        try await page.settle("the entry is back") { page.front == "word-M3" }
    }

    /// Left before a long article is all drawn, the rest waits.
    @Test func aLongArticleStopsBeingDrawnOutOfView() async throws {
        let page = try await DictionariesPageHost()
        defer { page.close() }
        try await page.install(DictionariesPageHost.headwords(), id: "words")
        try await page.install(Self.long, id: "long")
        page.temporary.defaults.set("lampbible://dictionary?module=long&entry=lengthy", forKey: "dictionaries.article")
        DictionaryArticleStages.blocksDrawn["long"] = 0
        await page.show()
        while DictionaryArticleStages.blocksDrawn["long"] == 0 { await page.turn(1) }
        page.requests.isBehind = true
        await page.turn(2)
        let drawn = DictionaryArticleStages.blocksDrawn["long", default: 0]
        #expect(drawn < 60, "all of it was drawn before it could be left")
        await page.turn(60)
        #expect(DictionaryArticleStages.blocksDrawn["long"] == drawn)
        page.requests.isBehind = false
        try await page.settle("the rest is drawn") { DictionaryArticleStages.blocksDrawn["long", default: 0] >= 60 }
    }

    @Test func aPageBackInViewIsAsItWasLeft() async throws {
        let page = try await DictionariesPageHost()
        defer { page.close() }
        try await page.install(DictionariesPageHost.headwords(), id: "words")
        try await page.install(Self.long, id: "long")
        page.temporary.defaults.set("lampbible://dictionary?module=long&entry=lengthy", forKey: "dictionaries.article")
        await page.show()
        try await page.settle("the entry is shown") { page.front == "lengthy" }
        await page.turn(60)
        for isLinked in [false, true] {
            if isLinked {
                page.requests.article = try await place("lengthy", "p40", in: page)
                try await page.settle("the link lands") { try! article(in: page).contentView.bounds.minY > 1_000 }
                await page.turn(20)
            }
            let table = try #require(page.views(DictionaryEntryTable.Table.self).first)
            let list = try #require(table.enclosingScrollView), text = try article(in: page)
            scroll(list, to: 900)
            scroll(text, to: 500)
            await page.turn(5)
            let rows = page.browser.rows, edition = page.browser.edition, loads = table.coordinator?.reloads
            let reading = page.browser.reading?.page?.reading
            DictionaryArticleStages.blocksDrawn["long"] = 0
            var changes = 0
            func watch() {
                withObservationTracking { _ = (page.browser.reading, page.browser.rows, page.browser.displayed) } onChange: {
                    MainActor.assumeIsolated { changes += 1 }
                }
            }
            watch()
            for _ in 0..<2 {
                page.requests.isBehind = true
                await page.turn(10)
                page.requests.isBehind = false
                await page.turn(40)
            }
            #expect(changes == 0)
            #expect(page.browser.rows === rows && page.browser.edition == edition && table.coordinator?.reloads == loads)
            #expect(page.browser.reading?.page?.reading == reading)
            #expect(DictionaryArticleStages.blocksDrawn["long"] == 0)
            #expect(list.contentView.bounds.minY == 900 && text.contentView.bounds.minY == 500, "linked: \(isLinked)")
            #expect(page.front == "lengthy")
        }
    }

    @Test func aListThatCouldNotBeReadIsTriedAgainOnReturn() async throws {
        let (page, _) = try await page()
        defer { page.close() }
        let file = try #require(page.browser.catalog?.files[LampExactID("hebrew")])
        let away = file.appendingPathExtension("away")
        try FileManager.default.moveItem(at: file, to: away)
        page.temporary.defaults.set("hebrew", forKey: "dictionaries.scope")
        try await page.settle("the list fails") { page.browser.error != nil }
        page.requests.isBehind = true
        await page.turn(5)
        try FileManager.default.moveItem(at: away, to: file)
        await page.turn(20)
        #expect(page.browser.error != nil)
        page.requests.isBehind = false
        try await page.settle("the list is read") { page.browser.error == nil && page.front == "H1" }
    }

    /// The listing outlives the page, whose own choice of a row does not.
    @Test func aPageMadeOverAListingAlreadyReadChoosesItsEntry() async throws {
        let (page, _) = try await page(saved: "lampbible://dictionary?module=words&entry=word-M3")
        defer { page.close() }
        page.window.contentView = nil
        await page.turn(5)
        await page.show()
        try await page.settle("the entry is shown") { page.front == "word-M3" }
        let table = try #require(page.views(DictionaryEntryTable.Table.self).first)
        #expect(lit(in: table) == ["word-M3"])
    }

    @Test func theSameLinkFollowedAgainLandsAgain() async throws {
        let page = try await DictionariesPageHost(scope: "long")
        defer { page.close() }
        try await page.install(Self.long, id: "long")
        await page.show()
        try await page.settle("the brief entry is shown") { page.front == "brief" }
        page.requests.article = try await place("lengthy", "p40", in: page)
        try await page.settle("the link lands") { try! article(in: page).contentView.bounds.minY > 1_000 }
        await page.turn(20)
        let text = try article(in: page), landed = text.contentView.bounds.minY
        scroll(text, to: 100)
        await page.turn(5)
        #expect(text.contentView.bounds.minY == 100)
        page.requests.article = try await place("lengthy", "p40", in: page)
        await page.turn(20)
        #expect(page.requests.article == nil)
        #expect(text.contentView.bounds.minY == landed)
    }
}
