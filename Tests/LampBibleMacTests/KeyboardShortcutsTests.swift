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

    @Test func pageListsEachBuiltMenuAndEditorChordOnce() {
        let window = Self.host(changes: false, appearance: .darkAqua)
        defer { window.close() }
        #expect(!window.isVisible)
        #expect(window.frame.width > 0 && window.frame.height > 0)
        var built = Set<LampMenuShortcut>()
        for count in [1, 2] {
            var context = LampMenuContext()
            context.aiEnabled = true
            context.formatTarget = .visual
            context.tabs = .init(kind: .document, count: count)
            for item in LampMenuBar.rows(context).values where item.isBuilt {
                if let key = item.shortcut { built.insert(key) }
                built.formUnion(item.alternates)
            }
        }
        let keys = KeyboardShortcutsView.groups.flatMap(\.rows).flatMap(\.keys)
        let editors = Set(LampMenuBar.editorShortcuts.keys)
        let editorKeys = KeyboardShortcutsView.groups.filter { $0.title == "Text editors" }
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
            for row in KeyboardShortcutsView.groups.flatMap(\.rows) {
                #expect(height(KeyboardShortcutsView.shortcutRow(row)) == line, "\(row.title)")
            }
        }
    }

    @Test func sheetListsAllChangesInOrder() {
        let window = Self.host(changes: true, appearance: .aqua)
        defer { window.close() }
        #expect(!window.isVisible)
        #expect(window.frame.width > 0 && window.frame.height > 0)
        #expect(KeyboardChangesSheet().rows == LampMenuBar.keyboardChanges)
    }

    @Test func voiceOverNamesTheKeys() {
        let keys = KeyboardShortcutsView.groups.flatMap(\.rows).flatMap(\.keys)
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
