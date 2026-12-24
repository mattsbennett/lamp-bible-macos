#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import Combine
import LampCore
import SwiftUI

/// What a menu row does in the window with the focus, kept by the view that
/// offers it (`OffersMenuAction`). An object rather than a closure: a closure
/// is new each time that view is drawn, and draws the row again with it.
@MainActor
final class MenuAction {
    fileprivate let chosen = PassthroughSubject<Void, Never>()

    func callAsFunction() { chosen.send() }
}

/// Offers the menus something to do here, for as long as `isOffered`.
struct OffersMenuAction: ViewModifier {
    let key: WritableKeyPath<FocusedValues, MenuAction?>
    /// Offered whatever in the window has the focus, not only this view.
    var ofScene = false
    var isOffered = true
    let perform: () -> Void
    @State private var action = MenuAction()

    func body(content: Content) -> some View {
        let offered = isOffered ? action : nil
        Group {
            if ofScene { content.focusedSceneValue(key, offered) } else { content.focusedValue(key, offered) }
        }
        .onReceive(action.chosen) { perform() }
    }
}

private struct WritingFindKey: FocusedValueKey {
    typealias Value = WritingFindController
}

/// ⌘S in the writing editor, always safe to press.
///
/// The writing saves itself — 1.5 seconds after a change, 900ms for a
/// workspace file, and everything on the way out — so this is not how a
/// writing is kept. It is here because ⌘S is a reflex, and a shortcut that
/// beeps reads as a writing that was not saved. The editor's status bar is
/// what actually answers the question.
///
/// Where something is waiting to be written it is written now; where nothing
/// is — which is most of the time — pressing it does nothing, and doing
/// nothing is the point. An item disabled for having nothing to save leaves
/// ⌘S unclaimed, and AppKit answers an unclaimed shortcut with the system
/// error sound.
struct WritingSaveKey: FocusedValueKey {
    typealias Value = MenuAction
}

struct NewTabActionKey: FocusedValueKey {
    typealias Value = MenuAction
}

/// ⇧⌘N in a library window: a new writing, edited in place in its Writing
/// section. Where no library window is in front, the writing gets a window
/// of its own.
struct NewWritingActionKey: FocusedValueKey {
    typealias Value = MenuAction
}

extension Notification.Name {
    /// A command for the library window it names (`object`), sent by
    /// `CommandPaletteWindows.send`.
    static let lampLibraryCommand = Notification.Name("lampLibraryCommand")

    /// A step (`Host.Step`) for the window it names (`object`), sent by
    /// `CommandPaletteWindows.Registry.step`.
    static let lampStep = Notification.Name("lampStep")

    /// Asks the window it names (`object`) to close the tab in front, where
    /// it has several (`Host.CloseTab`). Sent by `Registry.closeTab`.
    static let lampCloseTab = Notification.Name("lampCloseTab")

    /// Asks the library window it names (`object`) to close its palette or
    /// passage field, where one is open. Sent by `Registry.closeTab` first.
    static let lampCloseField = Notification.Name("lampCloseField")

    /// Asks the library window it names (`object`), about to close, to save
    /// its notes, and to stay until they are saved. Sent as it is asked to close
    /// (`CommandPaletteWindows.LibraryWindowClosing`).
    static let lampKeepWindow = Notification.Name("lampKeepWindow")

    /// Has the library window it names (`object`) show an unsaved note in one
    /// of its tabs. Sent by `Registry.show`.
    static let lampShowNote = Notification.Name("lampShowNote")
}

extension FocusedValues {
    /// A new tab in whichever pane is being used — the reader's asks for a
    /// passage, Search opens an empty search — and nil in a section that has
    /// no tabs, which greys the item rather than acting on a pane out of
    /// sight.
    var newTabAction: MenuAction? {
        get { self[NewTabActionKey.self] }
        set { self[NewTabActionKey.self] = newValue }
    }

    var newWritingAction: MenuAction? {
        get { self[NewWritingActionKey.self] }
        set { self[NewWritingActionKey.self] = newValue }
    }

    var writingFind: WritingFindController? {
        get { self[WritingFindKey.self] }
        set { self[WritingFindKey.self] = newValue }
    }

    var writingSave: MenuAction? {
        get { self[WritingSaveKey.self] }
        set { self[WritingSaveKey.self] = newValue }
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

            NewTabRow()
            DuplicateTabRow()

            Button("New Book Reader Window") {
                openWindow(id: "book-reader", value: BookReaderRequest())
            }

            Button("New Writing Window") {
                openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
            }

            Divider()
            NewWritingRow()

            Button("New Deck") {
                openWindow(
                    id: "slide-studio",
                    value: SlideStudioRequest(newDeckID: UUID().uuidString)
                )
            }
            .keyboardShortcut("n", modifiers: [.command, .option, .shift])

            LibraryFileRows()

            Button("Import or Create Content…") {
                openWindow(id: "add-to-library")
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Button("Recovery Copies…") {
                CommandPaletteWindows.send(.recovery) { openWindow(id: "reader") }
            }
            .help("Recover unsaved text or copies of writings no longer in the library")

            Divider()

            SaveRow()
        }

        CommandGroup(after: .textEditing) {
            FindMenu()
        }

        CommandGroup(after: .sidebar) {
            StudyColumnRows()

            Divider()

            ReaderLayoutRows()

            Divider()

            TextRows()

            // Before Enter Full Screen, which the system adds without one.
            Divider()
        }

        CommandMenu("Go") {
            GoHistoryPair()
            ReadingHistoryMenu()

            Divider()

            Button("Go to Passage or Search…") {
                CommandPaletteWindows.send(.route(.passageField)) { openWindow(id: "reader") }
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("Go to Anything…") {
                CommandPaletteWindows.send(.palette) { openWindow(id: "reader") }
            }
            .keyboardShortcut("k", modifiers: .command)

            Divider()

            GoSteps()

            Divider()

            GoPlaces()
        }

        CommandMenu("Passage") {
            TranslationMenu()
            CompanionRows()

            Divider()

            ReadAloudRows()
        }

        CommandMenu("Study") {
            StudyTools()

            Divider()

            StudyPin()

            Divider()

            StudyNoteRow()
            LinkStudyScrollingRow()
        }

        // In place of the system's Lamp Bible Help: Lamp has no help book.
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") {
                openWindow(id: "keyboard-shortcuts")
            }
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

        CommandGroup(after: .windowSize) {
            WindowTabs()
            LibraryWindowRow()
        }

        SidebarCommands()
    }
}

/// The rows that close, in place of the system's Close, which would take ⌘W
/// from Close Tab. Not among the bar's other commands: each window group brings
/// the system's Close with it, and the last group's is the one there is. So
/// these belong to that group.
struct CloseCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            CloseRows()
        }
    }
}

/// Counts a redraw of the bar, or of a view in it, for tests and measuring.
@MainActor
func menuDrawn(_ name: String, reading windows: CommandPaletteWindows.Registry? = nil) {
    #if DEBUG || LAMP_MEASURE
    (windows ?? CommandPaletteWindows.registry).menuRedraws[name, default: 0] += 1
    #endif
}

// MARK: - View

/// The study tools and the chat beside the Reader in front, shown or hidden.
struct StudyColumnRows: View {
    var windows = CommandPaletteWindows.registry
    @AppStorage(AIFeatures.key) private var aiEnabled = AIFeatures.defaultValue

    // Apart from the rows, as a stored setting has to be (`GoPlaces`).
    var body: some View { Rows(windows: windows, aiEnabled: aiEnabled) }

    private struct Rows: View {
        let windows: CommandPaletteWindows.Registry
        let aiEnabled: Bool

        var body: some View {
            let _ = menuDrawn("View’s study column", reading: windows)
            let context = {
                var context = windows.studyContext
                context.aiEnabled = aiEnabled
                return context
            }()
            ForEach(LampMenuBar.studyColumn(context)) { row in
                CommandRow(row: row) {
                    windows.sendToReader(.route(.study(row.id == "view.readerChat" ? .toggleChat : .toggleTools)))
                }
            }
        }
    }
}

/// How the Reader sets its text, in every window of it: off elsewhere, where
/// the checks still say how it is.
struct ReaderLayoutRows: View {
    let windows: CommandPaletteWindows.Registry
    let store: UserDefaults
    private var layout: ReaderLayoutChoice
    @AppStorage private var showsMarkers: Bool

    init(windows: CommandPaletteWindows.Registry? = nil, store: UserDefaults = .standard) {
        self.windows = windows ?? CommandPaletteWindows.registry
        self.store = store
        layout = ReaderLayoutChoice(store: store)
        _showsMarkers = AppStorage(
            wrappedValue: ReaderCrossReferenceMarkers.defaultValue, ReaderCrossReferenceMarkers.key, store: store)
    }

    var body: some View { Rows(windows: windows, store: store, layout: layout.mode, showsMarkers: showsMarkers) }

    /// Given no closure: one is never the same as the last, and the rows
    /// would be drawn again for every setting the app writes.
    private struct Rows: View {
        let windows: CommandPaletteWindows.Registry
        let store: UserDefaults
        let layout: ReaderLayoutMode
        let showsMarkers: Bool

        var body: some View {
            let _ = menuDrawn("Layout and markers", reading: windows)
            let context = {
                var context = windows.placeContext
                context.layout = .init(rawValue: layout.rawValue) ?? context.layout
                context.showsCrossReferenceMarkers = showsMarkers
                return context
            }()
            let menu = LampMenuBar.layout(in: context)
            Menu(menu.title) {
                ForEach(Array(zip(menu.items, ReaderLayoutMode.allCases)), id: \.0.id) { row, mode in
                    CommandToggle(row: row) {
                        if windows.reader != nil { ReaderLayoutChoice(store: store).choose(mode) }
                    }
                }
            }
            CommandToggle(row: LampMenuBar.crossReferenceMarkers(in: context)) {
                if windows.reader != nil { store.set(!showsMarkers, forKey: ReaderCrossReferenceMarkers.key) }
            }
        }
    }
}

/// Sets the text of the place in front, wherever that keeps it: the Reader's,
/// a book's, or a writing's as it is read.
struct TextRows: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("View’s text", reading: windows)
        ForEach(LampMenuBar.textRows(windows.text)) { row in
            if row.items.isEmpty {
                CommandRow(row: row) { change(row) }
            } else {
                Menu(row.title) {
                    ForEach(row.items) { row in
                        if row.kind == .choice {
                            CommandToggle(row: row) { change(row) }
                        } else {
                            CommandRow(row: row) { change(row) }
                        }
                    }
                }
            }
        }
    }

    private func change(_ row: LampMenuItem) {
        if let change = LampMenuBar.textChanges[row.id] { windows.step(.text(change)) }
    }
}

// MARK: - Go

/// Previous and next in the window in front: the Reader's chapters or a
/// plan's readings, a book's sections, its writings, or the entries of the
/// headword Dictionaries shows. Then the Reader's Bible books, and the way
/// out of a plan. One view for them all, which read one value.
struct GoSteps: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Go’s steps", reading: windows)
        let steps = windows.steps
        let kind = steps?.kind ?? .none
        ForEach(LampMenuBar.stepPair(kind, steps?.ends ?? .init())) { row in
            CommandRow(row: row) { windows.step(.pair(forward: row.id == "go.nextStep")) }
        }
        Divider()
        ForEach(LampMenuBar.bibleBookPair(steps?.bibleBooks ?? .init())) { row in
            CommandRow(row: row) { windows.step(.bibleBook(forward: row.id == "go.nextBibleBook")) }
        }
        CommandRow(row: LampMenuBar.exitPlanMode(kind)) { windows.step(.exitPlan) }
    }
}

/// Back and Forward through the Reader's passages, in the library window in
/// front or, from another kind of window, the frontmost behind it, which
/// comes forward on the Reader.
struct GoHistoryPair: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Go’s Back and Forward", reading: windows)
        ForEach(LampMenuBar.historyPair(windows.library?.history ?? .init())) { row in
            CommandRow(row: row) { windows.sendIfOpen(.route(.history(forward: row.id == "go.forward"))) }
        }
    }
}

/// The passages that window's Reader has left, the last first.
struct ReadingHistoryMenu: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Reading History", reading: windows)
        let visits = windows.library?.visits ?? []
        // By its place in the list: a passage can be there twice.
        let menu = LampMenuBar.readingHistory(visits.enumerated().map { .init(id: "\($0)", title: $1.title) })
        Menu(menu.title) {
            ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, row in
                if row.kind == .separator {
                    Divider()
                } else {
                    CommandRow(row: row) {
                        if visits.indices.contains(index) {
                            windows.sendIfOpen(.route(.location(visits[index].location, placement: .here)))
                        } else {
                            windows.clearHistory()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Passage

/// The translations the Reader in front can read in: the one it has, then
/// those its window read last.
struct TranslationMenu: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Translation", reading: windows)
        let context = {
            var context = windows.placeContext
            context.translations = windows.library?.translations ?? []
            return context
        }()
        let menu = LampMenuBar.translation(in: context)
        let ids = Dictionary(uniqueKeysWithValues: context.translations.flatMap(\.rows).map { ("passage.translation.\($0.id)", $0.id) })
        Menu(menu.title) {
            ForEach(menu.items) { row in
                if row.kind == .separator {
                    Divider()
                } else if row.kind == .heading {
                    MenuHeading(title: row.title)
                } else if let id = ids[row.id] {
                    CommandToggle(row: row) { windows.sendToReader(.route(.reader(.translation(id)))) }
                } else {
                    CommandRow(row: row) { windows.sendToReader(.showPalette(.translations)) }
                }
            }
        }
    }
}

/// Reads another translation beside the Reader's, and swaps the two.
struct CompanionRows: View {
    var windows = CommandPaletteWindows.registry

    private var context: LampMenuContext {
        var context = windows.placeContext
        context.canAddCompanion = windows.front?.companions.canAdd == true
        context.canSwapCompanion = windows.front?.companions.canSwap == true
        return context
    }

    var body: some View {
        let _ = menuDrawn("Companions", reading: windows)
        ForEach(LampMenuBar.companionRows(context)) { row in
            CommandRow(row: row) {
                windows.sendToReader(.route(.reader(row.id == "passage.addCompanion" ? .addCompanion : .swapTranslations)))
            }
        }
    }
}

/// Starts the Reader in front reading aloud, and stops any that is, from
/// whatever window. The toolbar pauses it.
struct ReadAloudRows: View {
    var windows = CommandPaletteWindows.registry

    private var context: LampMenuContext {
        var context = windows.placeContext
        if windows.front?.inPlan == true { context.step = .planReading }
        context.selectedVerse = windows.front?.selectedVerse ?? .none
        context.canReadAloud = windows.front?.canReadAloud == true
        context.isReadingAloud = windows.readingAloud.isOn
        return context
    }

    var body: some View {
        let _ = menuDrawn("Read Aloud", reading: windows)
        let context = context
        ForEach(LampMenuBar.readAloudRows(context)) { row in
            CommandRow(row: row) {
                // Where the reading ended after the row was drawn, Stop doesn't start another.
                if row.id == "passage.readAloud", context.isReadingAloud || windows.readingAloud.isOn {
                    windows.readingAloud.stop()
                } else {
                    windows.sendToReader(.route(.reader(
                        row.id == "passage.readFromBeginning" ? .readFromBeginning : .readFromVerse)))
                }
            }
        }
    }
}

// MARK: - Study

/// The study tools and the pinned item, each going to the Reader with the
/// pane open on it, from any place or window. A tool opens a library window
/// where there is none; the pin belongs to the one there is.
struct StudyTools: View {
    var windows = CommandPaletteWindows.registry
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("Study’s tools", reading: windows)
        ForEach(LampMenuBar.studyTools(windows.studyContext)) { row in
            CommandToggle(row: row) {
                if let tool = LampStudyPane.Tool.allCases.first(where: { LampMenuBar.toolRow($0) == row.id }) {
                    windows.send(.route(.study(.tool(tool)))) { openWindow(id: "reader") }
                } else {
                    windows.sendIfOpen(.route(.study(.pinned)))
                }
            }
        }
    }
}

/// Pins what is in front, and goes back to, opens or lets go of the pin
/// there is.
struct StudyPin: View {
    var windows = CommandPaletteWindows.registry
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("Study’s pin", reading: windows)
        ForEach(LampMenuBar.pinRows(context)) { row in
            if row.kind == .list {
                Menu(row.title) {
                    ForEach(Array(row.items.enumerated()), id: \.element.id) { index, pin in
                        CommandRow(row: pin) { pinAgain(index) }
                    }
                }
            } else {
                CommandRow(row: row) { choose(row.id) }
            }
        }
    }

    private var context: LampMenuContext {
        var context = windows.studyContext
        context.pinnable = windows.uncovered?.pinnable
        context.itemInFront = windows.uncovered?.itemInFront
        context.recentPins = windows.recentPinRows
        return context
    }

    private func pinAgain(_ index: Int) {
        guard let pins = windows.library?.recentPins, pins.indices.contains(index) else { return }
        windows.sendIfOpen(.route(.study(.pin(pins[index].item))))
    }

    private func choose(_ id: String) {
        switch id {
        case "study.pin":
            if let item = windows.uncovered?.pinnable {
                windows.send(.route(.study(.pin(item)))) { openWindow(id: "reader") }
            }
        case "study.pinBack": windows.sendIfOpen(.route(.study(.previousPin)))
        case "study.choosePin": windows.send(.route(.section(.dictionaries))) { openWindow(id: "reader") }
        case "study.openPin": windows.sendIfOpen(.route(.study(.openPin)))
        case "study.unpin": windows.unpin()
        default: break
        }
    }
}

/// The note on the verse chosen in the Reader in front.
struct StudyNoteRow: View {
    var windows = CommandPaletteWindows.registry

    private var context: LampMenuContext {
        var context = windows.placeContext
        context.selectedVerse = windows.front?.selectedVerse ?? .none
        return context
    }

    var body: some View {
        let _ = menuDrawn("Add or Edit Note", reading: windows)
        CommandRow(row: LampMenuBar.note(in: context)) { windows.sendToReader(.route(.study(.note))) }
    }
}

/// Whether the Reader in front and its study pane scroll together. From
/// elsewhere it is off, and says how the library's window has it.
struct LinkStudyScrollingRow: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        if let link = windows.library?.scrollLink {
            Linked(windows: windows, link: link)
        } else {
            LinkRow(windows: windows, isLinked: ReaderScrollLink.isLinked())
        }
    }

    private struct Linked: View {
        let windows: CommandPaletteWindows.Registry
        @ObservedObject var link: ReaderScrollLink

        var body: some View { LinkRow(windows: windows, isLinked: link.isLinked) }
    }

    /// Given no closure, as the link changes for more than this row shows:
    /// it is suspended whenever a note is being written.
    private struct LinkRow: View {
        let windows: CommandPaletteWindows.Registry
        let isLinked: Bool

        var body: some View {
            let _ = menuDrawn("Link Study Tool Scrolling", reading: windows)
            let context = {
                var context = windows.placeContext
                context.linksStudyScrolling = isLinked
                return context
            }()
            CommandToggle(row: LampMenuBar.linkScrolling(in: context)) {
                windows.reader?.scrollLink?.isLinked = !isLinked
            }
        }
    }
}

// MARK: - Window

/// The previous and next tab of the window in front: the Reader's, Search's,
/// or a writing's documents.
struct WindowTabs: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Window’s tabs", reading: windows)
        ForEach(LampMenuBar.tabPair(areSeveral: windows.tabs?.areSeveral ?? false)) { row in
            CommandRow(row: row) { windows.step(.tab(forward: row.id == "window.nextTab")) }
        }
    }
}

/// A command as the model has it: its title, its key, and whether it is on.
private struct CommandRow: View {
    let row: LampMenuItem
    let perform: () -> Void

    var body: some View {
        Button(row.title, action: perform)
            .keyboardShortcut(row.shortcut.map(KeyboardShortcut.init))
            .disabled(!row.isEnabled)
    }
}

/// A command with a check while its row is on.
private struct CommandToggle: View {
    let row: LampMenuItem
    let perform: () -> Void

    var body: some View {
        // Set on or off, it does the same: what it shows can be in another window.
        Toggle(row.title, isOn: Binding(get: { row.state == .on }, set: { _ in perform() }))
            .keyboardShortcut(row.shortcut.map(KeyboardShortcut.init))
            .disabled(!row.isEnabled)
    }
}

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
        let _ = menuDrawn("Go’s places", reading: windows)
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

extension KeyboardShortcut {
    /// A row's chord as the model has it.
    init(_ shortcut: LampMenuShortcut) {
        var modifiers: EventModifiers = []
        if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }
        if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
        if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
        self.init(KeyEquivalent(shortcut.key), modifiers: modifiers)
    }
}

/// A title over some of a menu's rows. A `Section` with the title draws a
/// separator above it and another below its rows, and so two between one
/// section and the next.
struct MenuHeading: View {
    let title: String

    var body: some View { Text(title).font(.caption.bold()) }
}

struct DuplicateTabRow: View {
    var windows = CommandPaletteWindows.registry

    private var context: LampMenuContext {
        var context = windows.placeContext
        if windows.front?.inPlan == true { context.step = .planReading }
        return context
    }

    var body: some View {
        let _ = menuDrawn("Duplicate Tab", reading: windows)
        CommandRow(row: LampMenuBar.duplicateTab(in: context)) {
            windows.sendToReader(.route(.duplicateTab))
        }
    }
}

struct LibraryFileRows: View {
    var windows = CommandPaletteWindows.registry
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("File’s library commands", reading: windows)
        row(LampMenuBar.newReadingPlan, .route(.newReadingPlan))
        Divider()
        row(LampMenuBar.openWritingRow, .showPalette(.writings))
        Divider()
        row(LampMenuBar.installModule, .route(.installModule))
        row(LampMenuBar.importStudyData, .route(.importStudyData))
    }

    private func row(_ item: LampMenuItem, _ command: PendingLibraryCommands.Command) -> some View {
        CommandRow(row: item) { windows.send(command) { openWindow(id: "reader") } }
    }
}

// MARK: - Rows that follow the focus

struct NewTabRow: View {
    @FocusedValue(\.newTabAction) private var newTab

    var body: some View {
        let _ = menuDrawn("New Tab")
        Button("New Tab") { newTab?() }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(newTab == nil)
    }
}

struct NewWritingRow: View {
    var windows = CommandPaletteWindows.registry
    var beep: () -> Void = { NSSound.beep() }
    @FocusedValue(\.newWritingAction) private var newWriting
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("New Writing")
        Button("New Writing") {
            if windows.isBehindLibrarySheet {
                beep()
            } else if let newWriting {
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
/// Enabled whenever a writing editor is in front, whether or not anything is
/// waiting to be written, so that the shortcut is always claimed and never
/// beeps; greyed out elsewhere in Lamp, where there is nothing for ⌘S to mean.
struct SaveRow: View {
    @FocusedValue(\.writingSave) private var writingSave

    var body: some View {
        let _ = menuDrawn("Save")
        Button("Save") { writingSave?() }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(writingSave == nil)
    }
}

/// Brings the library window forward, or opens one.
struct LibraryWindowRow: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        CommandRow(row: LampMenuBar.library) {
            CommandPaletteWindows.registry.showLibrary { openWindow(id: "reader") }
        }
    }
}

/// ⌘W closes the tab in front where there are several, as in Safari, and the
/// window where there is one. The rows can be a moment behind the tabs, so
/// which it is, is asked as either is chosen.
struct CloseRows: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Close", reading: windows)
        ForEach(LampMenuBar.closing(areSeveral: windows.tabs?.areSeveral == true)) { row in
            switch row.id {
            case "file.closeWindow":
                CommandRow(row: row) { windows.closeWindow() }
            case "file.close":
                CommandRow(row: row) { windows.closeTab() }
                    .modifierKeyAlternate(.shift) {
                        ForEach(LampMenuBar.closing(areSeveral: true).filter { $0.id == "file.closeWindow" }) { row in
                            CommandRow(row: row) { windows.closeWindow() }
                        }
                    }
                    .modifierKeyAlternate(.option) { closeAll }
            default:
                CommandRow(row: row) { windows.closeTab() }
                    .modifierKeyAlternate(.option) { closeAll }
            }
        }
    }

    static let closeAllAction = Selector(("closeAll:"))

    /// As the system's, which comes and goes with its Close.
    private var closeAll: some View {
        Button("Close All") { NSApp.sendAction(Self.closeAllAction, to: nil, from: nil) }
            .keyboardShortcut("w", modifiers: [.command, .option])
    }
}

/// Only a writing window has a find bar, so elsewhere its rows stay off.
struct FindMenu: View {
    @FocusedValue(\.writingFind) private var writingFind

    var body: some View {
        let _ = menuDrawn("Find")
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
