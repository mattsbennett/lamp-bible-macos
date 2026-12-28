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

    init(scope: String = "", dark: Bool = false, size: CGSize = CGSize(width: 900, height: 640)) async throws {
        library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        temporary.defaults.set(scope, forKey: "dictionaries.scope")
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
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
