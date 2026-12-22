#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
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

/// Opens the reader's passage field, which takes a reference, a Strong's key
/// or words to search for. A menu item because the toolbar button cannot say
/// all that, and the menu is where someone looks for it.
struct GoToPassageActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

/// ⌘K: the palette that goes anywhere in Lamp, in the window in front.
struct CommandPaletteActionKey: FocusedValueKey {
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

    /// ⌘K when no scene has published `commandPaletteAction`: the library
    /// window it names (`object`) answers it.
    static let lampToggleCommandPalette = Notification.Name("lampToggleCommandPalette")
}

extension FocusedValues {
    var commandPaletteAction: (() -> Void)? {
        get { self[CommandPaletteActionKey.self] }
        set { self[CommandPaletteActionKey.self] = newValue }
    }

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

    var goToPassageAction: (() -> Void)? {
        get { self[GoToPassageActionKey.self] }
        set { self[GoToPassageActionKey.self] = newValue }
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

struct LampBibleCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.installModuleAction) private var installModule
    @FocusedValue(\.commandPaletteAction) private var commandPalette
    @FocusedValue(\.importStudyDataAction) private var importStudyData
    @FocusedValue(\.newTabAction) private var newTab
    @FocusedValue(\.goToPassageAction) private var goToPassage
    @FocusedValue(\.newWritingAction) private var newWriting
    @FocusedValue(\.writingFind) private var writingFind
    @FocusedValue(\.writingSave) private var writingSave
    @FocusedValue(\.writingCloseTab) private var writingCloseTab
    @FocusedObject private var scrollLink: ReaderScrollLink?

    let softwareUpdater: SoftwareUpdater

    var body: some Commands {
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

            Button("Install Module…") {
                installModule?()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(installModule == nil)

            Button("Import Personal Study Data…") {
                importStudyData?()
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(importStudyData == nil)

            Button("New Tab") {
                newTab?()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(newTab == nil)

            Button("New Book Reader Window") {
                openWindow(id: "book-reader", value: BookReaderRequest())
            }

            Button("New Writing Window") {
                openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
            }

            Button("New Writing") {
                if let newWriting {
                    newWriting()
                } else {
                    openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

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

            // Writing saves itself — 1.5 seconds after a change, 900ms for a
            // workspace file, and everything on the way out — so this is not
            // how a writing is kept; the editor's status bar is what says so.
            // It is here because ⌘S is a reflex, and a shortcut that beeps
            // reads as work not saved.
            //
            // In this group rather than `CommandGroup(replacing: .saveItem)`:
            // that placement rendered nothing at all in a running copy, since
            // the app is not document-based and has no save item to replace.
            //
            // Enabled whenever a writing editor is in front, whether or not
            // anything is waiting to be written, so that the shortcut is
            // always claimed and never beeps; greyed out elsewhere in Lamp,
            // where there is nothing for ⌘S to mean.
            Button("Save") { writingSave?.save() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(writingSave == nil)

            // Only while a writing editor shows more than one tab, and then
            // ahead of the system's Close in this menu, so it takes ⌘W. Gone
            // otherwise rather than disabled, which would leave ⌘W claimed
            // by an item that does nothing.
            if let writingCloseTab {
                Button("Close Tab") { writingCloseTab.close() }
                    .keyboardShortcut("w", modifiers: .command)
            }
        }

        // Only a writing window has a find bar, so elsewhere these stay off.
        CommandGroup(after: .textEditing) {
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

        CommandGroup(after: .sidebar) {
            // Never disabled: the focused value can be missing while the
            // window has nothing focused in it, which left ⌘K dead exactly
            // when it is wanted. Then a library window is named and asked,
            // and raised, since the palette lives in it: from Settings, ⌘K
            // brings the library forward with the palette open. With no
            // library window at all, it opens one, and the palette with it.
            Button("Go to Anything…") {
                if let commandPalette {
                    commandPalette()
                } else if let window = CommandPaletteWindows.target() {
                    window.makeKeyAndOrderFront(nil)
                    NotificationCenter.default.post(name: .lampToggleCommandPalette, object: window)
                } else {
                    CommandPaletteWindows.paletteRequestedForNextWindow = Date()
                    openWindow(id: "reader")
                }
            }
                .keyboardShortcut("k", modifiers: .command)
            Button("Go to Passage or Search…") { goToPassage?() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(goToPassage == nil)
            Divider()

            Toggle("Link Study Tool Scrolling", isOn: Binding(
                get: { scrollLink?.isLinked ?? false },
                set: { newValue in scrollLink?.isLinked = newValue }
            ))
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(scrollLink == nil)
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
