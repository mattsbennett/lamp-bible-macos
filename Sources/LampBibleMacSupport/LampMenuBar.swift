import Foundation
import LampCore
import LampModuleKit

/// A chord as a menu row prints it: a key and its modifiers.
public struct LampMenuShortcut: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// The character AppKit and SwiftUI both name the key by. A letter is lowercase.
    public let key: Character
    public let modifiers: Modifiers

    public init(_ key: Character, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    public static let leftArrow: Character = "\u{F702}"
    public static let rightArrow: Character = "\u{F703}"
    public static let tab: Character = "\t"
    /// What ⇧⇥ types. SwiftUI matches a Tab shortcut whatever the Shift key.
    public static let backTab: Character = "\u{19}"
    static let delete: Character = "\u{8}"
    static let deleteForward: Character = "\u{F728}"

    /// As a Mac menu prints it, modifiers in the order ⌃⌥⇧⌘.
    public var description: String {
        let marks: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let name = switch key {
        case Self.leftArrow: "←"
        case Self.rightArrow: "→"
        case Self.tab, Self.backTab: "⇥"
        case "\r": "↩"
        case Self.delete: "⌫"
        case Self.deleteForward: "⌦"
        case " ": "Space"
        case "-": "−"
        default: key.uppercased()
        }
        return marks.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
    }
}

/// A row of the menu bar, resolved for one moment's context.
public struct LampMenuItem: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable {
        case command
        /// On or off by itself.
        case toggle
        /// One of a set, of which the one that holds is marked.
        case choice
        case submenu
        /// A submenu whose rows are the reader's own: passages, writings, files.
        case list
        case heading
        case separator
    }

    public enum Origin: Sendable {
        case lamp
        /// Drawn by SwiftUI or AppKit, which decide when it is enabled. One
        /// with no shortcut may print a key that differs between keyboards.
        case system
        /// Lamp's row for a command whose key the focused editor takes first.
        case editor
    }

    public enum State: Sendable {
        case off, on, mixed
    }

    public let id: String
    public let title: String
    public var kind = Kind.command
    public var origin = Origin.lamp
    public var shortcut: LampMenuShortcut?
    /// Other chords for the same command, which the row doesn't print.
    public var alternates: [LampMenuShortcut] = []
    /// What the command has been called, or is called in another place.
    public var formerNames: [String] = []
    /// A submenu always opens. Where it is off, every row in it is.
    public var isEnabled = true
    public var state = State.off
    public var items: [LampMenuItem] = []

    /// The tooltip of a button that does the same: "Next Chapter (⌥⌘→)".
    public var tooltip: String { shortcut.map { "\(title) (\($0))" } ?? title }

    /// This row and every row under it.
    public var flattened: [LampMenuItem] { [self] + items.flatMap(\.flattened) }
}

extension [LampMenuItem] {
    /// Whether these rows, as they are now, have `row` by the name it had as
    /// it was drawn, and on. A list only holds others: it is never chosen.
    public func offers(_ row: LampMenuItem) -> Bool {
        flatMap(\.flattened).contains { $0.id == row.id && $0.title == row.title && $0.isEnabled && $0.items.isEmpty }
    }
}

public struct LampMenu: Identifiable, Equatable, Sendable {
    public let title: String
    public let items: [LampMenuItem]
    public var id: String { title }
}

/// What the model reads of the window in front, and of the library.
public struct LampMenuContext: Equatable, Sendable {
    public enum Window: Sendable {
        case library, writing, bookReader, skill, slideStudio, other, none
    }

    /// Whether a pair of commands can go each way.
    public struct Ends: Equatable, Sendable {
        public var previous: Bool
        public var next: Bool

        public init(previous: Bool = false, next: Bool = false) {
            self.previous = previous
            self.next = next
        }
    }

    /// What Go's step pair moves by in the place in front.
    public enum Step: String, CaseIterable, Sendable {
        case chapter = "Chapter"
        case planReading = "Plan Reading"
        case section = "Section"
        case writing = "Writing"
        case entry = "Entry"
        case none
    }

    /// A row of a list the context brings with it.
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public var isOn: Bool
        public var formerNames: [String] = []

        public init(id: String, title: String, isOn: Bool = false) {
            self.id = id
            self.title = title
            self.isOn = isOn
        }
    }

    public struct Group: Equatable, Sendable {
        public let title: String
        public let rows: [Row]

        public init(title: String, rows: [Row]) {
            self.title = title
            self.rows = rows
        }
    }

    public struct Tabs: Equatable, Sendable {
        public enum Kind: Sendable { case reader, search, document }
        public let kind: Kind
        public let count: Int

        public init(kind: Kind, count: Int) {
            self.kind = kind
            self.count = count
        }

        public var areSeveral: Bool { count > 1 }
    }

    public enum SelectedVerse: Sendable { case none, withoutNote, withNote }

    /// Raw values are the reader's saved layouts.
    public enum Layout: String, CaseIterable, Sendable {
        case continuousParagraphs, versePerLine, sideBySide

        public var title: String {
            switch self {
            case .continuousParagraphs: "Continuous Paragraph Flow"
            case .versePerLine: "Verse per Line"
            case .sideBySide: "Side by Side"
            }
        }
    }

    /// The editor with the caret, in a writing or in a note.
    public enum FormatTarget: Sendable { case none, markdown, visual }

    /// The writing in front, being read or edited.
    public struct Writing: Equatable, Sendable {
        public struct File: Identifiable, Equatable, Sendable {
            public enum Tab: Sendable {
                case active, open, closed

                /// How a menu marks it.
                public var mark: LampMenuItem.State {
                    switch self {
                    case .active: .on
                    case .open: .mixed
                    case .closed: .off
                    }
                }
            }
            public let id: String
            public let title: String
            public let tab: Tab

            public init(id: String, title: String, tab: Tab) {
                self.id = id
                self.title = title
                self.tab = tab
            }
        }

        /// What the assistant changed in the document in front that the
        /// writer hasn't read, and what can be done about it now.
        public struct Review: Equatable, Sendable {
            public var canMarkSelection: Bool
            public var canRestoreWording: Bool
            public var canStep: Bool

            public init(canMarkSelection: Bool = false, canRestoreWording: Bool = false, canStep: Bool = false) {
                self.canMarkSelection = canMarkSelection
                self.canRestoreWording = canRestoreWording
                self.canStep = canStep
            }
        }

        /// `LampMenuBar.writingKey`, or empty for one not saved yet.
        public let id: String
        /// Whether an editor in this window has it, ready to be used.
        public var isEditing = true
        /// Whether the library has it, to present, share or export.
        public var isSaved = true
        /// Whether it can be exported by itself: only My Writing's can.
        public var canExport = false
        /// Read here because another window is editing it.
        public var isEditedElsewhere = false
        public var isVisual = true
        public var canWriteVisually = true
        public var showsDetails = false
        public var showsAssistant = false
        public var canBuildDeck = false
        public var decks: [Row] = []
        /// Whether the document in front is one with a history.
        public var hasHistory = false
        public var files: [File] = []
        /// The document in front, where it can go to the Trash.
        public var trashableFile: String?
        public var isWorkspaceAvailable = false
        /// Nil where nothing is marked.
        public var review: Review?

        public init(id: String) { self.id = id }
    }

    public var window = Window.none
    /// The library window's place.
    public var place: LampLibraryPlace?
    public var aiEnabled = false
    public var isSidebarShown = true

    public var step = Step.none
    public var steps = Ends()
    public var bibleBooks = Ends()
    /// The Reader's, in the library window in front or, from another kind of
    /// window, the frontmost behind it.
    public var history = Ends()
    public var readingHistory: [Row] = []
    /// Each plan's readings for today.
    public var todaysReadings: [Group] = []

    /// By language (`LampMenuBar.translations`).
    public var translations: [Group] = []
    public var canAddCompanion = false
    public var canSwapCompanion = false
    public var canReadAloud = false
    public var isReadingAloud = false
    public var selectedVerse = SelectedVerse.none
    public var layout = Layout.continuousParagraphs
    public var showsCrossReferenceMarkers = true
    /// The text of the place in front, where it shows prose with a size of its own.
    public var text: LampTextAppearance?

    public var study = LampStudyPane()
    /// Whether the column holding the study tools and Chat is open.
    public var isStudyColumnOpen = false
    public var recentPins: [Row] = []
    public var linksStudyScrolling = true
    /// The article, book section or writing in front, where it can be pinned.
    public var pinnable: LampPinnedItem?
    /// What is on show there, where it is something that could be pinned: a
    /// writing whichever of its documents is in front.
    public var itemInFront: LampPinnedItem.ID?

    public var tabs: Tabs?
    /// Whether what is being written in the window in front can be saved.
    public var canSave = false
    public var writing: Writing?
    /// The writing last changed, by `LampMenuBar.writingKey`.
    public var lastWriting: Row?
    /// `LampMenuBar.openRecent`.
    public var openRecent: [Row] = []
    public var formatTarget = FormatTarget.none

    public init() {}

    var isReaderInFront: Bool { window == .library && place == .reader }
    /// The tab bar is hidden while a reading plan is open in the Reader.
    var hasSeveralTabs: Bool {
        guard let tabs, tabs.areSeveral else { return false }
        return !(tabs.kind == .reader && step == .planReading)
    }
}

/// A command that the model gives another key than Lamp has had for it.
public struct LampKeyboardChange: Identifiable, Equatable, Sendable {
    /// The rows it moved on, in the order of the chords.
    public let itemIDs: [String]
    public let title: String
    public let former: [LampMenuShortcut]
    /// Empty where the model gives the command no key.
    public let current: [LampMenuShortcut]
    /// What the model has the former chord do, or that it keeps it.
    public let note: String?
    public var id: String { title }
}

/// Lamp's menu bar as data: what each menu holds, and how each row reads,
/// for what is in front. The bar on screen draws its rows from here, and
/// `LampMeasure`'s `menus` audit holds it against all of them.
public enum LampMenuBar {
    public static func menus(_ context: LampMenuContext) -> [LampMenu] {
        [
            menu("Lamp Bible", application),
            menu("File", file(context)),
            menu("Edit", edit(context)),
            menu("Format", format(context)),
            menu("View", view(context)),
            menu("Go", go(context)),
            menu("Passage", passage(context)),
            menu("Study", study(context)),
            menu("Writing", writing(context)),
            menu("Window", window(context)),
            menu("Help", help),
        ]
    }

    /// Every row by its id, for what names a command as the menus do.
    public static func rows(_ context: LampMenuContext) -> [String: LampMenuItem] {
        Dictionary(menus(context).flatMap(\.items).flatMap(\.flattened).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Go's step pair, previous then next, named for what it moves by. Where
    /// nothing steps it reads Section, and is off.
    public static func stepPair(_ step: LampMenuContext.Step, _ ends: LampMenuContext.Ends) -> [LampMenuItem] {
        let shown = step == .none ? LampMenuContext.Step.section : step
        // The pair is found by any place's name for it.
        let others = LampMenuContext.Step.allCases.filter { $0 != shown && $0 != .none }.map(\.rawValue)
        return [
            item("go.previousStep", "Previous \(shown.rawValue)", previousStep,
                 enabled: step != .none && ends.previous, former: others.map { "Previous \($0)" }),
            item("go.nextStep", "Next \(shown.rawValue)", nextStep,
                 enabled: step != .none && ends.next, former: others.map { "Next \($0)" }),
        ]
    }

    /// Go's Bible book pair, previous then next. The Reader's alone, and
    /// none in a plan.
    public static func bibleBookPair(_ ends: LampMenuContext.Ends) -> [LampMenuItem] {
        [
            item("go.previousBibleBook", "Previous Bible Book", previousBibleBook,
                 enabled: ends.previous, former: ["Previous Book"]),
            item("go.nextBibleBook", "Next Bible Book", nextBibleBook,
                 enabled: ends.next, former: ["Next Book"]),
        ]
    }

    /// The Reader's way back through the passages it has shown, and forward
    /// again, wherever the person is.
    public static func historyPair(_ ends: LampMenuContext.Ends) -> [LampMenuItem] {
        [
            item("go.back", "Back", back, enabled: ends.previous,
                 former: ["Back in Reading History", "Go Back"]),
            item("go.forward", "Forward", forward, enabled: ends.next,
                 former: ["Forward in Reading History", "Go Forward"]),
        ]
    }

    /// The passages Back goes through, the last first, and the way to forget them.
    public static func readingHistory(_ passages: [LampMenuContext.Row]) -> LampMenuItem {
        let rows = passages.map { item("go.history.\($0.id)", $0.title) }
        return item("go.history", "Reading History", kind: .list, former: ["History"], items: sections([
            rows.isEmpty ? [item("go.history.none", "No Reading History", enabled: false)] : rows,
            rows.isEmpty ? [] : [item("go.clearHistory", "Clear History")],
        ], in: "go.history"))
    }

    /// Each plan's readings for today, under its name, with a check on the
    /// one being read.
    public static func todaysReadings(_ plans: [LampMenuContext.Group]) -> LampMenuItem {
        let readings = plans.enumerated().flatMap { index, plan in
            [item("go.todaysReadings.plan\(index)", plan.title, kind: .heading)]
                + plan.rows.map { item("go.todaysReadings.\($0.id)", $0.title, kind: .toggle, on: $0.isOn) }
        }
        return item("go.todaysReadings", "Today’s Readings", kind: .list, enabled: !readings.isEmpty, items: readings)
    }

    /// Off where the Reader isn't in front with a plan open.
    public static func exitPlanMode(_ step: LampMenuContext.Step) -> LampMenuItem {
        item("go.exitPlanMode", "Exit Plan Mode", enabled: step == .planReading)
    }

    /// The tabs of the window in front, the first after the last. Their bar
    /// has the alternates.
    public static func tabPair(areSeveral: Bool) -> [LampMenuItem] {
        [
            item("window.previousTab", "Show Previous Tab", previousTab, enabled: areSeveral,
                 alternates: [controlShiftTab]),
            item("window.nextTab", "Show Next Tab", nextTab, enabled: areSeveral, alternates: [controlTab]),
        ]
    }

    public static func duplicateTab(in context: LampMenuContext) -> LampMenuItem {
        item("file.duplicateTab", "Duplicate Tab", enabled: context.isReaderInFront && context.step != .planReading)
    }

    public static let newReadingPlan = item("file.newReadingPlan", "New Reading Plan…")

    public static let openWritingRow = item("file.openWriting", "Open Writing…", openWriting)

    /// The writings changed last, and the way to empty the list.
    public static func openRecent(_ writings: [LampMenuContext.Row]) -> LampMenuItem {
        item("file.openRecent", "Open Recent", kind: .list, items: sections([
            writings.map { item("file.openRecent.\($0.id)", $0.title) },
            [item("file.clearMenu", "Clear Menu", enabled: !writings.isEmpty)],
        ], in: "file.openRecent"))
    }

    /// The one ⌘S, for whatever is being written in the window in front.
    public static func save(_ canSave: Bool) -> LampMenuItem {
        item("file.save", "Save", .init("s"), enabled: canSave)
    }

    public static let installModule = item("file.installModule", "Install Module…")

    public static let importStudyData = item("file.importStudyData", "Import Personal Study Data…", .init("o", [.option, .command]))

    /// What closes the tab in front, where there are several, and the window.
    /// With one tab, Close Window takes Close's place while Shift is held.
    public static func closing(areSeveral: Bool) -> [LampMenuItem] {
        areSeveral
            ? [
                item("file.closeTab", "Close Tab", close),
                item("file.closeWindow", "Close Window", closeWindow),
            ]
            : [item("file.close", "Close", close, alternates: [closeWindow])]
    }

    // MARK: - Writing

    /// A writing by its module as well: two modules can each have one of an id.
    public static func writingKey(module: String, id: String) -> String { "\(module)/\(id)" }

    /// The writing last changed, from wherever the person is, but for its own editor.
    public static func resume(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.resume", "Resume \(context.lastWriting?.title ?? "Last Writing")",
             enabled: context.lastWriting != nil && context.lastWriting?.id != context.writing?.id)
    }

    /// A writing window's, which it closes. The library's Writing has nothing to be done with.
    public static func doneEditing(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.done", "Done Editing", .init("e", [.shift, .command]),
             enabled: context.window == .writing, former: ["Done"])
    }

    public static func showEditor(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.showEditor", "Show Editor Window", enabled: context.writing?.isEditedElsewhere == true)
    }

    public static func present(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.present", "Present", enabled: context.writing?.isSaved == true)
    }

    /// Builds the writing's deck, opens the one it has, or lists them.
    public static func deck(_ context: LampMenuContext) -> LampMenuItem {
        let decks = context.writing?.decks ?? []
        if decks.count > 1 {
            return item("writing.decks", "Decks", kind: .list, items: decks.map { item("writing.deck.\($0.id)", $0.title) })
        }
        // By its deck, so that one that goes meanwhile isn't built again.
        return decks.first.map { item("writing.deck.\($0.id)", "Open Deck") }
            ?? item("writing.deck", "Build Deck", enabled: context.writing?.canBuildDeck == true)
    }

    public static func share(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.share", "Share as Markdown…", enabled: context.writing?.isSaved == true)
    }

    public static func export(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.export", "Export…", enabled: context.writing?.isSaved == true && context.writing?.canExport == true)
    }

    public static func writeIn(_ context: LampMenuContext) -> LampMenuItem {
        let writing = context.writing.flatMap { $0.isEditing ? $0 : nil }
        return item("writing.surface", "Write in", kind: .submenu, enabled: writing != nil, items: [
            item("writing.surface.visual", "Visual", kind: .choice,
                 enabled: writing?.canWriteVisually == true, on: writing?.isVisual == true),
            item("writing.surface.markdown", "Markdown", kind: .choice, enabled: writing != nil, on: writing?.isVisual == false),
        ])
    }

    public static func history(_ context: LampMenuContext) -> LampMenuItem {
        item("writing.history", "Revision History…",
             enabled: context.writing?.isEditing == true && context.writing?.hasHistory == true)
    }

    /// The writing's own files, with a check on the one in front and a dash
    /// on the others that are open.
    public static func files(_ context: LampMenuContext) -> LampMenuItem {
        let writing = context.writing.flatMap { $0.isEditing ? $0 : nil }
        let files = (writing?.files ?? []).map { file in
            var row = item("writing.file.\(file.id)", file.title, kind: .choice)
            row.state = file.tab.mark
            return row
        }
        let trashable = writing?.trashableFile
        let canReachWorkspace = writing?.isWorkspaceAvailable == true
        return item("writing.files", "Files", kind: .list, enabled: writing != nil, former: ["Workspace"], items: sections([
            files.isEmpty ? [] : [item("writing.files.heading", "This Writing’s Files", kind: .heading)] + files,
            [
                item("writing.newFile", "New Markdown File…", enabled: writing != nil),
                item("writing.trashFile", trashable.map { "Move “\($0)” to Trash…" } ?? "Move to Trash…", enabled: trashable != nil),
            ],
            [
                item("writing.openOtherFile", "Open Other File…", enabled: canReachWorkspace),
                item("writing.revealWorkspace", "Reveal Workspace in Finder", enabled: canReachWorkspace),
            ],
        ], in: "writing.files"))
    }

    /// The assistant's changes the writer hasn't read. Off, every row of it,
    /// where there are none.
    public static func review(_ context: LampMenuContext) -> LampMenuItem {
        let review = context.writing.flatMap { $0.isEditing ? $0.review : nil }
        return item("writing.review", "Review", kind: .submenu, enabled: review != nil, items: sections([
            [
                item("writing.nextChange", "Next Change", enabled: review?.canStep == true),
                item("writing.previousChange", "Previous Change", enabled: review?.canStep == true),
            ],
            [
                item("writing.markSelection", "Mark Selection as Reviewed", enabled: review?.canMarkSelection == true),
                item("writing.markAll", "Mark All as Reviewed", enabled: review != nil),
                item("writing.restoreWording", "Restore Original Wording…", enabled: review?.canRestoreWording == true),
            ],
        ], in: "writing.review"))
    }

    /// The library window, brought forward or opened.
    public static let library = item("window.library", "Lamp Bible", .init("0"))

    // MARK: - Format

    /// The marks either editor writes. The editor with the caret takes their
    /// keys before the menus do.
    public static func marks(for target: LampMenuContext.FormatTarget) -> [LampMenuItem] {
        func row(_ id: String, _ title: String, _ shortcut: LampMenuShortcut) -> LampMenuItem {
            item(id, title, shortcut, enabled: target != .none, origin: .editor)
        }
        return [
            row("format.bold", "Bold", .init("b")),
            row("format.italic", "Italic", .init("i")),
            row("format.underline", "Underline", .init("u")),
            row("format.strikethrough", "Strikethrough", .init("x", [.shift, .command])),
        ]
    }

    /// The visual editor's alone, and so are their keys.
    public static func blocks(for target: LampMenuContext.FormatTarget) -> [LampMenuItem] {
        let visual = target == .visual
        func row(_ id: String, _ title: String, _ shortcut: LampMenuShortcut) -> LampMenuItem {
            item(id, title, visual ? shortcut : nil, enabled: visual, origin: .editor)
        }
        return [
            row("format.heading1", "Heading 1", .init("1", [.option, .command])),
            row("format.heading2", "Heading 2", .init("2", [.option, .command])),
            row("format.heading3", "Heading 3", .init("3", [.option, .command])),
            row("format.quote", "Quote", .init("b", [.shift, .command])),
            row("format.bulletedList", "Bulleted List", .init("8", [.shift, .command])),
            row("format.numberedList", "Numbered List", .init("7", [.shift, .command])),
        ]
    }

    // MARK: - View

    /// The panes beside the writing in front, each shown or hidden.
    public static func writingPanes(_ context: LampMenuContext) -> [LampMenuItem] {
        let writing = context.writing.flatMap { $0.isEditing ? $0 : nil }
        let details = pane("view.writingDetails", "Writing Details",
                           shown: writing?.showsDetails == true, enabled: writing != nil)
        guard context.aiEnabled else { return [details] }
        return [details, pane("view.writingAssistant", "Writing Assistant",
                              shown: writing?.showsAssistant == true, enabled: writing != nil)]
    }

    /// The column beside the Reader in front: its study tools, and with AI on
    /// its chat, each shown or hidden.
    public static func studyColumn(_ context: LampMenuContext) -> [LampMenuItem] {
        let reader = context.isReaderInFront
        let isOpen = reader && context.isStudyColumnOpen
        let tools = pane("view.studyTools", "Study Tools", .init("i", [.shift, .command]),
                         shown: isOpen && !context.study.isChatOpen, enabled: reader)
        guard context.aiEnabled else { return [tools] }
        return [tools, pane("view.readerChat", "Reader Chat", .init("j", [.shift, .command]),
                            shown: isOpen && context.study.isChatOpen, enabled: reader, former: ["Reader Chat"])]
    }

    /// The Reader's layouts, with a check on the one it has.
    public static func layout(in context: LampMenuContext) -> LampMenuItem {
        let reader = context.isReaderInFront
        return item("view.layout", "Layout", kind: .submenu, enabled: reader, items: LampMenuContext.Layout.allCases.map {
            item("view.layout.\($0.rawValue)", $0.title, kind: .choice, enabled: reader, on: $0 == context.layout)
        })
    }

    public static func crossReferenceMarkers(in context: LampMenuContext) -> LampMenuItem {
        item("view.crossReferenceMarkers", "Cross-Reference Markers", kind: .toggle,
             enabled: context.isReaderInFront, on: context.showsCrossReferenceMarkers)
    }

    /// The rows that set the text of the place in front, each off where it
    /// has no further to go, and all of them where nothing in front has a
    /// text size.
    public static func textRows(_ text: LampTextAppearance?) -> [LampMenuItem] {
        func row(_ id: String, _ title: String, _ shortcut: LampMenuShortcut? = nil) -> LampMenuItem {
            item(id, title, shortcut, enabled: textChanges[id].map { text?.allows($0) == true } ?? false)
        }
        func typeface(_ id: String, _ title: String) -> LampMenuItem {
            var choice = row(id, title)
            choice.kind = .choice
            choice.state = text?.typeface.map { textChanges[id] == .typeface($0) } == true ? .on : .off
            return choice
        }
        let spacings = [row("view.looser", "Looser"), row("view.tighter", "Tighter")]
        let typefaces = [typeface("view.typeface.serif", "Serif"), typeface("view.typeface.sansSerif", "Sans Serif")]
        return [
            row("view.larger", "Larger", .init("+")),
            row("view.smaller", "Smaller", .init("-")),
            item("view.lineSpacing", "Line Spacing", kind: .submenu, enabled: text != nil, items: spacings),
            item("view.typeface", "Typeface", kind: .submenu, enabled: text?.typeface != nil, items: typefaces),
            row("view.resetText", "Reset Text Appearance"),
        ]
    }

    /// What each of those rows does, by its id.
    public static let textChanges: [String: LampTextAppearance.Change] = [
        "view.larger": .larger, "view.smaller": .smaller, "view.looser": .looser, "view.tighter": .tighter,
        "view.typeface.serif": .typeface(.serif), "view.typeface.sansSerif": .typeface(.sansSerif), "view.resetText": .reset,
    ]

    // MARK: - Passage

    /// The translations to read in, with a check on the Reader's, and the way
    /// to all of them.
    public static func translation(in context: LampMenuContext) -> LampMenuItem {
        let reader = context.isReaderInFront
        // As every list of translations has it: one language isn't named.
        let isNamed = context.translations.count > 1
        let translations = context.translations.enumerated().flatMap { index, language in
            (isNamed ? [item("passage.language\(index)", language.title, kind: .heading)] : [])
                + language.rows.map {
                    item("passage.translation.\($0.id)", $0.title, kind: .choice, enabled: reader, on: $0.isOn,
                         former: $0.formerNames)
                }
        }
        return item("passage.translation", "Translation", kind: .list, enabled: reader, items: sections([
            translations, [item("passage.allTranslations", "All Translations…", enabled: reader)],
        ], in: "passage.translation"))
    }

    /// The Reader's columns: one more, and the two there are the other way round.
    public static func companionRows(_ context: LampMenuContext) -> [LampMenuItem] {
        let reader = context.isReaderInFront
        return [
            item("passage.addCompanion", "Add a Companion Translation",
                 enabled: reader && context.canAddCompanion),
            item("passage.swapTranslations", "Swap Translations",
                 enabled: reader && context.canSwapCompanion),
        ]
    }

    /// Starts the Reader in front reading aloud. While one reads, in any
    /// window, it can be stopped from anywhere.
    public static func readAloudRows(_ context: LampMenuContext) -> [LampMenuItem] {
        let starts = context.isReaderInFront && context.canReadAloud
        let titles = ["Read Aloud", "Stop Read Aloud"], isReading = context.isReadingAloud
        return [
            item("passage.readAloud", titles[isReading ? 1 : 0], .init("r", [.control, .command]),
                 enabled: starts || isReading, former: [titles[isReading ? 0 : 1]]),
            item("passage.readFromBeginning",
                 context.step == .planReading ? "Read Reading from Beginning" : "Read Chapter from Beginning",
                 enabled: starts),
            item("passage.readFromVerse", "Read from Selected Verse",
                 enabled: starts && context.selectedVerse != .none),
        ]
    }

    // MARK: - Study

    /// The study tools and the pinned item, with a check on the one that the
    /// Reader in front shows. The tools are always there to go to.
    public static func studyTools(_ context: LampMenuContext) -> [LampMenuItem] {
        let showing = context.isReaderInFront && context.isStudyColumnOpen && !context.study.isChatOpen
            ? context.study.showing : nil
        let isPinShowing = if case .pinned = showing { true } else { false }
        return LampStudyPane.Tool.allCases.enumerated().map { index, tool in
            item(toolRow(tool), tool.title, .init(Character("\(index + 1)")), kind: .choice,
                 on: showing == .tool(tool), former: ["Show \(tool.title)"])
        } + [
            item("study.pinned", context.study.pinned?.title ?? "No Pinned Item", .init("5"), kind: .choice,
                 enabled: context.study.pinned != nil, on: isPinShowing),
        ]
    }

    /// The id of a study tool's row.
    public static func toolRow(_ tool: LampStudyPane.Tool) -> String { "study.tool.\(tool.rawValue)" }

    /// Pinning what is in front, and what can be done with the pin there is.
    public static func pinRows(_ context: LampMenuContext) -> [LampMenuItem] {
        let pinned = context.study.pinned
        // Core forgets a pin's steps with it, but a saved pane can have lost
        // the pin and kept them.
        let previous = pinned == nil ? nil : context.study.backSteps.first
        let home = pinned.flatMap(place(of:))
        // Its own window is already where a writing opens.
        let isPinInFront = [.library, .writing].contains(context.window) && context.itemInFront == pinned?.id
        return [
            item("study.pin", context.pinnable.map { "Pin \($0.title) Beside Reader" } ?? "Pin Beside Reader",
                 .init("p", [.control, .command]), enabled: context.pinnable != nil),
            item("study.pinBack", "Back to \(previous?.title ?? "Previous Pin")", enabled: previous != nil),
            recentPins(context.recentPins),
            item("study.choosePin", "Choose Pin…",
                 enabled: !(context.window == .library && context.place == .dictionaries)),
            openPin(home, isInFront: isPinInFront),
            unpin(pinned),
        ]
    }

    /// What was pinned before, the last first.
    public static func recentPins(_ pins: [LampMenuContext.Row]) -> LampMenuItem {
        item("study.recentPins", "Recent Pins", kind: .list, enabled: !pins.isEmpty, items: pins.isEmpty
            ? [item("study.recentPins.none", "No Recent Pins", enabled: false)]
            : pins.map { item("study.recentPins.\($0.id)", $0.title) })
    }

    /// Goes to the place that holds the pinned item. The pin's own menu has
    /// it too, and is only ever in the Reader.
    public static func openPin(_ pinned: LampPinnedItem?) -> LampMenuItem {
        openPin(pinned.flatMap(place(of:)), isInFront: false)
    }

    private static func openPin(_ home: LampLibraryPlace?, isInFront: Bool) -> LampMenuItem {
        item("study.openPin", "Open in \(home.map(shortName) ?? "Its Place")", enabled: home != nil && !isInFront)
    }

    public static func unpin(_ pinned: LampPinnedItem?) -> LampMenuItem {
        item("study.unpin", pinned.map { "Unpin \($0.title)" } ?? "Unpin", enabled: pinned != nil)
    }

    /// The selected verse's own note, in the Reader in front.
    public static func note(in context: LampMenuContext) -> LampMenuItem {
        item("study.note", context.selectedVerse == .withNote ? "Edit Note" : "Add Note", .init("n", [.control, .command]),
             enabled: context.isReaderInFront && context.selectedVerse != .none)
    }

    public static func linkScrolling(in context: LampMenuContext) -> LampMenuItem {
        item("study.linkScrolling", "Link Study Tool Scrolling", .init("l", [.shift, .command]), kind: .toggle,
             enabled: context.isReaderInFront, on: context.linksStudyScrolling)
    }

    public static func place(of pin: LampPinnedItem) -> LampLibraryPlace? {
        switch pin.kind {
        case .bibleDictionaryEntry, .lexiconEntry: .dictionaries
        case .bookSection: .books
        case .writing: .writing
        case .unknown: nil
        }
    }

    // MARK: - Chords

    public static let editorShortcuts: [LampMenuShortcut: String] = [
        .init("b"): "Bold", .init("i"): "Italic", .init("u"): "Underline", .init("e"): "Inline Code",
        .init("y"): "Redo in the visual editor", .init("\r"): "Leave a code block or close a footnote",
        .init("s", [.shift, .command]): "Strikethrough in the visual editor",
        .init("x", [.shift, .command]): "Strikethrough", .init("b", [.shift, .command]): "Quote",
        .init("7", [.shift, .command]): "Numbered List", .init("8", [.shift, .command]): "Bulleted List",
        .init("9", [.shift, .command]): "Task List",
        .init("0", [.option, .command]): "Paragraph", .init("1", [.option, .command]): "Heading 1",
        .init("2", [.option, .command]): "Heading 2", .init("3", [.option, .command]): "Heading 3",
        .init("4", [.option, .command]): "Heading 4", .init("5", [.option, .command]): "Heading 5",
        .init("6", [.option, .command]): "Heading 6", .init("c", [.option, .command]): "Code Block",
        .init(LampMenuShortcut.delete): "Delete to the start of the line",
        .init(LampMenuShortcut.deleteForward): "Delete to the end of the line",
        .init(LampMenuShortcut.leftArrow): "Start of the line", .init(LampMenuShortcut.rightArrow): "End of the line",
    ]

    /// Chords no row of Lamp's may take, with what has each: the text
    /// editors' own, which an editor beside the reader would swallow, and the system's.
    public static let reserved: [LampMenuShortcut: String] = editorShortcuts.merging([
        .init("3", [.shift, .command]): "Screenshot", .init("4", [.shift, .command]): "Screenshot of a selection",
        .init("5", [.shift, .command]): "Screenshot options", .init("`"): "Next window",
        .init("?"): "Help", .init("f", [.control, .command]): "Full screen",
        .init(" ", [.control, .command]): "Emoji & Symbols", .init("d", [.option, .command]): "Show or hide the Dock",
        .init("d", [.control, .command]): "Look Up", .init("q", [.control, .command]): "Lock Screen",
        .init("q", [.shift, .command]): "Log Out", .init("q", [.option, .command]): "Quit and Keep Windows",
        .init("h", [.option, .command]): "Hide Others", .init("m", [.option, .command]): "Minimize All",
        .init("w", [.option, .command]): "Close All",
    ]) { editor, _ in editor }

    /// Every command that the model gives a new key, or takes one from, once.
    public static let keyboardChanges: [LampKeyboardChange] = [
        .init(
            itemIDs: ["go.previousStep", "go.nextStep"], title: "Previous and Next Chapter",
            former: [.init("["), .init("]")], current: [previousStep, nextStep], note: nil
        ),
        .init(
            itemIDs: ["go.previousBibleBook", "go.nextBibleBook"], title: "Previous and Next Bible Book",
            former: [.init("[", [.shift, .command]), .init("]", [.shift, .command])],
            current: [previousBibleBook, nextBibleBook], note: nil
        ),
        .init(
            itemIDs: ["go.back", "go.forward"], title: "Back and Forward in Reading History",
            former: [.init("[", [.option, .command]), .init("]", [.option, .command])],
            current: [back, forward], note: nil
        ),
        .init(
            itemIDs: ["window.previousTab", "window.nextTab"], title: "Previous and Next Tab",
            former: [controlShiftTab, controlTab], current: [previousTab, nextTab],
            note: "\(controlShiftTab) and \(controlTab) still work."
        ),
        .init(
            itemIDs: ["file.closeWindow"], title: "Close Window",
            former: [close], current: [closeWindow],
            note: "With more than one tab open, \(close) closes the tab in front."
        ),
        .init(
            itemIDs: ["file.installModule"], title: "Install Module…",
            former: [openWriting], current: [], note: "\(openWriting) opens a writing."
        ),
    ]

    private static let previousStep = LampMenuShortcut(LampMenuShortcut.leftArrow, [.option, .command])
    private static let nextStep = LampMenuShortcut(LampMenuShortcut.rightArrow, [.option, .command])
    private static let previousBibleBook = LampMenuShortcut(LampMenuShortcut.leftArrow, [.option, .shift, .command])
    private static let nextBibleBook = LampMenuShortcut(LampMenuShortcut.rightArrow, [.option, .shift, .command])
    private static let back = LampMenuShortcut("[")
    private static let forward = LampMenuShortcut("]")
    private static let previousTab = LampMenuShortcut("[", [.shift, .command])
    private static let nextTab = LampMenuShortcut("]", [.shift, .command])
    private static let controlTab = LampMenuShortcut(LampMenuShortcut.tab, .control)
    private static let controlShiftTab = LampMenuShortcut(LampMenuShortcut.backTab, [.control, .shift])
    private static let close = LampMenuShortcut("w")
    private static let closeWindow = LampMenuShortcut("w", [.shift, .command])
    private static let openWriting = LampMenuShortcut("o")

    // MARK: - Lists

    public struct Translation: Equatable, Sendable {
        public let id: String
        public let name: String
        public let abbreviation: String?
        public let language: String

        public init(id: String, name: String, abbreviation: String? = nil, language: String) {
            self.id = id
            self.name = name
            self.abbreviation = abbreviation
            self.language = language
        }
    }

    /// The translations Passage lists: the current one, then those read most
    /// recently in the window, then the library's order, up to `limit`. Shown
    /// by language in the library's order, so choosing one doesn't move it.
    public static func translations(
        _ library: [Translation], current: String?, recent: [String], limit: Int = 6
    ) -> [LampMenuContext.Group] {
        let known = Set(library.map(\.id))
        var chosen = Set<String>()
        for id in [current].compactMap({ $0 }) + recent + library.map(\.id)
        where chosen.count < limit && known.contains(id) {
            chosen.insert(id)
        }
        let shown = library.filter { chosen.contains($0.id) }
        var languages: [String] = []
        for translation in shown where !languages.contains(translation.language) {
            languages.append(translation.language)
        }
        return languages.map { language in
            LampMenuContext.Group(title: language, rows: shown.filter { $0.language == language }.map { translation in
                var row = LampMenuContext.Row(id: translation.id, title: translation.name, isOn: translation.id == current)
                row.formerNames = [translation.name, translation.abbreviation].compactMap { $0 }.map { "Read in \($0)" }
                return row
            })
        }
    }

    public struct RecentWriting: Equatable, Sendable {
        public let id: String
        public let title: String
        public let changed: Date

        public init(id: String, title: String, changed: Date) {
            self.id = id
            self.title = title
            self.changed = changed
        }
    }

    /// File › Open Recent: the writings changed since the menu was last
    /// cleared, newest first, up to `limit`.
    public static func openRecent(
        _ writings: [RecentWriting], clearedAt: Date?, limit: Int = 10
    ) -> [LampMenuContext.Row] {
        writings
            .filter { writing in clearedAt.map { writing.changed > $0 } ?? true }
            .sorted { $0.changed > $1.changed }
            .prefix(limit)
            .map { LampMenuContext.Row(id: $0.id, title: $0.title) }
    }
}

// MARK: - Help's search

public extension LampMenuBar {
    /// A row found by another name than its title.
    struct FoundRow: Equatable, Sendable {
        /// The titles of the menus it is in, from the bar down.
        public let menus: [String]
        public let title: String
        /// All it may be titled on screen, where what is in front has changed.
        public let names: [String]
    }

    /// The rows a former name of which `matches`, in the bar's order, for a
    /// search of Help. The system lists those whose titles match, so one of
    /// them is here only for the whole of an old name, to say what it is now.
    /// A list runs nothing itself: its rows that are on answer for it.
    static func found(
        _ words: String, in context: LampMenuContext, matches: (String) -> Bool
    ) -> [FoundRow] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        func answers(_ row: LampMenuItem) -> Bool {
            row.formerNames.contains { $0.caseInsensitiveCompare(words) == .orderedSame }
                || (!matches(row.title) && row.formerNames.contains(where: matches))
        }
        func search(_ rows: [LampMenuItem], under menus: [String], all: Bool = false) -> [FoundRow] {
            rows.filter { $0.kind != .separator && $0.kind != .heading }.flatMap { row in
                guard row.items.isEmpty else {
                    return search(row.items, under: menus + [row.title], all: all || answers(row))
                }
                let isFound = all ? row.isEnabled : answers(row)
                return isFound ? [FoundRow(menus: menus, title: row.title, names: [row.title] + row.formerNames)] : []
            }
        }
        return self.menus(context).flatMap { search($0.items, under: [$0.title]) }
    }
}

// MARK: - The menus

private extension LampMenuBar {
    static let application: [[LampMenuItem]] = [
        [
            system("app.about", "About Lamp Bible"),
            item("app.checkForUpdates", "Check for Updates…"),
        ],
        [system("app.settings", "Settings…", .init(","))],
        [system("app.services", "Services", kind: .submenu)],
        [
            system("app.hide", "Hide Lamp Bible", .init("h")),
            system("app.hideOthers", "Hide Others", .init("h", [.option, .command])),
            system("app.showAll", "Show All"),
        ],
        [system("app.quit", "Quit Lamp Bible", .init("q"))],
    ]

    static func file(_ context: LampMenuContext) -> [[LampMenuItem]] {
        let reader = context.isReaderInFront
        let search = context.window == .library && context.place == .search
        return [
            [
                item("file.newWindow", "New Window", .init("n"), former: ["New Reader Window"]),
                item("file.newTab", "New Tab", .init("t"), enabled: reader || search, former: ["New Reader Tab"]),
                duplicateTab(in: context),
                item("file.newBookReaderWindow", "New Book Reader Window"),
                item("file.newWritingWindow", "New Writing Window"),
            ],
            [
                item("file.newWriting", "New Writing", .init("n", [.shift, .command])),
                item("file.newDeck", "New Deck", .init("n", [.option, .shift, .command])),
                newReadingPlan,
            ],
            [
                openWritingRow,
                openRecent(context.openRecent),
            ],
            [
                installModule,
                importStudyData,
                item("file.importOrCreate", "Import or Create Content…", .init("m", [.shift, .command])),
            ],
            [
                save(context.canSave),
                item("file.recoveryCopies", "Recovery Copies…"),
            ],
            closing(areSeveral: context.hasSeveralTabs),
        ]
    }

    static func edit(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [
            [system("edit.undo", "Undo", .init("z")), system("edit.redo", "Redo", .init("z", [.shift, .command]))],
            [
                system("edit.cut", "Cut", .init("x")),
                system("edit.copy", "Copy", .init("c")),
                system("edit.paste", "Paste", .init("v")),
                system("edit.delete", "Delete"),
                system("edit.selectAll", "Select All", .init("a")),
            ],
            [item("edit.find", "Find", kind: .submenu, enabled: context.writing != nil, items: sections([
                [
                    item("edit.find.find", "Find…", .init("f")),
                    item("edit.find.replace", "Find and Replace…", .init("f", [.option, .command])),
                ],
                [
                    item("edit.find.next", "Find Next", .init("g")),
                    item("edit.find.previous", "Find Previous", .init("g", [.shift, .command])),
                ],
            ], in: "edit.find"))],
            [
                system("edit.autoFill", "AutoFill", kind: .submenu),
                system("edit.startDictation", "Start Dictation…"),
                system("edit.emoji", "Emoji & Symbols"),
            ],
        ]
    }

    static func format(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [marks(for: context.formatTarget), blocks(for: context.formatTarget)]
    }

    static func view(_ context: LampMenuContext) -> [[LampMenuItem]] {
        let panes = [
            system("view.sidebar", context.window == .library && context.isSidebarShown ? "Hide Sidebar" : "Show Sidebar",
                   .init("s", [.control, .command])),
        ] + studyColumn(context) + writingPanes(context)
        return [
            panes,
            [
                layout(in: context),
                crossReferenceMarkers(in: context),
            ],
            textRows(context.text),
            [system("view.fullScreen", "Enter Full Screen")],
        ]
    }

    static func go(_ context: LampMenuContext) -> [[LampMenuItem]] {
        var places: [[LampMenuItem]] = []
        for group in LampLibraryPlaces.groups(available: Set(LampLibraryPlace.allCases), aiEnabled: context.aiEnabled) {
            let rows = group.places.map { place in
                item("go.place.\(place.rawValue)", place.displayName,
                     place == .search ? .init("f", [.shift, .command]) : nil,
                     kind: .choice, on: context.window == .library && context.place == place)
            }
            // A titled group follows the one before it under its heading.
            if let title = group.title, !places.isEmpty {
                places[places.count - 1] += [item("go.heading.\(title)", title, kind: .heading)] + rows
            } else {
                places.append(rows)
            }
        }
        return [
            historyPair(context.history) + [readingHistory(context.readingHistory)],
            [
                item("go.passage", "Go to Passage or Search…", .init("l")),
                item("go.anything", "Go to Anything…", .init("k")),
            ],
            stepPair(context.step, context.steps),
            bibleBookPair(context.isReaderInFront ? context.bibleBooks : .init()) + [exitPlanMode(context.step)],
            [todaysReadings(context.todaysReadings)],
        ] + places
    }

    static func passage(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [[translation(in: context)] + companionRows(context), readAloudRows(context)]
    }

    static func study(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [studyTools(context), pinRows(context), [note(in: context), linkScrolling(in: context)]]
    }

    static func shortName(_ place: LampLibraryPlace) -> String {
        place == .dictionaries ? "Dictionaries" : place.displayName
    }

    static func writing(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [
            [resume(context)],
            [doneEditing(context), showEditor(context)],
            [present(context), deck(context), share(context), export(context)],
            [writeIn(context), history(context), files(context)],
            context.aiEnabled ? [review(context)] : [],
        ]
    }

    static func window(_ context: LampMenuContext) -> [[LampMenuItem]] {
        [
            [
                system("window.minimize", "Minimize", .init("m")),
                system("window.zoom", "Zoom"),
                system("window.fill", "Fill"),
                system("window.center", "Center"),
            ],
            [
                system("window.moveAndResize", "Move & Resize", kind: .submenu),
                system("window.fullScreenTile", "Full Screen Tile", kind: .submenu),
            ],
            [
            ] + tabPair(areSeveral: context.hasSeveralTabs) + [
                library,
            ],
            [
                system("window.bringAllToFront", "Bring All to Front"),
                system("window.removeFromSet", "Remove Window from Set"),
            ],
        ]
    }

    static let help: [[LampMenuItem]] = [
        [
            item("help.keyboardShortcuts", "Keyboard Shortcuts"),
            item("help.notices", "Third-Party Notices"),
        ],
        [
            item("help.report", "Report a Problem", kind: .submenu, items: [
                item("help.report.email", "By Email…"),
                item("help.report.issue", "On GitHub…"),
            ]),
        ],
    ]

    // MARK: - Making rows

    static func menu(_ title: String, _ groups: [[LampMenuItem]]) -> LampMenu {
        LampMenu(title: title, items: sections(groups, in: title))
    }

    /// The groups in order with a separator between each two, an empty one left out.
    static func sections(_ groups: [[LampMenuItem]], in menu: String) -> [LampMenuItem] {
        groups.filter { !$0.isEmpty }.enumerated().flatMap { index, group in
            index == 0 ? group : [item("\(menu).separator\(index)", "", kind: .separator)] + group
        }
    }

    static func item(
        _ id: String, _ title: String, _ shortcut: LampMenuShortcut? = nil, kind: LampMenuItem.Kind = .command,
        enabled: Bool = true, on: Bool = false, origin: LampMenuItem.Origin = .lamp,
        alternates: [LampMenuShortcut] = [], former: [String] = [],
        items: [LampMenuItem] = []
    ) -> LampMenuItem {
        LampMenuItem(
            id: id, title: title, kind: kind, origin: origin, shortcut: shortcut, alternates: alternates,
            formerNames: former, isEnabled: enabled, state: on ? .on : .off, items: items
        )
    }

    /// A pane's row, found by the title it isn't showing too.
    static func pane(
        _ id: String, _ name: String, _ shortcut: LampMenuShortcut? = nil, shown: Bool, enabled: Bool,
        former: [String] = []
    ) -> LampMenuItem {
        item(id, "\(shown ? "Hide" : "Show") \(name)", shortcut, enabled: enabled,
             former: ["\(shown ? "Show" : "Hide") \(name)"] + former)
    }

    static func system(
        _ id: String, _ title: String, _ shortcut: LampMenuShortcut? = nil,
        kind: LampMenuItem.Kind = .command
    ) -> LampMenuItem {
        item(id, title, shortcut, kind: kind, origin: .system)
    }
}

public extension LampStudyPane.Tool {
    /// The tool's name, on the pane's strip and in the Study menu.
    var title: String {
        switch self {
        case .commentary: "Commentary"
        case .verse: "Verse"
        case .notes: "Notes"
        case .lexicon: "Lexicon"
        }
    }
}
