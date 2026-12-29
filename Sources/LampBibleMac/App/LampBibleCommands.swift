#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import Combine
import LampCore
import LampModuleKit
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

    /// Asks the views in the window it names, its `object`, which of them can
    /// save now (`Host.CanSave`). Sent by `Registry.step`.
    static let lampCanSave = Notification.Name("lampCanSave")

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

            Divider()

            SaveRow()

            Button("Recovery Copies…") {
                CommandPaletteWindows.send(.recovery) { openWindow(id: "reader") }
            }
            .help("Recover unsaved text or copies of writings no longer in the library")
        }

        CommandGroup(after: .textEditing) {
            FindMenu()
        }

        // Here the system puts Format between Edit and View. A menu of its
        // own would come after View.
        CommandGroup(replacing: .textFormatting) {
            FormatRows()
        }

        CommandGroup(after: .sidebar) {
            StudyColumnRows()
            WritingPanesInView()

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

            TodaysReadingsMenu()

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

        CommandMenu("Writing") {
            WritingMenuRows()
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
            Divider()
            Menu("Report a Problem") {
                Button("By Email…") { ProblemReport().email.map { _ = NSWorkspace.shared.open($0) } }
                Button("On GitHub…") { ProblemReport().issue.map { _ = NSWorkspace.shared.open($0) } }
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

// MARK: - Format

/// The editor of a writing or a note that Format's rows act on.
@MainActor
protocol FormattedEditor: AnyObject {
    var formatTarget: LampMenuContext.FormatTarget { get }
    var window: NSWindow? { get }
    /// Does what the row of that id says.
    func format(_ row: String)
}

/// The editor that has the caret, in whatever window, as each says when it
/// gets it and when it loses it.
@MainActor @Observable
final class EditorWithCaret {
    static let shared = EditorWithCaret()

    private(set) var target = LampMenuContext.FormatTarget.none
    /// Watched too: the next window's editor can take the same rows as the last.
    private(set) weak var editor: (any FormattedEditor)?
    /// The page last given the caret, until it says it has lost it. It may
    /// have nothing to format meanwhile.
    @ObservationIgnored weak var page: TipTapEditorCoordinator?

    func moved(to editor: any FormattedEditor) {
        if self.editor !== editor { self.editor = editor }
        if target != editor.formatTarget { target = editor.formatTarget }
    }

    /// Nothing where the caret is in another by now: a page says that it has
    /// lost the caret some time after the next editor has it.
    func left(_ editor: any FormattedEditor) {
        guard self.editor == nil || self.editor === editor else { return }
        if self.editor != nil { self.editor = nil }
        if target != .none { target = .none }
    }
}

/// The editor with the caret takes these keys itself, before the menus are
/// asked, so choosing a row is all that comes here.
struct FormatRows: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Format", reading: windows)
        let target = windows.formatTarget
        ForEach(LampMenuBar.marks(for: target), content: row)
        Divider()
        ForEach(LampMenuBar.blocks(for: target), content: row)
    }

    private func row(_ row: LampMenuItem) -> some View {
        CommandRow(row: row) { windows.format(row.id) }
    }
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
            ForEach(LampMenuBar.studyColumn(windows.studyContext(aiEnabled: aiEnabled))) { row in
                CommandRow(row: row) {
                    // Hidden already, it isn't shown again by the row that hides it.
                    guard LampMenuBar.studyColumn(windows.studyContext(aiEnabled: aiEnabled)).offers(row) else { return }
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

// MARK: - What the library has

/// The writings changed last and today's readings, for the menus. Kept apart
/// from the library's model, which publishes far more than these, so that a
/// menu is drawn again only when what it lists has changed.
@MainActor @Observable
final class MenuShelf {
    /// The writer's own, the last changed first. Not watched: each save
    /// gives one a new time, which no menu shows.
    @ObservationIgnored private(set) var writings: [LampMenuBar.RecentWriting] = []
    @ObservationIgnored private(set) var clearedAt: Date?
    /// Those changed last, but for any from before Open Recent was cleared.
    private(set) var openRecent: [LampMenuContext.Row] = []
    /// The writing last changed, though Open Recent has been cleared of it.
    private(set) var lastWriting: LampMenuContext.Row?
    /// Each chosen plan that has readings today, on its first.
    private(set) var readings: [PlanReadingMode] = []
    /// The day `readings` are of.
    private(set) var today: Date
    private(set) var isLoadingReadings = false

    @ObservationIgnored private var places: [String: (module: String, id: String)] = [:]
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var watches: Set<AnyCancellable> = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    static let clearedKey = "menu.openRecent.clearedAt"

    init(store: UserDefaults = .standard, now: @escaping @MainActor () -> Date = { Date() }) {
        self.store = store
        self.now = now
        today = now()
        clearedAt = store.object(forKey: Self.clearedKey) as? Date
    }

    func follow(_ model: LibraryModel, notifications: NotificationCenter = .default) {
        watches = []
        model.writings.changes.sink { [weak self] list in
            MainActor.assumeIsolated { self?.take(list) }
        }.store(in: &watches)
        // Each says what it will be, before the model has it. A plan replaced
        // by one with other readings can look the same but for its module.
        let modules = model.$modules.map { $0.filter { $0.kind == .plan } }.removeDuplicates()
        model.$plans.combineLatest(model.$selectedPlanIDs, modules).sink { [weak self, weak model] plans, chosen, _ in
            MainActor.assumeIsolated {
                guard let model else { return }
                self?.load(plans.filter { chosen.contains($0.id) }, from: model.library)
            }
        }.store(in: &watches)
        notifications.publisher(for: .NSCalendarDayChanged)
            .merge(with: notifications.publisher(for: .NSSystemClockDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak model] _ in
                MainActor.assumeIsolated {
                    guard let model else { return }
                    self?.load(model.plans.filter { model.selectedPlanIDs.contains($0.id) }, from: model.library)
                }
            }.store(in: &watches)
    }

    /// In the palette's order for the writings changed last.
    func take(_ list: [LampDevotional]) {
        let own = list.filter(\.isEditable).sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
        places = Dictionary(own.map {
            (LampMenuBar.writingKey(module: $0.moduleID, id: $0.id), ($0.moduleID, $0.id))
        }, uniquingKeysWith: { first, _ in first })
        let recent = own.map {
            LampMenuBar.RecentWriting(
                id: LampMenuBar.writingKey(module: $0.moduleID, id: $0.id),
                title: $0.title.isEmpty ? "Untitled" : $0.title, changed: $0.lastModified ?? .distantPast
            )
        }
        writings = recent
        listWritings()
    }

    private func listWritings() {
        let recent = LampMenuBar.openRecent(writings, clearedAt: clearedAt)
        if openRecent != recent { openRecent = recent }
        let last = writings.first.map { LampMenuContext.Row(id: $0.id, title: $0.title) }
        if lastWriting != last { lastWriting = last }
    }

    /// The day's, for each plan. The menu bar's extra lists them too.
    private func load(_ plans: [LampReadingPlan], from library: LampLibrary) {
        loading?.cancel()
        let date = now(), day = LampPlanCalendar.dayNumber(for: date), year = LampPlanCalendar.year(for: date)
        if !isLoadingReadings { isLoadingReadings = true }
        loading = Task { [weak self] in
            var loaded: [PlanReadingMode] = []
            for plan in plans {
                guard let found = try? await library.readingPlanDay(moduleID: plan.id, day: day),
                      let first = found.readings.first else { continue }
                loaded.append(PlanReadingMode(
                    planID: plan.id, planName: plan.name, day: day, year: year, readings: found.readings, activeReadingID: first.id
                ))
            }
            guard !Task.isCancelled, let self else { return }
            if readings != loaded { readings = loaded }
            if !Calendar.current.isDate(today, inSameDayAs: date) { today = date }
            isLoadingReadings = false
        }
    }

    func place(of writing: String) -> (module: String, id: String)? { places[writing] }

    /// Empties Open Recent until something is written again. A writing from
    /// another Mac can bear a time this one hasn't come to, and goes too.
    func clearRecent() {
        let cleared = ([now()] + writings.prefix(1).map(\.changed)).max()
        clearedAt = cleared
        store.set(cleared, forKey: Self.clearedKey)
        listWritings()
    }

    /// Each plan's readings, with a check on the one that is on screen.
    func todaysReadings(reading: CommandPaletteWindows.Host.PlanReading?) -> [LampMenuContext.Group] {
        readings.map { plan in
            LampMenuContext.Group(title: plan.planName, rows: plan.readings.map { each in
                var mode = plan
                mode.activeReadingID = each.id
                return .init(id: "\(plan.planID).\(each.id)", title: each.displayDescription, isOn: reading == .init(mode))
            })
        }
    }

    /// The plan on the reading that a row of `todaysReadings` names, while
    /// the plan is still chosen.
    func reading(_ row: String) -> PlanReadingMode? {
        for plan in readings {
            for each in plan.readings where row == "go.todaysReadings.\(plan.planID).\(each.id)" {
                var mode = plan
                mode.activeReadingID = each.id
                return mode
            }
        }
        return nil
    }
}

extension CommandPaletteWindows.Registry {
    /// Opens a writing the menus list, by its key: in the window that is
    /// editing it, or in the library's Writing, as the palette does.
    func openWriting(_ key: String, openLibrary: () -> Void) {
        guard let place = shelf.place(of: key), !OpenWritingEditors.bringForward(place.id) else { return }
        send(.route(.writing(place.id, module: LampExactID(place.module))), openLibrary: openLibrary)
    }
}

/// The writings changed last, whatever window is in front.
struct OpenRecentMenu: View {
    var windows = CommandPaletteWindows.registry
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("Open Recent", reading: windows)
        let writings = windows.shelf.openRecent
        let menu = LampMenuBar.openRecent(writings)
        let ids = Dictionary(uniqueKeysWithValues: writings.map { ("file.openRecent.\($0.id)", $0.id) })
        Menu(menu.title) {
            ForEach(menu.items) { row in
                if row.kind == .separator {
                    Divider()
                } else {
                    CommandRow(row: row) {
                        if let id = ids[row.id] {
                            windows.openWriting(id) { openWindow(id: "reader") }
                        } else {
                            windows.shelf.clearRecent()
                        }
                    }
                }
            }
        }
    }
}

/// Today's readings in the chosen plans. Choosing one opens the Reader on it,
/// in its plan.
struct TodaysReadingsMenu: View {
    var windows = CommandPaletteWindows.registry
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = menuDrawn("Today’s Readings", reading: windows)
        // Checked only while the Reader in front has it.
        let menu = LampMenuBar.todaysReadings(windows.shelf.todaysReadings(reading: windows.reader?.planReading))
        if menu.items.isEmpty {
            // SwiftUI opens a disabled menu all the same.
            CommandRow(row: menu) {}
        } else {
            Menu(menu.title) {
                ForEach(menu.items) { row in
                    if row.kind == .heading {
                        MenuHeading(title: row.title)
                    } else {
                        CommandToggle(row: row) {
                            if let mode = windows.shelf.reading(row.id) {
                                windows.send(.route(.planReading(mode))) { openWindow(id: "reader") }
                            }
                        }
                    }
                }
            }
        }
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
                            // Cleared since, or another window's by now, it isn't there to go back to.
                            guard windows.library?.visits.contains(visits[index]) == true else { return }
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
                } else if LampMenuBar.readAloudRows(self.context).offers(row) {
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
                } else if LampMenuBar.studyTools(windows.studyContext).offers(row) {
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
        let pins = windows.library?.recentPins ?? []
        ForEach(LampMenuBar.pinRows(context)) { row in
            if row.kind == .list {
                Menu(row.title) {
                    ForEach(Array(row.items.enumerated()), id: \.element.id) { index, pin in
                        CommandRow(row: pin) { if pins.indices.contains(index) { pinAgain(pins[index]) } }
                    }
                }
            } else {
                CommandRow(row: row) { choose(row) }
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

    private func pinAgain(_ pin: CommandPaletteWindows.Host.RecentPin) {
        guard windows.library?.recentPins.contains(pin) == true else { return }
        windows.sendIfOpen(.route(.study(.pin(pin.item))))
    }

    /// Each is of the pin it names, or of what is in front.
    private func choose(_ row: LampMenuItem) {
        guard LampMenuBar.pinRows(context).offers(row) else { return }
        switch row.id {
        case "study.pin":
            if let item = windows.uncovered?.pinToTake {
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

// MARK: - Writing

/// The Writing menu. Each part is a view of its own, which reads only what
/// it shows, and all but Resume are done by the view that has the writing
/// (`WritingEditorChrome.OffersWriting`), as its own controls do them.
struct WritingMenuRows: View {
    var windows = CommandPaletteWindows.registry
    @AppStorage(AIFeatures.key) private var aiEnabled = AIFeatures.defaultValue

    var body: some View {
        WritingRows(windows: windows, part: .resume)
        Divider()
        WritingRows(windows: windows, part: .window)
        Divider()
        WritingRows(windows: windows, part: .output)
        Divider()
        WritingRows(windows: windows, part: .editor)
        WritingRows(windows: windows, part: .files)
        if aiEnabled {
            Divider()
            WritingRows(windows: windows, part: .review)
        }
    }
}

/// View's rows for the panes beside the writing in front.
struct WritingPanesInView: View {
    var windows = CommandPaletteWindows.registry
    @AppStorage(AIFeatures.key) private var aiEnabled = AIFeatures.defaultValue

    var body: some View { WritingRows(windows: windows, part: .panes, aiEnabled: aiEnabled) }
}

private struct WritingRows: View {
    enum Part: String {
        case resume = "Resume", window = "Done Editing and Show Editor Window", output = "Present, deck, Share and Export"
        case editor = "Write in and Revision History", files = "Files", review = "Review", panes = "View’s writing panes"
    }

    let windows: CommandPaletteWindows.Registry
    let part: Part
    var aiEnabled = true
    @Environment(\.openWindow) private var openWindow

    private var rows: [LampMenuItem] {
        // Not the place, which changes far more often than what these show.
        var context = LampMenuContext()
        context.window = windows.uncovered?.kind ?? .none
        context.aiEnabled = aiEnabled
        func reading(_ parts: WritingEditorChrome.MenuParts) -> LampMenuContext {
            context.writing = windows.uncovered?.writing(parts)
            return context
        }
        switch part {
        case .resume:
            context.lastWriting = windows.shelf.lastWriting
            return [LampMenuBar.resume(reading([]))]
        case .window:
            let context = reading([])
            return [LampMenuBar.doneEditing(context), LampMenuBar.showEditor(context)]
        case .output:
            let context = reading(.deck)
            return [LampMenuBar.present(context), LampMenuBar.deck(context), LampMenuBar.share(context), LampMenuBar.export(context)]
        case .editor:
            let context = reading([.surface, .history])
            return [LampMenuBar.writeIn(context), LampMenuBar.history(context)]
        case .files: return [LampMenuBar.files(reading(.files))]
        case .review: return [LampMenuBar.review(reading(.review))]
        case .panes: return LampMenuBar.writingPanes(reading(.panes))
        }
    }

    var body: some View {
        let _ = menuDrawn(part.rawValue, reading: windows)
        let last = part == .resume ? windows.shelf.lastWriting : nil
        ForEach(rows) { row in
            if row.items.isEmpty {
                CommandRow(row: row) { choose(row, resuming: last) }
            } else {
                Menu(row.title) {
                    ForEach(row.items) { row in
                        switch row.kind {
                        case .separator: Divider()
                        case .heading: MenuHeading(title: row.title)
                        case .choice: MarkedToggle(title: row.title, state: row.state) { choose(row) }.disabled(!row.isEnabled)
                        default: CommandRow(row: row) { choose(row) }
                        }
                    }
                }
            }
        }
    }

    /// Each is still what it says as it is chosen: another writing can be in
    /// front by then, or another file, or the pane it hides hidden already.
    private func choose(_ row: LampMenuItem, resuming last: LampMenuContext.Row? = nil) {
        if let last {
            // By its key: one changed since then isn't the one named.
            if last.id != windows.uncovered?.writing([])?.id { windows.openWriting(last.id) { openWindow(id: "reader") } }
        } else if rows.offers(row) {
            windows.step(.writing(row.id))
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

/// A menu's row with a check, a dash or neither. A dash is how SwiftUI shows
/// a toggle whose sources differ.
struct MarkedToggle: View {
    let title: String
    let state: LampMenuItem.State
    let perform: () -> Void

    var body: some View {
        // Chosen, it sets each source, and only the first does anything.
        Toggle(title, sources: [
            Binding(get: { state != .off }, set: { _ in perform() }), Binding(get: { state == .on }, set: { _ in }),
        ], isOn: \.self)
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
        OpenRecentMenu(windows: windows)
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

/// ⌘S, for whatever is being written in the window in front: a writing, a
/// note, a deck or a skill, each of which says when it can be saved
/// (`TakesSave`). Never for one behind a sheet or another window.
///
/// A writing saves itself, 1.5 seconds after a change, a workspace file 900 ms
/// after one, and everything on the way out, so this is not how one is kept,
/// and its editor's status bar is what says so. The row is on all the same
/// while a writing is being edited: ⌘S is a reflex, and a beep in answer to it
/// reads as work not saved.
struct SaveRow: View {
    var windows = CommandPaletteWindows.registry

    var body: some View {
        let _ = menuDrawn("Save", reading: windows)
        CommandRow(row: LampMenuBar.save(windows.uncovered?.canSave == true)) { windows.step(.save) }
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
