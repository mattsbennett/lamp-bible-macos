#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import SwiftUI

private struct InstallModuleActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct WritingFindKey: FocusedValueKey {
    typealias Value = WritingFindController
}

/// ⌘S in the writing editor.
///
/// The writing saves itself — 1.5 seconds after a change, 900ms for a
/// workspace file, and everything on the way out — so this is not how a
/// writing is kept. It is here because ⌘S is a reflex, and a shortcut that
/// beeps reads as a writing that was not saved. The editor's status bar is
/// what actually answers the question.
struct WritingSaveKey: FocusedValueKey {
    typealias Value = WritingSave
}

/// What ⌘S does in the editor.
///
/// Always safe to press. Where something is waiting to be written it is
/// written now; where nothing is — which is most of the time, the writing
/// having saved itself a second and a half ago — pressing it does nothing,
/// and doing nothing is the point. An item disabled for having nothing to
/// save leaves ⌘S unclaimed, and AppKit answers an unclaimed shortcut with
/// the system error sound: that is how a writing that was safely saved came
/// to beep at the writer for asking.
struct WritingSave {
    let save: () -> Void
}

/// ⌘W in the writing editor, while it shows more than one tab: the tab in
/// front closes, Main Prose's included, as a tab does in Safari. With one
/// tab left the editor publishes none, and ⌘W is the system's Close again,
/// so the last tab closes the window and the editor never shows nothing.
struct WritingCloseTabKey: FocusedValueKey {
    typealias Value = WritingCloseTab
}

struct WritingCloseTab {
    let close: () -> Void
}

private struct ImportStudyDataActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct NewTabActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

/// ⇧⌘N in a library window: a new writing, edited in place in its Writing
/// section. Where no library window is in front, the writing gets a window
/// of its own.
struct NewWritingActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension Notification.Name {
    static let lampShowRecoveryCopies = Notification.Name("lampShowRecoveryCopies")

    /// A command for the library window it names (`object`), sent by
    /// `CommandPaletteWindows.send`.
    static let lampLibraryCommand = Notification.Name("lampLibraryCommand")
}

extension FocusedValues {
    var installModuleAction: (() -> Void)? {
        get { self[InstallModuleActionKey.self] }
        set { self[InstallModuleActionKey.self] = newValue }
    }


    var importStudyDataAction: (() -> Void)? {
        get { self[ImportStudyDataActionKey.self] }
        set { self[ImportStudyDataActionKey.self] = newValue }
    }

    /// A new tab in whichever pane is being used — the reader's asks for a
    /// passage, Search opens an empty search — and nil in a section that has
    /// no tabs, which greys the item rather than acting on a pane out of
    /// sight.
    var newTabAction: (() -> Void)? {
        get { self[NewTabActionKey.self] }
        set { self[NewTabActionKey.self] = newValue }
    }

    var newWritingAction: (() -> Void)? {
        get { self[NewWritingActionKey.self] }
        set { self[NewWritingActionKey.self] = newValue }
    }

    var writingFind: WritingFindController? {
        get { self[WritingFindKey.self] }
        set { self[WritingFindKey.self] = newValue }
    }

    var writingSave: WritingSave? {
        get { self[WritingSaveKey.self] }
        set { self[WritingSaveKey.self] = newValue }
    }

    var writingCloseTab: WritingCloseTab? {
        get { self[WritingCloseTabKey.self] }
        set { self[WritingCloseTabKey.self] = newValue }
    }
}

/// The menu bar. It reads nothing that changes: built again, it costs the
/// main thread about 40 ms, so each row or list that does is a view of its own.
struct LampBibleCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    let softwareUpdater: SoftwareUpdater

    var body: some Commands {
        let _ = menuDrawn("the bar")
        CommandGroup(after: .appInfo) {
            CheckForUpdatesCommand(updater: softwareUpdater)
        }

        // In place of the system's New menu, which lists every window group,
        // those that open empty without a value included.
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                openWindow(id: "reader")
            }
            .keyboardShortcut("n", modifiers: .command)

            InstallModuleRow()
            ImportStudyDataRow()
            NewTabRow()

            Button("New Book Reader Window") {
                openWindow(id: "book-reader", value: BookReaderRequest())
            }

            Button("New Writing Window") {
                openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
            }

            NewWritingRow()

            Button("New Deck") {
                openWindow(
                    id: "slide-studio",
                    value: SlideStudioRequest(newDeckID: UUID().uuidString)
                )
            }
            .keyboardShortcut("n", modifiers: [.command, .option, .shift])

            Button("Import or Create Content…") {
                openWindow(id: "add-to-library")
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Button("Recovery Copies…") {
                if let library = CommandPaletteWindows.frontmostLibrary() {
                    if library.isMiniaturized { library.deminiaturize(nil) }
                    library.makeKeyAndOrderFront(nil)
                    NotificationCenter.default.post(name: .lampShowRecoveryCopies, object: library)
                } else {
                    CommandPaletteWindows.recoveryRequestedForNextWindow = Date()
                    openWindow(id: "reader")
                }
            }
            .help("Recover unsaved text or copies of writings no longer in the library")

            Divider()

            SaveRow()
            CloseTabRow()
        }

        CommandGroup(after: .textEditing) {
            FindMenu()
        }

        CommandGroup(after: .sidebar) {
            LinkStudyScrollingRow()
        }

        CommandMenu("Go") {
            Button("Go to Passage or Search…") {
                CommandPaletteWindows.send(.route(.passageField)) { openWindow(id: "reader") }
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("Go to Anything…") {
                CommandPaletteWindows.send(.palette) { openWindow(id: "reader") }
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            GoPlaces()
        }

        // In place of the system's Lamp Bible Help: Lamp has no help book.
        CommandGroup(replacing: .help) {
            Button("Third-Party Notices") {
                if let readme = Bundle.main.url(
                    forResource: "README",
                    withExtension: "txt",
                    subdirectory: "Third Party Licenses"
                ) {
                    NSWorkspace.shared.open(readme)
                }
            }
        }

        SidebarCommands()
    }
}

/// Counts a redraw of the bar, or of a view in it, for tests and measuring.
@MainActor
func menuDrawn(_ name: String) {
    #if DEBUG || LAMP_MEASURE
    LampMeasure.menuRedraws[name, default: 0] += 1
    #endif
}

// MARK: - Go

/// The sidebar's places, under its headings, with a check on the one the
/// window in front shows. Choosing one brings a library window forward on it.
struct GoPlaces: View {
    var windows = CommandPaletteWindows.registry
    @AppStorage(AIFeatures.key) private var aiEnabled = AIFeatures.defaultValue

    // Apart from the list: a stored setting draws its view again at every
    // write to the defaults, whatever the key.
    var body: some View { GoPlaceRows(windows: windows, aiEnabled: aiEnabled) }
}

private struct GoPlaceRows: View {
    let windows: CommandPaletteWindows.Registry
    let aiEnabled: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("Go’s places")
        let shown = windows.front?.place
        ForEach(LibrarySection.groups(aiEnabled: aiEnabled)) { group in
            if let title = group.title {
                MenuHeading(title: title)
            } else if group.id != .top {
                Divider()
            }
            rows(group.places, shown: shown)
        }
    }

    private func rows(_ places: [LampLibraryPlace], shown: LampLibraryPlace?) -> some View {
        ForEach(places) { place in
            if let section = LibrarySection(place: place) {
                // Set on or off, it goes there: it may be in another window.
                Toggle(place.displayName, isOn: Binding(get: { place == shown }, set: { _ in
                    CommandPaletteWindows.send(.route(.section(section))) { openWindow(id: "reader") }
                }))
                .keyboardShortcut(place == .search ? KeyboardShortcut("f", modifiers: [.command, .shift]) : nil)
            }
        }
    }
}

/// A title over some of a menu's rows. A `Section` with the title draws a
/// separator above it and another below its rows, and so two between one
/// section and the next.
struct MenuHeading: View {
    let title: String

    var body: some View { Text(title).font(.caption.bold()) }
}

// MARK: - Rows that follow the focus

private struct InstallModuleRow: View {
    @FocusedValue(\.installModuleAction) private var installModule

    var body: some View {
        Button("Install Module…") { installModule?() }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(installModule == nil)
    }
}

private struct ImportStudyDataRow: View {
    @FocusedValue(\.importStudyDataAction) private var importStudyData

    var body: some View {
        Button("Import Personal Study Data…") { importStudyData?() }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(importStudyData == nil)
    }
}

private struct NewTabRow: View {
    @FocusedValue(\.newTabAction) private var newTab

    var body: some View {
        Button("New Tab") { newTab?() }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(newTab == nil)
    }
}

private struct NewWritingRow: View {
    @FocusedValue(\.newWritingAction) private var newWriting
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Writing") {
            if let newWriting {
                newWriting()
            } else {
                openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
            }
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }
}

/// Writing saves itself — 1.5 seconds after a change, 900ms for a workspace
/// file, and everything on the way out — so this is not how a writing is
/// kept; the editor's status bar is what says so. It is here because ⌘S is a
/// reflex, and a shortcut that beeps reads as work not saved.
///
/// Among File's own rows rather than in `CommandGroup(replacing: .saveItem)`:
/// that placement rendered nothing at all in a running copy, since the app is
/// not document-based and has no save item to replace.
///
/// Enabled whenever a writing editor is in front, whether or not anything is
/// waiting to be written, so that the shortcut is always claimed and never
/// beeps; greyed out elsewhere in Lamp, where there is nothing for ⌘S to mean.
private struct SaveRow: View {
    @FocusedValue(\.writingSave) private var writingSave

    var body: some View {
        Button("Save") { writingSave?.save() }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(writingSave == nil)
    }
}

/// Only while a writing editor shows more than one tab, and then ahead of the
/// system's Close in this menu, so it takes ⌘W. Gone otherwise rather than
/// disabled, which would leave ⌘W claimed by an item that does nothing.
private struct CloseTabRow: View {
    @FocusedValue(\.writingCloseTab) private var writingCloseTab

    var body: some View {
        if let writingCloseTab {
            Button("Close Tab") { writingCloseTab.close() }
                .keyboardShortcut("w", modifiers: .command)
        }
    }
}

/// Only a writing window has a find bar, so elsewhere its rows stay off.
private struct FindMenu: View {
    @FocusedValue(\.writingFind) private var writingFind

    var body: some View {
        Menu("Find") {
            Button("Find…") { writingFind?.show(replacing: false) }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find and Replace…") { writingFind?.show(replacing: true) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
            Button("Find Next") { writingFind?.findNext() }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { writingFind?.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        .disabled(writingFind == nil)
    }
}

private struct LinkStudyScrollingRow: View {
    @FocusedObject private var scrollLink: ReaderScrollLink?

    var body: some View {
        Toggle("Link Study Tool Scrolling", isOn: Binding(
            get: { scrollLink?.isLinked ?? false },
            set: { newValue in scrollLink?.isLinked = newValue }
        ))
        .keyboardShortcut("l", modifiers: [.command, .shift])
        .disabled(scrollLink == nil)
    }
}
