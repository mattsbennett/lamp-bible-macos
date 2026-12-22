import AppKit
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// Which window the menu bar reads and a command for the library goes to,
/// and what of the bar is drawn again when that window changes.
@MainActor
struct LampWindowRegistryTests {
    /// A window that says it is on screen without being put there.
    private final class FakeWindow: NSWindow {
        var shown = true
        var minimised = false
        var sheetOf: NSWindow?
        var popoverOf: NSWindow?

        init() {
            super.init(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                       styleMask: [.titled], backing: .buffered, defer: true)
            isReleasedWhenClosed = false
        }

        override var isVisible: Bool { shown && !minimised }
        override var isMiniaturized: Bool { minimised }
        override var sheetParent: NSWindow? { sheetOf }
        override var parent: NSWindow? { get { popoverOf } set { popoverOf = newValue } }
    }

    /// A registry of windows held front to back, one of them key or none.
    @MainActor private final class Desk {
        var key: NSWindow?
        var windows: [NSWindow] = []
        /// Kept here as a window's contents keep theirs.
        var hosts: [CommandPaletteWindows.Host] = []
        let notifications = NotificationCenter()
        lazy var registry = CommandPaletteWindows.Registry(
            keyWindow: { [unowned self] in key }, windows: { [unowned self] in windows }, notifications: notifications
        )

        func open(_ kind: LampMenuContext.Window) -> (FakeWindow, CommandPaletteWindows.Host) {
            let window = FakeWindow(), host = CommandPaletteWindows.Host(kind: kind)
            windows.insert(window, at: 0)
            hosts.append(host)
            registry.register(host, in: window)
            return (window, host)
        }

        func bringForward(_ window: NSWindow, key isKey: Bool = true) {
            windows.removeAll { $0 === window }
            windows.insert(window, at: 0)
            key = isKey ? window : nil
            notifications.post(name: isKey ? NSWindow.didBecomeKeyNotification : NSWindow.didChangeOcclusionStateNotification,
                               object: window)
        }
    }

    // MARK: - The window in front

    @Test func theKeyWindowIsReadElseTheFrontmostRegistered() {
        let desk = Desk()
        #expect(desk.registry.front == nil)
        let (first, firstHost) = desk.open(.library)
        let (second, secondHost) = desk.open(.library)
        let (writing, writingHost) = desk.open(.writing)
        for (window, host) in [(first, firstHost), (writing, writingHost), (second, secondHost)] {
            desk.bringForward(window)
            #expect(desk.registry.front === host)
        }
        // Key without being frontmost.
        desk.key = first
        desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: first)
        #expect(desk.registry.front === firstHost)
        // Settings doesn't register, and leaves the bar on the window behind it.
        desk.bringForward(FakeWindow())
        #expect(desk.registry.front === secondHost)
        // Nothing is key in the measuring copy, or in an app behind another.
        desk.bringForward(writing, key: false)
        #expect(desk.registry.front === writingHost)
    }

    @Test func aSheetOrPopoverIsItsWindows() {
        let desk = Desk()
        let (behind, behindHost) = desk.open(.library)
        let (front, frontHost) = desk.open(.library)
        let popover = FakeWindow(), sheet = FakeWindow()
        popover.popoverOf = behind
        sheet.sheetOf = front
        for (window, host) in [(popover, behindHost), (sheet, frontHost)] {
            desk.key = window
            desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: window)
            #expect(desk.registry.front === host)
            #expect(desk.registry.frontmostLibrary() === host)
        }
    }

    @Test func aWindowClosedOrMinimisedIsNotInFront() {
        let desk = Desk()
        let (behind, behindHost) = desk.open(.library)
        let (front, frontHost) = desk.open(.writing)
        desk.bringForward(front)
        #expect(desk.registry.front === frontHost)
        // Said while it is still key and on screen.
        desk.notifications.post(name: NSWindow.willCloseNotification, object: front)
        #expect(desk.registry.front === behindHost)
        front.shown = false
        desk.key = nil
        desk.notifications.post(name: NSWindow.didChangeOcclusionStateNotification, object: front)
        #expect(desk.registry.front === behindHost)

        behind.minimised = true
        desk.notifications.post(name: NSWindow.didMiniaturizeNotification, object: behind)
        #expect(desk.registry.front == nil)
        // Still where a command for the library goes.
        #expect(desk.registry.frontmostLibrary() === behindHost)

        // Opened again, the same window is read again.
        front.shown = true
        desk.bringForward(front)
        #expect(desk.registry.front === frontHost)
    }

    @Test func aCommandForTheLibraryPassesOverOtherWindows() {
        let desk = Desk()
        let (minimised, _) = desk.open(.library)
        minimised.minimised = true
        let (_, library) = desk.open(.library)
        for kind in [LampMenuContext.Window.writing, .bookReader, .slideStudio] {
            desk.bringForward(desk.open(kind).0)
            #expect(desk.registry.front?.kind == kind)
            #expect(desk.registry.frontmostLibrary() === library)
        }
    }

    @Test func aHostLeavesWithItsWindow() {
        let desk = Desk()
        weak var gone: CommandPaletteWindows.Host?
        let window = FakeWindow()
        desk.windows = [window]
        autoreleasepool {
            let host = CommandPaletteWindows.Host(kind: .library)
            gone = host
            desk.registry.register(host, in: window)
            #expect(desk.registry.front === host)
            // Moved to another window, it is no longer the first one's.
            let next = FakeWindow()
            desk.registry.register(host, in: next)
            #expect(desk.registry.host(of: window) == nil)
            #expect(desk.registry.front == nil)
            desk.registry.register(host, in: window)
        }
        #expect(gone == nil)
        #expect(desk.registry.front == nil)
        #expect(desk.registry.frontmostLibrary() == nil)
    }

    @Test func aWindowRegistersItselfAndIsLetGoWithItsContents() {
        weak var host: CommandPaletteWindows.Host?
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        autoreleasepool {
            window.contentView = NSHostingView(rootView: Text("John 11").modifier(RegistersWindow(.bookReader)))
            window.contentView?.layoutSubtreeIfNeeded()
            host = CommandPaletteWindows.registry.host(of: window)
            #expect(host?.kind == .bookReader)
            window.contentView = nil
            window.close()
        }
        #expect(CommandPaletteWindows.registry.host(of: window) == nil)
        #expect(host == nil)
    }

    // MARK: - What the library is asked for

    @Test func theLastOfSeveralRoutesIsFollowedInItsTurn() {
        var commands = PendingLibraryCommands()
        commands.request(.route(.section(.books)))
        commands.request(.palette)
        commands.request(.route(.passageField))
        #expect(commands.takeReady(interfaceMounted: false, sheetAttached: false).isEmpty)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) == [.palette, .route(.passageField)])
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false).isEmpty)
    }

    /// Going elsewhere would take the sheet away with what is typed in it.
    @Test func aRouteWaitsBehindASheetAndSaysSo() {
        var commands = PendingLibraryCommands()
        var beeps = 0
        commands.request(.route(.section(.search)), sheetAttached: true) { beeps += 1 }
        #expect(beeps == 1)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: true).isEmpty)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) == [.route(.section(.search))])
        #expect(beeps == 1)
    }

    // MARK: - Go's places

    @available(macOS 15, *)
    private func rows(_ menu: NSMenu) -> [NSMenuItem] {
        menu.update()
        return menu.items
    }

    @Test(arguments: [true, false]) func goHoldsThePlacesAsTheModelHasThem(aiEnabled: Bool) throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.go.")
        defer { temporary.remove() }
        temporary.defaults.set(aiEnabled, forKey: AIFeatures.key)
        let desk = Desk()
        let (window, host) = desk.open(.library)
        host.place = .books
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: GoPlaces(windows: desk.registry).defaultAppStorage(temporary.defaults))
        var context = LampMenuContext()
        context.window = .library
        context.place = .books
        context.aiEnabled = aiEnabled
        let go = try #require(LampMenuBar.menus(context).first { $0.title == "Go" }).items
        let places = Array(go.drop { !$0.id.hasPrefix("go.place.") })
        #expect(rows(menu).map(LampMeasure.MenuRow.init).map { $0.isHeading ? .heading : $0.isSeparator ? .separator : .choice }
            == places.map(\.kind))
        let live = rows(menu).filter { !$0.isSeparatorItem }
        #expect(live.map(\.title) == places.filter { $0.kind != .separator }.map(\.title))
        #expect(live.filter { $0.state == .on }.map(\.title) == ["Books"])
        #expect(live.contains { $0.title == "Chats" } == aiEnabled)
        #expect(live.filter { !$0.keyEquivalent.isEmpty }.map(\.title) == ["Search"])
        #expect(live.first { $0.title == "Search" }?.keyEquivalent.lowercased() == "f")
    }

    /// The check follows the window in front and its place, drawing the list
    /// once for each, and nothing for what the list doesn't read.
    @Test func onlyAChangeOfPlaceDrawsTheListAgain() async {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (first, firstHost) = desk.open(.library)
        let (second, secondHost) = desk.open(.library)
        let (writing, _) = desk.open(.writing)
        firstHost.place = .reader
        secondHost.place = .books
        desk.bringForward(first)
        let temporary = TemporaryDefaults("lamp.menu.drawn.")
        defer { temporary.remove() }
        let menu = NSHostingMenu(rootView: GoPlaces(windows: desk.registry).defaultAppStorage(temporary.defaults))
        func marked() -> [String] { rows(menu).filter { $0.state == .on }.map(\.title) }
        #expect(marked() == ["Reader"])

        func drawn(_ change: () -> Void) async -> Int {
            func settle() async {
                for _ in 0..<5 {
                    menu.update()
                    await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
                }
            }
            await settle()
            let before = LampMeasure.menuRedraws["Go’s places", default: 0]
            change()
            await settle()
            return LampMeasure.menuRedraws["Go’s places", default: 0] - before
        }
        // A reader tab brings its own study pane, which the list doesn't read.
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        #expect(await drawn { firstHost.pane = pane } == 0)
        #expect(await drawn { secondHost.place = .writing } == 0)
        // Nor any other setting the app writes.
        #expect(await drawn { temporary.defaults.set(1, forKey: "lamp.unrelated") } == 0)
        #expect(marked() == ["Reader"])
        #expect(await drawn { firstHost.place = .search } == 1)
        #expect(marked() == ["Search"])
        #expect(await drawn { desk.bringForward(second) } == 1)
        #expect(marked() == ["Writing"])
        #expect(await drawn { desk.bringForward(writing) } == 1)
        #expect(marked() == [])
    }

    // MARK: - The source

    private func source(_ file: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/\(file)"), encoding: .utf8)
    }

    /// Whatever the bar itself reads builds all of it again when it changes.
    @Test func theBarItselfReadsNothingThatChanges() throws {
        let commands = try source("App/LampBibleCommands.swift")
        let start = try #require(commands.range(of: "struct LampBibleCommands: Commands {")).upperBound
        let bar = commands[start...].components(separatedBy: "\n}\n")[0]
        let wrappers = bar.matches(of: #/@\w+(?:\(\\\.\w+\))? private var/#).map { String($0.output) }
        #expect(wrappers == [#"@Environment(\.openWindow) private var"#])
        #expect(!bar.contains("CommandPaletteWindows.registry"))
    }

    @Test func everyWindowWithCommandsRegisters() throws {
        let app = try source("App/LampBibleMacApp.swift")
        for (view, kind) in [
            ("StandaloneBookReaderView(request:", ".bookReader"), ("WritingEditorWindow(request:", ".writing"),
            ("SlideStudioView(request:", ".slideStudio"),
        ] {
            let made = try #require(app.components(separatedBy: view).dropFirst().first)
            #expect(made.components(separatedBy: ".environmentObject")[0].contains(".modifier(RegistersWindow(\(kind)))"), "\(view)")
        }
    }

    /// The palette names its commands from the menus' rows, and each row it
    /// asks for is one they have.
    @Test func thePaletteNamesItsCommandsAsTheMenusDo() throws {
        let root = try source("Library/LibraryRootView.swift")
        let start = try #require(root.range(of: "private func paletteCommands()")).upperBound
        let commands = root[start...].components(separatedBy: "\n    }\n")[0]
        #expect(!commands.contains("title:"))
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.aiEnabled = true
        let menu = LampMenuBar.rows(context)
        let ids = commands.matches(of: #/row: menu\["([^"\\]+)"\]/#).map { String($0.output.1) }
        #expect(ids.count == 10)
        for id in ids { #expect(menu[id] != nil, "\(id)") }
        for tool in LampStudyPane.Tool.allCases { #expect(menu["study.tool.\(tool.rawValue)"] != nil) }

        let back = try #require(CommandPaletteItem(id: "back", row: menu["go.back"], systemImage: "", keywords: ["History"]) { _ in })
        #expect(back.title == "Back")
        #expect(back.keywords == ["Back in Reading History", "Go Back", "History"])
        context.aiEnabled = false
        let off = LampMenuBar.rows(context)["view.readerChat"]
        #expect(CommandPaletteItem(id: "chat", row: off, systemImage: "") { _ in } == nil)
    }
}
