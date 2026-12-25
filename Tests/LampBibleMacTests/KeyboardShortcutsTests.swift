import AppKit
import LampBibleMacSupport
import SwiftUI
import Testing
@testable import LampBibleMac

@MainActor
struct KeyboardShortcutsTests {
    @Test func onlyAnUpdateToAnUnseenKeymapShowsChanges() {
        for (seen, current, returning, expected) in [
            (0, 1, false, false), (0, 1, true, true), (1, 1, true, false),
            (1, 2, true, true), (2, 1, true, false),
        ] {
            #expect(KeyboardChangesLaunch.shouldShow(
                seenVersion: seen, keymapVersion: current, ranEarlierVersion: returning
            ) == expected)
        }
    }

    @Test func firstSessionDoesNotTurnANewInstallIntoAnUpdate() {
        let suite = TemporaryDefaults("KeyboardChangesNew")
        defer { suite.remove() }
        let launch = KeyboardChangesLaunch(defaults: suite.defaults)
        ReaderTabSessionStore.save(.init(), session: UUID(), defaults: suite.defaults)
        #expect(!launch.claim())
        #expect(!KeyboardChangesLaunch(defaults: suite.defaults).claim())
    }

    @Test func onlyTheFirstWindowClaimsTheUpdateAndAppearancePersistsIt() {
        let suite = TemporaryDefaults("KeyboardChangesUpdate")
        defer { suite.remove() }
        ReaderTabSessionStore.save(.init(), session: UUID(), defaults: suite.defaults)
        let launch = KeyboardChangesLaunch(defaults: suite.defaults)
        #expect(launch.claim())
        #expect(!launch.claim())
        launch.markSeen()
        #expect(!KeyboardChangesLaunch(defaults: suite.defaults).claim())
    }

    /// A library window whose sheet is attached by hand, and never drawn.
    private final class SheetWindow: NSWindow {
        var shown: NSWindow?
        var ended: ((NSApplication.ModalResponse) -> Void)?

        init(_ content: some View) {
            super.init(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200),
                       styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            contentView = NSHostingView(rootView: content)
        }

        /// SwiftUI attaches a sheet only to a window on screen.
        override var isVisible: Bool { true }

        override func beginSheet(_ sheet: NSWindow, completionHandler ended: ((NSApplication.ModalResponse) -> Void)? = nil) {
            shown = sheet
            self.ended = ended
        }

        override func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
            guard sheet === shown else { return }
            shown = nil
            ended?(returnCode)
        }

        override func endSheet(_ sheet: NSWindow) { endSheet(sheet, returnCode: .stop) }
    }

    private final class Seen { var canBeSeen = false; var isShowing = false }

    private struct Library: View {
        let seen: Seen
        @Environment(\.isShowingKeyboardChanges) private var isShowing
        var body: some View {
            let _ = seen.isShowing = isShowing
            Text("John 11")
        }
    }

    private func settle(_ windows: NSWindow...) async {
        for _ in 0..<5 {
            for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
    }

    /// One restored minimised can't be seen, and would take the sheet to the Dock.
    @Test func theFirstWindowThatCanBeSeenShowsTheChangesOnce() async throws {
        let suite = TemporaryDefaults("KeyboardChangesShown")
        defer { suite.remove() }
        ReaderTabSessionStore.save(.init(), session: UUID(), defaults: suite.defaults)
        let launch = KeyboardChangesLaunch(defaults: suite.defaults)
        func isOwed() -> Bool { KeyboardChangesLaunch(defaults: suite.defaults).claim() }
        func open() -> (SheetWindow, Seen) {
            let seen = Seen()
            let window = SheetWindow(Library(seen: seen).modifier(
                KeyboardChangesOnLaunch(launch: launch, canBeSeen: { _ in seen.canBeSeen })
            ))
            return (window, seen)
        }
        let (minimised, first) = open(), (window, second) = open()
        defer { for each in [minimised, window] { each.contentView = nil; each.close() } }
        func say(_ window: NSWindow) async {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            await settle(minimised, window)
        }
        await settle(minimised, window)
        #expect(minimised.shown == nil && window.shown == nil && isOwed())

        // Another window's news is not its own.
        second.canBeSeen = true
        await say(minimised)
        #expect(window.shown == nil && isOwed())
        await say(window)
        let sheet = try #require(window.shown)
        #expect(second.isShowing && !first.isShowing)
        #expect(!isOwed())
        // Quit isn't held off by it.
        #expect(!sheet.preventsApplicationTerminationWhenModal)

        // What Esc comes to in a window that takes no other key from it.
        #expect((sheet.firstResponder ?? sheet).tryToPerform(#selector(NSResponder.cancelOperation), with: nil))
        await settle(minimised, window)
        #expect(window.shown == nil && !second.isShowing)

        first.canBeSeen = true
        await say(minimised)
        await say(window)
        #expect(minimised.shown == nil && window.shown == nil)
    }

    /// The app's own scenes are too much to host, so their source is read.
    @Test func theAppShowsTheChangesAndOpensThePage() throws {
        func source(_ file: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/App/\(file)"), encoding: .utf8)
        }
        let app = try source("LampBibleMacApp.swift")
        let library = try #require(app.components(separatedBy: #"WindowGroup("Lamp Bible", id: "reader") {"#).dropFirst().first)
        #expect(library.components(separatedBy: ".commands {")[0]
            .contains(".modifier(KeyboardChangesOnLaunch(launch: objects.keyboardChanges))"))
        let help = try source("LampBibleCommands.swift").components(separatedBy: "CommandGroup(replacing: .help)")[1]
            .components(separatedBy: "CommandGroup(")[0]
        let opened = try #require(help.firstMatch(of: #/Button\("Keyboard Shortcuts"\) \{\s+openWindow\(id: "([^"]+)"\)/#)).output.1
        let scene = try #require(app.components(separatedBy: #"Window("Keyboard Shortcuts", id: "\#(opened)") {"#).dropFirst().first)
        #expect(scene.components(separatedBy: "}")[0].contains("KeyboardShortcutsView()"))
    }

    @Test func voiceOverReadsEachChangeOnce() async {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = NSHostingView(rootView: KeyboardChangesSheet().environment(\.accessibilityEnabled, true))
        await settle(window)
        let read = SpokenElement.all(in: window.contentView).map(\.name)
        for change in LampMenuBar.keyboardChanges {
            let rows = read.filter { $0.hasPrefix(change.title) }
            #expect(rows == ["\(change.title). Before, \(change.former.spoken). Now, \(change.current.spoken)."])
            for keys in [change.former, change.current] where !keys.isEmpty {
                #expect(!read.contains(keys.spoken), "\(change.title)")
            }
        }
        #expect(!read.contains("None"))
    }

    @Test func pageNamesWhatARowDoesWhateverIsInFront() {
        let titles = { (aiEnabled: Bool) in
            Dictionary(uniqueKeysWithValues: KeyboardShortcutsView.groups(aiEnabled: aiEnabled).flatMap(\.rows)
                .map { ($0.keys[0].description, $0.title) })
        }
        let on = titles(true), off = titles(false)
        for (keys, title) in [
            ("⌃⌘S", "Show or Hide Sidebar"), ("⇧⌘I", "Show or Hide Study Tools"),
            ("⌥⌘←", "Previous Chapter, Plan Reading, Section, Writing or Entry"),
            ("⌥⌘→", "Next Chapter, Plan Reading, Section, Writing or Entry"),
            ("⇧⌘L", "Link Study Tool Scrolling"), ("⌘+", "Larger"), ("⌘−", "Smaller"), ("⇧⌘E", "Done Editing"),
            ("⌘3", "Notes"), ("⌘5", "Show Pinned Item"), ("⌃⌘P", "Pin Beside Reader"), ("⌃⌘N", "Add or Edit Note"),
            ("⌃⌘R", "Start or Stop Read Aloud"),
            ("⌘W", "Close Tab or Window"), ("⇧⌘W", "Close Window"), ("⌘0", "Show Lamp Bible Window"),
        ] {
            #expect(on[keys] == title && off[keys] == title, "\(keys)")
        }
        #expect(on["⇧⌘J"] == "Show or Hide Reader Chat")
        #expect(off["⇧⌘J"] == nil)
        #expect(on.count == off.count + 1)
        for title in off.values { #expect(!title.contains("Chat") && !title.contains("Assistant")) }
    }

    @Test(arguments: [true, false]) func pageListsEachMenuAndEditorChordOnce(aiEnabled: Bool) {
        var built = Set<LampMenuShortcut>()
        for count in [1, 2] {
            var context = LampMenuContext()
            context.aiEnabled = aiEnabled
            context.formatTarget = .visual
            context.tabs = .init(kind: .document, count: count)
            for item in LampMenuBar.rows(context).values {
                if let key = item.shortcut { built.insert(key) }
                built.formUnion(item.alternates)
            }
        }
        let groups = KeyboardShortcutsView.groups(aiEnabled: aiEnabled)
        let keys = groups.flatMap(\.rows).flatMap(\.keys)
        let editors = Set(LampMenuBar.editorShortcuts.keys)
        let editorKeys = groups.filter { $0.title == "Text editors" }
            .flatMap(\.rows).flatMap(\.keys)
        #expect(Set(editorKeys) == editors.subtracting(built))
        let expected = built.union(editors)
        #expect(Set(keys) == expected)
        #expect(keys.count == expected.count)
    }

    @Test func oneLineRowsMatchTheTextHeight() {
        // Propose the sheet's content width. An unconstrained grid hides premature wrapping.
        for (font, width) in [(Font.body, 512.0), (.system(size: 24), 960.0)] {
            func height(_ view: some View) -> CGFloat {
                let host = NSHostingController(rootView: view.font(font))
                return host.sizeThatFits(in: .init(width: width, height: 1000)).height
            }
            let line = height(Text("Command"))
            for change in KeyboardChangesSheet().rows {
                let row = Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20) {
                    KeyboardChangesSheet.changeRow(change)
                }
                #expect(height(row) == line, "\(change.title)")
            }
            for row in KeyboardShortcutsView.groups(aiEnabled: true).flatMap(\.rows) {
                #expect(height(KeyboardShortcutsView.shortcutRow(row)) == line, "\(row.title)")
            }
        }
    }

    @Test func voiceOverNamesTheKeys() {
        let keys = KeyboardShortcutsView.groups(aiEnabled: true).flatMap(\.rows).flatMap(\.keys)
        for key in keys {
            #expect(key.spoken.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " })
        }
        #expect(LampMenuShortcut("[", [.shift, .command]).spoken == "Shift Command Left Bracket")
        #expect(LampMenuShortcut(LampMenuShortcut.backTab, [.control, .shift]).spoken == "Control Shift Tab")
    }

    /// Retain the returned window while capturing its content view. Never order it on screen.
    static func host(changes: Bool, appearance: NSAppearance.Name) -> NSWindow {
        let content = changes ? AnyView(KeyboardChangesSheet()) : AnyView(KeyboardShortcutsView())
        let host = NSHostingView(rootView: content)
        if !changes { host.sizingOptions = [] }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 640),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        if changes { window.setContentSize(host.intrinsicContentSize) }
        host.layoutSubtreeIfNeeded()
        return window
    }
}

/// SwiftUI's own text is not in views, so it is read as an assistive app
/// reads it. SwiftUI answers only once one has asked for its whole interface,
/// which is asked of the whole app: tests side by side share it, and the last
/// to finish takes it back.
@MainActor
func withAssistiveReading(_ check: () async throws -> Void) async throws {
    let wanted = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    AssistiveReading.readers += 1
    NSApplication.shared.accessibilitySetValue(true, forAttribute: wanted)
    defer {
        AssistiveReading.readers -= 1
        if AssistiveReading.readers == 0 { NSApplication.shared.accessibilitySetValue(false, forAttribute: wanted) }
    }
    try await check()
}

@MainActor private enum AssistiveReading { static var readers = 0 }

/// An element VoiceOver reads in a view hosted with `accessibilityEnabled`.
/// SwiftUI's own don't say they are `NSAccessibilityProtocol`.
@MainActor
struct SpokenElement {
    let name: String
    private let object: NSObject

    static func all(in view: NSView?) -> [SpokenElement] { view.map { below($0) } ?? [] }

    private static func below(_ object: NSObject) -> [SpokenElement] {
        let children = value(of: object, "accessibilityChildren") as? [NSObject] ?? []
        return children.flatMap { child -> [SpokenElement] in
            let name = [value(of: child, "accessibilityLabel"), value(of: child, "accessibilityValue")]
                .compactMap { $0 as? String }.first { !$0.isEmpty }
            return (name.map { [SpokenElement(name: $0, object: child)] } ?? []) + below(child)
        }
    }

    private static func value(of object: NSObject, _ name: String) -> Any? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil
    }

    func press() { object.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress)) }
}
