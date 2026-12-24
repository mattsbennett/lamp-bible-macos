import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// What a search of the Help menu finds by a command's other names, and what
/// choosing it does.
@MainActor
struct HelpSearchTests {
    /// A window in front, the menu Go as Lamp draws it, and what was asked of either.
    @MainActor private final class Desk {
        /// A window that says it is on screen without being put there.
        private final class ShownWindow: NSWindow { override var isVisible: Bool { true } }

        let host: CommandPaletteWindows.Host
        let window: NSWindow = ShownWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                                           styleMask: .borderless, backing: .buffered, defer: true)
        let notifications = NotificationCenter()
        /// What has the keys in place of the window.
        var key: NSWindow? {
            didSet { notifications.post(name: NSWindow.didBecomeKeyNotification, object: key ?? window) }
        }
        var aiEnabled = true
        var beeps = 0
        var steps: [CommandPaletteWindows.Host.Step] = []
        /// Work left for when the menus have closed.
        var later: [@MainActor () -> Void] = []
        let bar = NSMenu()
        private let view = UUID()
        lazy var registry = CommandPaletteWindows.Registry(
            keyWindow: { [unowned self] in key ?? window }, windows: { [unowned self] in [window] }, notifications: notifications
        )
        lazy var search = HelpSearch(
            windows: registry, bar: { [unowned self] in bar }, aiEnabled: { [unowned self] in aiEnabled },
            beep: { [unowned self] in beeps += 1 }, onceMenusClose: { [unowned self] in later.append($0) }
        )

        init(_ kind: LampMenuContext.Window = .library) {
            host = .init(kind: kind)
            host.place = .reader
            window.isReleasedWhenClosed = false
            registry.register(host, in: window)
            let go = NSMenuItem(title: "Go", action: nil, keyEquivalent: "")
            go.submenu = NSHostingMenu(rootView: Group { GoSteps(windows: registry); ReadingHistoryMenu(windows: registry) })
            bar.addItem(go)
            notifications.addObserver(forName: .lampStep, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    if let step = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step { self?.steps.append(step) }
                }
            }
        }

        func show(_ step: LampMenuContext.Step, previous: Bool = true, next: Bool = true) async {
            let ends = LampMenuContext.Ends(previous: previous, next: next)
            host.publish(.init(step, ends, bibleBooks: step == .chapter ? ends : .init()), by: view)
            await turn()
        }

        func turn() async {
            for _ in 0..<3 {
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
        }

        /// As the system asks: away from the main thread, its answer told from any.
        func find(_ words: String, limit: Int = 15) async -> [(titles: [String], item: Any)] {
            let search = search
            return await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    search.searchForItems(withSearch: words, resultLimit: limit) { items in
                        continuation.resume(returning: items.map { (search.localizedTitles(forItem: $0), $0) })
                    }
                }
            }
        }

        func choose(_ item: Any) async {
            search.performAction(forItem: item)
            await turn()
            let work = later
            later = []
            work.forEach { $0() }
            await turn()
        }
    }

    private func matches(_ words: String) -> (String) -> Bool {
        { name in
            NSApplication.shared.searchString(
                words, inUserInterfaceItemString: name, range: NSRange(location: 0, length: (name as NSString).length),
                found: nil
            )
        }
    }

    private func everyRow(_ context: LampMenuContext) -> [LampMenuItem] {
        LampMenuBar.menus(context).flatMap(\.items).flatMap(\.flattened)
    }

    @Test func anOldNameFindsTheRowAndChoosingItRunsIt() async throws {
        let desk = Desk()
        await desk.show(.chapter)
        let found = await desk.find("Previous Book")
        #expect(found.map(\.titles) == [["Go", "Previous Bible Book"]])
        let item = try #require(found.first).item
        await desk.choose(item)
        #expect(desk.steps == [.bibleBook(forward: false)])
        #expect(desk.beeps == 0)

        // Off, it does nothing.
        await desk.show(.chapter, previous: false)
        await desk.choose(item)
        #expect(desk.steps.count == 1 && desk.beeps == 1)
        #expect(await desk.find("nothing Lamp has").isEmpty)
        #expect(await desk.find(" ").isEmpty)
    }

    /// The pair is found by what it steps in any place, under its name there.
    @Test func aStepNotShowingFindsTheOneThatIs() async throws {
        let desk = Desk()
        for (step, name) in [(LampMenuContext.Step.chapter, "Next Chapter"), (.section, "Next Section")] {
            await desk.show(step)
            for other in LampMenuContext.Step.allCases where other != .none && other != step {
                #expect(await desk.find("next \(other.rawValue.lowercased())").map(\.titles) == [["Go", name]])
            }
        }
        // Found, and the place then changed: the row has another title.
        let item = try #require(await desk.find("Next Entry").first).item
        await desk.show(.writing)
        await desk.choose(item)
        #expect(desk.steps == [.pair(forward: true)])
    }

    /// While Help is open its search field may have the keys, and the rows of
    /// the window under it are off.
    @Test func aRowIsNamedForTheWindowInFrontAndRunOnceItHasTheKeysAgain() async throws {
        let desk = Desk()
        await desk.show(.chapter)
        let menu = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        menu.isReleasedWhenClosed = false
        desk.key = menu
        #expect(desk.registry.front === desk.host && desk.registry.steps == nil)
        let item = try #require(await desk.find("Next Section").first)
        #expect(item.titles == ["Go", "Next Chapter"])
        desk.search.performAction(forItem: item.item)
        await desk.turn()
        #expect(desk.steps.isEmpty && desk.beeps == 0 && desk.later.count == 1)
        desk.key = nil
        await desk.turn()
        desk.later.forEach { $0() }
        #expect(desk.steps == [.pair(forward: true)])
    }

    /// A menu's rows are as they were until it opens, or is asked to fill itself in.
    @Test func aMenuNotOpenedSinceIsBroughtUpToDate() async throws {
        final class Filling: NSObject, NSMenuDelegate {
            var isOn = false
            var chosen = 0
            @objc func choose(_ sender: Any?) { chosen += 1 }
            func menuNeedsUpdate(_ menu: NSMenu) {
                menu.removeAllItems()
                menu.autoenablesItems = false
                let row = menu.addItem(withTitle: "Previous Bible Book", action: #selector(choose), keyEquivalent: "")
                row.target = self
                row.isEnabled = isOn
            }
        }
        let desk = Desk(), filling = Filling(), go = NSMenu(title: "Go")
        await desk.show(.chapter)
        filling.menuNeedsUpdate(go)
        go.delegate = filling
        desk.bar.items[0].submenu = go
        let item = try #require(await desk.find("Previous Book").first).item
        await desk.choose(item)
        #expect((filling.chosen, desk.beeps) == (0, 1))
        filling.isOn = true
        await desk.choose(item)
        #expect((filling.chosen, desk.beeps) == (1, 1))
    }

    @Test func aListAnswersWithItsRows() async throws {
        let desk = Desk()
        await desk.show(.chapter)
        // Back and Forward were "in Reading History", and are found on or off.
        let pair = [["Go", "Back"], ["Go", "Forward"]]
        #expect(await desk.find("History").map(\.titles) == pair)
        #expect(await desk.find("History", limit: 1).count == 1)
        desk.host.visits = [
            .init(location: .typed(reference: 43_011_001, through: 43_011_001, in: "BSB"), title: "John 11"),
            .init(location: .typed(reference: 19_023_001, through: 19_023_001, in: "BSB"), title: "Psalm 23"),
        ]
        await desk.turn()
        #expect(await desk.find("history").map(\.titles) == pair + [
            ["Go", "Reading History", "John 11"], ["Go", "Reading History", "Psalm 23"], ["Go", "Reading History", "Clear History"],
        ])
    }

    @Test func everyOtherNameFindsItsRow() {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.aiEnabled = true
        context.readingHistory = [.init(id: "0", title: "John 11")]
        context.writing = .init(id: "measured")
        for row in everyRow(context) {
            for name in row.formerNames {
                let found = LampMenuBar.found(name, in: context, matches: matches(name))
                let titles = row.items.isEmpty ? [row.title]
                    : row.items.flatMap(\.flattened).filter { $0.isEnabled && $0.items.isEmpty && $0.title != "" && $0.kind != .heading }
                        .map(\.title)
                #expect(Set(found.map(\.title)).isSuperset(of: titles), "\(name)")
            }
        }
        // The system lists a row whose title answers.
        #expect(LampMenuBar.found("New Read", in: context, matches: matches("New Read")).map(\.title) == ["New Window", "New Tab"])
        #expect(LampMenuBar.found("New", in: context, matches: matches("New")).isEmpty)
        #expect(LampMenuBar.found("Show Commentary", in: context, matches: matches("Show Commentary")).map(\.title) == ["Commentary"])
        // The editor's Done, by the name of its row.
        #expect(LampMenuBar.found("Done", in: context, matches: { _ in false }).map(\.menus) == [["Writing"]])
    }

    @Test func withAIOffNoChatIsFound() async {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        for (isOn, titles) in [(true, ["Show Reader Chat"]), (false, [])] {
            context.aiEnabled = isOn
            for words in ["Reader Chat", "Hide Reader Chat", "chat"] {
                let found = LampMenuBar.found(words, in: context, matches: matches(words))
                #expect(found.map(\.title) == (words == "chat" ? [] : titles), "\(words)")
            }
        }
        let desk = Desk()
        for isOn in [true, false] {
            desk.aiEnabled = isOn
            #expect(desk.search.context.aiEnabled == isOn)
            for words in ["Chat", "Assistant"] { #expect(await desk.find(words).isEmpty) }
            #expect(await desk.find("Hide Writing Assistant").map(\.titles) == (isOn ? [["View", "Show Writing Assistant"]] : []))
        }
    }

    @Test func theAppRegistersTheSearchAsItStarts() throws {
        let app = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/App/LampBibleMacApp.swift"), encoding: .utf8)
        let launched = try #require(app.components(separatedBy: "func applicationDidFinishLaunching(").dropFirst().first)
        #expect(launched.components(separatedBy: "\n    }\n")[0]
            .contains("NSApp.registerUserInterfaceItemSearchHandler(HelpSearch.shared)"))
    }
}
