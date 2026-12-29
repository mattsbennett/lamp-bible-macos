import AppKit
import AVFoundation
import Combine
import LampCore
import LampModuleKit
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
        var attached: NSWindow?
        /// What it was asked for, in order.
        var asked: [String] = []

        init() {
            super.init(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                       styleMask: [.titled], backing: .buffered, defer: true)
            isReleasedWhenClosed = false
        }

        override var isVisible: Bool { shown && !minimised }
        override var isMiniaturized: Bool { minimised }
        override var sheetParent: NSWindow? { sheetOf }
        override var parent: NSWindow? { get { popoverOf } set { popoverOf = newValue } }
        override var attachedSheet: NSWindow? { attached }
        override func makeKeyAndOrderFront(_ sender: Any?) { asked.append("key") }
        // Not the window's own: it runs the main loop for as long as the button
        // shows pressed, under the tests running beside this one.
        override func performClose(_ sender: Any?) { asked.append("close") }
        override func close() {
            asked.append("closed outright")
            super.close()
        }
        override func deminiaturize(_ sender: Any?) {
            asked.append("restore")
            minimised = false
        }
    }

    /// A registry of windows held front to back, one of them key or none.
    @MainActor private final class Desk {
        var key: NSWindow?
        var windows: [NSWindow] = []
        /// Kept here as a window's contents keep theirs.
        var hosts: [CommandPaletteWindows.Host] = []
        let notifications: NotificationCenter
        var now = Date(timeIntervalSinceReferenceDate: 0)
        /// Work left for the next turn.
        var later: [@MainActor () -> Void] = []
        /// The key press being answered.
        var event: NSEvent?
        lazy var registry = CommandPaletteWindows.Registry(
            keyWindow: { [unowned self] in key }, windows: { [unowned self] in windows }, notifications: notifications,
            now: { [unowned self] in now }, nextTurn: { [unowned self] in later.append($0) },
            closeKeyWindow: { [unowned self] in
                closes += 1
                return canClose
            },
            event: { [unowned self] in event },
            beep: { [unowned self] in beeps += 1 }, readingAloud: readingAloud, caret: caret, shelf: shelf
        )
        let caret = EditorWithCaret()
        /// Set before the registry is first asked for, by a test that lists anything.
        var shelf: MenuShelf?
        /// The Readers reading aloud, in any of these windows.
        let readingAloud = ReadingAloud()
        /// How often the window that has the keys was to close, and whether it could.
        var closes = 0
        var canClose = true
        var beeps = 0
        /// Each command posted, with the window it named.
        var posted: [(command: PendingLibraryCommands.Command?, window: NSWindow?)] = []
        private var watch: AnyCancellable?

        init(notifications: NotificationCenter = NotificationCenter()) {
            self.notifications = notifications
            watch = notifications.publisher(for: .lampLibraryCommand).sink { [unowned self] note in
                posted.append((note.userInfo?["command"] as? PendingLibraryCommands.Command, note.object as? NSWindow))
            }
        }

        func turn() {
            let work = later
            later = []
            work.forEach { $0() }
        }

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

    @Test func aWindowFreedWithItsContentsStillInItIsLetGo() async {
        weak var gone: NSWindow?
        autoreleasepool {
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                                  styleMask: .titled, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Text("John 11").modifier(RegistersWindow(.bookReader)))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(CommandPaletteWindows.registry.host(of: window) != nil)
            gone = window
            window.close()
        }
        // AppKit lets go of a closed window some turns later.
        for _ in 0..<500 where gone != nil {
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        #expect(gone == nil)
    }

    // MARK: - Sending a command to the library

    @Test func aCommandBringsTheLibraryForwardUnlessItHasTheKeys() {
        let desk = Desk()
        let (library, host) = desk.open(.library)
        let (writing, writingHost) = desk.open(.writing)
        desk.bringForward(library)
        desk.registry.send(.palette) { Issue.record("a window was opened") }
        #expect(library.asked == [])

        desk.bringForward(writing)
        #expect(desk.registry.front === writingHost)
        // Come forward without becoming key, which nothing announces.
        desk.windows = [library, writing]
        desk.key = nil
        desk.registry.send(.route(.section(.books))) { Issue.record("a window was opened") }
        #expect(library.asked == ["key"])
        #expect(desk.registry.front === host)

        library.asked = []
        library.minimised = true
        desk.registry.send(.palette) { Issue.record("a window was opened") }
        #expect(library.asked == ["restore", "key"])
        #expect(desk.posted.map(\.command) == [.palette, .route(.section(.books)), .palette])
        #expect(desk.posted.allSatisfy { $0.window === library })
    }

    /// Typed at a popover left with the keys, the palette's words would go
    /// into it.
    @Test func thePaletteTakesTheKeysFromAPopoverAndNotFromASheet() {
        let desk = Desk()
        let (library, _) = desk.open(.library)
        let popover = FakeWindow()
        popover.popoverOf = library
        desk.key = popover
        desk.registry.send(.route(.passageField)) {}
        #expect(library.asked == [])
        desk.registry.send(.palette) {}
        #expect(library.asked == ["key"])
        desk.registry.send(.route(.section(.books))) {}
        #expect(library.asked == ["key", "key"])

        library.asked = []
        let sheet = FakeWindow()
        sheet.sheetOf = library
        library.attached = sheet
        desk.key = sheet
        desk.registry.send(.palette) {}
        desk.registry.send(.route(.section(.books))) {}
        #expect(library.asked == [])
        #expect(desk.posted.count == 5)
    }

    @Test func commandsWithNoLibraryOpenOneWindowWhichTakesTheLast() {
        let desk = Desk()
        var opened = 0
        func send(_ command: PendingLibraryCommands.Command) { desk.registry.send(command) { opened += 1 } }
        send(.route(.passageField))
        desk.now += 4
        send(.palette)
        #expect(opened == 1)
        // Another kind of window leaves it for the library's.
        _ = desk.open(.writing)
        let (library, _) = desk.open(.library)
        #expect(desk.posted.isEmpty, "said before its receiver was listening")
        desk.turn()
        #expect(desk.posted.map(\.command) == [.palette])
        #expect(desk.posted.first?.window === library)
        // Taken once.
        _ = desk.open(.library)
        desk.turn()
        #expect(desk.posted.count == 1)
    }

    /// Its copies may be all there is of what was typed, so a palette or a
    /// place asked for as well takes neither its turn nor its window.
    @Test func recoveryCopiesAskedForWithNoLibraryAreShownBesideTheLastCommand() {
        let recovery = PendingLibraryCommands.Command.recovery, books = PendingLibraryCommands.Command.route(.section(.books))
        for (sent, taken) in [
            ([recovery, .palette], [recovery, .palette]), ([.palette, books, recovery], [books, recovery]),
            ([recovery, .palette, recovery, books], [recovery, books]),
        ] {
            let desk = Desk()
            var opened = 0
            for command in sent { desk.registry.send(command) { opened += 1 } }
            #expect(opened == 1)
            let (library, _) = desk.open(.library)
            desk.turn()
            #expect(desk.posted.map(\.command) == taken)
            #expect(desk.posted.allSatisfy { $0.window === library })
        }
    }

    /// A row of the history chosen as the last library window goes has no
    /// window to go to. Kept, it would be taken for one that is opening, and
    /// the next command would wait for that.
    @Test func aCommandForAnOpenLibraryIsDroppedWithNone() {
        let desk = Desk()
        var opened = 0
        desk.registry.sendIfOpen(.route(.history(forward: false)))
        desk.registry.send(.palette) { opened += 1 }
        #expect(opened == 1)
        // Nor does it take the place of what a window is opening for.
        desk.registry.sendIfOpen(.route(.history(forward: true)))
        _ = desk.open(.library)
        desk.turn()
        #expect(desk.posted.map(\.command) == [.palette])
    }

    @Test func aCommandNoWindowCameForGoesStale() {
        let desk = Desk()
        var opened = 0
        desk.registry.send(.palette) { opened += 1 }
        desk.now += 5
        desk.registry.send(.palette) { opened += 1 }
        #expect(opened == 2)
        desk.now += 5
        _ = desk.open(.library)
        desk.turn()
        #expect(desk.posted.isEmpty)
    }

    /// The window a library's contents are in, its interface mounted or not.
    @Observable fileprivate final class Library {
        var isMounted = false
        var paletteScope: CommandPaletteScope?
        var makingPlan = false
        var importer = false
        var studyImporter = false
        var place: LampLibraryPlace = .reader

        func go(_ route: LibraryRoute) {
            went.append(route)
            if case .writing = route { place = .writing }
            if route == .newReadingPlan {
                place = .plans
                makingPlan = true
            }
        }

        var showsRecovery = false
        var showsChanges = false
        var went: [LibraryRoute] = []
        var fieldsClosed = 0
        var isChoosingPassage = false
        var hasUnsavedNote = false
        var asksToKeep = 0
        var historiesCleared = 0
        var beeps = 0
    }

    private struct LibraryContents: View {
        let library: Library
        let pane: StudyPaneState
        var tabs: TabbedPlaces?
        var link: ReaderScrollLink?

        var body: some View {
            @Bindable var library = library
            ZStack {
                if library.place == .plans { Text("Plans") } else { Text(library.place.rawValue) }
                tabs
            }
            .newReadingPlanSheet(isPresented: $library.makingPlan)
            .modifier(LibraryCommandReceiver(
                interfaceMounted: library.isMounted, showingRecoveryCopies: $library.showsRecovery, pane: pane, readers: nil,
                scrollLink: link,
                paletteScope: $library.paletteScope, place: library.place,
                go: library.go, closePassageField: {
                    library.fieldsClosed += 1
                    defer { library.isChoosingPassage = false }
                    return library.isChoosingPassage
                },
                keepWindow: { _ in
                    library.asksToKeep += 1
                    return library.hasUnsavedNote
                },
                showNote: { _, _ in },
                clearHistory: { library.historiesCleared += 1 },
                isMakingPlan: $library.makingPlan, showingImporter: $library.importer,
                showingStudyDataImporter: $library.studyImporter, beep: { library.beeps += 1 }
            ))
        }
    }

    /// Accept SwiftUI's sheet without ordering a window onto the screen.
    private final class SheetWindow: NSWindow {
        private var presented: NSWindow?
        private var completion: ((NSApplication.ModalResponse) -> Void)?
        override var attachedSheet: NSWindow? { presented }
        override var isVisible: Bool { true }
        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            presented = sheetWindow
            completion = handler
        }
        override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
            presented = nil
            let done = completion
            completion = nil
            done?(returnCode)
        }
    }

    @Test func planSheetSurvivesAPinAndALink() async throws {
        let root = try source("Library/LibraryRootView.swift")
        let today = try source("Library/TodayView.swift")
        #expect(root.contains("TodayView(\n                isMakingPlan: $isMakingPlan"))
        #expect(today.contains("@Binding var isMakingPlan: Bool"))
        #expect(!today.contains("NewReadingPlanSheet("))
        #expect(root.contains(".newReadingPlanSheet(isPresented: $isMakingPlan)\n        .sheet(isPresented: $showingRecoveryCopies)"))
        let temporary = TemporaryDefaults("lamp.planSheet.")
        defer { temporary.remove() }
        let library = Library()
        library.isMounted = true
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let window = SheetWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1100, height: 800),
                                 styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let view = NSHostingView(rootView: LibraryContents(library: library, pane: pane)
            .defaultAppStorage(temporary.defaults).transaction { $0.disablesAnimations = true })
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        await turns(view)
        NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                        userInfo: ["command": PendingLibraryCommands.Command.route(.newReadingPlan)])
        await turns(view)
        let sheet = try #require(window.attachedSheet)
        let pin = LampPinnedItem.writing(moduleID: "module", id: "id", title: "Morning")
        library.place = .books
        NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                        userInfo: ["command": PendingLibraryCommands.Command.route(.study(.pin(pin)))])
        await turns(view)
        // It would have taken the sheet's own view away.
        #expect(!library.went.contains(.study(.pin(pin))) && library.beeps == 1)
        #expect(CommandPaletteWindows.registry.host(of: window)?.place == .books)
        #expect(window.attachedSheet === sheet)
        library.go(try #require(LibraryRoute(macLink: LampMacLink.writing("another").url)))
        await turns(view)
        #expect(CommandPaletteWindows.registry.host(of: window)?.place == .writing)
        #expect(window.attachedSheet === sheet)
        library.makingPlan = false
        await turns(view)
        #expect(window.attachedSheet == nil)
        NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                        userInfo: ["command": PendingLibraryCommands.Command.palette])
        #expect(library.paletteScope == .everything && library.beeps == 1)
        #expect(!library.went.contains(.study(.pin(pin))))
    }

    @Test func recoveryWaitsForEachImporterBindingToClear() async throws {
        let temporary = TemporaryDefaults("lamp.recoveryWait.")
        defer { temporary.remove() }
        for key in [\Library.importer, \.studyImporter] {
            let library = Library()
            library.isMounted = true
            let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
            let window = FakeWindow()
            let view = NSHostingView(rootView: LibraryContents(library: library, pane: pane))
            window.contentView = view
            defer { window.contentView = nil; window.close() }
            await turns(view)
            library[keyPath: key] = true
            await turns(view)
            NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                            userInfo: ["command": PendingLibraryCommands.Command.recovery])
            NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
            await turns(view)
            #expect(!library.showsRecovery)
            library[keyPath: key] = false
            await turns(view)
            #expect(library.showsRecovery)
        }
    }

    @Test func aLibraryWindowFollowsTheCommandsThatNameIt() async throws {
        let temporary = TemporaryDefaults("lamp.menu.receiver.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        func open() -> (NSWindow, Library) {
            let library = Library()
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LibraryContents(library: library, pane: pane))
            window.contentView?.layoutSubtreeIfNeeded()
            return (window, library)
        }
        let (window, library) = open()
        let (other, another) = open()
        defer { for window in [window, other] { window.contentView = nil; window.close() } }
        func post(_ command: PendingLibraryCommands.Command) {
            NotificationCenter.default.post(name: .lampLibraryCommand, object: window, userInfo: ["command": command])
        }
        #expect(CommandPaletteWindows.registry.host(of: window)?.place == .reader)
        post(.route(.section(.books)))
        #expect(library.went == [])
        library.isMounted = true
        another.isMounted = true
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        #expect(library.went == [.section(.books)])
        // The passage field is a popover, and would keep the palette's keys.
        post(.palette)
        #expect(library.paletteScope == .everything && library.fieldsClosed == 1)
        var startup = PendingLibraryCommands()
        startup.request(.palette)
        startup.request(.showPalette(.writings))
        startup.request(.palette)
        #expect(startup.takeReady(interfaceMounted: true, sheetAttached: false) == [.palette])
        post(.showPalette(.translations))
        #expect(library.paletteScope == .translations)
        post(.showPalette(.writings))
        #expect(library.paletteScope == .writings)
        post(.palette)
        #expect(library.paletteScope == .everything)
        post(.route(.passageField))
        #expect(library.paletteScope == nil && library.fieldsClosed == 4)
        #expect(library.went == [.section(.books), .passageField])
        #expect(another.went == [] && another.paletteScope == nil)
        post(.clearHistory)
        #expect(library.went.count == 2 && (library.historiesCleared, another.historiesCleared) == (1, 0))
        #expect(library.beeps == 0)
        post(.route(.newReadingPlan))
        post(.route(.installModule))
        post(.route(.importStudyData))
        post(.showPalette(.writings))
        #expect(library.went.last == .newReadingPlan && library.paletteScope == nil)
        #expect(library.beeps == 3)
        library.makingPlan = false
        // Asked for in one turn, before Recovery Copies' sheet is attached.
        post(.recovery)
        post(.palette)
        #expect(library.showsRecovery && library.paletteScope == nil)
        #expect(!another.showsRecovery)
        #expect((library.beeps, another.beeps) == (4, 0))
    }

    /// Nor before the keyboard changes' sheet is attached.
    @Test func thePaletteDoesNotOpenUnderTheKeyboardChanges() async {
        let temporary = TemporaryDefaults("lamp.menu.changes.")
        defer { temporary.remove() }
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let library = Library()
        library.isMounted = true
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        struct Shown: View {
            let library: Library
            let contents: LibraryContents
            var body: some View { contents.environment(\.isShowingKeyboardChanges, library.showsChanges) }
        }
        window.contentView = NSHostingView(rootView: Shown(library: library, contents: LibraryContents(library: library, pane: pane)))
        for (isShowing, beeps) in [(false, 0), (true, 1), (false, 1)] {
            library.showsChanges = isShowing
            await turns(window.contentView!)
            library.paletteScope = nil
            NotificationCenter.default.post(
                name: .lampLibraryCommand, object: window, userInfo: ["command": PendingLibraryCommands.Command.palette]
            )
            #expect((library.paletteScope != nil) == !isShowing)
            #expect(library.beeps == beeps)
        }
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

    /// Going elsewhere would take the sheet away with what is typed in it,
    /// and going once it has closed could be minutes later. The palette would
    /// show under the sheet, which would take its words.
    @Test(arguments: [PendingLibraryCommands.Command.route(.section(.search)), .palette, .showPalette(.writings), .showPalette(.translations), .clearHistory])
    func behindASheetAllButRecoveryBeepAndAreDropped(_ command: PendingLibraryCommands.Command) {
        var commands = PendingLibraryCommands()
        var beeps = 0
        commands.request(command, sheetAttached: true) { beeps += 1 }
        #expect(beeps == 1)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) { beeps += 1 }.isEmpty)
        #expect(beeps == 1)

        // Asked for before the interface was there, and a sheet came with it.
        commands.request(command) { beeps += 1 }
        #expect(commands.takeReady(interfaceMounted: false, sheetAttached: true) { beeps += 1 }.isEmpty)
        #expect(beeps == 1)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: true) { beeps += 1 }.isEmpty)
        #expect(beeps == 2)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false).isEmpty)

        // After recovery, it would be under the sheet that brings; before it, not.
        commands.request(.recovery)
        commands.request(command)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) { beeps += 1 } == [.recovery])
        #expect(beeps == 3)
        commands.request(command)
        commands.request(.recovery)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) { beeps += 1 } == [command, .recovery])
        #expect(beeps == 3)
    }

    // MARK: - Go's places

    @available(macOS 15, *)
    private func rows(_ menu: NSMenu) -> [NSMenuItem] {
        menu.update()
        return menu.items
    }

    @Test(arguments: [LibraryRoute.newReadingPlan, .installModule, .importStudyData])
    func aFileSheetTakesTheKeysAtStartup(_ route: LibraryRoute) {
        var commands = PendingLibraryCommands()
        commands.request(.route(route))
        commands.request(.showPalette(.writings))
        commands.request(.recovery)
        var beeps = 0
        let ready = commands.takeReady(interfaceMounted: true, sheetAttached: false) { beeps += 1 }
        #expect(ready == [.route(route)])
        #expect(beeps == 1)
        #expect(commands.takeReady(interfaceMounted: true, sheetAttached: false) == [.recovery])
    }

    @Test func duplicatingPreservesBothScrollPositionsAndPins() throws {
        let temporary = TemporaryDefaults("lamp.duplicate.")
        defer { temporary.remove() }
        var tabs = ReaderTabCollection(initialLocation: .typed(reference: 43_003_016, through: 43_003_016, in: "B"))
        let original = tabs.selectedID
        func memory(_ prefix: String) -> ReaderScrollMemory {
            ReaderScrollMemory(defaults: temporary.defaults, keyPrefix: prefix)
        }
        let reader = memory("reader."), study = memory("study.")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 800))
        for (pane, y) in [(reader, 124.0), (study, 246.0)] {
            pane.register(scroll, passage: "John")
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            pane.save(tab: original)
        }
        study.track(tab: original)
        study.selectPin("writing")
        try #require(study.writingPin(passage: "writing")).save(73)
        // The tab strip can duplicate a background tab.
        _ = tabs.addBlank()
        let copy = try #require(LibraryRootView.duplicateTab(original, in: &tabs, reader: reader, study: study))
        for (pane, y) in [(memory("reader."), 124.0), (memory("study."), 246.0)] {
            scroll.contentView.scroll(to: .zero)
            pane.prepare(tab: copy.id)
            pane.register(scroll, passage: "John")
            pane.restoreIfReady()
            #expect(scroll.contentView.bounds.minY == CGFloat(y))
        }
        let pin = memory("study.")
        pin.track(tab: copy.id)
        pin.selectPin("writing")
        #expect(pin.writingPin(passage: "writing")?.offset == 73)
    }

    @Test func duplicatingABlankTabShowsItsCopy() throws {
        var tabs = ReaderTabCollection()
        let original = tabs.addBlank()
        let temporary = TemporaryDefaults("lamp.duplicate.")
        defer { temporary.remove() }
        let reader = ReaderScrollMemory(defaults: temporary.defaults)
        let study = ReaderScrollMemory(defaults: temporary.defaults, keyPrefix: "study.")
        let copy = try #require(LibraryRootView.duplicateTab(original, in: &tabs, reader: reader, study: study))
        #expect(copy.isBlank && copy.id != original && copy.id == tabs.selectedID)
        #expect(LibraryRootView.duplicateTab(UUID(), in: &tabs, reader: reader, study: study) == nil)
    }

    @Test func fileRowsFollowTheReaderAndReachItFromAnotherWindow() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (library, host) = desk.open(.library)
        let (writing, _) = desk.open(.writing)
        let menu = NSHostingMenu(rootView: Group {
            DuplicateTabRow(windows: desk.registry)
            LibraryFileRows(windows: desk.registry)
        })
        let stepper = UUID()
        host.place = .reader
        desk.bringForward(library)
        host.publish(.init(.planReading, .init()), by: stepper)
        for _ in 0..<3 { menu.update(); await turns(NSView()) }
        #expect(try !#require(rows(menu).first { $0.title == "Duplicate Tab" }).isEnabled)
        host.publish(.init(.chapter, .init()), by: stepper)
        let ids = ["file.duplicateTab", "file.newReadingPlan", "file.openWriting", "file.openRecent",
                   "file.installModule", "file.importStudyData"]
        for place: LampLibraryPlace? in [.reader, .search, nil] {
            let before = desk.registry.menuRedraws
            host.place = place
            desk.bringForward(place == nil ? writing : library)
            for _ in 0..<3 {
                menu.update()
                await turns(NSView())
            }
            var context = LampMenuContext()
            if place == .search {
                let delta = desk.registry.menuRedraws.merging(before) { $0 - $1 }.filter { $0.value != 0 }
                #expect(delta == ["Duplicate Tab": 1])
            }
            context.window = place == nil ? .writing : .library
            context.place = place
            let model = LampMenuBar.rows(context)
            let expected = ids.compactMap { model[$0] }
            #expect(expected.count == ids.count)
            let live = rows(menu).filter { !$0.isSeparatorItem }.map(LampMeasure.MenuRow.init)
            #expect(live.map(\.title) == expected.map(\.title))
            #expect(live.map(\.shortcut) == expected.map(\.shortcut))
            #expect(live.map(\.isEnabled) == expected.map(\.isEnabled))
            desk.posted = []
            library.asked = []
            for (index, row) in menu.items.enumerated() where row.isEnabled && !row.isSeparatorItem && row.submenu == nil {
                menu.performActionForItem(at: index)
            }
            var commands: [PendingLibraryCommands.Command] = [
                .route(.newReadingPlan), .showPalette(.writings), .route(.installModule), .route(.importStudyData),
            ]
            if place == .reader { commands.insert(.route(.duplicateTab), at: 0) }
            #expect(desk.posted.map(\.command) == commands)
            #expect(desk.posted.allSatisfy { $0.window === library })
            if place == nil { #expect(library.asked == Array(repeating: "key", count: 4)) }
        }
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
            let before = desk.registry.menuRedraws["Go’s places", default: 0]
            change()
            await settle()
            return desk.registry.menuRedraws["Go’s places", default: 0] - before
        }
        // A reader tab brings its own study pane, which the list doesn't read.
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        #expect(await drawn { firstHost.pane = pane } == 0)
        #expect(await drawn { secondHost.place = .writing } == 0)
        // Nor any other setting the app writes, once SwiftUI has worked out
        // the list's fields. It does so in the background, and until then
        // compares the list's bytes, those between the fields included, and
        // can draw it again where no field has changed.
        var writes = 0, redraws = 1
        while redraws != 0, writes < 500 {
            writes += 1
            redraws = await drawn { temporary.defaults.set(writes, forKey: "lamp.unrelated") }
            if redraws != 0 { try? await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(redraws == 0, "still drawn again at write \(writes)")
        #expect(marked() == ["Reader"])
        #expect(await drawn { firstHost.place = .search } == 1)
        #expect(marked() == ["Search"])
        #expect(await drawn { desk.bringForward(second) } == 1)
        #expect(marked() == ["Writing"])
        #expect(await drawn { desk.bringForward(writing) } == 1)
        #expect(marked() == [])
    }

    // MARK: - Go's step pair

    /// What a view in a window steps through, and what it was asked to do.
    @Observable fileprivate final class Stepping {
        var steps: CommandPaletteWindows.Host.Steps?
        var isThere = true
        var asked: [Bool] = []

        init(_ steps: CommandPaletteWindows.Host.Steps?) { self.steps = steps }
    }

    /// Two places of a window, one shown over the other for a moment.
    private struct Places: View {
        let places: [Stepping]

        var body: some View {
            VStack {
                ForEach(places.indices, id: \.self) { index in
                    if places[index].isThere {
                        Text("John 11").modifier(TakesSteps(steps: places[index].steps) { places[index].asked.append($0) })
                    }
                }
            }
        }
    }

    private func turns(_ view: NSView) async {
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
    }

    /// Counted in turns rather than seconds, so a slow machine gets longer. A
    /// change that never comes fails here, by the line that waited for it.
    private func wait(
        _ view: NSView, until isDone: () -> Bool, at line: SourceLocation = #_sourceLocation
    ) async throws {
        var left = 20_000
        while left > 0, !isDone() {
            left -= 1
            await turns(view)
        }
        try #require(isDone(), "It never came", sourceLocation: line)
    }

    @Test func aStepIsTakenByTheViewThatOfferedItInTheWindowInFront() async {
        let desk = Desk(notifications: NotificationCenter.default)
        func open(_ kind: LampMenuContext.Window, _ places: [Stepping]) -> (FakeWindow, NSView) {
            let (window, host) = desk.open(kind)
            let view = NSHostingView(rootView: Places(places: places).environment(\.commandHost, host))
            window.contentView = view
            return (window, view)
        }
        let book = Stepping(.init(.section, .init(next: true)))
        let writing = Stepping(.init(.writing, .init(previous: true, next: true))), silent = Stepping(nil)
        let (bookWindow, bookView) = open(.bookReader, [book])
        let (writingWindow, writingView) = open(.writing, [writing, silent])
        defer { for window in [bookWindow, writingWindow] { window.contentView = nil } }
        await turns(bookView)
        await turns(writingView)

        desk.bringForward(bookWindow)
        #expect(desk.registry.steps == book.steps)
        desk.registry.step(.pair(forward: true))
        #expect((book.asked, writing.asked) == ([true], []))
        desk.bringForward(writingWindow)
        #expect(desk.registry.steps == writing.steps)
        desk.registry.step(.pair(forward: false))
        #expect((book.asked, writing.asked, silent.asked) == ([true], [false], []))

        // The ends as they become, and the view that offers next takes over.
        writing.steps = .init(.writing, .init(previous: true))
        await turns(writingView)
        #expect(desk.registry.steps == writing.steps)
        silent.steps = .init(.entry, .init(next: true))
        await turns(writingView)
        #expect(desk.registry.steps == silent.steps)
        desk.registry.step(.pair(forward: true))
        #expect((writing.asked, silent.asked) == ([false], [true]))
        // The one it took over from leaves it alone as it goes.
        writing.isThere = false
        await turns(writingView)
        #expect(desk.registry.steps == silent.steps)
        silent.isThere = false
        await turns(writingView)
        #expect(desk.registry.steps == nil)
    }

    @Test func aTabBarOnItsWayOutTakesNothingFromTheOneThatCame() {
        let host = CommandPaletteWindows.Host(kind: .library), going = UUID(), coming = UUID()
        let documents = LampMenuContext.Tabs(kind: .document, count: 1), reader = LampMenuContext.Tabs(kind: .reader, count: 2)
        host.publishTabs(documents, by: going)
        host.publishTabs(reader, by: coming)
        // Its documents, read in only now.
        host.publishTabs(.init(kind: .document, count: 3), by: going)
        #expect(host.tabs == reader && host.hasTabs(of: coming) && !host.hasTabs(of: going))
        host.publishTabs(nil, by: going)
        #expect(host.tabs == reader && host.hasTabs(of: coming))
        // One that came late, and goes: those behind it are there again.
        host.publishTabs(documents, by: going)
        #expect(host.tabs == documents && host.hasTabs(of: going))
        host.publishTabs(nil, by: going)
        #expect(host.tabs == reader && host.hasTabs(of: coming))
        host.publishTabs(nil, by: coming)
        #expect(host.tabs == nil && !host.hasTabs(of: coming))
    }

    /// The keys are then with a sheet, or with Settings, and a step would
    /// move something behind it.
    @Test func nothingStepsBehindASheetOrAWindowThatDoesNotRegister() {
        let desk = Desk()
        var asked = 0
        let watch = desk.notifications.publisher(for: .lampStep).sink { _ in asked += 1 }
        defer { watch.cancel() }
        let (window, host) = desk.open(.writing)
        let steps = CommandPaletteWindows.Host.Steps(.writing, .init(next: true))
        host.publish(steps, by: UUID())
        let tabs = LampMenuContext.Tabs(kind: .document, count: 2)
        host.publishTabs(tabs, by: UUID())
        // A bar gone leaves the tabs of the one that took its place.
        host.publishTabs(nil, by: UUID())
        let sheet = FakeWindow(), popover = FakeWindow(), onSheet = FakeWindow()
        sheet.sheetOf = window
        popover.popoverOf = window
        onSheet.popoverOf = sheet
        for (key, isOn) in [(window, true), (sheet, false), (popover, true), (onSheet, false), (FakeWindow(), false),
                            (window, true)] {
            desk.key = key
            desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: key)
            #expect(desk.registry.front === host)
            #expect(desk.registry.steps == (isOn ? steps : nil))
            #expect(desk.registry.tabs == (isOn ? tabs : nil))
            asked = 0
            desk.registry.step(.pair(forward: true))
            #expect(asked == (isOn ? 1 : 0))
        }
        // Behind another app nothing is key, and the bar reads as it did.
        desk.bringForward(window, key: false)
        #expect(desk.registry.steps == steps)
    }

    @Observable fileprivate final class Bar {
        let kind: LampMenuContext.Tabs.Kind
        var ids: [UUID]
        var selected: UUID
        init(_ kind: LampMenuContext.Tabs.Kind, _ count: Int) {
            self.kind = kind
            let ids = (0..<count).map { _ in UUID() }
            self.ids = ids
            selected = ids[0]
        }
        var index: Int? { ids.firstIndex(of: selected) }
        func close(_ chosen: UUID?) -> Bool {
            guard ids.count > 1, let index = ids.firstIndex(of: chosen ?? selected) else { return false }
            let id = ids.remove(at: index)
            if selected == id { selected = ids[min(index, ids.count - 1)] }
            return true
        }
    }
    @Observable fileprivate final class Shown { var place: LampLibraryPlace = .reader; var inPlan = false }

    /// The reader's bar stays behind Search's, held back and disabled, as in a library window.
    private struct TabbedPlaces: View {
        let shown: Shown
        let reader: Bar
        let search: Bar

        private func bar(_ bar: Bar) -> some View {
            LibraryTabBar(
                kind: bar.kind, items: bar.ids.map { LibraryTabStripItem(id: $0, title: "John 11", isNamed: false) },
                selectedID: bar.selected, select: { bar.selected = $0 },
                close: { _ in }, closeInFront: bar.close, duplicate: { _ in }, rename: { _, _ in }, move: { _, _ in },
                clearNameTitle: "", newTabHelp: "", newTab: {}
            )
        }

        var body: some View {
            let isReader = shown.place == .reader, inPlan = shown.inPlan
            ZStack {
                OutOfSightUpdates(isShown: isReader) { if !inPlan { bar(reader) } }
                    .equatable()
                    .disabled(!isReader)
                if shown.place == .search { bar(search) }
            }
        }
    }

    @Test func windowsPairStepsTheTabsOnScreen() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk(notifications: NotificationCenter.default)
        let (window, host) = desk.open(.library)
        let shown = Shown(), reader = Bar(.reader, 3), search = Bar(.search, 2)
        let view = NSHostingView(rootView: TabbedPlaces(shown: shown, reader: reader, search: search)
            .frame(width: 600, height: 60).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: WindowTabs(windows: desk.registry))
        /// Holds the rows against the model for `tabs`.
        @MainActor func check(_ tabs: LampMenuContext.Tabs?, _ comment: Comment) async {
            for _ in 0..<5 {
                await turns(view)
                menu.update()
            }
            #expect(desk.registry.tabs == tabs, comment)
            let model = LampMenuBar.tabPair(areSeveral: (tabs?.count ?? 0) > 1), live = menu.items.map(LampMeasure.MenuRow.init)
            #expect(live.map(\.title) == ["Show Previous Tab", "Show Next Tab"])
            #expect(live.map(\.shortcut) == model.map(\.shortcut))
            #expect(live.map(\.isEnabled) == model.map(\.isEnabled), comment)
        }
        /// Chooses each row in turn and says which tab is open after it.
        @MainActor func step(_ rows: [Int], in bar: Bar) async -> [Int?] {
            var opened: [Int?] = []
            for row in rows {
                menu.performActionForItem(at: row)
                // The tab opens once its highlight has been drawn.
                let before = bar.selected
                for _ in 0..<50 where bar.selected == before { await turns(view) }
                opened.append(bar.index)
            }
            return opened
        }
        await check(.init(kind: .reader, count: 3), "the reader")
        #expect(await step([1, 1, 1, 0], in: reader) == [1, 2, 0, 2])

        shown.place = .search
        await check(.init(kind: .search, count: 2), "Search over the reader")
        #expect(await step([1, 1, 0], in: search) == [1, 0, 1])
        #expect(reader.index == 2, "the reader's stay as they were behind it")

        shown.place = .books
        await check(nil, "a place with none")
        shown.place = .reader
        await check(.init(kind: .reader, count: 3), "the reader again")
        // As they are now, not as the bar was first drawn.
        reader.ids.removeLast(2)
        reader.selected = reader.ids[0]
        await check(.init(kind: .reader, count: 1), "one tab")
        reader.ids.append(UUID())
        await check(.init(kind: .reader, count: 2), "another")
        #expect(await step([1], in: reader) == [1])
        shown.inPlan = true
        await check(nil, "a plan, which has no bar")
    }

    /// The rows are chosen as they were left, before they are drawn for what
    /// has changed.
    @Test func closeTabIsForTheTabsAsTheyAreWhenItIsChosen() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk(notifications: NotificationCenter.default)
        let (window, host) = desk.open(.library)
        let shown = Shown(), reader = Bar(.reader, 1), search = Bar(.search, 2)
        let view = NSHostingView(rootView: TabbedPlaces(shown: shown, reader: reader, search: search)
            .frame(width: 600, height: 60).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: CloseRows(windows: desk.registry))
        /// Holds the rows, those for Shift and Option among them, against the model.
        @MainActor func check(_ titles: [String], areSeveral: Bool) async {
            for _ in 0..<5 {
                await turns(view)
                menu.update()
            }
            let live = menu.items.map(LampMeasure.MenuRow.init), model = LampMenuBar.closing(areSeveral: areSeveral)
            #expect(live.map { "\($0.isAlternate ? "or " : "")\($0.title) \($0.shortcut?.description ?? "")" } == titles)
            let rows = live.filter { !$0.isAlternate }
            #expect(rows.map(\.title) == model.map(\.title) && rows.map(\.shortcut) == model.map(\.shortcut))
            #expect(rows.map(\.isEnabled) == model.map(\.isEnabled))
        }
        let one = ["Close ⌘W", "or Close Window ⇧⌘W", "or Close All ⌥⌘W"]
        let several = ["Close Tab ⌘W", "or Close All ⌥⌘W", "Close Window ⇧⌘W"]

        // Close, with a second tab open since: the tab in front, not the window.
        await check(one, areSeveral: false)
        let first = reader.selected
        reader.ids.append(UUID())
        reader.selected = reader.ids[1]
        menu.performActionForItem(at: 0)
        #expect(reader.ids == [first] && reader.selected == first && desk.closes == 0)
        await check(one, areSeveral: false)
        menu.performActionForItem(at: 0)
        #expect(reader.ids == [first] && desk.closes == 1)

        // Close Tab, with the others gone since.
        reader.ids.append(UUID())
        await check(several, areSeveral: true)
        reader.ids.removeLast()
        menu.performActionForItem(at: 0)
        #expect(reader.ids == [first] && desk.closes == 2)

        // A tab just chosen, which the pane has yet to open, is the one in front.
        let others = [UUID(), UUID()]
        reader.ids += others
        await check(several, areSeveral: true)
        desk.registry.step(.tab(forward: true))
        #expect(reader.selected == first)
        menu.performActionForItem(at: 0)
        #expect(reader.ids == [first, others[1]])
        await check(several, areSeveral: true)
        #expect(reader.selected == first)

        // Search's own, with the reader's behind it.
        shown.place = .search
        await check(several, areSeveral: true)
        let kept = search.ids[1]
        menu.performActionForItem(at: 0)
        #expect(search.ids == [kept] && reader.ids.count == 2 && desk.closes == 2)

        // A place without a bar, and a plan, whose tabs are out of sight.
        for hide in [{ shown.place = .books }, { shown.place = .reader; shown.inPlan = true }] {
            hide()
            await check(one, areSeveral: false)
            let closes = desk.closes
            menu.performActionForItem(at: 0)
            #expect(reader.ids.count == 2 && desk.closes == closes + 1)
        }
        #expect(desk.beeps == 0)
    }

    /// Each window group brings the system's Close, and the last one's stays.
    @Test func theLastWindowGroupHasTheRowsThatClose() throws {
        let app = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/App/LampBibleMacApp.swift"), encoding: .utf8)
        let last = try #require(app.components(separatedBy: "        WindowGroup(").last)
        #expect(last.components(separatedBy: "\n        }\n").dropFirst().first?.contains(".commands { CloseCommands() }") == true)
        #expect(app.components(separatedBy: "CloseCommands()").count == 2)
    }

    /// A sheet, a popover, Settings: what has the keys closes if it can, and
    /// no tab of the window behind it does.
    @Test func whatHasTheKeysClosesBeforeAnythingBehindIt() {
        let desk = Desk()
        var asked: [NSWindow?] = []
        let watch = desk.notifications.publisher(for: .lampCloseTab).sink { note in
            asked.append(note.object as? NSWindow)
            (note.userInfo?["asked"] as? CommandPaletteWindows.Host.CloseTab)?.isDone = true
        }
        defer { watch.cancel() }
        let (window, _) = desk.open(.library)
        let sheet = FakeWindow(), popover = FakeWindow(), settings = FakeWindow()
        sheet.sheetOf = window
        popover.popoverOf = window
        for key in [sheet, popover, settings] {
            desk.bringForward(key)
            desk.closes = 0
            desk.registry.closeTab()
            #expect(asked.isEmpty && desk.closes == 1)
        }
        desk.key = window
        desk.closes = 0
        desk.registry.closeTab()
        #expect(asked == [window] && desk.closes == 0)
        // No window has them: the frontmost can be in another Space.
        desk.key = nil
        #expect(desk.registry.front?.window === window)
        desk.registry.closeTab()
        #expect(asked == [window] && desk.closes == 0 && desk.beeps == 1)
        desk.beeps = 0

        // Close Window closes the window that a popover belongs to.
        for (key, closes, own) in [(window, 1, 0), (sheet, 1, 0), (settings, 1, 0), (popover, 0, 1)] {
            desk.key = key
            desk.closes = 0
            window.asked = []
            desk.registry.closeWindow()
            #expect(desk.closes == closes && window.asked.filter { $0 == "close" }.count == own)
        }

        #expect(desk.beeps == 0)
        desk.canClose = false
        desk.key = sheet
        desk.registry.closeTab()
        desk.registry.closeWindow()
        #expect(desk.beeps == 2)
    }

    private static func pressing(_ key: String, isARepeat: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: isARepeat, keyCode: 13
        ))
    }

    /// One tab, or one window, however long the key is held.
    @Test func aKeyHeldDownClosesOnce() async throws {
        let desk = Desk(notifications: NotificationCenter.default)
        let (window, host) = desk.open(.library)
        let reader = Bar(.reader, 4)
        let view = NSHostingView(rootView: TabbedPlaces(shown: Shown(), reader: reader, search: Bar(.search, 1))
            .frame(width: 600, height: 60).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        await turns(view)
        func hold(_ close: () -> Void) throws {
            for isARepeat in [false, true, true] {
                desk.event = try Self.pressing("w", isARepeat: isARepeat)
                close()
            }
        }
        try hold { desk.registry.closeTab() }
        #expect(reader.ids.count == 3 && desk.closes == 0)
        reader.ids = [reader.selected]
        try hold { desk.registry.closeTab() }
        #expect(reader.ids.count == 1 && desk.closes == 1)
        try hold { desk.registry.closeWindow() }
        #expect(desk.closes == 2 && desk.beeps == 0)
    }

    /// Over a place with tabs and one without, with another window's palette open too.
    @Test(arguments: [LampLibraryPlace.reader, .books])
    func thePaletteOrPassageFieldClosesBeforeWhatIsBehindIt(_ place: LampLibraryPlace) async throws {
        let temporary = TemporaryDefaults("lamp.menu.closeField.")
        defer { temporary.remove() }
        let desk = Desk(notifications: NotificationCenter.default)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let shown = Shown(), reader = Bar(.reader, 2)
        shown.place = place
        func open(_ tabs: TabbedPlaces?) async throws -> (FakeWindow, Library) {
            let window = FakeWindow(), library = Library()
            library.isMounted = true
            library.place = place
            let view = NSHostingView(rootView: LibraryContents(library: library, pane: pane, tabs: tabs)
                .frame(width: 600, height: 60))
            window.contentView = view
            await turns(view)
            desk.registry.register(try #require(CommandPaletteWindows.registry.host(of: window)), in: window)
            return (window, library)
        }
        let (other, another) = try await open(nil)
        let (window, library) = try await open(TabbedPlaces(shown: shown, reader: reader, search: Bar(.search, 1)))
        defer { for window in [window, other] { window.contentView = nil; window.close() } }
        another.paletteScope = .everything
        let popover = FakeWindow()
        popover.popoverOf = window
        library.paletteScope = .writings
        desk.bringForward(window)
        desk.registry.closeTab()
        #expect(library.paletteScope == nil)
        // The field has the keys, or its popover is still on its way.
        for key in [popover, window] {
            library.isChoosingPassage = true
            desk.key = key
            desk.registry.closeTab()
            #expect(!library.isChoosingPassage)
        }
        #expect(reader.ids.count == 2 && desk.closes == 0)
        #expect(another.paletteScope == .everything && another.fieldsClosed == 0)
        desk.registry.closeTab()
        #expect((reader.ids.count, desk.closes) == (place == .reader ? (1, 0) : (2, 1)))
        #expect(desk.beeps == 0)
    }

    private final class PlainWindowDelegate: NSObject, NSWindowDelegate {}

    /// By its only tab, or from a place without one: its notes are out of
    /// sight and as much lost.
    @Test(arguments: [LampLibraryPlace.reader, .search, .books])
    func aWindowWithAnUnsavedNoteStays(_ place: LampLibraryPlace) async throws {
        let temporary = TemporaryDefaults("lamp.menu.keepWindow.")
        defer { temporary.remove() }
        let desk = Desk(notifications: NotificationCenter.default)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let shown = Shown(), window = FakeWindow(), library = Library()
        shown.place = place
        library.isMounted = true
        library.place = place
        let tabs = TabbedPlaces(shown: shown, reader: Bar(.reader, 1), search: Bar(.search, 1))
        // SwiftUI's window has its delegate before its view.
        let own = PlainWindowDelegate()
        window.delegate = own
        let view = NSHostingView(rootView: LibraryContents(library: library, pane: pane, tabs: tabs)
            .frame(width: 600, height: 60))
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        await turns(view)
        desk.registry.register(try #require(CommandPaletteWindows.registry.host(of: window)), in: window)
        desk.bringForward(window)
        // As AppKit asks before it closes a window by any route.
        let delegate = try #require(window.delegate)
        #expect(delegate === own)
        library.hasUnsavedNote = true
        #expect(delegate.windowShouldClose?(window) == false && library.asksToKeep == 1)
        library.hasUnsavedNote = false
        #expect(delegate.windowShouldClose?(window) == true && library.asksToKeep == 2)
        // ⌘W with one tab closes the window, which asks no more than that.
        desk.registry.closeTab()
        #expect(desk.closes == 1 && library.asksToKeep == 2 && desk.beeps == 0)
    }

    /// Closed once its notes are saved, a window isn't asked again. The
    /// delegate it came with stays, and is asked first.
    @Test func aWindowsOwnDelegateGoesOnAnswering() throws {
        @MainActor final class Own: NSObject, NSWindowDelegate {
            var closes = true, asked = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool { asked += 1; return closes }
            func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undo }
            let undo = UndoManager()
        }
        final class ClosingWindow: NSWindow {
            var answers: [Bool?] = []
            override func performClose(_ sender: Any?) { answers.append(delegate?.windowShouldClose?(self)) }
        }
        let own = Own(), window = ClosingWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.delegate = own
        var asked = 0
        for _ in 0..<2 {
            CommandPaletteWindows.LibraryWindowClosing.attach(to: window) { _ in asked += 1; return false }
        }
        // SwiftUI delivers a link or a file only to a window with its own delegate.
        #expect(window.delegate === own)
        window.performClose(nil)
        #expect(window.answers == [false] && asked == 1 && own.asked == 1)
        CommandPaletteWindows.LibraryWindowClosing.close(window)
        #expect(window.answers == [false, true] && asked == 1)
        window.performClose(nil)
        #expect(window.answers == [false, true, false] && asked == 2)
        own.closes = false
        CommandPaletteWindows.LibraryWindowClosing.close(window)
        window.performClose(nil)
        #expect(window.answers.suffix(2) == [false, false] && asked == 2)
        // Another window with a delegate of the same class is no library window.
        let other = ClosingWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.delegate = own
        other.performClose(nil)
        own.closes = true
        let before = own.asked
        other.performClose(nil)
        #expect(other.answers == [false, true] && asked == 2 && own.asked == before + 1)
        // A second library window, with the class hooked already.
        CommandPaletteWindows.LibraryWindowClosing.attach(to: other) { _ in asked += 1; return false }
        other.performClose(nil)
        #expect(other.answers == [false, true, false] && asked == 3 && own.asked == before + 2)
        #expect(window.delegate?.windowWillReturnUndoManager?(window) === own.undo)
        #expect(window.delegate?.responds(to: #selector(NSWindowDelegate.windowWillMiniaturize(_:))) == false)
    }

    /// While something observes an object, it has a stand-in for its class,
    /// which goes when the observer does.
    @Test func aWindowIsAskedAfterItsDelegateIsNoLongerObserved() {
        final class Observed: NSObject, NSWindowDelegate { @objc dynamic var value = 0 }
        final class VetoingWindow: NSWindow {
            var closes = false
            @objc func windowShouldClose(_ window: NSWindow) -> Bool { closes }
        }
        let own = Observed(), window = VetoingWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.delegate = own
        var asked = 0
        let observer = own.observe(\.value) { _, _ in }
        CommandPaletteWindows.LibraryWindowClosing.attach(to: window) { _ in asked += 1; return false }
        observer.invalidate()
        // With no answer of its delegate's own, the window's comes first.
        #expect(window.delegate?.windowShouldClose?(window) == false && asked == 0)
        window.closes = true
        #expect(window.delegate?.windowShouldClose?(window) == false && asked == 1)
    }

    /// The system's own Close, which asks a window whether it should: never
    /// `close()`, and nothing at all of a window with no close button.
    @Test func theKeyWindowIsClosedAsItsCloseButtonWould() {
        for canClose in [true, false] {
            let window = FakeWindow()
            window.styleMask = canClose ? [.titled, .closable] : .titled
            defer { window.close() }
            #expect(LampMeasure.withKeys(in: window) { CommandPaletteWindows.closeKeyWindow() } == canClose)
            #expect(window.asked == (canClose ? ["close"] : []))
        }
    }

    /// Not sent: it would close the windows of the tests running beside this one.
    @Test func closeAllHasSomeoneToAnswerIt() {
        #expect(NSApplication.shared.target(forAction: CloseRows.closeAllAction, to: nil, from: nil) != nil)
    }

    @Test func lampBibleBringsTheLibraryForwardOrOpensIt() {
        let desk = Desk()
        var opened = 0
        // Pressed twice before the window is there, it opens one.
        for _ in 0..<2 { desk.registry.showLibrary { opened += 1 } }
        #expect(opened == 1)
        // A command asked for meanwhile is that window's to carry out.
        desk.registry.send(.route(.section(.books))) { opened += 1 }
        let (library, _) = desk.open(.library)
        desk.turn()
        #expect(opened == 1 && desk.posted.map(\.command) == [.route(.section(.books))])

        let (writing, _) = desk.open(.writing)
        desk.bringForward(writing)
        desk.registry.showLibrary { opened += 1 }
        #expect(library.asked == ["key"])
        library.minimised = true
        desk.registry.showLibrary { opened += 1 }
        #expect(library.asked == ["key", "restore", "key"])
        #expect(opened == 1 && desk.posted.count == 1)
    }

    @Test func theStepPairIsNamedForWhatItMovesByAndDrawnOnlyWhenThatChanges() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        var asked: [CommandPaletteWindows.Host.Step?] = []
        let watch = desk.notifications.publisher(for: .lampStep).sink {
            asked.append($0.userInfo?["step"] as? CommandPaletteWindows.Host.Step)
        }
        defer { watch.cancel() }
        let (first, firstHost) = desk.open(.library)
        let (second, _) = desk.open(.library)
        let view = UUID()
        firstHost.publish(.init(.section, .init(next: true)), by: view)
        desk.bringForward(first)
        let menu = NSHostingMenu(rootView: GoSteps(windows: desk.registry))
        let content = NSView()
        func drawn(_ change: () -> Void) async -> Int {
            await turns(content)
            let before = desk.registry.menuRedraws["Go’s steps", default: 0]
            change()
            for _ in 0..<5 {
                menu.update()
                await turns(content)
            }
            return desk.registry.menuRedraws["Go’s steps", default: 0] - before
        }
        func shown() -> [String] { rows(menu).prefix(2).map { $0.title + ($0.isEnabled ? "" : ", off") } }
        #expect(shown() == ["Previous Section, off", "Next Section"])
        let keys = rows(menu).prefix(2).map { ($0.keyEquivalent, $0.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)) }
        #expect(keys.map(\.0) == [NSLeftArrowFunctionKey, NSRightArrowFunctionKey].map { String(UnicodeScalar($0)!) })
        #expect(keys.allSatisfy { $0.1.subtracting([.function, .numericPad]) == [.option, .command] })
        menu.performActionForItem(at: 1)
        #expect(asked == [.pair(forward: true)])

        #expect(await drawn { firstHost.publish(.init(.section, .init(next: true)), by: view) } == 0)
        #expect(await drawn { firstHost.place = .books } == 0)
        #expect(await drawn { firstHost.publish(.init(.writing, .init(previous: true)), by: view) } == 1)
        #expect(shown() == ["Previous Writing", "Next Writing, off"])
        menu.performActionForItem(at: 0)
        #expect(asked == [.pair(forward: true), .pair(forward: false)])
        #expect(await drawn { firstHost.publish(.init(.entry, .init()), by: view) } == 1)
        #expect(shown() == ["Previous Entry, off", "Next Entry, off"])
        #expect(await drawn { desk.bringForward(second) } == 1)
        #expect(shown() == ["Previous Section, off", "Next Section, off"])
    }

    /// The Bible Book rows and Exit Plan Mode, under the pair: each on only
    /// where it does something, and doing it by the view that takes the steps.
    @Test func theBibleBooksAndExitPlanModeFollowTheStepPair() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk(notifications: NotificationCenter.default)
        let (window, host) = desk.open(.library)
        var asked: [String] = []
        func show(_ steps: CommandPaletteWindows.Host.Steps?) async {
            let view = NSHostingView(rootView: Text("John 11").modifier(TakesSteps(
                steps: steps, stepBook: { asked.append("book \($0)") }, exitPlan: { asked.append("exit") },
                step: { asked.append("pair \($0)") }
            )).environment(\.commandHost, host))
            window.contentView = view
            await turns(view)
        }
        defer { window.contentView = nil }
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: GoSteps(windows: desk.registry))
        /// The rows that are on, by the model for `context` and in the menu, and what choosing each did.
        func check(_ steps: CommandPaletteWindows.Host.Steps?, _ on: [String], _ outcomes: [String]) async throws {
            await show(steps)
            for _ in 0..<5 {
                menu.update()
                await turns(NSView())
            }
            var context = LampMenuContext()
            context.window = .library
            context.place = .reader
            context.step = steps?.kind ?? .none
            context.steps = steps?.ends ?? .init()
            context.bibleBooks = steps?.bibleBooks ?? .init()
            let go = try #require(LampMenuBar.menus(context).first { $0.title == "Go" }).items
            let model = Array(go.drop { $0.id != "go.previousStep" }.prefix(6))
            let live = rows(menu).map(LampMeasure.MenuRow.init)
            #expect(live.map(\.isSeparator) == model.map { $0.kind == .separator })
            #expect(live.filter { !$0.isSeparator }.map(\.title) == model.filter { $0.kind != .separator }.map(\.title))
            #expect(live.map(\.shortcut) == model.map(\.shortcut))
            #expect(live.filter(\.isEnabled).filter { !$0.isSeparator }.map(\.title) == on)
            #expect(model.filter { $0.isEnabled && $0.kind != .separator }.map(\.title) == on)
            asked = []
            for (index, row) in live.enumerated() where row.isEnabled && !row.isSeparator { menu.performActionForItem(at: index) }
            #expect(asked == outcomes)
        }
        try await check(
            .init(.chapter, .init(previous: true, next: true), bibleBooks: .init(next: true)),
            ["Previous Chapter", "Next Chapter", "Next Bible Book"], ["pair false", "pair true", "book true"]
        )
        try await check(
            .init(.chapter, .init(), bibleBooks: .init(previous: true)), ["Previous Bible Book"], ["book false"]
        )
        try await check(
            .init(.planReading, .init(next: true)), ["Next Plan Reading", "Exit Plan Mode"], ["pair true", "exit"]
        )
        try await check(nil, [], [])

        // A step asked for behind a sheet goes nowhere.
        await show(.init(.planReading, .init()))
        let sheet = FakeWindow()
        sheet.sheetOf = window
        desk.bringForward(sheet)
        asked = []
        desk.registry.step(.exitPlan)
        #expect(asked == [])
        desk.bringForward(window)
        desk.registry.step(.exitPlan)
        #expect(asked == ["exit"])
    }

    /// Back, Forward and the list are the library window's, whatever window
    /// is in front of it, and go to it as the places do.
    @Test func goListsTheHistoryOfTheLibraryWindowACommandGoesTo() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let menu = NSHostingMenu(rootView: Group {
            GoHistoryPair(windows: desk.registry)
            ReadingHistoryMenu(windows: desk.registry)
        })
        /// Holds the menu against the model for `host`'s history.
        func check(_ host: CommandPaletteWindows.Host?) async throws -> NSMenu {
            for _ in 0..<5 {
                menu.update()
                menu.items.last?.submenu?.update()
                await turns(NSView())
            }
            var context = LampMenuContext()
            context.window = .writing
            context.history = host?.history ?? .init()
            context.readingHistory = (host?.visits ?? []).enumerated().map { .init(id: "\($0)", title: $1.title) }
            let model = try #require(LampMenuBar.menus(context).first { $0.title == "Go" }).items.prefix(3)
            let live = menu.items.map(LampMeasure.MenuRow.init), list = try #require(menu.items.last?.submenu)
            #expect(live.map(\.title) == model.map(\.title))
            #expect(live.map(\.shortcut) == model.map(\.shortcut))
            #expect(live.prefix(2).map(\.isEnabled) == model.prefix(2).map(\.isEnabled))
            let rows = list.items.map(LampMeasure.MenuRow.init), modelRows = try #require(model.last).items
            #expect(rows.map(\.isSeparator) == modelRows.map { $0.kind == .separator })
            #expect(rows.filter { !$0.isSeparator }.map(\.title) == modelRows.filter { $0.kind != .separator }.map(\.title))
            #expect(rows.filter { !$0.isSeparator }.map(\.isEnabled) == modelRows.filter { $0.kind != .separator }.map(\.isEnabled))
            return list
        }
        _ = try await check(nil)

        let (behind, behindHost) = desk.open(.library), (library, host) = desk.open(.library)
        let (writing, _) = desk.open(.writing)
        for window in [behind, library, writing] { desk.bringForward(window) }
        let john = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 11)
        let acts = ReaderLocation(translationID: "BSB", bookNumber: 44, chapterNumber: 1)
        behindHost.history = .init(next: true)
        host.history = .init(previous: true)
        // Left twice, John is listed twice.
        host.visits = [(john, "John 11 (BSB)"), (acts, "Acts 1 (BSB)"), (john, "John 11 (BSB)")].map { .init(location: $0, title: $1) }
        let list = try await check(host)
        #expect(!menu.items[1].isEnabled)
        menu.performActionForItem(at: 0)
        for row in [1, 2] { list.performActionForItem(at: row) }
        #expect(desk.posted.map(\.command) == [
            .route(.history(forward: false)),
            .route(.location(acts, placement: .here)), .route(.location(john, placement: .here)),
        ])
        #expect(desk.posted.allSatisfy { $0.window === library } && library.asked == ["key", "key", "key"])
        // Nothing to see, so its window stays where it is.
        list.performActionForItem(at: 4)
        #expect(desk.posted.last?.command == .clearHistory && desk.posted.last?.window === library)
        #expect(library.asked.count == 3)

        // The window closed, the next one's; and then nobody's.
        for (window, next) in [(library, behindHost), (behind, nil)] {
            desk.notifications.post(name: NSWindow.willCloseNotification, object: window)
            desk.windows.removeAll { $0 === window }
            #expect(desk.registry.library === next)
            _ = try await check(next)
        }
    }

    // MARK: - View

    /// A menu's rows as they show, with those of its submenus after each: a
    /// submenu's own row always opens.
    private static func lines(_ items: [LampMenuItem]) -> [String] {
        items.filter { $0.kind != .separator }.flatMap { row in
            ["\(row.title) \(row.shortcut?.description ?? "") \(row.state) \(!row.items.isEmpty || row.isEnabled)"] + lines(row.items)
        }
    }

    private static func lines(_ menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem }.flatMap { item in
            let row = LampMeasure.MenuRow(item)
            let shown = "\(row.title) \(row.shortcut?.description ?? "") \(row.state) \(item.submenu != nil || row.isEnabled)"
            return [shown] + (item.submenu.map(lines) ?? [])
        }
    }

    /// Brings a menu and its submenus up to date.
    private func refresh(_ menu: NSMenu) async {
        for _ in 0..<5 {
            menu.update()
            for each in menu.items.compactMap(\.submenu) { each.update() }
            await turns(NSView())
        }
    }

    private func choose(_ title: String, of menu: NSMenu) throws {
        let row = try #require(menu.items.firstIndex { $0.title == title }, "\(title)")
        try #require(menu.items[row].isEnabled, "\(title)")
        menu.performActionForItem(at: row)
    }

    /// Holds the parts of `menu` that each change draws again to those it names.
    private func expect(
        _ changes: [(names: Set<String>, change: () -> Void)], of menu: NSMenu, on desk: Desk, at line: SourceLocation = #_sourceLocation
    ) async {
        // As first drawn, with nothing more to come.
        var drawn: [String: Int] = [:]
        repeat {
            drawn = desk.registry.menuRedraws
            await refresh(menu)
        } while desk.registry.menuRedraws != drawn
        for (index, (names, change)) in changes.enumerated() {
            let before = desk.registry.menuRedraws
            change()
            await refresh(menu)
            let again = Set(desk.registry.menuRedraws.merging(before) { $0 - $1 }.filter { $0.value != 0 }.keys)
            #expect(again == names, "change \(index)", sourceLocation: line)
        }
    }

    /// The column's rows go to the library window, and the layout and the
    /// markers are the reader's own settings: off away from the Reader, where
    /// they keep their checks.
    @Test func viewsRowsForTheReaderAreItsColumnsAndItsSettings() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.view.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        defaults.set(true, forKey: AIFeatures.key)
        let desk = Desk()
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        let menu = NSHostingMenu(rootView: Group {
            StudyColumnRows(windows: desk.registry)
            ReaderLayoutRows(windows: desk.registry, store: defaults)
        }.defaultAppStorage(defaults))
        func check(_ name: String, _ change: (inout LampMenuContext) -> Void) async {
            await refresh(menu)
            var context = LampMenuContext()
            context.aiEnabled = true
            change(&context)
            #expect(Self.lines(menu) == Self.lines(
                LampMenuBar.studyColumn(context) + [LampMenuBar.layout(in: context), LampMenuBar.crossReferenceMarkers(in: context)]
            ), "\(name)")
        }
        await check("no window") { _ in }
        let (library, host) = desk.open(.library)
        host.pane = pane
        host.place = .reader
        desk.bringForward(library)
        await check("the Reader, its column shut") { ($0.window, $0.place) = (.library, .reader) }
        try choose("Show Study Tools", of: menu)
        try choose("Show Reader Chat", of: menu)
        #expect(desk.posted.map(\.command) == [.route(.study(.toggleTools)), .route(.study(.toggleChat))])
        #expect(desk.posted.allSatisfy { $0.window === library })

        pane.column = .chat
        func chat(_ context: inout LampMenuContext) {
            (context.window, context.place, context.isStudyColumnOpen) = (.library, .reader, true)
            context.study = pane.study
        }
        await check("under Chat", chat)
        #expect(menu.items.prefix(2).map(\.title) == ["Show Study Tools", "Hide Reader Chat"])

        // Side by side goes back to the layout it was chosen from.
        let layouts = try #require(menu.items.first { $0.title == "Layout" }?.submenu)
        for (title, mode, before) in [
            ("Verse per Line", ReaderLayoutMode.versePerLine, nil as ReaderLayoutMode?), ("Side by Side", .sideBySide, .versePerLine),
            ("Side by Side", .sideBySide, .versePerLine),
        ] {
            try choose(title, of: layouts)
            #expect(defaults.string(forKey: "reader.layoutMode") == mode.rawValue)
            #expect(defaults.string(forKey: "reader.layoutModeBeforeSideBySide") == before?.rawValue, "\(title)")
            await check(title) { chat(&$0); $0.layout = .init(rawValue: mode.rawValue)! }
        }
        try choose("Cross-Reference Markers", of: menu)
        #expect(defaults.object(forKey: ReaderCrossReferenceMarkers.key) as? Bool == false)
        func set(_ context: inout LampMenuContext) {
            context.study = pane.study
            context.isStudyColumnOpen = true
            context.layout = .sideBySide
            context.showsCrossReferenceMarkers = false
        }
        await check("the markers off") { chat(&$0); set(&$0) }

        host.place = .books
        await check("Books") { set(&$0); ($0.window, $0.place) = (.library, .books) }
        #expect(menu.items.allSatisfy { $0.submenu != nil || !$0.isEnabled } && layouts.items.allSatisfy { !$0.isEnabled })
        #expect(layouts.items.filter { $0.state == .on }.map(\.title) == ["Side by Side"])
        let (writing, _) = desk.open(.writing)
        desk.bringForward(writing)
        await check("a writing's window") { set(&$0); $0.window = .writing }

        desk.bringForward(library)
        host.place = .reader
        for _ in 0..<2 { await refresh(menu) }
        let posted = desk.posted.count, markers = defaults.object(forKey: ReaderCrossReferenceMarkers.key) as? Bool
        desk.bringForward(FakeWindow())
        // Chosen before the menu is drawn again, then as it is drawn.
        for title in ["Hide Reader Chat", "Cross-Reference Markers"] { try choose(title, of: menu) }
        try choose("Verse per Line", of: layouts)
        #expect(desk.posted.count == posted)
        #expect(defaults.object(forKey: ReaderCrossReferenceMarkers.key) as? Bool == markers)
        #expect(defaults.string(forKey: "reader.layoutMode") == ReaderLayoutMode.sideBySide.rawValue)
        await check("behind Settings") { set(&$0) }
        #expect(layouts.items.allSatisfy { !$0.isEnabled })
        desk.bringForward(library)
        defaults.set(false, forKey: AIFeatures.key)
        await check("AI off") { chat(&$0); set(&$0); $0.aiEnabled = false }
        #expect(!menu.items.contains { $0.title.contains("Chat") })
    }

    /// Every row for the Reader, chosen before the menu is drawn again once
    /// another window or place has come to the front.
    @Test func aRowForTheReaderActsOnlyOnTheOneInFront() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.behind.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        defaults.set(true, forKey: AIFeatures.key)
        let desk = Desk(), link = ReaderScrollLink(defaults: defaults)
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        let (other, otherHost) = desk.open(.library), (writing, _) = desk.open(.writing), (library, host) = desk.open(.library)
        host.pane = pane
        host.scrollLink = link
        host.selectedVerse = .withNote
        host.translations = [.init(title: "English", rows: [.init(id: "BSB", title: "BSB")])]
        host.companions = .init(canAdd: true, canSwap: true)
        host.canReadAloud = true
        otherHost.place = .books
        let menu = NSHostingMenu(rootView: Group {
            StudyColumnRows(windows: desk.registry)
            ReaderLayoutRows(windows: desk.registry, store: defaults)
            TranslationMenu(windows: desk.registry)
            CompanionRows(windows: desk.registry)
            ReadAloudRows(windows: desk.registry)
            StudyNoteRow(windows: desk.registry)
            LinkStudyScrollingRow(windows: desk.registry)
            DuplicateTabRow(windows: desk.registry)
        }.defaultAppStorage(defaults))
        @MainActor func enabled(_ menu: NSMenu) -> [(menu: NSMenu, row: Int)] {
            var rows: [(menu: NSMenu, row: Int)] = []
            for (row, item) in menu.items.enumerated() {
                if let list = item.submenu {
                    rows += enabled(list)
                } else if item.isEnabled, !item.isSeparatorItem {
                    rows.append((menu, row))
                }
            }
            return rows
        }
        @MainActor func settings() -> [String] {
            ["linked \(link.isLinked)", defaults.string(forKey: "reader.layoutMode") ?? "",
             "\(defaults.object(forKey: ReaderCrossReferenceMarkers.key) as? Bool ?? true)"]
        }
        /// Chooses each, and gives the rows' names.
        @MainActor func chooseAll(once away: () -> Void) async -> [String] {
            host.place = .reader
            desk.bringForward(library)
            await refresh(menu)
            let rows = enabled(menu)
            desk.posted = []
            for window in [library, other] { window.asked = [] }
            away()
            for row in rows { row.menu.performActionForItem(at: row.row) }
            return rows.map { $0.menu.items[$0.row].title }
        }
        let names = [
            "Show Study Tools", "Show Reader Chat", "Cross-Reference Markers", "BSB", "All Translations…",
            "Add a Companion Translation", "Swap Translations", "Read Aloud", "Read Chapter from Beginning",
            "Read from Selected Verse", "Edit Note", "Link Study Tool Scrolling", "Duplicate Tab",
        ]
        let places: [(name: String, away: () -> Void)] = [
            ("a writing's window", { desk.bringForward(writing) }),
            ("the library at Books", { host.place = .books }),
            ("another library window, at Books", { desk.bringForward(other) }),
            ("Settings", { desk.bringForward(FakeWindow()) }),
        ]
        for (name, away) in places {
            let before = settings()
            let chosen = await chooseAll(once: away)
            #expect(chosen.filter(names.contains) == names && chosen.count == names.count + ReaderLayoutMode.allCases.count, "\(name)")
            #expect(desk.posted.map(\.command) == [], "\(name)")
            for (now, was) in zip(settings(), before) { #expect(now == was, "\(name)") }
            #expect(library.asked == [] && other.asked == [], "\(name)")
        }
        // As drawn, each goes to the window in front, or changes its setting.
        let before = settings()
        _ = await chooseAll {}
        #expect(desk.posted.count == names.count - 2 && desk.posted.allSatisfy { $0.window === library })
        #expect(zip(settings(), before).allSatisfy { $0 != $1 })
    }

    /// Each part is drawn for what it shows, and none for a setting it doesn't read.
    @Test func viewDrawsOnlyTheRowsThatChange() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.viewDraws.")
        defer { temporary.remove() }
        let defaults = temporary.defaults, desk = Desk()
        let (library, host) = desk.open(.library)
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        host.pane = pane
        host.place = .reader
        desk.bringForward(library)
        let menu = NSHostingMenu(rootView: Group {
            StudyColumnRows(windows: desk.registry)
            ReaderLayoutRows(windows: desk.registry, store: defaults)
            TextRows(windows: desk.registry)
        }.defaultAppStorage(defaults))
        let column = "View’s study column", layout = "Layout and markers", text = "View’s text", id = UUID()
        let larger = LampTextAppearance(size: 21, lineSpacing: 6, typeface: nil, defaultTypeface: nil,
                                        sizes: .readerText, lineSpacings: .readerLineSpacing)
        let changes: [(names: Set<String>, change: () -> Void)] = [
            ([], { defaults.set(1, forKey: "lamp.test.unread") }),
            ([], { host.selectedVerse = .withNote }),
            ([column], { pane.column = .study }),
            ([layout], { defaults.set(ReaderLayoutMode.versePerLine.rawValue, forKey: "reader.layoutMode") }),
            ([layout], { defaults.set(false, forKey: ReaderCrossReferenceMarkers.key) }),
            ([text], { host.publishText(larger, by: id) }),
            ([], { host.publishText(larger, by: id) }),
            ([column, layout], { host.place = .books }),
            ([text], { host.publishText(nil, by: id) }),
        ]
        await expect(changes, of: menu, on: desk)
    }

    /// A window's places as View sees their text: the reader's from around
    /// every place, as in the library window, a book's from its own menu, and
    /// an article's, whose menu isn't View's.
    private struct Proses: View {
        let shown: Shown
        @AppStorage("reader.fontSize") private var size = LampTextScale.readerText.defaultValue
        @AppStorage("reader.lineSpacing") private var spacing = LampTextScale.readerLineSpacing.defaultValue
        @AppStorage("reader.typeface") private var typeface = ProseTypeface.readerDefault
        @AppStorage("books.fontSize") private var bookSize = LampTextScale.bookText.defaultValue
        @AppStorage("books.lineSpacing") private var bookSpacing = LampTextScale.bookLineSpacing.defaultValue

        var reader: ProseTextSettings {
            ProseTextSettings(fontSize: $size, lineSpacing: $spacing, typeface: $typeface, defaultTypeface: .readerDefault,
                              fontScale: .readerText, lineSpacingScale: .readerLineSpacing)
        }

        var body: some View {
            ZStack {
                Text("John 11")
                if shown.place != .reader {
                    TextSizeMenu(fontSize: $bookSize, lineSpacing: $bookSpacing, fontScale: .bookText,
                                 lineSpacingScale: .bookLineSpacing, isInViewMenu: shown.place == .books)
                }
            }
            .modifier(OffersText(settings: shown.place == .reader ? reader : nil))
        }
    }

    /// The Reader's own menu, whose rows View's do the same as.
    private struct ReadersMenu: View {
        @AppStorage("reader.fontSize") private var size = LampTextScale.readerText.defaultValue
        @AppStorage("reader.lineSpacing") private var spacing = LampTextScale.readerLineSpacing.defaultValue
        @AppStorage("reader.typeface") private var typeface = ProseTypeface.readerDefault

        var body: some View {
            TextSizeMenuItems(text: ProseTextSettings(
                fontSize: $size, lineSpacing: $spacing, typeface: $typeface, defaultTypeface: .readerDefault,
                fontScale: .readerText, lineSpacingScale: .readerLineSpacing
            ))
        }
    }

    @Test func viewSetsTheTextOfThePlaceInFront() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.text.")
        defer { temporary.remove() }
        let defaults = temporary.defaults, desk = Desk(notifications: .default), shown = Shown()
        let (window, host) = desk.open(.library), (other, _) = desk.open(.library)
        defer { for window in [window, other] { window.contentView = nil } }
        let view = NSHostingView(rootView: Proses(shown: shown).environment(\.commandHost, host).defaultAppStorage(defaults))
        window.contentView = view
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: TextRows(windows: desk.registry))
        let own = NSHostingMenu(rootView: ReadersMenu().defaultAppStorage(defaults))
        func settle() async {
            await turns(view)
            await refresh(menu)
            await refresh(own)
        }
        func everyRow(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(everyRow) ?? []) } }
        func isOn(_ title: String, in menu: NSMenu) throws -> Bool {
            try #require(everyRow(menu).first { $0.title == title && $0.submenu == nil }, "\(title)").isEnabled
        }
        func choose(_ title: String) throws {
            let row = try #require(everyRow(menu).first { $0.title == title && $0.submenu == nil }, "\(title)")
            try #require(row.isEnabled, "\(title)")
            row.menu?.performActionForItem(at: try #require(row.menu?.index(of: row)))
        }
        // At every end, and at the defaults, View's rows are on just where the reader's own are.
        let sizes = LampTextScale.readerText, spacings = LampTextScale.readerLineSpacing
        // The view has to be there to be told of a change.
        await settle()
        for size in [sizes.minimum, sizes.defaultValue, sizes.maximum] {
            for spacing in [spacings.minimum, spacings.defaultValue, spacings.maximum] {
                defaults.set(size, forKey: "reader.fontSize")
                defaults.set(spacing, forKey: "reader.lineSpacing")
                await settle()
                #expect(Self.lines(menu) == Self.lines(LampMenuBar.textRows(host.text)))
                for (title, expected) in [
                    ("Larger", size < sizes.maximum), ("Smaller", size > sizes.minimum),
                    ("Looser", spacing < spacings.maximum), ("Tighter", spacing > spacings.minimum),
                    ("Reset Text Appearance", size != sizes.defaultValue || spacing != spacings.defaultValue),
                ] {
                    #expect(try isOn(title, in: menu) == expected, "\(title) at \(size), \(spacing)")
                    #expect(try isOn(title, in: own) == expected, "\(title) at \(size), \(spacing), in the reader's menu")
                }
            }
        }
        try choose("Reset Text Appearance")
        #expect(defaults.double(forKey: "reader.fontSize") == sizes.defaultValue)
        #expect(defaults.double(forKey: "reader.lineSpacing") == spacings.defaultValue)
        await settle()
        for title in ["Looser", "Sans Serif"] { try choose(title) }
        #expect(defaults.double(forKey: "reader.lineSpacing") == spacings.stepped(spacings.defaultValue, by: 1))
        #expect(defaults.string(forKey: "reader.typeface") == ProseTypeface.sansSerif.rawValue)

        // By its keys, each press from the size the last one left.
        for (code, others, size) in [(24, .maskShift, 1), (24, .maskShift, 2), (27, [], 1)] as [(UInt16, CGEventFlags, Double)] {
            let press = try #require(LampMeasure.commandKey(code, others))
            #expect(menu.performKeyEquivalent(with: press))
            #expect(defaults.double(forKey: "reader.fontSize") == sizes.defaultValue + size)
        }

        // A book's is its own, with no typeface here to choose.
        shown.place = .books
        await settle()
        #expect(host.text?.sizes == .bookText)
        try choose("Larger")
        #expect(defaults.double(forKey: "books.fontSize") == LampTextScale.bookText.defaultValue + 1)
        #expect(defaults.double(forKey: "reader.fontSize") == sizes.defaultValue + 1)
        #expect(try !isOn("Serif", in: menu))
        // One whose menu isn't View's leaves nothing to set, as a sheet over the text does.
        shown.place = .dictionaries
        await settle()
        #expect(everyRow(menu).allSatisfy { $0.submenu != nil || !$0.isEnabled })
        shown.place = .reader
        await settle()
        #expect(try isOn("Larger", in: menu))
        let sheet = FakeWindow()
        sheet.sheetOf = window
        desk.bringForward(sheet)
        await settle()
        #expect(everyRow(menu).allSatisfy { $0.submenu != nil || !$0.isEnabled })
        desk.bringForward(other)
        await settle()
        #expect(try !isOn("Larger", in: menu))
    }

    /// Where two views in a window have a text, View names one and sets that one.
    @Test func onlyTheTextViewNamesIsSet() async throws {
        let desk = Desk(notifications: .default)
        let (window, host) = desk.open(.library)
        defer { window.contentView = nil }
        desk.bringForward(window)
        final class Sizes { var of = [16.0, 24.0] }
        let sizes = Sizes()
        func text(_ index: Int) -> ProseTextSettings {
            ProseTextSettings(fontSize: Binding { sizes.of[index] } set: { sizes.of[index] = $0 }, lineSpacing: .constant(6))
        }
        let view = NSHostingView(rootView: ZStack {
            Text("John 11").modifier(OffersText(settings: text(0)))
            Text("John 12").modifier(OffersText(settings: text(1)))
        }.environment(\.commandHost, host))
        window.contentView = view
        await turns(view)
        let named = try #require(sizes.of.firstIndex { $0 == host.text?.size })
        var expected = sizes.of
        expected[named] += 1
        desk.registry.step(.text(.larger))
        #expect(sizes.of == expected)
    }

    /// The places that have a text for View, and no others.
    @Test func theReaderABookAndAWritingBeingReadOfferTheirText() throws {
        #expect(try source("Library/LibraryRootView.swift").contains(".modifier(OffersText(settings: showsReader ? readerText : nil))"))
        let library = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library")
        var given: [String] = []
        for file in try FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path })
        where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            given += text.matches(of: #/fontSize: \$(\w+),(?:(?!TextSizeMenu\()[\s\S])*?isInViewMenu: true/#).map { "\(file.lastPathComponent) \($0.output.1)" }
        }
        #expect(given == ["BookModulesView.swift fontSize", "DevotionalsAndQuizzesView.swift devotionalFontSize"])
    }

    // MARK: - Passage

    /// A library window's Reader, as the menus are told of it.
    @Observable fileprivate final class Read {
        var current: String?
        var canReadAloud = false
        var companions = CommandPaletteWindows.Host.Companions()
    }

    private struct PassageReader: View {
        let read: Read
        @ObservedObject var model: LibraryModel

        var body: some View {
            Text("John 11").modifier(SaysTranslations(
                current: read.current, canReadAloud: read.canReadAloud, companions: read.companions, model: model
            ))
        }
    }

    /// Runs `body` with eight translations installed, one of them hidden.
    private func withTranslations(_ body: (LibraryModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.menu.translations.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for id in ["AAA", "BBB", "CCC", "DDD", "EEE", "FFF", "GGG", "HHH"] {
            _ = try await library.install(from: ModuleMediaFixture.translation(id: id, in: root))
        }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        model.setModuleHidden("BBB", hidden: true)
        try await body(model)
    }

    /// The Reader's, then those its own window read last, then the library's,
    /// each switched to in the library window.
    @Test func passageListsTheTranslationsItsWindowReadLast() async throws {
        guard #available(macOS 15, *) else { return }
        try await withTranslations { model in
            let desk = Desk(), read = Read(), otherRead = Read()
            read.current = "AAA"
            otherRead.current = "HHH"
            let (window, host) = desk.open(.library), (other, otherHost) = desk.open(.library)
            defer { for window in [window, other] { window.contentView = nil } }
            let view = NSHostingView(rootView: PassageReader(read: read, model: model).environment(\.commandHost, host))
            let otherView = NSHostingView(rootView: PassageReader(read: otherRead, model: model).environment(\.commandHost, otherHost))
            window.contentView = view
            other.contentView = otherView
            host.place = .reader
            otherHost.place = .reader
            desk.bringForward(window)
            let menu = NSHostingMenu(rootView: TranslationMenu(windows: desk.registry))
            func check(_ names: [String], on: [String], at line: SourceLocation = #_sourceLocation) async throws {
                await turns(view)
                await turns(otherView)
                await refresh(menu)
                let list = try #require(menu.items.first?.submenu)
                #expect(list.items.filter { !$0.isSeparatorItem }.map(\.title) == names + ["All Translations…"], sourceLocation: line)
                #expect(list.items.filter { $0.state == .on }.map(\.title) == on, sourceLocation: line)
            }
            // Six of the library's, without the hidden one.
            try await check(["AAA", "CCC", "DDD", "EEE", "FFF", "GGG"], on: ["AAA"])
            read.current = "HHH"
            try await check(["AAA", "CCC", "DDD", "EEE", "FFF", "HHH"], on: ["HHH"])
            // Those read stay, wherever the library has them, while the rest give way.
            read.current = "GGG"
            try await check(["AAA", "CCC", "DDD", "EEE", "GGG", "HHH"], on: ["GGG"])
            // One being read is there though it is hidden.
            read.current = "BBB"
            try await check(["AAA", "CCC", "DDD", "GGG", "HHH", "BBB"], on: ["BBB"])
            read.current = "CCC"
            try await check(["AAA", "CCC", "DDD", "EEE", "GGG", "HHH"], on: ["CCC"])
            model.setModuleHidden("DDD", hidden: true)
            try await check(["AAA", "CCC", "EEE", "FFF", "GGG", "HHH"], on: ["CCC"])

            let list = try #require(menu.items.first?.submenu)
            try choose("GGG", of: list)
            try choose("All Translations…", of: list)
            #expect(desk.posted.map(\.command) == [.route(.reader(.translation("GGG"))), .showPalette(.translations)])
            #expect(desk.posted.allSatisfy { $0.window === window })

            // The other window read none of these.
            desk.bringForward(other)
            try await check(["AAA", "CCC", "EEE", "FFF", "GGG", "HHH"], on: ["HHH"])
            #expect(list.items.allSatisfy { $0.isSeparatorItem || $0.isEnabled })
            let row = try #require(list.items.firstIndex { $0.title == "GGG" })
            desk.bringForward(FakeWindow())
            list.performActionForItem(at: row)
            #expect(desk.posted.count == 2)
            desk.bringForward(other)
            otherHost.place = .books
            try await check(["AAA", "CCC", "EEE", "FFF", "GGG", "HHH"], on: ["HHH"])
            #expect(list.items.allSatisfy { !$0.isEnabled })
        }
    }

    @Test func passageStartsAndStopsReadAloud() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (window, host) = desk.open(.library)
        host.place = .reader
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: ReadAloudRows(windows: desk.registry))
        func enabled() async -> [String] {
            await refresh(menu)
            return menu.items.filter(\.isEnabled).map(\.title)
        }
        #expect(await enabled() == [])
        host.canReadAloud = true
        #expect(await enabled() == ["Read Aloud", "Read Chapter from Beginning"])
        host.selectedVerse = .withoutNote
        #expect(await enabled() == ["Read Aloud", "Read Chapter from Beginning", "Read from Selected Verse"])
        for title in ["Read Aloud", "Read Chapter from Beginning", "Read from Selected Verse"] { try choose(title, of: menu) }
        #expect(desk.posted.map(\.command) == [
            .route(.reader(.readFromVerse)), .route(.reader(.readFromBeginning)), .route(.reader(.readFromVerse)),
        ])
        // By its key, which starts it and stops it.
        let press = try #require(LampMeasure.commandKey(15, .maskControl))
        #expect(menu.performKeyEquivalent(with: press))
        #expect(desk.posted.count == 4 && desk.posted.last?.command == .route(.reader(.readFromVerse)))
        let reader = read(aloudOn: desk)
        host.canReadAloud = false
        #expect(await enabled() == ["Stop Read Aloud"])
        #expect(menu.performKeyEquivalent(with: press))
        #expect(reader.state == .stopped && desk.posted.count == 4)
        host.canReadAloud = true
        host.publish(.init(.planReading, .init()), by: UUID())
        #expect(await enabled() == ["Read Aloud", "Read Reading from Beginning", "Read from Selected Verse"])
        host.place = .books
        #expect(await enabled() == [])
        // A sheet over the Reader has the keys.
        host.place = .reader
        #expect(await enabled().count == 3)
        let sheet = FakeWindow()
        sheet.sheetOf = window
        desk.bringForward(sheet)
        // Chosen before the menu is drawn again.
        menu.performActionForItem(at: 0)
        #expect(await enabled() == [] && desk.posted.count == 4)
    }

    /// A Reader reading aloud, with nothing heard.
    private func read(aloudOn desk: Desk) -> ReadAloudController {
        let reader = ReadAloudController(readingAloud: desk.readingAloud) { _ in }
        reader.play(items: [.init(reference: 43_011_035, verseNumber: 35, text: "Jesus wept.")],
                    startingAt: nil, language: "en", rate: 0.5) {}
        return reader
    }

    /// Whichever window reads, and whatever is in front, Stop ends it where it is.
    @Test func aReadingIsStoppedFromAnyWindow() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (behind, behindHost) = desk.open(.library), (writing, _) = desk.open(.writing), (library, host) = desk.open(.library)
        behindHost.place = .reader
        let sheet = FakeWindow()
        sheet.sheetOf = library
        let menu = NSHostingMenu(rootView: ReadAloudRows(windows: desk.registry))
        func enabled() async -> [String] {
            await refresh(menu)
            return menu.items.filter(\.isEnabled).map(\.title)
        }
        let places: [(name: String, place: LampLibraryPlace, front: NSWindow)] = [
            ("the Reader", .reader, library), ("Books", .books, library), ("a writing's window", .reader, writing),
            ("Settings", .reader, FakeWindow()), ("a sheet", .reader, sheet),
        ]
        for (name, place, front) in places {
            host.place = place
            desk.bringForward(front)
            #expect(await enabled() == [], "\(name)")
            let readers = [read(aloudOn: desk), read(aloudOn: desk)]
            #expect(await enabled() == ["Stop Read Aloud"], "\(name)")
            let help = LampMenuBar.readAloudRows(desk.registry.menuContext(aiEnabled: true))[0]
            #expect(help.title == "Stop Read Aloud" && help.isEnabled, "\(name)")
            for window in [library, behind] { window.asked = [] }
            try choose("Stop Read Aloud", of: menu)
            #expect(readers.map(\.state) == [.stopped, .stopped], "\(name)")
            #expect(desk.posted.isEmpty && library.asked == [] && behind.asked == [], "\(name)")
        }
        // One whose tab has gone can still be heard, and stopped.
        _ = read(aloudOn: desk)
        #expect(await enabled() == ["Stop Read Aloud"])
        try choose("Stop Read Aloud", of: menu)
        #expect(await enabled() == [])

        // Ended or begun since the menu was drawn.
        host.place = .reader
        host.canReadAloud = true
        desk.bringForward(library)
        let ended = read(aloudOn: desk)
        #expect(await enabled().first == "Stop Read Aloud")
        ended.stop()
        try choose("Stop Read Aloud", of: menu)
        #expect(desk.posted.isEmpty)
        #expect(await enabled().first == "Read Aloud")
        let begun = read(aloudOn: desk)
        try choose("Read Aloud", of: menu)
        #expect(begun.state == .stopped && desk.posted.isEmpty)
    }

    /// The windows' own Readers say so to the menu bar itself.
    @Test func aReaderSaysThatItIsReadingAloud() throws {
        #expect(CommandPaletteWindows.registry.readingAloud === ReadingAloud.shared)
        let reader = ReadAloudController { _ in }
        reader.play(items: [.init(reference: 43_011_035, verseNumber: 35, text: "Jesus wept.")],
                    startingAt: nil, language: "en", rate: 0.5) {}
        #expect(ReadingAloud.shared.isOn)
        reader.stop()
        #expect(try source("Library/ReaderWorkspace.swift").contains("let readAloud = ReadAloudController()"))
    }

    @Test func passageDrawsOnlyTheRowsThatChange() async {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (window, host) = desk.open(.library)
        host.place = .reader
        desk.bringForward(window)
        let menu = NSHostingMenu(rootView: Group {
            TranslationMenu(windows: desk.registry)
            CompanionRows(windows: desk.registry)
            ReadAloudRows(windows: desk.registry)
        })
        let translation = "Translation", aloud = "Read Aloud", companions = "Companions"
        var readers: [ReadAloudController] = []
        let changes: [(names: Set<String>, change: () -> Void)] = [
            ([], { host.publish(.init(.chapter, .init(next: true)), by: UUID()) }),
            ([aloud], { host.selectedVerse = .withoutNote }),
            ([aloud], { host.canReadAloud = true }),
            ([aloud], { readers.append(read(aloudOn: desk)) }),
            ([], { readers.append(read(aloudOn: desk)) }),
            ([], { readers[0].stop() }),
            ([aloud], { readers[1].stop() }),
            ([translation], { host.translations = [.init(title: "English", rows: [.init(id: "BSB", title: "BSB")])] }),
            ([companions], { host.companions = .init(canAdd: true) }),
            ([translation, companions, aloud], { host.place = .books }),
        ]
        await expect(changes, of: menu, on: desk)
    }

    @Test func passageAddsAColumnAndSwapsTwo() async throws {
        guard #available(macOS 15, *) else { return }
        try await withTranslations { model in
            let temporary = TemporaryDefaults("lamp.menu.companions.")
            defer { temporary.remove() }
            let defaults = temporary.defaults
            let companions = ReaderCompanions(store: defaults), layout = ReaderLayoutChoice(store: defaults)
            @MainActor func offer() -> [Bool] {
                let offer = companions.offer(beside: "AAA", layout: layout.mode, in: model)
                return [offer.canAdd, offer.canSwap]
            }
            @MainActor func add() -> [String] {
                companions.add(beside: "AAA", layout: layout, in: model)
                return companions.translations(beside: "AAA", in: model).map(\.id)
            }
            // One column has nothing to swap, and goes side by side.
            layout.choose(.versePerLine)
            #expect(offer() == [true, false])
            #expect(add() == ["CCC"] && layout.mode == .sideBySide)
            #expect(defaults.string(forKey: "reader.companionTranslationIDs") ?? "" == "")
            #expect(offer() == [true, true])
            // Then each that isn't read here and isn't hidden, until there is no room.
            #expect(add() == ["CCC", "DDD"] && offer() == [true, false])
            #expect(add() == ["CCC", "DDD", "EEE"] && offer() == [false, false])
            #expect(add() == ["CCC", "DDD", "EEE"])
            // The columns last read come back.
            layout.leaveSideBySide()
            #expect(layout.mode == .versePerLine && offer() == [true, false])
            #expect(add() == ["CCC", "DDD", "EEE"] && layout.mode == .sideBySide)
            // No other to read, and no passage.
            for id in ["CCC", "DDD", "EEE", "FFF", "GGG"] { model.setModuleHidden(id, hidden: true) }
            #expect(offer() == [false, true])
            model.setModuleHidden("HHH", hidden: true)
            #expect(offer() == [false, false])
            layout.leaveSideBySide()
            #expect(offer() == [false, false])
            model.setModuleHidden("HHH", hidden: false)
            #expect(companions.offer(beside: nil, layout: layout.mode, in: model) == .init())

            let desk = Desk(), read = Read()
            let (window, host) = desk.open(.library)
            defer { window.contentView = nil }
            let view = NSHostingView(rootView: PassageReader(read: read, model: model).environment(\.commandHost, host))
            window.contentView = view
            host.place = .reader
            desk.bringForward(window)
            let menu = NSHostingMenu(rootView: CompanionRows(windows: desk.registry))
            let offers: [(CommandPaletteWindows.Host.Companions, [Bool])] = [
                (.init(), [false, false]), (.init(canAdd: true), [true, false]),
                (.init(canSwap: true), [false, true]), (.init(canAdd: true, canSwap: true), [true, true]),
            ]
            for (offer, enabled) in offers {
                read.companions = offer
                await turns(view)
                await refresh(menu)
                #expect(menu.items.map(\.isEnabled) == enabled)
            }
            #expect(menu.items.map(\.title) == ["Add a Companion Translation", "Swap Translations"])
            for row in 0..<2 { menu.performActionForItem(at: row) }
            #expect(desk.posted.map(\.command) == [.route(.reader(.addCompanion)), .route(.reader(.swapTranslations))])
            host.place = .books
            await refresh(menu)
            #expect(menu.items.allSatisfy { !$0.isEnabled })
            host.place = .reader
            await refresh(menu)
            desk.bringForward(FakeWindow())
            menu.performActionForItem(at: 0)
            #expect(desk.posted.count == 2)
            await refresh(menu)
            #expect(menu.items.allSatisfy { !$0.isEnabled })
        }
    }

    /// `LibraryRootView` is too much to host, so its source is read.
    @Test func theLibraryWindowReadsWhatPassageAsks() throws {
        let root = try source("Library/LibraryRootView.swift")
        let start = try #require(root.range(of: "private func follow(_ request: ReaderRequest) {")).upperBound
        let follow = root[start...].components(separatedBy: "\n    }\n")[0]
        for line in [
            "guard model.translations.contains(where: { LampExactID.same($0.id, id) }) else { return }",
            "workspace.switchTranslation(to: id)",
            "case .readFromBeginning: if canReadAloud { startReadAloud(at: nil) }",
            "case .readFromVerse: if canReadAloud { startReadAloud(at: workspace.selectedVerseReference) }",
        ] { #expect(follow.contains(line), "\(line)") }
        // Nothing is changed in a Reader out of sight.
        #expect(follow.components(separatedBy: "switch request {")[0].contains("guard isReaderSelection(selection) else { return }"))
        // A request waits for the tabs, as the first one is replaced by those left open.
        #expect(root.contains("""
                    case .reader(let request):
                        guard model.hasReadLibrary && hasRestoredReaderTabs else { pendingRoute = route; return }
                        follow(request)
            """))
        #expect(root.contains(
            "current: workspace.selectedTranslationID, canReadAloud: canReadAloud, companions: companionOffer, model: model"))
        #expect(follow.contains(
            "companionChoices.add(beside: workspace.selectedTranslationID, layout: layoutChoice, in: model)"))
        #expect(root.contains(
            "companionChoices.offer(beside: workspace.selectedTranslationID, layout: layoutChoice.mode, in: model)"))
        // The page's own button adds the same column.
        #expect(try source("Library/TranslationReaderView.swift").contains(
            "companionChoices.add(beside: chapter.translationID, layout: layoutChoice, in: model)"))
    }

    // MARK: - Study

    private static let judea = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "judea", title: "Villages of Judea")
    private static let bethany = LampPinnedItem(
        kind: .bibleDictionaryEntry, moduleID: "words", key: "bethany", title: "Bethany")

    /// Its rows are the model's in every place and window, off only where
    /// they would do nothing, and each goes to the library window.
    @Test func studyReadsTheWindowInFrontAndTheLibrarysPane() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.study.")
        defer { temporary.remove() }
        let desk = Desk(), link = ReaderScrollLink(defaults: temporary.defaults)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let menu = NSHostingMenu(rootView: Group {
            StudyTools(windows: desk.registry)
            StudyPin(windows: desk.registry)
            StudyNoteRow(windows: desk.registry)
            LinkStudyScrollingRow(windows: desk.registry)
        })
        var recent: NSMenu? { menu.items.first { $0.title == "Recent Pins" }?.submenu }
        /// Holds the menu against the model, and the model against what is given here.
        func check(_ name: String, _ change: (inout LampMenuContext) -> Void) async throws {
            for _ in 0..<5 {
                menu.update()
                recent?.update()
                await turns(NSView())
            }
            var context = LampMenuContext()
            change(&context)
            let model = try #require(LampMenuBar.menus(context).first { $0.title == "Study" }).items
            #expect(Self.lines(menu) == Self.lines(model), "\(name)")
        }
        @discardableResult func choose(_ title: String) throws -> PendingLibraryCommands.Command? {
            let row = try #require(menu.items.firstIndex { $0.title == title }, "\(title)")
            try #require(menu.items[row].isEnabled, "\(title)")
            let before = desk.posted.count
            menu.performActionForItem(at: row)
            return desk.posted.count == before + 1 ? desk.posted.last?.command : nil
        }
        // As the last window left it, which is where a new one starts.
        try await check("no window") { $0.linksStudyScrolling = ReaderScrollLink.isLinked() }

        let (library, host) = desk.open(.library)
        host.pane = pane
        host.scrollLink = link
        host.place = .reader
        desk.bringForward(library)
        try await check("the Reader, its column shut") { ($0.window, $0.place) = (.library, .reader) }
        pane.pinBesideReader(Self.judea)
        pane.pinBesideReader(Self.bethany)
        pane.apply(.showTool(.verse))
        host.selectedVerse = .withNote
        host.recentPins = [.init(item: Self.judea, title: "Villages of Judea — A Bible Atlas")]
        func pinned(_ context: inout LampMenuContext) {
            context.window = .library
            context.place = .reader
            context.study = pane.study
            context.isStudyColumnOpen = true
            context.recentPins = [.init(id: "0", title: "Villages of Judea — A Bible Atlas")]
            context.selectedVerse = .withNote
        }
        try await check("the Reader, Verse over a pin", pinned)
        #expect(menu.items.filter { $0.state == .on }.map(\.title) == ["Verse", "Link Study Tool Scrolling"])
        #expect(try choose("Commentary") == .route(.study(.tool(.commentary))))
        #expect(try choose("Lexicon") == .route(.study(.tool(.lexicon))))
        #expect(try choose("Bethany") == .route(.study(.pinned)))
        #expect(try choose("Back to Villages of Judea") == .route(.study(.previousPin)))
        #expect(try choose("Choose Pin…") == .route(.section(.dictionaries)))
        #expect(try choose("Open in Dictionaries") == .route(.study(.openPin)))
        #expect(try choose("Unpin Bethany") == .unpin)
        #expect(try choose("Edit Note") == .route(.study(.note)))

        // Its own window's, by the row's key and not by a command.
        try choose("Link Study Tool Scrolling")
        #expect(!link.isLinked)
        try await check("unlinked") { pinned(&$0); $0.linksStudyScrolling = false }
        host.place = .dictionaries
        let offered = UUID()
        host.publishPin(Self.bethany, by: offered)
        try await check("Dictionaries, on the pinned article") {
            pinned(&$0)
            $0.place = .dictionaries
            $0.pinnable = Self.bethany
            $0.itemInFront = Self.bethany.id
            $0.linksStudyScrolling = false
        }

        // Settings, or a sheet, in front of it or of the Reader: nothing
        // there is acted on or checked, and the library's own rows stay.
        let sheet = FakeWindow()
        sheet.sheetOf = library
        for place in [LampLibraryPlace.dictionaries, .reader] {
            for cover in [FakeWindow(), sheet] {
                desk.bringForward(library)
                host.place = place
                pane.follow(.tool(.verse))
                host.publishPin(place == .reader ? nil : Self.bethany, by: offered)
                for _ in 0..<5 { menu.update(); await turns(NSView()) }
                let rows = menu.items.filter { ["Pin Bethany Beside Reader", "Edit Note", "Link Study Tool Scrolling"].contains($0.title) }
                #expect(rows.filter(\.isEnabled).map(\.title) == (place == .reader
                    ? ["Edit Note", "Link Study Tool Scrolling"] : ["Pin Bethany Beside Reader"]))
                let before = (desk.posted.count, link.isLinked)
                desk.bringForward(cover)
                // Chosen before the menu is drawn again.
                for row in rows where row.isEnabled { menu.performActionForItem(at: menu.index(of: row)) }
                #expect(desk.posted.count == before.0)
                #expect(link.isLinked == before.1)
                try await check("\(place), covered") {
                    pinned(&$0)
                    ($0.window, $0.place) = (.none, nil)
                    $0.linksStudyScrolling = false
                }
                #expect(menu.items.first { $0.title == "Choose Pin…" }?.isEnabled == true)
                #expect(menu.items.first { $0.title == "Open in Dictionaries" }?.isEnabled == true)
                // Help lists the rows as they are for the window behind it.
                let help = desk.registry.menuContext(aiEnabled: true)
                #expect(help.window == .library && help.place == place && help.selectedVerse == .withNote)
                #expect(help.pinnable == (place == .reader ? nil : Self.bethany) && help.itemInFront == help.pinnable?.id)
            }
        }

        // From a writing's window the pin goes to the library, which comes forward for it.
        let (writing, writingHost) = desk.open(.writing)
        let waited = LampPinnedItem.writing(moduleID: "writing", id: "waited", title: "Why Jesus Waited")
        writingHost.publishPin(waited, by: UUID())
        desk.bringForward(writing)
        try await check("a writing's window") {
            pinned(&$0)
            ($0.window, $0.place, $0.pinnable, $0.selectedVerse) = (.writing, nil, waited, .none)
            $0.itemInFront = waited.id
            $0.linksStudyScrolling = false
        }
        library.asked = []
        #expect(try choose("Unpin Bethany") == .unpin)
        #expect(library.asked == [], "unpinning brought the library forward")
        #expect(try choose("Pin Why Jesus Waited Beside Reader") == .route(.study(.pin(waited))))
        #expect(library.asked == ["key"])
        try #require(recent).performActionForItem(at: 0)
        #expect(desk.posted.last?.command == .route(.study(.pin(Self.judea))))
        #expect(try choose("Notes") == .route(.study(.tool(.notes))))
        #expect(desk.posted.allSatisfy { $0.window === library })

        // The library closed as Recent Pins was open: nothing opens for the
        // pin, and a window opened later doesn't take it.
        let posted = desk.posted.count
        desk.windows.removeAll { $0 === library }
        try #require(recent).performActionForItem(at: 0)
        _ = desk.open(.library)
        desk.turn()
        #expect(desk.posted.count == posted)
    }

    /// Moving about the library draws again only what names where it is, and
    /// choosing a verse only the note's row.
    @Test func studyDrawsOnlyTheRowsThatChange() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.studyDraws.")
        defer { temporary.remove() }
        let desk = Desk()
        let (library, host) = desk.open(.library)
        // The host leaves its pane to the window's contents to keep.
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let link = ReaderScrollLink(defaults: temporary.defaults), linking = "Link Study Tool Scrolling"
        host.pane = pane
        host.scrollLink = link
        host.place = .reader
        desk.bringForward(library)
        let menu = NSHostingMenu(rootView: Group {
            StudyTools(windows: desk.registry)
            StudyPin(windows: desk.registry)
            StudyNoteRow(windows: desk.registry)
            LinkStudyScrollingRow(windows: desk.registry)
        })
        func drawn(_ change: () -> Void) async -> Set<String> {
            let before = desk.registry.menuRedraws
            change()
            for _ in 0..<3 { menu.update(); await turns(NSView()) }
            return Set(desk.registry.menuRedraws.merging(before) { $0 - $1 }.filter { $0.value != 0 }.keys)
        }
        _ = await drawn {}
        let changes: [(names: Set<String>, change: () -> Void)] = [
            (["Add or Edit Note"], { host.selectedVerse = .withoutNote }),
            (["Study’s pin"], { host.publishPin(Self.bethany, by: UUID()) }),
            ([], { host.history = .init(previous: true) }),
            (["Study’s tools", "Study’s pin"], { pane.follow(.tool(.lexicon)) }),
            // As a note takes the caret, and gives it up.
            ([], { link.isSuspended = true }),
            ([], { link.isSuspended = false }),
            ([linking], { link.isLinked.toggle() }),
        ]
        for (index, (names, change)) in changes.enumerated() {
            let redrawn = await drawn(change)
            #expect(redrawn == names, "change \(index)")
        }
    }

    /// A pin can be chosen from a writing's window with the library closed.
    @Test func aPinWaitsForALibraryWindowWhereNoneIsOpen() {
        let desk = Desk()
        _ = desk.open(.writing)
        var opened = 0
        let pin = PendingLibraryCommands.Command.route(.study(.pin(Self.bethany)))
        let search = PendingLibraryCommands.Command.route(.section(.search))
        // One window for two requests, which follows the last.
        for (asked, taken) in [([pin, pin], pin), ([search, pin], pin), ([pin, search], search)] {
            opened = 0
            for command in asked { desk.registry.send(command) { opened += 1 } }
            #expect(opened == 1 && desk.posted.isEmpty)
            let (window, _) = desk.open(.library)
            desk.turn()
            #expect(desk.posted.map(\.command) == [taken] && desk.posted.allSatisfy { $0.window === window })
            desk.posted = []
            desk.windows.removeAll { $0 === window }
        }
        // Not one opened long after for another reason.
        desk.registry.send(pin) {}
        desk.now += 60
        let (behind, _) = desk.open(.library)
        desk.turn()
        #expect(desk.posted.isEmpty)

        // The button's own window, whichever is in front.
        behind.minimised = true
        let (front, _) = desk.open(.library)
        desk.registry.send(pin, in: behind) { opened += 1 }
        #expect(behind.asked == ["restore", "key"] && front.asked.isEmpty && opened == 1)
        #expect(desk.posted.count == 1 && desk.posted[0].window === behind)
    }

    /// As one place gives way to another, the new one can offer its item
    /// before the old one says it has gone.
    @Test func whatIsOnScreenIsOfferedToPin() async {
        let host = CommandPaletteWindows.Host(kind: .library)
        let shown = Shown()
        struct Places: View {
            let shown: Shown
            var body: some View {
                if shown.place == .dictionaries { Text("Bethany").modifier(OffersPin(item: LampWindowRegistryTests.bethany)) }
                if shown.place == .books { Text("Judea").modifier(OffersPin(
                    item: shown.inPlan ? nil : LampWindowRegistryTests.judea, shown: LampWindowRegistryTests.judea.id
                )) }
            }
        }
        let view = NSHostingView(rootView: Places(shown: shown).environment(\.commandHost, host))
        for (place, inPlan, item) in [
            (LampLibraryPlace.dictionaries, false, Self.bethany as LampPinnedItem?), (.books, false, Self.judea),
            (.books, true, nil), (.books, false, Self.judea), (.dictionaries, false, Self.bethany), (.reader, false, nil),
        ] {
            (shown.place, shown.inPlan) = (place, inPlan)
            await turns(view)
            #expect(host.pinnable == item, "\(place)")
            // Judea in a plan stands for a document that can't be pinned.
            #expect(host.itemInFront == (place == .books ? Self.judea : item)?.id, "\(place)")
        }
        let first = UUID(), second = UUID()
        host.publishPin(Self.bethany, by: first)
        host.publishPin(Self.judea, by: second)
        host.publishPin(nil, by: first)
        #expect(host.pinnable == Self.judea)
        host.publishPin(nil, by: second)
        #expect(host.pinnable == nil)
    }

    private struct Studying: View {
        @ObservedObject var reader: ReaderWorkspace
        @ObservedObject var model: LibraryModel
        let pane: StudyPaneState

        var body: some View {
            Text("John 1").modifier(SaysStudy(verse: reader.verseForNote, pane: pane, model: model))
        }
    }

    /// The row reads Edit Note for a note in the module chosen in Notes, as
    /// the reader's own menu does.
    @Test func aWindowSaysWhichVerseIsChosenAndWhatWasPinned() async throws {
        let temporary = TemporaryDefaults("lamp.menu.saysStudy.")
        defer { temporary.remove() }
        try await withReader(at: 1) { reader, model in
            await isRead(reader)
            let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
            let other = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
            let host = CommandPaletteWindows.Host(kind: .library)
            let view = NSHostingView(rootView: Studying(reader: reader, model: model, pane: pane).environment(\.commandHost, host))
            reader.focusVerse(nil)
            await turns(view)
            #expect(host.selectedVerse == .none && host.recentPins.isEmpty)
            let verse = 43_001_001
            reader.focusVerse(verse)
            await turns(view)
            #expect(host.selectedVerse == .withoutNote)
            try await model.savePersonalNote(reference: verse, title: "In the beginning", content: "Words",
                                             verseReferences: [verse], footnotes: [])
            await turns(view)
            #expect(host.selectedVerse == .withNote)
            let study = try await model.library.createEditableModule(kind: .notes, name: "Study")
            await model.refreshNow()
            await turns(view)
            #expect(host.selectedVerse == .withNote)
            // Chosen in another window, where this pane has chosen none.
            other.chooseNoteModule(study.id, in: model)
            await turns(view)
            #expect(pane.noteTarget == nil && host.selectedVerse == .withoutNote)
            pane.chooseNoteModule(LampPersonalModule.notes.id, in: model)
            await turns(view)
            #expect(host.selectedVerse == .withNote)
            pane.chooseNoteModule(study.id, in: model)
            await turns(view)
            #expect(host.selectedVerse == .withoutNote)

            pane.pinBesideReader(Self.judea)
            pane.pinBesideReader(Self.bethany)
            await turns(view)
            #expect(host.recentPins == [.init(item: Self.judea, title: "Villages of Judea — atlas")])
            // Pinned in another window.
            let waited = LampPinnedItem.writing(moduleID: "writing", id: "waited", title: "Why Jesus Waited")
            other.pinBesideReader(waited)
            await turns(view)
            #expect(host.recentPins.map(\.title) == ["Why Jesus Waited — Writing", "Villages of Judea — atlas"])
            pane.unpin()
            await turns(view)
            #expect(host.recentPins.map(\.item) == [Self.bethany, waited, Self.judea])

            // A verse of a book this Bible hasn't got has no page to write beside.
            reader.openChapter(holding: 1_001_001)
            await isRead(reader)
            await turns(view)
            #expect(reader.missingBook == 1 && reader.selectedVerseReference == 1_001_001)
            #expect(reader.verseForNote == nil && host.selectedVerse == .none)
        }
    }

    /// Unpin acts where the window is, and only in the window it names.
    @Test func aLibraryWindowUnpinsAndGivesItsLink() async throws {
        let temporary = TemporaryDefaults("lamp.menu.unpin.")
        defer { temporary.remove() }
        let link = ReaderScrollLink(defaults: temporary.defaults)
        func open() async -> (FakeWindow, Library, StudyPaneState) {
            let library = Library(), window = FakeWindow()
            library.isMounted = true
            library.place = .books
            let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
            pane.pinBesideReader(Self.bethany)
            pane.column = .chat
            window.contentView = NSHostingView(rootView: LibraryContents(library: library, pane: pane, link: link))
            await turns(window.contentView!)
            return (window, library, pane)
        }
        let (window, library, pane) = await open(), (other, _, others) = await open()
        defer { for window in [window, other] { window.contentView = nil; window.close() } }
        #expect(CommandPaletteWindows.registry.host(of: window)?.scrollLink === link)
        NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                        userInfo: ["command": PendingLibraryCommands.Command.unpin])
        #expect(pane.study.pinned == nil && pane.column == .chat)
        #expect(others.study.pinned == Self.bethany)
        #expect(library.went.isEmpty && library.place == .books && library.beeps == 0)

        // A pin is a route, which the palette closes for.
        library.paletteScope = .everything
        NotificationCenter.default.post(name: .lampLibraryCommand, object: window,
                                        userInfo: ["command": PendingLibraryCommands.Command.route(.study(.pin(Self.judea)))])
        #expect(library.went == [.study(.pin(Self.judea))] && library.paletteScope == nil)

        // Another tab brings its pane, and the window's link is the same one.
        final class Told { var count = 0 }
        let told = Told(), host = try #require(CommandPaletteWindows.registry.host(of: window))
        withObservationTracking { _ = host.scrollLink } onChange: { told.count += 1 }
        let shown = try #require(window.contentView as? NSHostingView<LibraryContents>)
        shown.rootView = LibraryContents(library: library, pane: others, link: link)
        await turns(shown)
        #expect(host.pane === others && host.scrollLink === link && told.count == 0)
    }

    private struct Reading: View {
        @ObservedObject var reader: ReaderWorkspace
        let model: LibraryModel

        var body: some View {
            Text("John 1").modifier(SaysReadingHistory(
                ends: .init(previous: reader.canGoBackInHistory, next: reader.canGoForwardInHistory),
                passages: reader.recentLocations, model: model
            ))
        }
    }

    @Test func aWindowSaysWhereItsReaderHasBeen() async throws {
        try await withReader(at: 1) { reader, model in
            await isRead(reader)
            let host = CommandPaletteWindows.Host(kind: .library)
            let view = NSHostingView(rootView: Reading(reader: reader, model: model).environment(\.commandHost, host))
            @MainActor func check(_ ends: LampMenuContext.Ends, _ titles: [String]) async {
                await turns(view)
                #expect(host.history == ends)
                #expect(host.visits.map(\.title) == titles)
                #expect(host.visits.map(\.location) == reader.recentLocations)
            }
            await check(.init(), [])
            for (book, chapter) in [(43, 2), (44, 1), (43, 2)] {
                reader.openHistoryLocation(ReaderLocation(translationID: "BSB", bookNumber: book, chapterNumber: chapter))
                await isRead(reader)
                await turns(view)
            }
            await check(.init(previous: true), ["Acts 1 (BSB)", "John 2 (BSB)", "John 1 (BSB)"])
            // Another edition comes, with a name of its own for a book.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            for (name, titles) in [("Yohana", ["Acts 1 (BSB)", "Yohana 2 (BSB)", "Yohana 1 (BSB)"]),
                                   ("John", ["Acts 1 (BSB)", "John 2 (BSB)", "John 1 (BSB)"])] {
                _ = try await model.library.install(from: ModuleMediaFixture.translation(
                    id: "BSB", in: folder.appendingPathComponent(name), books: [(name, 43, 2), ("Acts", 44, 1)]))
                await model.refreshNow()
                await check(.init(previous: true), titles)
            }
            reader.goThroughHistory(forward: false, in: .constant(nil)) { _ in }
            await check(.init(previous: true, next: true), ["John 2 (BSB)", "John 1 (BSB)"])
            await isRead(reader)
            reader.clearHistory()
            await check(.init(), [])
            #expect(place(reader) == [44, 1])
        }
    }

    /// A reader of John, two chapters, and Acts, one, at `chapter` of John.
    private func withReader(at chapter: Int, _ body: (ReaderWorkspace) async throws -> Void) async throws {
        try await withReader(at: chapter) { reader, _ in try await body(reader) }
    }

    private func withReader(at chapter: Int, _ body: (ReaderWorkspace, LibraryModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.reader.steps.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.install(from: ModuleMediaFixture.translation(
            id: "BSB", in: root, books: [("John", 43, 2), ("Acts", 44, 1)]))
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let reader = ReaderWorkspace()
        reader.start(model: model, at: ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: chapter))
        try await body(reader, model)
    }

    private func isRead(_ reader: ReaderWorkspace) async {
        for await loading in reader.$isLoadingChapter.values where !loading { break }
    }

    private func place(_ reader: ReaderWorkspace) -> [Int?] { [reader.selectedBookNumber, reader.selectedChapterNumber] }

    /// However a tab opens, Back is off until its first move and then returns
    /// to where it opened, at the verse it opened at.
    @Test func aTabsFirstMoveCanBeUndone() async throws {
        try await withReader(at: 1) { _, model in
            let acts = ReaderLocation(translationID: "BSB", bookNumber: 44, chapterNumber: 1, verseReference: 44_001_001)
            let john = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            /// `open` opens a tab, which is then at `opening`.
            @MainActor func check(_ opening: ReaderLocation, _ name: String, _ open: @MainActor (ReaderWorkspace) -> Void) async {
                let tab = ReaderWorkspace()
                open(tab)
                #expect(!tab.canGoBackInHistory && tab.recentLocations.isEmpty, "\(name), as it opens")
                await isRead(tab)
                #expect(place(tab) == [opening.bookNumber, opening.chapterNumber], "\(name)")
                #expect(!tab.canGoBackInHistory && !tab.canGoForwardInHistory, "\(name), read in")
                let next = opening.bookNumber == 44 ? john : acts
                tab.openHistoryLocation(next)
                #expect(tab.recentLocations == [opening], "\(name)")
                await isRead(tab)
                tab.goThroughHistory(forward: false, in: .constant(nil)) { _ in }
                #expect(tab.currentLocation == opening, "\(name)")
                #expect(!tab.canGoBackInHistory && tab.canGoForwardInHistory, "\(name)")
                await isRead(tab)
            }
            // As the window opens one restored, duplicated or asked for by a link.
            await check(acts, "at a verse") { tab in
                tab.start(model: model, at: acts)
                tab.focusVerse(acts.verseReference)
            }
            await check(john, "at a chapter") { $0.start(model: model, at: john) }
            // A link followed before the window had its tabs isn't where the tab opened.
            await check(john, "after a link") { tab in
                tab.openReference(44_001_001, translationID: "BSB")
                tab.start(model: model, at: john)
            }
            await check(john, "a new tab's first passage") { tab in
                tab.startBlank(model: model)
                #expect(!tab.canGoBackInHistory)
                tab.selectPassage(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            }
            // The library's place, whose book a first launch doesn't know.
            model.adoptActiveReader(translationID: "BSB", book: nil, chapter: 1, verse: nil, books: [], contents: .empty)
            #expect(model.selectedBookNumber == nil)
            await check(.init(translationID: "BSB", bookNumber: 43, chapterNumber: 1), "a first launch") {
                $0.start(model: model, at: nil)
            }
            // One it does know is where the tab opened, before its books are read in.
            model.adoptActiveReader(translationID: "BSB", book: 43, chapter: 2, verse: nil, books: [], contents: .empty)
            let tab = ReaderWorkspace()
            tab.start(model: model, at: nil)
            #expect(!tab.canGoBackInHistory)
            tab.openHistoryLocation(acts)
            #expect(tab.recentLocations == [john])
            await isRead(tab)
        }
    }

    @Test func aBlankTabOpensAnUntranslatedPassage() async throws {
        let root = try source("Library/LibraryRootView.swift")
        let route = try #require(root.range(of: "case .passage(let start, let end, let translationID, let placement):")).upperBound
        #expect(root[route...].components(separatedBy: "case .location")[0]
            .contains("translationID ?? workspace.referenceTranslation(in: model)"))
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            _ = try await model.library.install(from: ModuleMediaFixture.translation(
                id: "ALT", in: model.library.rootURL.deletingLastPathComponent()))
            await model.refreshNow()
            let first = try #require(model.translations.first?.id)
            let preferred = try #require(model.translations.last?.id)
            try #require(preferred != first)
            let reading = LampPlanReading(id: 0, startReference: 43_001_001, endReference: 43_001_010)
            let mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                       readings: [reading], activeReadingID: 0)
            enum Route: CaseIterable { case reading, linkInPlan, link }
            for choice in [preferred, nil] {
                for route in Route.allCases {
                    model.adoptActiveReader(translationID: choice, book: nil, chapter: 1,
                                            verse: nil, books: [], contents: .empty)
                    let pool = ReaderTabPool()
                    var open = route == .link ? nil : mode
                    pool.claimFirst(for: pool.currentID, plan: Binding(get: { open }, set: { open = $0 }))
                    let tab = pool.current
                    tab.startBlank(model: model)
                    tab.becomeActive(in: model)
                    #expect(model.selectedTranslationID == choice)
                    switch route {
                    case .reading: tab.openPlanReading(reading)
                    case .linkInPlan, .link: tab.openReference(reading.startReference)
                    }
                    await isRead(tab)
                    #expect(tab.chapter?.translationID == (choice ?? first), "\(route)")
                    #expect(tab.selectedVerseReference == reading.startReference)
                    #expect(model.selectedTranslationID == (choice ?? first), "\(route)")
                    #expect(!tab.isBlank && !tab.canGoBackInHistory)
                }
            }
        }
    }

    @Test(arguments: [true, false])
    func newTabsFromABlankTabKeepTheLibraryTranslation(openAll: Bool) async throws {
        let root = try source("Library/LibraryRootView.swift")
        // Check the two window actions that choose the location before a tab exists.
        if openAll {
            let start = try #require(root.range(of: "private func openAllPlanReadings(")).upperBound
            let action = root[start...].components(separatedBy: "\n    }")[0]
            #expect(action.contains("workspace.readerLocation(for: reading.startReference, in: model)"))
            #expect(action.contains("readerTabs.add(location: location)"))
        } else {
            let start = try #require(root.range(of: "private func openReferenceInNewTab(")).upperBound
            let action = root[start...].components(separatedBy: "\n    }")[0]
            #expect(action.contains("workspace.readerLocation(for: reference, in: model)"))
            #expect(action.contains("openReaderTab(at: location)"))
        }
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            _ = try await model.library.install(from: ModuleMediaFixture.translation(
                id: "ALT", in: model.library.rootURL.deletingLastPathComponent()))
            await model.refreshNow()
            let preferred = try #require(model.translations.last?.id)
            try #require(preferred != model.translations.first?.id)
            model.adoptActiveReader(translationID: preferred, book: nil, chapter: 1,
                                    verse: nil, books: [], contents: .empty)
            let pool = ReaderTabPool()
            var tabs = ReaderTabCollection()
            let readings = [43_001_001, 43_001_002].enumerated().map {
                LampPlanReading(id: $0, startReference: $1, endReference: $1)
            }
            var mode: PlanReadingMode?
            pool.claimFirst(for: tabs.addBlank(), plan: Binding(get: { mode }, set: { mode = $0 }))
            let blank = pool.current
            blank.startBlank(model: model)
            blank.becomeActive(in: model)
            for reading in readings.prefix(openAll ? 2 : 1) {
                let location = try #require(blank.readerLocation(for: reading.startReference, in: model))
                #expect(location.translationID == preferred)
                tabs.add(location: location)
            }
            if openAll {
                mode = PlanReadingMode(planID: "john", planName: "John", day: 1, year: 2026,
                                       readings: readings, activeReadingID: 1)
            }
            let shown = pool.show(tabs.selectedID).workspace
            shown.becomeActive(in: model)
            shown.start(model: model, at: tabs.selectedTab?.location)
            await isRead(shown)
            #expect(shown.chapter?.translationID == preferred)
            #expect(model.selectedTranslationID == preferred)
        }
    }

    @Test func anUnplacedTabCannotClearTheLibraryTranslation() async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let tab = ReaderWorkspace()
            tab.startBlank(model: model)
            tab.becomeActive(in: model)
            tab.open(translationID: nil, book: 43, chapter: 1, verse: nil)
            #expect(model.selectedTranslationID == "BSB")
        }
    }

    @Test func overlappingReadingsKeepTheOneChosenByNext() async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let readings = [
                LampPlanReading(id: 5, startReference: 43_001_001, endReference: 43_002_010),
                LampPlanReading(id: 9, startReference: 43_002_001, endReference: 43_002_010)
            ]
            var open: PlanReadingMode? = PlanReadingMode(
                planID: "plan", planName: "Plan", day: 1, year: 2026, readings: readings, activeReadingID: 5)
            let plan = Binding(get: { open }, set: { open = $0 })
            let pool = ReaderTabPool()
            pool.claimFirst(for: pool.currentID, plan: plan)
            let tab = pool.current
            tab.start(model: model, at: initial.currentLocation)
            await isRead(tab)
            tab.step(forward: true, in: plan)
            await isRead(tab)
            #expect(tab.selectedVerseReference == 43_002_001)
            #expect(open?.activeReadingID == 9)
            // The window follows this same choice when the new location arrives.
            let root = try source("Library/LibraryRootView.swift")
            #expect(root.contains("let reading = mode.reading(containing: reference)"))
            #expect(open?.reading(containing: 43_002_001)?.id == 9)
            tab.openReference(43_002_004)
            #expect(open?.activeReadingID == 9)
            tab.openReference(43_001_001)
            #expect(open?.activeReadingID == 5)
            await isRead(tab)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func returningToAChatTabResolvesItsPlaceInThePlan(kept: Bool, inside: Bool) async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let pool = ReaderTabPool()
            var open: PlanReadingMode?
            let chat = UUID()
            pool.claimFirst(for: chat, plan: Binding(get: { open }, set: { open = $0 }))
            let place = ReaderLocation(translationID: "BSB", bookNumber: inside ? 44 : 43, chapterNumber: 1)
            pool.current.start(model: model, at: place)
            await isRead(pool.current)
            let other = pool.show(UUID()).workspace
            other.start(model: model, at: initial.currentLocation)
            if !kept { pool.releaseHidden() }
            let readings = [43_002_001, 44_001_001].enumerated().map {
                LampPlanReading(id: $0, startReference: $1, endReference: $1)
            }
            open = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                   readings: readings, activeReadingID: 0)
            other.openPlanReading(readings[0])
            await isRead(other)
            let (tab, isNew) = pool.show(chat)
            #expect(isNew == !kept)
            if isNew { tab.start(model: model, at: place) }
            else { tab.refreshQuietly() }
            await isRead(tab)
            #expect(open?.activeReadingID == (inside ? 1 : nil))
            #expect(tab.currentLocation?.startReference == place.startReference)
            #expect(tab.selectedVerseReference == (inside ? place.startReference : nil))
            #expect(!tab.canGoBackInHistory)
            if inside {
                tab.openReference(place.startReference)
                #expect(!tab.canGoBackInHistory)
            }
            tab.selectPassage(translationID: place.translationID, bookNumber: place.bookNumber, chapterNumber: 1)
            #expect(!tab.canGoBackInHistory)
        }
    }

    @Test func choosingTheOpenPlanChapterDoesNotAddAStop() async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let pool = ReaderTabPool()
            var open: PlanReadingMode?
            let plan = Binding(get: { open }, set: { open = $0 })
            pool.claimFirst(for: pool.currentID, plan: plan)
            let tab = pool.current
            tab.start(model: model, at: initial.currentLocation)
            let reading = LampPlanReading(id: 0, startReference: 43_002_001, endReference: 43_002_010)
            open = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                   readings: [reading], activeReadingID: 0)
            tab.openPlanReading(reading)
            await isRead(tab)
            tab.selectPassage(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            tab.goThroughHistory(forward: false, in: plan) { _ in }
            #expect(tab.currentLocation == initial.currentLocation)
            #expect(!tab.canGoBackInHistory)
            await isRead(tab)
        }
    }

    @Test func backToAFocusedVerseUsesThatVersesBookAndChapter() async throws {
        try await withReader(at: 2) { tab in
            await isRead(tab)
            tab.focusVerse(44_001_007)
            tab.openPlanReading(.init(id: 0, startReference: 43_002_001, endReference: 44_001_010))
            tab.goThroughHistory(forward: false, in: .constant(nil)) { _ in }
            #expect(tab.currentLocation == ReaderLocation(
                translationID: "BSB", bookNumber: 44, chapterNumber: 1, verseReference: 44_001_007))
            await isRead(tab)
        }
    }

    @Test func onlyTheReadersOwnScrollToTheEndFinishesAReading() {
        // The passage fits at the top, followed by one viewport of scroll tail.
        let short = ScrollGeometry(contentOffset: .zero, contentSize: CGSize(width: 500, height: 700),
                                   contentInsets: .init(), containerSize: CGSize(width: 500, height: 600))
        func finishes(_ phases: [ScrollPhase]) -> Bool {
            zip(phases, phases.dropFirst()).contains {
                PlanReadingMode.scrollFinishesReading(from: $0, to: $1, at: short)
            }
        }

        // A live scroll can go straight to interacting. Neither a gesture
        // phase nor momentum is required to complete the reading.
        #expect(finishes([.idle, .interacting, .idle]))
        #expect(finishes([.idle, .tracking, .interacting, .idle]))
        #expect(finishes([.idle, .tracking, .interacting, .decelerating, .idle]))
        #expect(finishes([.animating, .interacting, .idle]))
        #expect(!finishes([.idle, .interacting, .decelerating]))
        #expect(!finishes([.idle, .idle]))
        #expect(!finishes([.idle, .animating, .idle]))
        #expect(!finishes([.interacting, .animating, .idle]))
        #expect(!finishes([.decelerating, .animating, .idle]))

        var long = short
        long.contentSize.height = 2000
        #expect(!PlanReadingMode.scrollFinishesReading(from: .interacting, to: .idle, at: long))
        long.contentOffset.y = 1000
        #expect(PlanReadingMode.scrollFinishesReading(from: .decelerating, to: .idle, at: long))
        #expect(!PlanReadingMode.scrollFinishesReading(from: .animating, to: .idle, at: long))
    }

    /// Headless AppKit has no display clock. Drive live scrolling with
    /// AppKit's notifications and put the animation at its final offset
    /// explicitly. SwiftUI supplies the phases and the geometry in both cases.
    @Test func aHostedShortReadingDistinguishesLiveScrollingFromScrollTo() async throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: -12_000, y: -12_000, width: 400, height: 600),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        defer { panel.close() }
        var proxy: ScrollViewProxy?
        var phases: [ScrollPhase] = []
        var completions = 0
        let host = NSHostingView(rootView: ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    Text("First verse").frame(height: 50)
                    Text("Last verse").frame(height: 50).id(1)
                    Color.clear.frame(height: ReaderScrollTail.height(for: 600))
                }
            }
            .onAppear { proxy = scroll }
            .onScrollPhaseChange { old, new, context in
                phases.append(new)
                if PlanReadingMode.scrollFinishesReading(from: old, to: new, at: context.geometry) {
                    completions += 1
                }
            }
        })
        host.sizingOptions = []
        panel.contentView = host
        panel.showOffScreen()
        func settle(until ready: () -> Bool) async {
            for _ in 0..<500 {
                if ready() { break }
                host.layoutSubtreeIfNeeded()
                await Task.yield()
            }
        }
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { findScroll($0) }.first
        }
        await settle { proxy != nil }
        let target = try #require(proxy)
        let scroll = try #require(findScroll(host))
        withAnimation(.easeInOut(duration: 0.2)) { target.scrollTo(1, anchor: .top) }
        await settle { phases.contains(.animating) }
        try #require(phases.contains(.animating))
        target.scrollTo(1, anchor: .top)
        await settle { phases.last == .idle }
        try #require(phases.last == .idle)
        try #require(scroll.contentView.bounds.minY > 0)
        #expect(completions == 0)

        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        await settle { phases.last == .interacting }
        try #require(phases.last == .interacting)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 90))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await settle { phases.last == .idle }
        #expect(phases.last == .idle)
        #expect(completions == 1)
    }

    @Test func theVisibleReaderChecksCompletionWhenItsScrollSettles() throws {
        let view = try source("Library/TranslationReaderView.swift")
        let start = try #require(view.range(of: ".onScrollPhaseChange {")).upperBound
        let handler = view[start...].components(separatedBy: "\n                }")[0]
        #expect(handler.contains("guard isActiveReader, isShown,"))
        #expect(handler.contains("PlanReadingMode.scrollFinishesReading(from: oldPhase, to: newPhase, at: context.geometry)"))
        #expect(handler.contains("planReadingMode?.completeActiveReading(in: model)"))
        // No other way through the reader can tick the reading. In particular
        // neither the animation nor the selection that initiates it can do so.
        #expect(view.components(separatedBy: ".completeActiveReading(").count == 2)
        #expect(view.components(separatedBy: ".setReadingCompleted(").count == 2)
        let mark = try #require(view.range(of: "model.setReadingCompleted(")).upperBound
        #expect(view[mark...].prefix(while: { $0 != ")" }).contains("completed: true"))
        #expect(view.contains(".onAppear { scrollToReaderLocation(proxy, chapters: chapters) }"))
        let passage = view[start...]
        for change in ["workspace.selectedVerseReference", "readerLayoutMode", "companionText.asked.sorted()"] {
            let body = try #require(passage.range(of: ".onChange(of: \(change))")).upperBound
            #expect(passage[body...].components(separatedBy: "\n                }")[0]
                .contains("scrollToReaderLocation(proxy, chapters: chapters)"), "\(change)")
        }
        #expect(view.contains(#"proxy.scrollTo("passage-top", anchor: .top)"#))
        #expect(view.contains("proxy.scrollTo(target, anchor: .center)"))
        #expect(view.contains("proxy.scrollTo(scrollTarget(for: reference, in: chapters), anchor: UnitPoint("))
        let follow = try #require(view.range(of: ".onChange(of: readAloud.currentReference)")).upperBound
        #expect(view[follow...].components(separatedBy: "\n        }")[0].contains("if followReadAloud { workspace.followSpokenVerse(reference, link: scrollLink) }"))
    }

    @Test func theToolbarCompletesOnlyTheReadingItQueued() throws {
        let root = try source("Library/LibraryRootView.swift")
        #expect(root.contains("case .stopped: startReadAloud(at: workspace.selectedVerseReference)"))
        let start = try #require(root.range(of: "private func startReadAloud(")).upperBound
        let play = root[start...].components(separatedBy: "\n    }")[0]
        #expect(play.contains("workspace.readAloud.play("))
        #expect(play.contains("[weak model, mode = planReadingMode]"))
        #expect(play.contains("mode?.completeActiveReading(in: model)"))
        let chapters = try #require(root.range(of: "private var readAloudChapters:")).upperBound
        #expect(root[chapters...].components(separatedBy: "\n    }")[0]
            .contains("guard planReadingMode == nil else { return [] }"))
    }

    @Test func hearingTheLastVerseWhileWritingCompletesTheReadingWithoutMovingTheNote() async throws {
        try await withReader(at: 1) { reader, model in
            await isRead(reader)
            let temporary = TemporaryDefaults("lamp.spoken.note.")
            defer { temporary.remove() }
            let link = ReaderScrollLink(defaults: temporary.defaults)
            let reading = LampPlanReading(id: 0, startReference: 43_001_001, endReference: 43_001_002)
            let mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: model.planProgressYear,
                                       readings: [reading], activeReadingID: 0)
            reader.focusVerse(reading.startReference)
            var selections: [Int?] = []
            let selection = reader.$selectedVerseReference.dropFirst().sink { selections.append($0) }
            defer { selection.cancel() }
            reader.followSpokenVerse(reading.startReference, link: link)
            #expect(selections.isEmpty)

            link.isSuspended = true
            var voice: [AVSpeechUtterance] = []
            let speech = ReadAloudController { voice.append($0) }
            let sender = AVSpeechSynthesizer()
            var finished = false
            speech.play(items: [.init(reference: reading.endReference, verseNumber: 2, text: "Verse")],
                        startingAt: nil, language: "en", rate: 0.5) {
                finished = true
                mode.completeActiveReading(in: model)
            }
            let last = try #require(voice.first)
            speech.speechSynthesizer(sender, didStart: last)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            try #require(speech.currentReference == reading.endReference)
            reader.followSpokenVerse(speech.currentReference, link: link)
            speech.speechSynthesizer(sender, didFinish: last)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            try #require(finished)
            let id = reading.completionID(planID: mode.planID, day: mode.day, year: mode.year)
            for await (marks, error) in model.$completedReadingIDs.combineLatest(model.$errorMessage).values {
                try #require(error == nil)
                if !marks.isEmpty {
                    #expect(marks == [id])
                    break
                }
            }
            #expect(reader.selectedVerseReference == reading.startReference)
            #expect(selections.isEmpty)
        }
    }

    @Test func readAloudStopsWhenTheReadingChangesWithinAChapter() throws {
        let readings = [
            LampPlanReading(id: 0, startReference: 19_119_001, endReference: 19_119_088),
            LampPlanReading(id: 1, startReference: 19_119_089, endReference: 19_119_176),
        ]
        func mode(plan: String = "psalms", day: Int = 1, year: Int = 2026, active: Int = 0) -> PlanReadingMode {
            PlanReadingMode(planID: plan, planName: "Psalms", day: day, year: year,
                            readings: readings, activeReadingID: active)
        }
        let speech = ReadAloudController { _ in }
        func check(_ old: PlanReadingMode?, _ new: PlanReadingMode?, _ expected: ReadAloudController.State) {
            speech.play(items: [.init(reference: 19_119_001, verseNumber: 1, text: "Verse")],
                        startingAt: nil, language: "en", rate: 0.5) {}
            speech.stopIfReadingChanged(from: old, to: new)
            #expect(speech.state == expected)
        }
        check(mode(), mode(active: 1), .stopped)
        check(mode(), nil, .stopped)
        check(nil, mode(), .stopped)
        check(mode(), mode(plan: "daily"), .stopped)
        check(mode(), mode(day: 2), .stopped)
        check(mode(), mode(year: 2027), .stopped)
        // Completion marks live on the model, leaving the mode unchanged.
        check(mode(), mode(), .playing)
        speech.stop()
        let view = try source("Library/TranslationReaderView.swift")
        let change = try #require(view.range(of: ".onChange(of: planReadingMode)")).upperBound
        #expect(view[change...].components(separatedBy: "\n        }")[0]
            .contains("readAloud.stopIfReadingChanged(from: old, to: mode)"))
    }

    @Test func readAloudControlsStayAvailableWhileTheReadingIsUnavailable() throws {
        typealias State = ReadAloudController.State
        for state in [State.playing, .paused] {
            #expect(state.menuEnabled(hasVerses: false, hasVoice: true))
            #expect(state.menuEnabled(hasVerses: true, hasVoice: false))
            #expect(state.menuEnabled(hasVerses: false, hasVoice: false))
            #expect(state.menuEnabled(hasVerses: true, hasVoice: true))
        }
        #expect(!State.stopped.menuEnabled(hasVerses: false, hasVoice: true))
        #expect(!State.stopped.menuEnabled(hasVerses: true, hasVoice: false))
        #expect(!State.stopped.menuEnabled(hasVerses: false, hasVoice: false))
        #expect(State.stopped.menuEnabled(hasVerses: true, hasVoice: true))
        let root = try source("Library/LibraryRootView.swift")
        #expect(root.contains(".disabled(!workspace.readAloud.state.menuEnabled(hasVerses: !readAloudVerses.isEmpty, hasVoice: readAloudHasVoice))"))
    }

    @Test func aVoiceIsStartedOnlyWhereItCanRead() throws {
        // A menu's rows send their actions through the application.
        _ = NSApplication.shared
        var started: [Int?] = []
        func rows(canStart: Bool, verse: Int? = 43_003_016) -> NSMenu {
            let menu = NSHostingMenu(rootView: ReadAloudStartRows(
                beginning: "Read Chapter from Beginning", selectedVerse: verse, canStart: canStart
            ) { started.append($0) })
            menu.update()
            return menu
        }
        let titles = ["Read Chapter from Beginning", "Read from Selected Verse"]
        let open = rows(canStart: true)
        #expect(open.items.map(\.title) == titles)
        #expect(open.items.map(\.isEnabled) == [true, true])
        for index in open.items.indices { open.performActionForItem(at: index) }
        #expect(started == [nil, 43_003_016])
        let shut = rows(canStart: false)
        #expect(shut.items.map(\.title) == titles)
        #expect(shut.items.map(\.isEnabled) == [false, false])
        #expect(rows(canStart: true, verse: nil).items.map(\.title) == [titles[0]])

        // Their own condition, whatever the voice is doing. Pause and Stop
        // follow the voice alone.
        let root = try source("Library/LibraryRootView.swift")
        let menu = try #require(root.range(of: "ReadAloudStartRows(")).upperBound
        let content = root[menu...].components(separatedBy: "} label: {")[0]
        #expect(content.contains("canStart: canReadAloud,"))
        #expect(root.contains("private var canReadAloud: Bool { !readAloudVerses.isEmpty && readAloudHasVoice }"))
        #expect(content.components(separatedBy: ".disabled(").count == 2)
        #expect(content.contains(".disabled(workspace.readAloud.state == .stopped)"))
    }

    @Test func onlyNaturallyFinishingReadAloudCompletesItsReading() async throws {
        var voice: [AVSpeechUtterance] = []
        let reader = ReadAloudController { voice.append($0) }
        let sender = AVSpeechSynthesizer()
        let items = (1...3).map { ReadAloudItem(reference: 43_001_000 + $0, verseNumber: $0, text: "Verse") }
        var completed: [String] = []
        func play(_ name: String, at reference: Int? = nil) {
            voice.removeAll()
            reader.play(items: items, startingAt: reference, language: "en", rate: 0.5) {
                completed.append(name)
            }
        }
        // The delegate serializes its callbacks on the main queue.
        func drain() async {
            await withCheckedContinuation { done in
                DispatchQueue.main.async { done.resume() }
            }
        }

        play("stopped")
        try #require(voice.count == 3)
        reader.speechSynthesizer(sender, didFinish: voice[0])
        reader.speechSynthesizer(sender, didStart: voice[1])
        await drain()
        #expect(reader.currentReference == items[1].reference)
        #expect(completed.isEmpty)
        let stopped = voice[2]
        reader.stop()
        reader.speechSynthesizer(sender, didStart: stopped)
        reader.speechSynthesizer(sender, didFinish: stopped)
        await drain()
        #expect(reader.state == .stopped && reader.currentReference == nil)
        #expect(completed.isEmpty)
        completed.removeAll()

        play("cancelled", at: items[2].reference)
        try #require(voice.count == 1)
        reader.speechSynthesizer(sender, didStart: voice[0])
        reader.speechSynthesizer(sender, didCancel: voice[0])
        await drain()
        #expect(reader.state == .stopped)
        #expect(completed.isEmpty)
        completed.removeAll()

        play("silent", at: items[2].reference)
        try #require(voice.count == 1)
        reader.speechSynthesizer(sender, didFinish: voice[0])
        await drain()
        #expect(reader.state == .stopped && completed.isEmpty)
        completed.removeAll()

        play("only the first verse started")
        try #require(voice.count == 3)
        reader.speechSynthesizer(sender, didStart: voice[0])
        for verse in voice { reader.speechSynthesizer(sender, didFinish: verse) }
        await drain()
        #expect(reader.state == .stopped && reader.currentReference == nil)
        #expect(completed.isEmpty)
        completed.removeAll()

        play("heard")
        try #require(voice.count == 3)
        reader.speechSynthesizer(sender, didCancel: stopped)
        reader.speechSynthesizer(sender, didFinish: voice[0])
        reader.speechSynthesizer(sender, didFinish: voice[1])
        reader.speechSynthesizer(sender, didStart: voice[2])
        await drain()
        #expect(completed.isEmpty)
        #expect(reader.state == .playing)
        reader.speechSynthesizer(sender, didFinish: voice[2])
        reader.speechSynthesizer(sender, didFinish: voice[2])
        await drain()
        #expect(reader.state == .stopped && reader.currentReference == nil)
        #expect(completed == ["heard"])
    }

    @Test func aPlanStartingAtTheOpenChapterIsOneStop() async throws {
        try await withReader(at: 1) { reader in
            await isRead(reader)
            let first = reader.currentLocation
            let chapter = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            let reading = LampPlanReading(id: 0, startReference: 43_002_001, endReference: 43_002_010)
            var mode: PlanReadingMode?
            let plan = Binding(get: { mode }, set: { mode = $0 })
            reader.openHistoryLocation(chapter)
            await isRead(reader)
            mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                   readings: [reading], activeReadingID: 0)
            reader.openPlanReading(reading)
            #expect(reader.selectedVerseReference == reading.startReference)
            reader.goThroughHistory(forward: false, in: plan) { _ in }
            #expect(reader.currentLocation == first)
            #expect(!reader.canGoBackInHistory)
            await isRead(reader)
            reader.goThroughHistory(forward: true, in: plan) { _ in }
            #expect(reader.selectedVerseReference == reading.startReference)
            await isRead(reader)

            // A particular verse is a different place, even in this chapter.
            reader.openReference(43_002_007)
            reader.openPlanReading(reading)
            reader.goThroughHistory(forward: false, in: plan) { _ in }
            #expect(reader.selectedVerseReference == 43_002_007)

            // Choosing a verse on the page changes focus without visiting a new place.
            reader.openHistoryLocation(chapter)
            reader.focusVerse(43_002_005)
            reader.openPlanReading(reading)
            reader.goThroughHistory(forward: false, in: plan) { _ in }
            #expect(reader.selectedVerseReference == 43_002_005)
        }
    }

    @Test(arguments: [true, false])
    func returningToAChapterInAPlanTakesOneBackStop(released: Bool) async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let pool = ReaderTabPool()
            let id = pool.currentID
            var mode: PlanReadingMode?
            let plan = Binding(get: { mode }, set: { mode = $0 })
            pool.claimFirst(for: id, plan: plan)
            let earlier = try #require(initial.currentLocation)
            let chapter = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            let reading = LampPlanReading(id: 0, startReference: 43_002_001, endReference: 43_002_010)
            pool.current.start(model: model, at: earlier)
            await isRead(pool.current)
            pool.current.openHistoryLocation(chapter)
            await isRead(pool.current)
            try #require(pool.current.canGoBackInHistory)
            if !released { pool.current.focusVerse(reading.startReference) }
            pool.show(UUID())
            if released { pool.releaseHidden() }
            mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                   readings: [reading], activeReadingID: 0)
            let (reader, fresh) = pool.show(id)
            try #require(fresh == released)
            if fresh { reader.start(model: model, at: chapter) }
            else { reader.refreshQuietly() }
            await isRead(reader)
            try #require(reader.canGoBackInHistory)
            #expect(reader.selectedVerseReference == reading.startReference)
            reader.openReference(reading.startReference)
            reader.goThroughHistory(forward: false, in: plan) { _ in }
            #expect(reader.currentLocation == earlier)
            #expect(!reader.canGoBackInHistory)
            await isRead(reader)
        }
    }

    @Test func releasedTabsKeepTheirOwnBackAndForwardUntilClosed() async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let pool = ReaderTabPool()
            let ids = [pool.currentID] + (0..<ReaderTabPool.capacity).map { _ in UUID() }
            let middle = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 2)
            for (index, id) in ids.enumerated() {
                let tab = pool.show(id).workspace
                tab.start(model: model, at: initial.currentLocation)
                tab.openReference(43_001_001 + index)
                tab.openHistoryLocation(middle)
                tab.openReference(44_001_001)
                tab.goThroughHistory(forward: false, in: .constant(nil)) { _ in }
                await isRead(tab)
            }
            #expect(pool.keptIDs.count == ReaderTabPool.capacity)
            for (index, id) in ids.enumerated() {
                let (tab, fresh) = pool.show(id)
                #expect(fresh)
                tab.start(model: model, at: middle)
                #expect(tab.canGoForwardInHistory)
                tab.goThroughHistory(forward: false, in: .constant(nil)) { _ in }
                #expect(tab.selectedVerseReference == 43_001_001 + index)
                await isRead(tab)
            }
            pool.releaseHidden()
            let restored = pool.show(ids[0]).workspace
            restored.start(model: model, at: .init(translationID: "BSB", bookNumber: 43,
                                                   chapterNumber: 1, verseReference: 43_001_001))
            #expect(restored.canGoBackInHistory && restored.canGoForwardInHistory)
            await isRead(restored)
            pool.close(ids[1])
            let reopened = pool.show(ids[1]).workspace
            reopened.start(model: model, at: middle)
            #expect(!reopened.canGoBackInHistory && !reopened.canGoForwardInHistory)
            await isRead(reopened)
        }
    }

    enum PassageRoute: CaseIterable {
        // Books, Writing, Quizzes, links, the palette and the picker's verse row.
        case reference, translatedReference, chapter, palette, notes, chat, standaloneBook, newTab, blankTab
    }

    @Test(arguments: PassageRoute.allCases, [true, false])
    func aPassageOpensOnThePage(route: PassageRoute, inside: Bool) async throws {
        try await withReader(at: 1) { initial, model in
            await isRead(initial)
            let temporary = TemporaryDefaults("lamp.plan.routes.")
            defer { temporary.remove() }
            let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
            let pool = ReaderTabPool()
            var mode: PlanReadingMode?
            let plan = Binding(get: { mode }, set: { mode = $0 })
            let source = UUID()
            pool.claimFirst(for: source, plan: plan)
            let reader = pool.current
            reader.start(model: model, at: initial.currentLocation)
            await isRead(reader)
            let completed = model.completedReadingIDs
            let readings = [43_002_001, 44_001_001].enumerated().map {
                LampPlanReading(id: $0, startReference: $1, endReference: $1)
            }
            mode = PlanReadingMode(planID: "plan", planName: "Plan", day: 1, year: 2026,
                                   readings: readings, activeReadingID: 0)
            reader.openPlanReading(readings[0])
            @MainActor func checkPage(_ verse: Int, reading: Int?) async {
                let tab = pool.current
                await isRead(tab)
                let page = TranslationReaderView(
                    model: model, workspace: tab, isShown: true, planReadingMode: plan,
                    readerSidebar: .constant(nil), lexicalHoverStore: ReaderLexicalHoverStore(),
                    isSidebarTransitioning: false, showImporter: {})
                let request = page.planReadingChapterRequest
                #expect(request?.readingID == reading)
                await page.loadPlanReadingChapters(for: request)
                #expect(tab.displayedVerseIDs == [verse])
                #expect(tab.currentLocation?.startReference == verse)
                #expect(tab.selectedTranslationID == "BSB")
                #expect(model.completedReadingIDs == completed)
            }
            await checkPage(43_002_001, reading: 0)
            let before = reader.currentLocation
            let location = ReaderLocation(translationID: "BSB", bookNumber: inside ? 44 : 43, chapterNumber: 1)
            let verse = location.startReference
            switch route {
            case .reference: reader.openReference(verse)
            case .translatedReference: reader.openReference(verse, translationID: "BSB")
            case .chapter: reader.selectPassage(translationID: "BSB", bookNumber: location.bookNumber, chapterNumber: 1)
            case .palette: reader.openHistoryLocation(location, in: plan)
            case .notes:
                try await model.library.setPersonalVerseNote(reference: verse, content: "Here")
                let notes = try await model.library.notesAndHighlights()
                let note = try #require(notes.items.first)
                note.open(in: reader, pane: pane, model: model) { #expect($0 == .reader) }
            case .chat:
                let id = UUID()
                defer { OpenReaderChats.release(id) }
                var tabs = ReaderTabCollection()
                OpenReaderChats.open(
                    id, reading: .init(chapter: verse - 1, translationID: "BSB"),
                    tabs: &tabs, reader: reader, pane: pane, model: model,
                    leave: OpenReaderChats.release, select: { #expect($0 == .reader) })
            case .standaloneBook:
                reader.becomeActive(in: model)
                model.openReference(verse, translationID: nil)
            case .newTab:
                pool.show(UUID()).workspace.start(model: model, at: location)
            case .blankTab:
                let tab = pool.show(UUID()).workspace
                tab.startBlank(model: model)
                tab.openReference(verse, translationID: "BSB")
            }
            await checkPage(verse, reading: inside ? 1 : nil)
            if inside { #expect(pool.current.selectedVerseReference == verse) }
            if route == .newTab || route == .blankTab {
                // A new tab starts here. It cannot go Back into the source tab.
                #expect(!pool.current.canGoBackInHistory)
                #expect(reader.currentLocation == before)
                pool.current.openReference(43_002_001)
                await isRead(pool.current)
                pool.current.goThroughHistory(forward: false, in: plan) { _ in }
                await checkPage(verse, reading: inside ? 1 : nil)
            } else {
                reader.goThroughHistory(forward: false, in: plan) { #expect($0 == .reader) }
                #expect(reader.currentLocation == before)
                await checkPage(43_002_001, reading: inside ? 0 : nil)
            }
        }
    }

    /// The plan's reading would stay on screen over a passage it doesn't hold.
    @Test func aPassageOfTheHistoryOutsideThePlanLeavesIt() async throws {
        try await withReader(at: 1) { reader, model in
            await isRead(reader)
            let mode = PlanReadingMode(
                planID: "gospel", planName: "Gospel", day: 1, year: 2026,
                readings: [43_002_001, 44_001_001].enumerated().map { .init(id: $0, startReference: $1, endReference: $1 + 9) },
                activeReadingID: 0)
            var open: PlanReadingMode?
            let plan = Binding(get: { open }, set: { open = $0 })
            let read = model.completedReadingIDs
            var selected: [LibrarySection] = []
            @MainActor func go(forward: Bool) {
                selected = []
                reader.goThroughHistory(forward: forward, in: plan) { selected.append($0) }
            }
            @MainActor func check(_ passage: [Int], inPlan: Bool, _ comment: Comment) async {
                #expect(place(reader) == passage, comment)
                #expect((open != nil) == inPlan, comment)
                await isRead(reader)
            }
            open = mode
            reader.openReference(43_002_001)
            reader.step(forward: false, in: plan)
            await isRead(reader)
            reader.step(forward: true, in: plan)
            await check([44, 1], inPlan: true, "the plan's second reading")
            go(forward: false)
            #expect(selected == [.reader])
            await check([43, 2], inPlan: true, "back to its first")
            go(forward: false)
            #expect(selected == [.reader])
            await check([43, 1], inPlan: false, "back to before it")
            open = mode
            go(forward: true)
            #expect(selected == [.reader])
            await check([43, 2], inPlan: true, "forward into it")

            let john1 = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 1)
            reader.openHistoryLocation(john1, in: plan)
            await check([43, 1], inPlan: false, "chosen from the list")
            #expect(reader.currentLocation == john1)
            // A chapter in the plan is shown by its first verse, for the page to scroll to.
            open = mode
            reader.openHistoryLocation(.init(translationID: "BSB", bookNumber: 44, chapterNumber: 1), in: plan)
            await check([44, 1], inPlan: true, "a chapter in it")
            #expect(reader.selectedVerseReference == 44_001_001)
            // Past the reading's last verse, in the chapter on screen.
            reader.openHistoryLocation(.init(translationID: "BSB", bookNumber: 44, chapterNumber: 1, verseReference: 44_001_011), in: plan)
            await check([44, 1], inPlan: false, "a verse past its end")
            #expect(model.completedReadingIDs == read)
            // With nowhere to go, neither the plan nor the place in the library is left.
            reader.clearHistory()
            open = mode
            go(forward: false)
            #expect(selected.isEmpty)
            await check([44, 1], inPlan: true, "no passage before")
        }
    }

    @Test func theReaderStepsItsChaptersOnceEachIsReadIn() async throws {
        try await withReader(at: 1) { reader in
            let none = Binding<PlanReadingMode?>.constant(nil)
            #expect(reader.steps(in: nil) == .init(.chapter, .init()))
            await isRead(reader)
            #expect(reader.steps(in: nil) == .init(.chapter, .init(next: true), bibleBooks: .init(next: true)))
            reader.step(forward: false, in: none)
            #expect(place(reader) == [43, 1])
            reader.step(forward: true, in: none)
            #expect(place(reader) == [43, 2])
            // A second press before the chapter is in goes nowhere.
            #expect(reader.steps(in: nil) == .init(.chapter, .init()))
            reader.step(forward: true, in: none)
            #expect(place(reader) == [43, 2])
            await isRead(reader)
            #expect(reader.steps(in: nil) == .init(.chapter, .init(previous: true, next: true), bibleBooks: .init(next: true)))
            reader.step(forward: true, in: none)
            await isRead(reader)
            #expect(place(reader) == [44, 1])
            #expect(reader.steps(in: nil) == .init(.chapter, .init(previous: true), bibleBooks: .init(previous: true)))
            reader.step(forward: false, in: none)
            #expect(place(reader) == [43, 2])
        }
    }

    /// Each book opens at its first chapter, from wherever in the other the
    /// reader is, and none in a plan, which has its own order.
    @Test func theReaderStepsItsBibleBooks() async throws {
        try await withReader(at: 2) { reader in
            reader.stepBook(forward: true, in: nil)
            #expect(place(reader) == [43, 2])
            await isRead(reader)
            let plan = PlanReadingMode(planID: "gospel", planName: "Gospel", day: 1, year: 2026,
                                       readings: [.init(id: 0, startReference: 43_002_001, endReference: 43_002_001)], activeReadingID: 0)
            #expect(reader.steps(in: plan) == .init(.planReading, .init()))
            reader.stepBook(forward: true, in: plan)
            reader.stepBook(forward: false, in: nil)
            #expect(place(reader) == [43, 2])
            reader.stepBook(forward: true, in: nil)
            #expect(place(reader) == [44, 1])
            // A second press before the book is in goes nowhere.
            reader.stepBook(forward: false, in: nil)
            #expect(place(reader) == [44, 1])
            await isRead(reader)
            reader.stepBook(forward: true, in: nil)
            #expect(place(reader) == [44, 1])
            reader.stepBook(forward: false, in: nil)
            #expect(place(reader) == [43, 1])
        }
    }

    /// A plan's readings go in the plan's order, not the Bible's.
    @Test func inAPlanTheReaderStepsItsReadings() async throws {
        try await withReader(at: 2) { reader in
            await isRead(reader)
            let verses = [43_002_001, 44_001_001, 43_001_001]
            var open: PlanReadingMode? = PlanReadingMode(
                planID: "gospel", planName: "Gospel", day: 1, year: 2026,
                readings: verses.enumerated().map { .init(id: $0, startReference: $1, endReference: $1) }, activeReadingID: 0)
            let plan = Binding(get: { open }, set: { open = $0 })
            #expect(reader.steps(in: open) == .init(.planReading, .init(next: true)))
            for (index, passage) in [(1, [44, 1]), (2, [43, 1])] {
                reader.step(forward: true, in: plan)
                #expect(open?.activeReadingID == index)
                #expect(place(reader) == passage)
                await isRead(reader)
                #expect(reader.steps(in: open) == .init(.planReading, .init(previous: true, next: index == 1)))
            }
            // The last reading's chapter has another after it.
            reader.step(forward: true, in: plan)
            #expect(open?.activeReadingID == 2)
            #expect(place(reader) == [43, 1])
            reader.step(forward: false, in: plan)
            #expect(open?.activeReadingID == 1)
            reader.isLoadingPlanReading = true
            #expect(reader.steps(in: open) == .init(.planReading, .init()))
        }
    }

    @Test func aWritingWindowStepsThroughItsListAsItIsSearched() {
        func writing(_ id: String, _ title: String, _ content: String = "", kind: String? = nil, own: Bool = true) -> LampDevotional {
            LampDevotional(id: id, moduleID: "mine", moduleName: "My Writing", title: title, category: kind,
                           content: content, isEditable: own)
        }
        // By title with numbers in order, one title twice, one not the writer's own.
        let all = [
            writing("ten", "Sign 10", "The raising of Lazarus"), writing("same-1", "Bethany", "Two days"),
            writing("not-mine", "Bethlehem", own: false), writing("two", "Sign 2", "Lazarus", kind: "sermon"),
            writing("same-2", "Bethany", "Lazarus is ill"), writing("wept", "Jesus Wept", kind: "sermon"),
        ]
        func check(_ list: WritingEditorList, _ order: [String]) {
            #expect(list.writings.map(\.id) == order)
            for id in all.filter(\.isEditable).map(\.id) {
                let before = list.beside(id, forward: false).map(\.id), after = list.beside(id, forward: true).map(\.id)
                #expect(list.ends(around: id) == .init(previous: !before.isEmpty, next: !after.isEmpty))
                #expect(before.reversed() + (order.contains(id) ? [id] : []) + after == order, "around \(id)")
            }
        }
        check(WritingEditorList(all), ["same-1", "same-2", "wept", "two", "ten"])
        check(WritingEditorList(all, query: " lazarus "), ["same-2", "two", "ten"])
        check(WritingEditorList(all, category: "Sermon"), ["wept", "two"])
        // A new writing, not saved yet, is nowhere in the list.
        #expect(WritingEditorList(all).ends(around: nil) == .init())
        #expect(WritingEditorList(all).beside("unsaved", forward: true).isEmpty)
    }

    /// A step is asked about at every save, with the list hidden or not.
    @Test func aSaveSearchesOnlyTheWritingItChanged() {
        func writing(_ id: String, _ content: String) -> LampDevotional {
            LampDevotional(id: id, moduleID: "mine", moduleName: "My Writing", title: id, content: content, isEditable: true)
        }
        var searched: [String] = []
        let matches = WritingEditorMatches { writing, query in
            searched.append(writing.id)
            return writing.matchesWritingSidebar(query)
        }
        var all = [writing("a", "Bethany"), writing("b", "Lazarus"), writing("c", "Lazarus"), writing("d", "Bethany")]
        func ends(_ query: String) -> LampMenuContext.Ends {
            searched = []
            return WritingEditorList(all, query: query, matches: matches).ends(around: "b")
        }
        #expect(ends("lazarus") == .init(next: true))
        #expect(searched == ["a", "c"])
        #expect(ends("lazarus") == .init(next: true))
        #expect(searched == [])
        all[0] = writing("a", "Lazarus of Bethany")
        #expect(ends("lazarus") == .init(previous: true, next: true))
        #expect(searched == ["a"])
        #expect(ends("bethany") == .init(previous: true, next: true))
        #expect(searched == ["a", "c", "d"])
        #expect(ends("") == .init(previous: true, next: true))
        #expect(searched == [])
    }

    @Test func aStepInAWritingWindowPassesOverWhatItCannotOpen() {
        func next(
            _ ahead: [String], held: Bool = true, repeating: Bool = false,
            elsewhere: Set<String> = [], barred: Set<String> = [], windows: Set<String> = []
        ) -> WritingEditorStep? {
            .next(ahead: ahead, isHeld: held, isRepeating: repeating, isOpenElsewhere: elsewhere.contains,
                  isBarred: barred.contains, hasWindow: windows.contains)
        }
        #expect(next(["a", "b", "c"]) == .open("a"))
        #expect(next(["a", "b", "c"], elsewhere: ["a"], barred: ["b"], windows: ["a"]) == .open("c"))
        #expect(next(["a", "b"], elsewhere: ["a", "b"], windows: ["b"]) == .bringForward("b"))
        #expect(next(["a", "b"], elsewhere: ["b"], barred: ["a"], windows: ["b"]) == .bringForward("b"))
        #expect(next(["a"], barred: ["a"]) == nil)
        #expect(next([]) == nil)
        // A held key waits for the writing it asked for; a press doesn't.
        #expect(next(["a"], held: false, repeating: true) == nil)
        #expect(next(["a"], held: false) == .open("a"))
        #expect(next(["a"], repeating: true) == .open("a"))
    }

    /// Stepped away from and back in one turn, a writing's editor is still
    /// open in the window it is stepped back in.
    @Test func aWritingLeftInThisWindowIsNotOpenElsewhere() {
        let id = "left-\(UUID().uuidString)", token = UUID(), visibility = PaneVisibility()
        func window() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let here = window(), other = window()
        defer { for window in [here, other] { window.contentView = nil; window.close() } }
        #expect(!OpenWritingEditors.isOpen(id, otherThanIn: here))
        here.contentView = NSHostingView(rootView: Color.clear.reportsVisibility(to: visibility))
        here.contentView?.layoutSubtreeIfNeeded()
        OpenWritingEditors.register(visibility, writingID: id, token: token)
        defer { OpenWritingEditors.unregister(writingID: id, token: token) }
        #expect(OpenWritingEditors.window(showing: id) === here)
        #expect(!OpenWritingEditors.isOpen(id, otherThanIn: here))
        #expect(OpenWritingEditors.isOpen(id, otherThanIn: other))
        #expect(OpenWritingEditors.isOpen(id, otherThanIn: nil))
    }

    @Observable fileprivate final class Request {
        var value: DevotionalEditorRequest?
        init(_ value: DevotionalEditorRequest) { self.value = value }
    }

    private struct EditorWindow: View {
        @Bindable var request: Request
        var body: some View { WritingEditorWindow(request: $request.value).modifier(RegistersWindow(.writing)) }
    }

    /// Stepped on and back in one turn, a writing window's editor is still
    /// there, whatever it was opened as: it goes on, or a second one on its
    /// writing would be turned away and close the window.
    @Test(.timeLimit(.minutes(5))) func aWindowSteppedBackBeforeItIsDrawnKeepsItsEditor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = TemporaryDefaults("lamp.writing.steps.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        // A file where the visual editor's page would go: the writing opens as Markdown, with no web page.
        try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let waited = "waited-\(UUID().uuidString)", wept = "wept-\(UUID().uuidString)"
        for (id, title) in [(waited, "Why Jesus Waited"), (wept, "Jesus Wept")] {
            _ = try await model.library.savePersonalDevotional(LampDevotional(
                id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
                title: title, content: "Two days", isEditable: true))
        }
        await model.refreshNow()

        // Known by its draft, as a new writing's window goes on being once saved.
        let opened = DevotionalEditorRequest(opening: waited, replacing: .init(devotionalID: waited))
        try #require(opened.editorIdentity != waited)
        let request = Request(opened)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: EditorWindow(request: request)
            .environmentObject(model).defaultAppStorage(temporary.defaults))
        window.showOffScreen()
        func until(_ isDone: () -> Bool, at line: SourceLocation = #_sourceLocation) async throws {
            try await wait(window.contentView!, until: isDone, at: line)
            await turns(window.contentView!)
        }
        func isLoaded(_ id: String) -> Bool { WritingChatTurns.askStored(id).open.count == 1 }
        func step(forward: Bool) {
            NotificationCenter.default.post(name: .lampStep, object: window, userInfo: ["step": CommandPaletteWindows.Host.Step.pair(forward: forward)])
        }
        // Nor while it is still loading, which it can't have finished: nothing has waited.
        window.contentView?.layoutSubtreeIfNeeded()
        step(forward: false)
        #expect(request.value?.devotionalID == wept)
        step(forward: true)
        #expect(request.value == opened)
        try await until { isLoaded(waited) }
        let host = try #require(CommandPaletteWindows.registry.host(of: window))
        #expect(host.steps == .init(.writing, .init(previous: true)))
        step(forward: false)
        #expect(request.value?.devotionalID == wept)
        step(forward: true)
        #expect(request.value == opened)
        await turns(window.contentView!)
        #expect(OpenWritingEditors.window(showing: waited) === window)
        #expect(isLoaded(waited) && !OpenWritingEditors.isOpen(wept))

        // Drawn, the other's editor takes over.
        step(forward: false)
        try await until { isLoaded(wept) && !OpenWritingEditors.isOpen(waited) }
        #expect(request.value == DevotionalEditorRequest(devotionalID: wept))
        window.contentView = nil
        window.close()
        try await wait(NSView()) { !OpenWritingEditors.isOpen(wept) && WritingChatTurns.askStored(wept).leaving.isEmpty }
    }

    @Test func holdingATabKeyStepsADocumentOnlyOnce() throws {
        var selected: String?
        var changes = 0
        for (forward, expected) in [(true, "Outline.md" as String?), (false, nil)] {
            for repeated in [false, true, true] {
                let event = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: forward ? .control : [.control, .shift],
                    timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
                    charactersIgnoringModifiers: "\t", isARepeat: repeated, keyCode: 48))
                DevotionalEditorView.stepDocument(from: selected, in: [nil, "Outline.md", "Sources.md"],
                                                  forward: forward, event: event) {
                    changes += 1
                    selected = $0
                }
                #expect(selected == expected)
            }
        }
        #expect(changes == 2)
    }

    /// By Window's pair and by the bar's own ⌃⇥ and ⌃⇧⇥, the prose among them,
    /// and closed one by one.
    @Test(.timeLimit(.minutes(5))) func aWritingsDocumentsAreSteppedInItsWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = TemporaryDefaults("lamp.writing.tabs.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        try Data().write(to: root.appendingPathComponent(".TipTapEditor"))
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let id = "waited-\(UUID().uuidString)"
        _ = try await model.library.savePersonalDevotional(LampDevotional(
            id: id, moduleID: LampPersonalModule.writing.id, moduleName: LampPersonalModule.writing.name,
            title: "Why Jesus Waited", content: "Two days", isEditable: true))
        let workspace = LampWritingWorkspace.url(libraryRootURL: root, writingID: id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let last = 12
        for number in 1...last {
            try Data("# Bethany \(number)\n".utf8).write(to: workspace.appendingPathComponent("Notes \(number).md"))
        }
        await model.refreshNow()
        var controls: LampMeasure.EditorControls?
        let recording = WritingOpenTally.Recording()
        recording.editorAppeared = { controls = $0 }
        model.writings.summaries.testRecording = recording

        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let view = NSHostingView(rootView: EditorWindow(request: Request(DevotionalEditorRequest(devotionalID: id)))
            .environmentObject(model).defaultAppStorage(temporary.defaults))
        window.contentView = view
        window.showOffScreen()
        func until(_ isDone: () -> Bool, at line: SourceLocation = #_sourceLocation) async throws {
            try await wait(view, until: isDone, at: line)
        }
        try await until { controls?.tabs().shown.count == last + 1 }
        let editor = try #require(controls), host = try #require(CommandPaletteWindows.registry.host(of: window))
        await turns(view)
        #expect(host.tabs == .init(kind: .document, count: last + 1))
        let tabs = editor.tabs().shown
        #expect(tabs.first == .some(nil) && editor.tabs().front == nil)
        func find<T: NSView>(_ type: T.Type, in parent: NSView, where matches: (T) -> Bool) -> T? {
            if let target = parent as? T, matches(target) { return target }
            for child in parent.subviews {
                if let target = find(type, in: child, where: matches) { return target }
            }
            return nil
        }
        let rank = try #require(find(NSScrollView.self, in: view) {
            ($0.documentView?.frame.width ?? 0) >= CGFloat(tabs.count) * LibraryTabStrip.minimumCellWidth
        })
        let end = try #require(rank.documentView).bounds.maxX
        #expect(rank.documentVisibleRect.maxX < end - LibraryTabStrip.minimumCellWidth)
        for (forward, next) in [(false, last), (true, 0), (true, 1), (true, 2), (false, 1)] {
            NotificationCenter.default.post(name: .lampStep, object: window, userInfo: ["step": CommandPaletteWindows.Host.Step.tab(forward: forward)])
            #expect(editor.tabs().front == tabs[next])
            await turns(view)
            if next == last || next == 0 {
                let x = next == last ? end - 1 : LibraryTabStrip.inset + 1
                func visible() -> Bool { rank.documentVisibleRect.minX <= x && x <= rank.documentVisibleRect.maxX }
                for _ in 0..<20 where !visible() {
                    view.needsLayout = true
                    await turns(view)
                }
                #expect(visible(), "tab \(next), visible \(rank.documentVisibleRect)")
            }
        }
        let text = try #require(find(NSTextView.self, in: view) { $0.string.contains("Bethany") })
        text.insertText("Unsaved ", replacementRange: NSRange(location: 0, length: 0))
        for (characters, modifiers, next) in [
            ("\t", NSEvent.ModifierFlags.control, 2), ("\u{19}", [.control, .shift], 1),
            ("\u{19}", [.control, .shift], 0), ("\u{19}", [.control, .shift], last),
        ] {
            let press = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48
            ))
            #expect(window.performKeyEquivalent(with: press))
            // SwiftUI may run the button on a later turn.
            for _ in 0..<50 where editor.tabs().front != tabs[next] { await turns(view) }
            #expect(editor.tabs().front == tabs[next])
            await turns(view)
            if next == 1 {
                #expect(find(NSTextView.self, in: view) { $0.string.hasPrefix("Unsaved ") } != nil)
            }
        }
        // Close Tab, each time the document in front, until there is one.
        // The key is held down each time, and closes only one.
        var press: NSEvent?, windowsClosed = 0
        let registry = CommandPaletteWindows.Registry(
            keyWindow: { window }, windows: { [window] }, closeKeyWindow: { windowsClosed += 1; return true },
            event: { press }, beep: {}
        )
        registry.register(host, in: window)
        func close() throws {
            for isARepeat in [false, true, true] {
                press = try Self.pressing("w", isARepeat: isARepeat)
                registry.closeTab()
            }
        }
        for left in (1...last).reversed() {
            let front = editor.tabs().front
            try close()
            try await until { editor.tabs().shown.count <= left }
            #expect(editor.tabs().shown.count == left && windowsClosed == 0)
            #expect(!editor.tabs().shown.contains(front) && editor.tabs().shown.contains(editor.tabs().front))
        }
        try close()
        #expect(editor.tabs().shown.count == 1 && windowsClosed == 1)
        window.contentView = nil
        window.close()
        try await wait(NSView()) { !OpenWritingEditors.isOpen(id) && WritingChatTurns.askStored(id).leaving.isEmpty }
    }

    @Test func anEditorIsShownAgainByTheRequestItWasMadeFor() {
        func shown(_ request: DevotionalEditorRequest, _ loadedID: String?) -> DevotionalEditorRequest {
            let value = WritingEditorLocation(request: request, loadedID: loadedID).windowValue
            return value.continued?.editor(forWindow: value.request) ?? value.request
        }
        let draft = DevotionalEditorRequest(), mine = DevotionalEditorRequest(devotionalID: "mine")
        for (request, id) in [(draft, "saved"), (mine, "mine"), (mine, "copy")] {
            #expect(shown(request, id) == request)
        }
        // Recovered into a copy, the window goes by the copy, so that asking for the original doesn't find it.
        #expect(WritingEditorLocation(request: mine, loadedID: "copy").windowValue.request == .init(devotionalID: "copy"))
        #expect(WritingEditorLocation(request: mine, loadedID: "mine").windowValue.continued == nil)
        // So does a new writing once saved, for another request for it to find the window.
        #expect(WritingEditorLocation(request: draft, loadedID: "saved").windowValue.request == .init(devotionalID: "saved"))
        #expect(WritingEditorLocation(request: draft, loadedID: nil).windowValue.request == draft)
    }

    /// Steps taken before the window draws any of them, from the editor on its page.
    @Test func aWindowsValueAndItsEditorAreOnOneWriting() {
        typealias Request = DevotionalEditorRequest
        let draft = Request(), mine = Request(devotionalID: "mine"), again = Request(opening: "mine", replacing: mine)
        /// Steps to another writing and then to `id`: the editor shown is
        /// the one on the page exactly when it has, or is loading, that writing.
        func check(_ mounted: Request, _ loadedID: String?, _ id: String, goesOn: Bool) {
            let editor = WritingEditorLocation(request: mounted, loadedID: loadedID)
            let away = editor.windowValue(askedFor: Request(opening: "other", replacing: mounted))
            #expect(away.request == Request(devotionalID: "other") && away.continued == nil)
            let value = editor.windowValue(askedFor: Request(opening: id, replacing: away.request))
            let shown = value.continued?.editor(forWindow: value.request) ?? value.request
            #expect(value.request.devotionalID == id)
            #expect((shown.editorIdentity == mounted.editorIdentity) == goesOn, "\(id) from \(loadedID ?? "loading")")
            if goesOn { #expect(shown == mounted) }
        }
        check(mine, "mine", "mine", goesOn: true)
        check(mine, nil, "mine", goesOn: true)
        check(again, nil, "mine", goesOn: true)
        check(mine, "copy", "copy", goesOn: true)
        // The original, in place of the copy recovered from it.
        check(mine, "copy", "mine", goesOn: false)
        check(draft, "saved", "saved", goesOn: true)
        // A new writing is nobody's until it is saved.
        let new = Request()
        #expect(WritingEditorLocation(request: draft, loadedID: nil).windowValue(askedFor: new).request == new)
    }

    @Test func aBookStepsOnlyFromASectionOfItsOwn() {
        func section(_ id: String, _ order: Int, under parent: String? = nil) -> LampBookSection {
            LampBookSection(id: "atlas/\(id)", moduleID: "atlas", sectionID: id, parentID: parent.map { "atlas/\($0)" },
                            type: "chapter", title: id, depth: 0, orderIndex: order, contentJSON: "[]", content: "")
        }
        // In the contents' order, a part's chapters under it.
        let sections = [section("two", 2), section("one", 1), section("ending", 3), section("inside", 1, under: "two")]
        func beside(_ id: String?, in book: String = "atlas") -> BookSectionNeighbours? {
            BookSectionNeighbours(of: id.map { "atlas/\($0)" }, in: sections, openBookID: book)
        }
        #expect(beside("one")?.steps == .init(.section, .init(next: true)))
        #expect(beside("inside")?.previous?.sectionID == "two")
        #expect(beside("inside")?.next?.sectionID == "ending")
        #expect(beside("ending")?.steps == .init(.section, .init(previous: true)))
        // Another book is chosen, and its sections aren't read yet.
        #expect(beside("inside", in: "nave") == nil)
        #expect(beside(nil) == nil)
        #expect(beside("gone") == nil)
    }

    // MARK: - Rows that follow the focus

    @Observable fileprivate final class Typing {
        var words = 0
        var hasTabs = true
        var done: [String] = []
    }

    /// As the library and the writing editor offer the menus what they do,
    /// drawn again for each word typed.
    private struct Offering: View {
        let typing: Typing

        var body: some View {
            let words = typing.words
            func offer(_ key: WritableKeyPath<FocusedValues, MenuAction?>, _ name: String, isOffered: Bool = true) -> OffersMenuAction {
                OffersMenuAction(key: key, ofScene: true, isOffered: isOffered) { typing.done.append("\(name) \(words)") }
            }
            return Text("\(words)")
                .modifier(offer(\.newTabAction, "tab", isOffered: typing.hasTabs))
                .modifier(offer(\.newWritingAction, "writing"))
        }
    }

    private static let focusedRows = [
        "New Tab", "New Writing", "Find",
    ]

    /// The rows are put in the window whose focused values they read: a menu
    /// is given them only by a window that has the keys.
    @Test func typingDrawsNoRowThatFollowsTheFocus() async throws {
        let typing = Typing()
        let find = WritingFindController()
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: VStack {
            Offering(typing: typing).focusedSceneValue(\.writingFind, find)
            NewTabRow()
            NewWritingRow()
            FindMenu()
        })
        func settle() async {
            for _ in 0..<5 {
                window.contentView?.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
        }
        // Only this test draws these rows, in the bar's own registry.
        func drawn() -> [String: Int] {
            CommandPaletteWindows.registry.menuRedraws.filter { Self.focusedRows.contains($0.key) }
        }
        func buttons(_ view: NSView?) -> [NSButton] {
            guard let view else { return [] }
            return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        await settle()
        let before = drawn()
        #expect(Set(before.keys) == Set(Self.focusedRows))
        for _ in 0..<3 {
            typing.words += 1
            await settle()
        }
        #expect(drawn() == before)

        // Offered no more, a row is drawn again, and only it.
        typing.hasTabs = false
        await settle()
        let after = drawn().merging(before) { $0 - $1 }.filter { $0.value != 0 }
        #expect(Set(after.keys) == ["New Tab"])
    }

    /// The library's writing would start behind its sheet, whatever the menu
    /// had when it was drawn.
    @Test func aWritingIsNotStartedBehindTheLibrarysSheet() async throws {
        let typing = Typing()
        let desk = Desk()
        let (library, _) = desk.open(.library), (writing, _) = desk.open(.writing)
        let ofLibrary = FakeWindow(), ofWriting = FakeWindow()
        ofLibrary.sheetOf = library
        ofWriting.sheetOf = writing
        var beeps = 0
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: VStack {
            Offering(typing: typing)
            NewWritingRow(windows: desk.registry, beep: { beeps += 1 })
        }.environment(\.accessibilityEnabled, true))
        await turns(window.contentView!)
        let row = try #require(SpokenElement.all(in: window.contentView).first { $0.name == "New Writing" })
        for (key, started, beeped) in [(library, 1, 0), (ofLibrary, 1, 1), (ofWriting, 2, 1)] {
            desk.key = key
            row.press()
            await turns(window.contentView!)
            #expect((typing.done.count, beeps) == (started, beeped))
        }
    }

    /// Chosen, the row does what the view would now, not when it first offered.
    @Test func anOfferedActionIsTheViewsAsItStands() async throws {
        let typing = Typing()
        final class Seen { var tab: MenuAction? }
        struct Reads: View {
            let seen: Seen
            @FocusedValue(\.newTabAction) private var tab
            var body: some View {
                let _ = seen.tab = tab
                Text("New Tab")
            }
        }
        let seen = Seen()
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: VStack { Offering(typing: typing); Reads(seen: seen) })
        for _ in 0..<2 {
            typing.words += 1
            for _ in 0..<5 {
                window.contentView?.layoutSubtreeIfNeeded()
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            }
            let tab = try #require(seen.tab)
            tab()
        }
        #expect(typing.done == ["tab 1", "tab 2"])
    }

    // MARK: - Save, Format and Writing

    /// Something being written, as a note, a deck, a skill or a writing says
    /// that it can be saved.
    @Observable fileprivate final class Written {
        var canSave: Bool
        var isThere = true
        var isCovered = false
        var saves = 0

        init(_ canSave: Bool) { self.canSave = canSave }
    }

    private struct Writes: View {
        let written: [Written]

        var body: some View {
            VStack {
                ForEach(written.indices, id: \.self) { index in
                    let each = written[index]
                    if each.isThere {
                        Text("Words").modifier(TakesSave(canSave: each.canSave) { each.saves += 1 }).disabled(each.isCovered)
                    }
                }
            }
        }
    }

    /// What isn't in front is never saved by ⌘S: behind a sheet, in another
    /// window, or covered in its own.
    @Test func saveIsForWhatIsWrittenInTheWindowInFront() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk(notifications: .default)
        let note = Written(true), deck = Written(false), skill = Written(true)
        func open(_ kind: LampMenuContext.Window, _ written: [Written]) async -> (FakeWindow, NSView) {
            let (window, host) = desk.open(kind)
            let view = NSHostingView(rootView: Writes(written: written).environment(\.commandHost, host))
            window.contentView = view
            await turns(view)
            return (window, view)
        }
        let (library, view) = await open(.library, [note, deck])
        let (skills, skillView) = await open(.skill, [skill])
        let books = await open(.bookReader, []).0
        defer { for window in [library, skills, books] { window.contentView = nil } }
        let menu = NSHostingMenu(rootView: SaveRow(windows: desk.registry))
        func press(_ window: NSWindow, key: NSWindow? = nil) async -> [Int] {
            desk.bringForward(window)
            if let key {
                desk.key = key
                desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: key)
            }
            await refresh(menu)
            let before = [note, deck, skill].map(\.saves)
            if menu.items[0].isEnabled { menu.performActionForItem(at: 0) }
            // Whatever the menu had when it was drawn, nothing else is saved.
            let after = [note, deck, skill].map(\.saves)
            if !menu.items[0].isEnabled { desk.registry.step(.save) }
            #expect([note, deck, skill].map(\.saves) == after)
            #expect(menu.items[0].isEnabled == (after != before))
            return zip(after, before).map(-)
        }
        #expect(await press(library) == [1, 0, 0])
        #expect(await press(skills) == [0, 0, 1])
        #expect(await press(books) == [0, 0, 0])
        let sheet = FakeWindow()
        sheet.sheetOf = library
        #expect(await press(library, key: sheet) == [0, 0, 0])
        // Settings, which has nothing to save.
        #expect(await press(library, key: FakeWindow()) == [0, 0, 0])

        note.isCovered = true
        await turns(view)
        #expect(await press(library) == [0, 0, 0])
        deck.canSave = true
        await turns(view)
        #expect(await press(library) == [0, 1, 0])
        deck.isThere = false
        await turns(view)
        #expect(await press(library) == [0, 0, 0])
        note.isCovered = false
        await turns(view)
        #expect(await press(library) == [1, 0, 0])
        skill.canSave = false
        await turns(skillView)
        #expect(await press(skills) == [0, 0, 0])
        menu.items.forEach { #expect(LampMeasure.MenuRow($0).shortcut == .init("s")) }
    }

    /// The writing, the note, the deck and the skill each save by that one
    /// row, and have no ⌘S of their own.
    @Test(arguments: [
        ("Library/DevotionalEditorView.swift", "TakesSave(canSave: true, save: saveActiveDocument)"),
        ("Library/StudyInspectorView.swift", "TakesSave(canSave: takesSave, save: save)"),
        ("Library/SkillEditorWindow.swift", "TakesSave(canSave: canSave) { Task { await save() } }"),
        ("Presentation/SlideStudioView.swift", "TakesSave(canSave: canSave) { _ = saveNow() }"),
    ])
    func eachEditorSavesByTheOneRow(_ file: String, _ save: String) throws {
        let text = try source(file)
        #expect(text.contains(save))
        #expect(!text.contains(#".keyboardShortcut("s", modifiers: .command)"#))
    }

    private func devotional(_ title: String, changed: Double, id: String? = nil, mine: Bool = true) -> LampDevotional {
        LampDevotional(id: id ?? title, moduleID: mine ? "writing" : "installed", moduleName: "Writing", title: title, content: "",
                       lastModified: Date(timeIntervalSinceReferenceDate: changed), isEditable: mine)
    }

    @Test func clearMenuEmptiesOpenRecentUntilSomethingIsWritten() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.recent.")
        defer { temporary.remove() }
        let desk = Desk(), store = temporary.defaults
        let shelf = MenuShelf(store: store, now: { Date(timeIntervalSinceReferenceDate: 100) })
        desk.shelf = shelf
        let (library, _) = desk.open(.library)
        desk.bringForward(library)
        let menu = NSHostingMenu(rootView: Group {
            OpenRecentMenu(windows: desk.registry)
            WritingMenuRows(windows: desk.registry)
        })
        func recent() async throws -> [String] {
            await refresh(menu)
            return try #require(rows(menu).first { $0.title == "Open Recent" }?.submenu).items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        #expect(try await recent() == ["Clear Menu"])
        shelf.take((1...12).map { devotional("Writing \($0)", changed: Double($0)) } + [devotional("Theirs", changed: 90, mine: false)])
        #expect(try await recent() == (3...12).reversed().map { "Writing \($0)" } + ["Clear Menu"])
        let list = try #require(menu.items[0].submenu)
        try choose("Writing 11", of: list)
        #expect(desk.posted.map(\.command) == [.route(.writing("Writing 11", module: LampExactID("writing")))])

        try choose("Clear Menu", of: list)
        #expect(try await recent() == ["Clear Menu"])
        #expect(try #require(menu.items[0].submenu).items.last?.isEnabled == false)
        // Resume still has the writing last changed, and a new launch is as clear.
        #expect(rows(menu).contains { $0.title == "Resume Writing 12" && $0.isEnabled })
        let again = MenuShelf(store: store)
        again.take(shelf.writings.map { devotional($0.title, changed: $0.changed.timeIntervalSinceReferenceDate) })
        #expect(again.openRecent.isEmpty && again.lastWriting?.title == "Writing 12")
        // Written in since.
        shelf.take([devotional("Writing 2", changed: 101), devotional("Writing 12", changed: 12)])
        #expect(try await recent() == ["Writing 2", "Clear Menu"])
        // From a Mac whose clock is ahead.
        shelf.take([devotional("Ahead", changed: 500)])
        shelf.clearRecent()
        #expect(shelf.openRecent.isEmpty)
    }

    @Test func todaysReadingsAreTheChosenPlansAndTheOneOnScreenIsChecked() async throws {
        guard #available(macOS 15, *) else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = TemporaryDefaults("lamp.menu.readings.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        var now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 12)))
        let day = LampPlanCalendar.dayNumber(for: now)
        for id in ["daily", "other"] {
            let file = root.appendingPathComponent("\(id).lamp")
            let json = """
            {"meta": {"schemaVersion": "1.0", "id": "\(id)", "type": "plan", "name": "Plan \(id)", "duration": 2, "readingsPerDay": 2},
             "days": [{"day": \(day), "readings": [{"sv": 1001001, "ev": 1001999}, {"sv": 43003016, "ev": 43003016}]}]}
            """
            _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "\(id).json", destinationURL: file)
            _ = try await library.install(from: file)
        }
        try await library.setPlanSelected(moduleID: "daily", selected: true)
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let desk = Desk(), days = NotificationCenter()
        let shelf = MenuShelf(store: temporary.defaults, now: { now })
        desk.shelf = shelf
        let (window, host) = desk.open(.library)
        desk.bringForward(window)
        host.place = .reader
        let menu = NSHostingMenu(rootView: TodaysReadingsMenu(windows: desk.registry))
        await refresh(menu)
        #expect(!menu.items[0].isEnabled)
        shelf.follow(model, notifications: days)
        try await wait(NSView()) { !shelf.readings.isEmpty }
        func shown() async throws -> [NSMenuItem] {
            await refresh(menu)
            return try #require(menu.items[0].submenu).items
        }
        let titles = [1_001_001...1_001_999, 43_003_016...43_003_016].map {
            LampPlanReading(id: 0, startReference: $0.lowerBound, endReference: $0.upperBound).displayDescription
        }
        #expect(try await shown().map(\.title) == ["Plan daily"] + titles)
        #expect(menu.items[0].isEnabled)
        #expect(try await shown().allSatisfy { $0.state == .off })
        try choose(titles[1], of: try #require(menu.items[0].submenu))
        var second = try #require(shelf.readings.first)
        second.activeReadingID = second.readings[1].id
        #expect(desk.posted.map(\.command) == [.route(.planReading(second))])

        // In the plan, on it; at another place; and on another day of it.
        host.planReading = .init(second)
        #expect(try await shown().map(\.state) == [.off, .off, .on])
        host.place = .writing
        #expect(try await shown().allSatisfy { $0.state == .off })
        host.place = .reader
        host.planReading = .init(PlanReadingMode(planID: second.planID, planName: second.planName, day: day - 1, year: second.year,
                                                 readings: second.readings, activeReadingID: second.activeReadingID))
        #expect(try await shown().allSatisfy { $0.state == .off })

        // Chosen as the first of two plans is no longer among them.
        try await library.setPlanSelected(moduleID: "other", selected: true)
        await model.refreshNow()
        try await wait(NSView()) { shelf.readings.count == 2 }
        let named = shelf.todaysReadings(reading: nil).map { $0.rows.map { "go.todaysReadings.\($0.id)" } }
        let first = try #require(shelf.readings.first).planID
        #expect(named.map { $0.compactMap(shelf.reading).map(\.planID) } == shelf.readings.map { [$0.planID, $0.planID] })
        try await library.setPlanSelected(moduleID: first, selected: false)
        await model.refreshNow()
        try await wait(NSView()) { shelf.readings.count == 1 }
        #expect(named[0].compactMap(shelf.reading).isEmpty)
        #expect(named[1].compactMap(shelf.reading).count == 2)

        // The next day has none.
        now += 86_400
        days.post(name: .NSCalendarDayChanged, object: nil)
        try await wait(NSView()) { shelf.readings.isEmpty }
        await refresh(menu)
        #expect(!menu.items[0].isEnabled)
    }

    /// Opened from the menu bar with the library not yet read, whatever
    /// windows Lamp has.
    @Test func theMenuBarsExtraOpensAReadingInItsPlanAndTheLibraryInItsWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let temporary = TemporaryDefaults("lamp.menu.extra.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        var now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 12)))
        let day = LampPlanCalendar.dayNumber(for: now)
        // The plans differ in their readings alone, and share John 3:16.
        func install(_ id: String, _ first: Int) async throws {
            let file = root.appendingPathComponent("\(id).lamp")
            try? FileManager.default.removeItem(at: file)
            let json = """
            {"meta": {"schemaVersion": "1.0", "id": "\(id)", "type": "plan", "name": "Plan \(id)", "duration": 2, "readingsPerDay": 2},
             "days": [{"day": \(day), "readings": [{"sv": \(first), "ev": \(first)}, {"sv": 43003016, "ev": 43003016}]}]}
            """
            _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "\(id).json", destinationURL: file)
            _ = try await library.install(from: file)
            try await library.setPlanSelected(moduleID: id, selected: true)
        }
        func title(_ reference: Int) -> String {
            LampPlanReading(id: 0, startReference: reference, endReference: reference).displayDescription
        }
        func date() -> String { now.formatted(date: .abbreviated, time: .omitted) }
        try await install("daily", 1_001_001)
        try await install("other", 2_001_001)

        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let desk = Desk(), days = NotificationCenter()
        let shelf = MenuShelf(store: temporary.defaults, now: { now })
        desk.shelf = shelf
        shelf.follow(model, notifications: days)
        /// What each window had been asked for as Lamp came forward.
        var forward: [[String]] = []
        let extra = FakeWindow()
        let view = NSHostingView(rootView: LampMenuBarView(windows: desk.registry, comeForward: {
            forward.append(desk.windows.compactMap { ($0 as? FakeWindow)?.asked.last })
        }).environmentObject(model).environment(\.accessibilityEnabled, true))
        extra.contentView = view
        defer { extra.contentView = nil }

        try await withAssistiveReading {
            @MainActor func names() -> [String] { SpokenElement.all(in: view).map(\.name) }
            @MainActor func press(_ name: String, last: Bool = false) throws {
                let found = SpokenElement.all(in: view).filter { $0.name == name }
                try #require(last ? found.last : found.first, "\(name)").press()
            }
            let none = "No reading-plan assignments for today."
            // It has the library read itself, and says nothing false meanwhile.
            var saidNone = false
            try await wait(view) {
                saidNone = saidNone || names().contains(none)
                return names().contains(title(1_001_001)) && names().contains(title(2_001_001))
            }
            #expect(!saidNone)
            #expect(names().contains(date()))
            let other = try #require(shelf.readings.last), daily = try #require(shelf.readings.first)
            #expect([daily.planID, other.planID] == ["daily", "other"])

            // With every window closed, the one opened takes it.
            try press(title(43_003_016), last: true)
            #expect(forward == [[]] && desk.posted.isEmpty)
            let (window, _) = desk.open(.library)
            desk.turn()
            var second = other
            second.activeReadingID = other.readings[1].id
            #expect(desk.posted.map(\.command) == [.route(.planReading(second))])

            // Minimised, the window there is comes back for it.
            window.minimised = true
            try press(title(1_001_001))
            #expect(window.asked == ["restore", "key"])
            #expect(desk.posted.map(\.command) == [.route(.planReading(second)), .route(.planReading(daily))])
            #expect(desk.posted.last?.window === window)

            window.minimised = true
            try press("Open Lamp Bible")
            #expect(window.asked == ["restore", "key", "restore", "key"])
            // Nothing was left for a window opened later, and Lamp came
            // forward before each window was asked.
            _ = desk.open(.library)
            desk.turn()
            #expect(desk.posted.count == 2)
            #expect(forward == [[], [], ["key"]])

            // A plan replaced by one that differs in its readings alone.
            try await install("daily", 19_023_001)
            await model.refreshNow()
            try await wait(view) { names().contains(title(19_023_001)) }
            #expect(!names().contains(title(1_001_001)))
            try await library.setPlanSelected(moduleID: "other", selected: false)
            await model.refreshNow()
            try await wait(view) { !names().contains(title(2_001_001)) }

            // The next day has none.
            now += 86_400
            days.post(name: .NSCalendarDayChanged, object: nil)
            try await wait(view) { names().contains(none) }
            #expect(names().contains(date()))
        }
    }

    /// An editor that notes what its toolbar has it do.
    @MainActor private final class Edited {
        var asked: [String] = []
        let chrome = WritingEditorChrome()
        let token = UUID()
        let review = WritingReviewSession(obligations: { WritingReviewObligations(fileURL: nil) })
        var state = WritingEditorToolbarState()

        init() {
            state.historyEnabled = true
            state.workspace.rows = WritingWorkspaceTabs.menuRows(
                documents: ["outline.md", "notes.md"], titles: ["outline.md": "Outline", "notes.md": "Notes"],
                shown: [nil, "notes.md"], active: nil, changedWhileClosed: ["outline.md"]
            )
            state.workspace.trashable = .init(id: "notes.md", title: "Notes")
            state.workspace.isAvailable = true
            state.canBuildDeck = true
            state.showsReview = true
            state.canMarkSelectionAsReviewed = true
            state.writing = LampPinnedItem.writing(moduleID: LampPersonalModule.writing.id, id: "waited", title: "Why Jesus Waited").id
        }

        func claim() {
            var actions = WritingEditorToolbarActions()
            func note(_ name: String) -> () -> Void { { [unowned self] in asked.append(name) } }
            actions.showHistory = note("history")
            actions.selectTab = { [unowned self] in asked.append("tab \($0 ?? "prose")") }
            actions.newFile = note("new")
            actions.trash = { [unowned self] in asked.append("trash \($0)") }
            actions.openOtherFile = note("other")
            actions.revealWorkspace = note("reveal")
            actions.setSurface = { [unowned self] in asked.append("\($0)") }
            actions.setDetails = { [unowned self] in asked.append("details \($0)") }
            actions.setAssistant = { [unowned self] in asked.append("assistant \($0)") }
            actions.openDeck = { [unowned self] in asked.append("deck \($0 ?? "new")") }
            actions.markSelectionAsReviewed = note("mark selection")
            actions.markAllAsReviewed = note("mark all")
            actions.restoreOriginalWording = note("restore")
            actions.stepToChange = { [unowned self] in asked.append($0 ? "next" : "previous") }
            chrome.claim(token, state: state, actions: actions, review: review)
        }

        func publish() { chrome.publish(state, from: token) }
    }

    private struct Edits: View {
        let edited: Edited
        let shown: Shown

        var body: some View {
            Text("Words").modifier(TakesWritingRows(editor: shown.place == .writing ? edited.chrome : nil, aiEnabled: { true }) { row in
                if !edited.chrome.choose(row) { edited.asked.append(row) }
            })
        }
    }

    private func commands(of menu: NSMenu) -> [(menu: NSMenu, row: NSMenuItem)] {
        menu.items.flatMap { row in row.submenu.map(commands) ?? (row.isSeparatorItem || row.action == nil ? [] : [(menu, row)]) }
    }

    @available(macOS 15, *)
    private func writingMenu(on desk: Desk, _ defaults: UserDefaults) -> NSHostingMenu<some View> {
        NSHostingMenu(rootView: Group {
            WritingPanesInView(windows: desk.registry)
            WritingMenuRows(windows: desk.registry)
        }.defaultAppStorage(defaults))
    }

    /// Each row has the toolbar's own action done, and is on only while an
    /// editor has the toolbar and shows.
    @Test func theWritingMenuDoesWhatItsEditorsToolbarDoes() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.writing.")
        defer { temporary.remove() }
        temporary.defaults.set(true, forKey: AIFeatures.key)
        let desk = Desk(notifications: .default), edited = Edited(), shown = Shown()
        let (window, host) = desk.open(.writing)
        shown.place = .writing
        let view = NSHostingView(rootView: Edits(edited: edited, shown: shown).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        await turns(view)
        desk.bringForward(window)
        let menu = writingMenu(on: desk, temporary.defaults)
        func enabled() async -> [String] {
            await refresh(menu)
            return commands(of: menu).filter(\.row.isEnabled).map(\.row.title)
        }
        #expect(await enabled() == ["Done Editing"])
        edited.claim()
        await turns(view)
        let titles = [
            "Show Writing Details", "Show Writing Assistant", "Done Editing", "Present", "Build Deck", "Share as Markdown…", "Export…",
            "Visual", "Markdown", "Revision History…", "Main Prose", "Outline — changed", "Notes", "New Markdown File…",
            "Move “Notes” to Trash…", "Open Other File…", "Reveal Workspace in Finder", "Mark Selection as Reviewed", "Mark All as Reviewed",
        ]
        let found = await enabled()
        #expect(Set(found) == Set(titles), "\(found)")
        for (menu, row) in commands(of: menu) where row.isEnabled { menu.performActionForItem(at: menu.index(of: row)) }
        #expect(Set(edited.asked) == [
            "details true", "assistant true", "writing.done", "writing.present", "deck new", "writing.share", "writing.export",
            "visual", "markdown", "history", "tab prose", "tab outline.md", "tab notes.md", "new", "trash notes.md", "other", "reveal",
            "mark selection", "mark all",
        ], "\(edited.asked)")
        #expect(edited.asked.count == titles.count)

        // A check on the tab in front, a dash on the other open, nothing on one closed.
        let files = commands(of: menu).map(\.row).filter { ["Main Prose", "Outline — changed", "Notes"].contains($0.title) }
        #expect(files.map(\.state) == [.on, .off, .mixed])

        // Asked for by a menu a moment behind. A list of decks builds none.
        edited.asked = []
        edited.state.decks = [.init(id: "a", title: "Waiting"), .init(id: "b", title: "Four Days")]
        edited.publish()
        try choose("Build Deck", of: menu)
        for row in ["writing.deck", "writing.decks", "writing.files"] { desk.registry.step(.writing(row)) }
        #expect(edited.asked == [])
        desk.registry.step(.writing("writing.deck.b"))
        #expect(edited.asked == ["deck b"])
        edited.state.decks = []
        edited.asked = []
        edited.state.historyEnabled = false
        edited.publish()
        desk.registry.step(.writing("writing.history"))
        desk.registry.step(.writing("writing.newFile"))
        #expect(edited.asked == ["new"])
        // Covered, and then with its editor gone.
        shown.place = .books
        await turns(view)
        #expect(await enabled() == ["Done Editing"])
        desk.registry.step(.writing("writing.newFile"))
        shown.place = .writing
        await turns(view)
        #expect(await enabled().count == titles.count - 1)
        edited.chrome.release(edited.token)
        #expect(await enabled() == ["Done Editing"])
        desk.registry.step(.writing("writing.newFile"))
        #expect(edited.asked == ["new"])

        temporary.defaults.set(false, forKey: AIFeatures.key)
        await refresh(menu)
        #expect(!rows(menu).contains { $0.title == "Review" || $0.title.contains("Assistant") })
    }

    @Test func writingDrawsOnlyTheRowsThatChange() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.writingDraws.")
        defer { temporary.remove() }
        temporary.defaults.set(true, forKey: AIFeatures.key)
        let desk = Desk(notifications: .default), edited = Edited(), shown = Shown()
        let shelf = MenuShelf(store: temporary.defaults)
        desk.shelf = shelf
        let (window, host) = desk.open(.library)
        shown.place = .writing
        let view = NSHostingView(rootView: Edits(edited: edited, shown: shown).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        edited.claim()
        await turns(view)
        desk.bringForward(window)
        func change(_ change: @escaping (inout WritingEditorToolbarState) -> Void) -> () -> Void {
            { change(&edited.state); edited.publish() }
        }
        let output = "Present, deck, Share and Export", editor = "Write in and Revision History", panes = "View’s writing panes"
        await expect([
            ([], change { $0.pin = nil }),
            ([], { host.place = .books }),
            ([], { host.selectedVerse = .withNote }),
            ([panes], change { $0.showsDetails = true }),
            ([editor], change { $0.surface = .markdown }),
            ([editor], change { $0.historyEnabled = false }),
            ([output], change { $0.canBuildDeck = false }),
            (["Files"], change { $0.workspace.trashable = nil }),
            (["Review"], change { $0.canMarkSelectionAsReviewed = false }),
            (["Resume", "Open Recent"], { shelf.take([devotional("One", changed: 1)]) }),
            // Saved again, at another time.
            ([], { shelf.take([devotional("One", changed: 2)]) }),
            (["Open Recent"], { shelf.clearRecent() }),
        ], of: NSHostingMenu(rootView: Group {
            OpenRecentMenu(windows: desk.registry)
            SaveRow(windows: desk.registry)
            WritingPanesInView(windows: desk.registry)
            WritingMenuRows(windows: desk.registry)
        }.defaultAppStorage(temporary.defaults)), on: desk)
    }

    @MainActor private final class FakeEditor: FormattedEditor {
        var formatTarget: LampMenuContext.FormatTarget
        weak var window: NSWindow?
        var asked: [String] = []

        init(_ target: LampMenuContext.FormatTarget, in window: NSWindow) {
            (formatTarget, self.window) = (target, window)
        }

        func format(_ row: String) { asked.append(row) }
    }

    @Test func formatActsOnTheEditorWithTheCaretInTheWindowInFront() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (library, _) = desk.open(.library), (writing, _) = desk.open(.writing)
        let note = FakeEditor(.visual, in: library), page = FakeEditor(.visual, in: writing), prose = FakeEditor(.markdown, in: writing)
        let menu = NSHostingMenu(rootView: FormatRows(windows: desk.registry))
        func enabled() async -> [String] {
            await refresh(menu)
            return rows(menu).filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
        }
        let marks = LampMenuBar.marks(for: .visual).map(\.title), blocks = LampMenuBar.blocks(for: .visual).map(\.title)
        desk.bringForward(library)
        #expect(await enabled() == [])
        desk.caret.moved(to: note)
        #expect(await enabled() == marks + blocks)
        try choose("Bold", of: menu)
        desk.bringForward(writing)
        #expect(await enabled() == [])
        desk.registry.format("format.bold")
        // Drawn again for an editor that takes the same rows.
        desk.caret.moved(to: page)
        #expect(await enabled() == marks + blocks)
        try choose("Quote", of: menu)
        desk.caret.moved(to: prose)
        #expect(await enabled() == marks)
        // Said late, by a page the caret has gone from.
        desk.caret.left(page)
        #expect(await enabled() == marks)
        try choose("Italic", of: menu)
        let sheet = FakeWindow()
        sheet.sheetOf = writing
        desk.key = sheet
        desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: sheet)
        #expect(await enabled() == [])
        desk.bringForward(writing)
        #expect(await enabled() == marks)
        desk.caret.left(prose)
        #expect(await enabled() == [])
        #expect([note.asked, page.asked, prose.asked] == [["format.bold"], ["format.quote"], ["format.italic"]])
    }

    /// The text itself, on screen as far as AppKit can tell.
    @Test func aWritingsMarkdownTellsFormatOfItsCaret() async throws {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let view = MeasuredTextView(usingTextLayoutManager: false), other = NSTextField(string: "Title"), caret = EditorWithCaret()
        view.caret = caret
        view.allowsUndo = true
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        content.addSubview(view)
        content.addSubview(other)
        window.contentView = content
        view.string = "One two"
        view.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(caret.target == .none)
        try #require(window.makeFirstResponder(view))
        await turns(view)
        #expect(caret.target == .markdown && caret.editor === view)
        // The key is the text's before it is the menu's, so Bold is done once.
        let bold = NSMenu()
        var chosen = 0
        let target = Chosen { chosen += 1; caret.editor?.format("format.bold") }
        let row = bold.addItem(withTitle: "Bold", action: #selector(Chosen.choose), keyEquivalent: "b")
        row.target = target
        let press = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
        if !window.performKeyEquivalent(with: press) { _ = bold.performKeyEquivalent(with: press) }
        #expect(view.string == "One **two**" && chosen == 0)
        caret.editor?.format("format.italic")
        #expect(view.string == "One _**two**_")
        caret.editor?.format("format.heading1")
        #expect(view.string == "One _**two**_")

        view.isEditable = false
        #expect(caret.target == .none)
        view.isEditable = true
        #expect(caret.target == .markdown)
        // A skill's.
        view.takesFormattingKeys = false
        #expect(caret.target == .none)
        view.takesFormattingKeys = true
        try #require(window.makeFirstResponder(other))
        #expect(caret.target == .none && caret.editor == nil)
        try #require(window.makeFirstResponder(view))
        await turns(view)
        #expect(caret.target == .markdown)
        view.removeFromSuperview()
        #expect(caret.target == .none)
    }

    private final class Chosen: NSObject {
        let perform: () -> Void
        init(_ perform: @escaping () -> Void) { self.perform = perform }
        @objc func choose() { perform() }
    }

    /// A view can change, or be hidden, with nothing drawn since: each is asked again.
    @Test func saveAsksAgainWhoCanSave() async throws {
        let desk = Desk(notifications: .default), note = Written(true), deck = Written(true)
        let (window, host) = desk.open(.library)
        let view = NSHostingView(rootView: Writes(written: [note, deck]).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        await turns(view)
        desk.bringForward(window)
        deck.canSave = false
        desk.registry.step(.save)
        #expect([note, deck].map(\.saves) == [1, 0])
        note.canSave = false
        desk.registry.step(.save)
        #expect([note, deck].map(\.saves) == [1, 0])
        note.canSave = true
        desk.registry.step(.save)
        #expect([note, deck].map(\.saves) == [2, 0])
    }

    @Observable fileprivate final class WrittenTabs {
        let ids = [UUID(), UUID()]
        let written = [Written(true), Written(false)]
        var front = 0
        var kept = [0]
        var isOpen = true

        func show(_ tab: Int) {
            if !kept.contains(tab) { kept.append(tab) }
            // A note's, out of sight.
            written[front].canSave = false
            front = tab
        }
    }

    private struct HostedTabs: View {
        let tabs: WrittenTabs

        var body: some View {
            if tabs.isOpen {
                ReaderTabHosts(keptIDs: tabs.kept.map { tabs.ids[$0] }, currentID: tabs.ids[tabs.front]) { id in
                    AnyView(Writes(written: [tabs.written[tabs.ids.firstIndex(of: id)!]]))
                }
            }
        }
    }

    /// Each tab is in a hosting view of its own, hidden with it.
    @Test func aHiddenOrClosedTabHasNothingToSave() async throws {
        let desk = Desk(notifications: .default), tabs = WrittenTabs()
        let (window, host) = desk.open(.library)
        let view = NSHostingView(rootView: HostedTabs(tabs: tabs).environment(\.commandHost, host))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        try await wait(view) { host.canSave }
        tabs.show(1)
        desk.registry.step(.save)
        #expect(tabs.written.map(\.saves) == [0, 0])
        try await wait(view) { !host.canSave }
        tabs.written[1].canSave = true
        try await wait(view) { host.canSave }
        desk.registry.step(.save)
        #expect(tabs.written.map(\.saves) == [0, 1])
        tabs.show(0)
        try await wait(view) { !host.canSave }
        tabs.written[0].canSave = true
        try await wait(view) { host.canSave }
        desk.registry.step(.save)
        #expect(tabs.written.map(\.saves) == [1, 1])
        // The column closes with its tabs in it.
        tabs.isOpen = false
        try await wait(view) { !host.canSave }
        desk.registry.step(.save)
        #expect(tabs.written.map(\.saves) == [1, 1])
    }

    /// The text keeps its window's caret while another has the keys, and has
    /// nothing to say as they come back. A popover of its own can have them too.
    @Test func formatComesBackWithItsWindowAndIsOffUnderAPopover() async throws {
        guard #available(macOS 15, *) else { return }
        let desk = Desk()
        let (library, _) = desk.open(.library), (writing, _) = desk.open(.writing)
        let text = MeasuredTextView(usingTextLayoutManager: false), page = FakeEditor(.visual, in: library)
        text.caret = desk.caret
        text.string = "One two"
        text.setSelectedRange(NSRange(location: 4, length: 3))
        writing.contentView = text
        defer { writing.contentView = nil }
        desk.bringForward(writing)
        try #require(writing.makeFirstResponder(text))
        await turns(NSView())
        let menu = NSHostingMenu(rootView: FormatRows(windows: desk.registry))
        func isOn() async -> Bool {
            await refresh(menu)
            return menu.items[0].isEnabled
        }
        #expect(await isOn())
        for leaves in [false, true] {
            desk.bringForward(library)
            desk.caret.moved(to: page)
            if leaves { desk.caret.left(page) }
            #expect(await isOn() != leaves)
            desk.bringForward(writing)
            #expect(await isOn())
        }
        let popover = FakeWindow()
        popover.popoverOf = writing
        desk.key = popover
        // Chosen before the menu has heard.
        try choose("Bold", of: menu)
        #expect(text.string == "One two")
        desk.notifications.post(name: NSWindow.didBecomeKeyNotification, object: popover)
        #expect(!(await isOn()))
        desk.registry.format("format.bold")
        #expect(text.string == "One two")
        desk.bringForward(writing)
        #expect(await isOn())
        try choose("Bold", of: menu)
        #expect(text.string == "One **two**")
        // Locked, with nothing drawn since.
        await refresh(menu)
        page.formatTarget = .visual
        desk.caret.moved(to: page)
        page.window = writing
        page.formatTarget = .none
        desk.registry.format("format.bold")
        #expect(page.asked == [])
    }

    /// A row that names a thing is for that one, or for nothing, where
    /// another has its place as the row is chosen.
    @Test func aRowIsForWhatItNames() async throws {
        guard #available(macOS 15, *) else { return }
        let temporary = TemporaryDefaults("lamp.menu.names.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        defaults.set(true, forKey: AIFeatures.key)
        let desk = Desk(notifications: .default), edited = Edited(), shown = Shown(), shelf = MenuShelf(store: defaults)
        desk.shelf = shelf
        let pane = StudyPaneState(defaults: defaults, scrollDefaults: defaults)
        let (library, host) = desk.open(.library)
        host.pane = pane
        host.place = .reader
        desk.bringForward(library)
        shown.place = .writing
        let view = NSHostingView(rootView: Edits(edited: edited, shown: shown).environment(\.commandHost, host))
        library.contentView = view
        defer { library.contentView = nil }
        edited.claim()
        pane.pinBesideReader(Self.judea)
        pane.pinBesideReader(Self.bethany)
        let waited = LampPinnedItem.writing(moduleID: "writing", id: "waited", title: "Why Jesus Waited")
        let offer = UUID(), john = ReaderLocation(translationID: "BSB", bookNumber: 43, chapterNumber: 11)
        host.publishPin(waited, by: offer)
        host.recentPins = [.init(item: Self.judea, title: "Judea"), .init(item: waited, title: "Waited")]
        host.visits = [.init(location: john, title: "John 11")]
        shelf.take([devotional("One", changed: 1)])
        await turns(view)
        let menu = NSHostingMenu(rootView: Group {
            StudyColumnRows(windows: desk.registry)
            StudyTools(windows: desk.registry)
            StudyPin(windows: desk.registry)
            ReadingHistoryMenu(windows: desk.registry)
            WritingPanesInView(windows: desk.registry)
            WritingMenuRows(windows: desk.registry)
        }.defaultAppStorage(defaults))
        func list(_ title: String) throws -> NSMenu { try #require(menu.items.first { $0.title == title }?.submenu) }
        let other = LampPinnedItem(kind: .bookSection, moduleID: "atlas", key: "jericho", title: "Jericho")
        let rows: [(title: String, of: String?, change: () -> Void)] = [
            ("Hide Study Tools", nil, { pane.column = nil }),
            ("Bethany", nil, { pane.pinBesideReader(other) }),
            ("Unpin Bethany", nil, { pane.pinBesideReader(other) }),
            ("Back to Villages of Judea", nil, { pane.pinBesideReader(other) }),
            ("Pin Why Jesus Waited Beside Reader", nil, { host.publishPin(other, by: offer) }),
            ("Judea", "Recent Pins", { host.recentPins.removeFirst() }),
            ("John 11", "Reading History", { host.visits = [] }),
            ("Show Writing Details", nil, { edited.state.showsDetails = true; edited.publish() }),
            ("Move “Notes” to Trash…", "Files", {
                edited.state.workspace.trashable = .init(id: "outline.md", title: "Outline")
                edited.publish()
            }),
        ]
        for (title, submenu, change) in rows {
            await refresh(menu)
            desk.posted = []
            change()
            try choose(title, of: try submenu.map(list) ?? menu)
            #expect(desk.posted.map(\.command) == [], "\(title)")
            #expect(edited.asked == [], "\(title)")
            // Back as it was, for the next.
            pane.apply(.unpin)
            pane.pinBesideReader(Self.judea)
            pane.pinBesideReader(Self.bethany)
            host.publishPin(waited, by: offer)
        }
        // Each as it is now does what it says.
        await refresh(menu)
        try choose("Hide Study Tools", of: menu)
        try choose("Unpin Bethany", of: menu)
        try choose("Move “Outline” to Trash…", of: try list("Files"))
        #expect(desk.posted.map(\.command) == [.route(.study(.toggleTools)), .unpin])
        #expect(edited.asked == ["trash outline.md"])

        // The one it names, though another has been written in since.
        desk.posted = []
        shelf.take([devotional("Two", changed: 2), devotional("One", changed: 1)])
        try choose("Resume One", of: menu)
        #expect(desk.posted.map(\.command) == [.route(.writing("One", module: LampExactID("writing")))])
    }

    // MARK: - The skill's window

    /// Asked twice over, one save follows the other, with what was typed between them.
    @Test func aSkillsWindowSavesOnceAtATime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.menu.skill.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        try await WorkspaceSkillStore.saveSkill(name: "outline", description: "Outlines", instructions: "Begin.", in: root)
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let desk = Desk(notifications: .default)
        let (window, host) = desk.open(.skill)
        let view = NSHostingView(rootView: SkillEditorWindow(request: SkillEditorRequest(name: "outline"))
            .environmentObject(model).environment(\.commandHost, host).defaultAppStorage(temporary.defaults))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        func texts(_ view: NSView) -> [NSTextView] { [view].compactMap { $0 as? NSTextView } + view.subviews.flatMap(texts) }
        func instructions() -> MeasuredTextView? { texts(view).lazy.compactMap { $0 as? MeasuredTextView }.first }
        func stored() async throws -> String {
            try await WorkspaceSkillStore.markdownFiles(ofSkill: "outline", in: root).first { $0.path == "SKILL.md" }?.text ?? ""
        }
        try await wait(view) { instructions()?.string == "Begin." && instructions()?.isEditable == true }
        #expect(!host.canSave)
        let text = try #require(instructions())
        func type(_ words: String) { text.insertText(words, replacementRange: NSRange(location: (text.string as NSString).length, length: 0)) }
        type(" Then go on.")
        try await wait(view) { host.canSave }
        // Held by itself: the files' owner is every test's.
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        model.testHeldSkillSave = { for await _ in released {} }
        desk.registry.step(.save)
        try await wait(view) { instructions()?.isEditable == false }
        // As typed before the fields were drawn held still.
        text.string += " And end."
        text.didChangeText()
        for _ in 0..<3 { desk.registry.step(.save) }
        release.finish()
        try await wait(view) { !host.canSave }
        #expect(try await stored().contains("Begin. Then go on. And end."))
        #expect(instructions()?.string == "Begin. Then go on. And end." && instructions()?.isEditable == true)
    }

    @MainActor @Observable final class SkillShown { var isShown = true }
    /// Closes the window's view as its scene would close its window.
    private struct SkillHost: View {
        @Bindable var shown: SkillShown
        var body: some View {
            NavigationStack {
                Color.clear.navigationDestination(isPresented: $shown.isShown) {
                    SkillEditorWindow(request: SkillEditorRequest(name: nil))
                }
            }
        }
    }

    /// A new skill's window goes to the skill's own once all in it is saved,
    /// by the first save or by one that follows it.
    @Test(arguments: [false, true]) func aNewSkillsWindowGivesWayOnceAllIsSaved(typesMore: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.menu.skill.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: nil)
        let desk = Desk(notifications: .default), shown = SkillShown()
        let (window, host) = desk.open(.skill)
        let view = NSHostingView(rootView: SkillHost(shown: shown)
            .environmentObject(model).environment(\.commandHost, host).defaultAppStorage(temporary.defaults))
        window.contentView = view
        defer { window.contentView = nil }
        desk.bringForward(window)
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func fields() -> [NSTextField] { all(view).compactMap { $0 as? NSTextField }.filter(\.isEditable) }
        func instructions() -> MeasuredTextView? { all(view).lazy.compactMap { $0 as? MeasuredTextView }.first }
        try await wait(view) { fields().count == 2 && instructions()?.isEditable == true }
        for (field, words) in zip(fields(), ["outline", "Outlines"]) {
            try #require(window.makeFirstResponder(field))
            (field.currentEditor() as? NSTextView)?.insertText(words, replacementRange: NSRange(location: 0, length: 0))
        }
        let text = try #require(instructions())
        text.insertText("Begin.", replacementRange: NSRange(location: 0, length: 0))
        try await wait(view) { host.canSave }
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        model.testHeldSkillSave = { for await _ in released {} }
        desk.registry.step(.save)
        try await wait(view) { instructions()?.isEditable == false }
        if typesMore {
            text.string += " And end."
            text.didChangeText()
            desk.registry.step(.save)
        }
        #expect(shown.isShown)
        release.finish()
        try await wait(view) { !shown.isShown }
        let stored = try await WorkspaceSkillStore.markdownFiles(ofSkill: "outline", in: root).first { $0.path == "SKILL.md" }?.text
        #expect(stored?.contains(typesMore ? "Begin. And end." : "Begin.") == true)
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
        let wrapper = #/@\w+(?:\.\w+)*(?:<[^>\n]*>)?(?:\([^\n]*?\))?\s+(?:\w+(?:\(set\))?\s+)*var \w+/#
        #expect(bar.matches(of: wrapper).map { String($0.output) } == [#"@Environment(\.openWindow) private var openWindow"#])
        #expect(!bar.contains("CommandPaletteWindows.registry"))
        // Each way of writing one is seen.
        for each in ["@AppStorage(AIFeatures.key) private var ai", "@State var n", "@FocusedValue(\\.save) var save",
                     #"@AppStorage("ai.enabled") private(set) var ai"#, "@StateObject\n    private var link",
                     "@Query<Row>(sort: \\.title) fileprivate var rows"] {
            #expect(each.wholeMatch(of: wrapper) != nil, "\(each)")
        }
    }

    /// A closure given as a focused value is another at each drawing, and
    /// draws its row again. Objects are given, or an action by `OffersMenuAction`.
    @Test func everyFocusedValueAMenuRowReadsIsAnObjectKept() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let commands = try String(
            contentsOf: sources.appendingPathComponent("LampBibleMac/App/LampBibleCommands.swift"), encoding: .utf8
        )
        var given: [String] = []
        for case let file as URL in try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            given += text.matches(of: #/\.focused(?:Scene)?Value\(\s*([^\s,]+),\s*([^)\n]+)/#).filter { match in
                match.output.1 == "key" || commands.contains("@FocusedValue(\(match.output.1))")
            }.map { "\($0.output.1), \($0.output.2)" }
        }
        #expect(given.sorted() == [#"\.writingFind, find"#, #"\.writingFind, previewFind"#, "key, offered", "key, offered"].sorted())
    }

    @Test func everyWindowWithCommandsRegisters() throws {
        let app = try source("App/LampBibleMacApp.swift")
        for (view, kind) in [
            ("StandaloneBookReaderView(request:", ".bookReader"), ("WritingEditorWindow(request:", ".writing"),
            ("SlideStudioView(request:", ".slideStudio"), ("SkillEditorWindow(request:", ".skill"),
        ] {
            let made = try #require(app.components(separatedBy: view).dropFirst().first)
            #expect(made.components(separatedBy: ".environmentObject")[0].contains(".modifier(RegistersWindow(\(kind)))"), "\(view)")
        }
    }

    /// The library window is too much to host, so its source is read: it
    /// offers the Reader's steps from around every place, and its buttons
    /// for them say the menu's key.
    @Test func theLibraryWindowOffersTheReadersSteps() throws {
        let root = try source("Library/LibraryRootView.swift")
        func declaration(_ start: String) throws -> String {
            let start = try #require(root.range(of: start)).upperBound
            return root[start...].components(separatedBy: "\n    }\n")[0]
        }
        let detail = try declaration("private var detail: some View {")
        let place = try #require(detail.range(of: "sectionDetail")).upperBound
        let steps = try #require(detail[place...].range(of: ".modifier(TakesSteps(")).upperBound
        let offered = detail[steps...].components(separatedBy: "\n        ))\n")[0]
        #expect(offered.contains("steps: showsReader ? workspace.steps(in: planReadingMode) : nil"))
        #expect(offered.contains("stepBook: stepReaderBook, exitPlan: { planReadingMode = nil }, step: stepReader"))
        #expect(try declaration("private func goButton(").contains(".help(row.tooltip)"))
        #expect(detail[place...].contains(".modifier(SaysReadingHistory("))
        #expect(detail.contains("ends: .init(previous: workspace.canGoBackInHistory, next: workspace.canGoForwardInHistory),"))
        #expect(detail.contains("passages: workspace.recentLocations, model: model"))
        for button in ["readerStepButton", "bookStepButton"] {
            #expect(try declaration("private func \(button)(").contains("goButton("))
        }
        let back = try declaration("private func historyButton(")
        #expect(back.contains("LampMenuBar.historyPair(ends)") && back.contains(".help(row.tooltip)"))
        #expect(back.contains("go(to: .history(forward: forward))"))
        // Each way through the history says which plan is open, and a passage
        // there twice is listed twice.
        #expect(root.contains("workspace.goThroughHistory(forward: forward, in: $planReadingMode, select: select)"))
        #expect(root.contains("workspace.openHistoryLocation(location, in: $planReadingMode)"))
        #expect(root.contains("ForEach(Array(workspace.recentLocations.enumerated()), id: \\.offset)"))
        #expect(root.contains(#"id: "recent:\(index)""#))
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
        #expect(ids.count == 8)
        for id in ids { #expect(menu[id] != nil, "\(id)") }
        for tool in LampStudyPane.Tool.allCases { #expect(menu["study.tool.\(tool.rawValue)"] != nil) }

        let back = try #require(CommandPaletteItem(id: "back", row: menu["go.back"], systemImage: "", keywords: ["History"]) { _ in })
        #expect(back.title == "Back")
        #expect(back.keywords == ["Back in Reading History", "Go Back", "History"])
        // Back and Forward, each only where it can go.
        #expect(commands.contains("canGoBackInHistory") && commands.contains("canGoForwardInHistory"))
        for (ends, offered) in [
            (LampMenuContext.Ends(), [Bool]()), (.init(previous: true), [false]), (.init(next: true), [true]),
            (.init(previous: true, next: true), [false, true]),
        ] {
            var went: [Bool] = []
            let items = CommandPaletteItem.history(ends) { went.append($0) }
            #expect(items.map(\.title) == offered.map { $0 ? "Forward" : "Back" })
            for item in items { item.perform(.here) }
            #expect(went == offered)
        }
        context.aiEnabled = false
        let off = LampMenuBar.rows(context)["view.readerChat"]
        #expect(CommandPaletteItem(id: "chat", row: off, systemImage: "") { _ in } == nil)
    }
}
