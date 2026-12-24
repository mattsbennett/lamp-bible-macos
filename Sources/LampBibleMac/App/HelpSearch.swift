import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// Answers a search of the Help menu by what a command used to be called, or
/// is called in another place. The system finds rows by their titles, and
/// lists these after them under Help Topics: "Go > Previous Bible Book".
@MainActor
final class HelpSearch: NSObject, NSUserInterfaceItemSearching {
    static let shared = HelpSearch()

    private let windows: CommandPaletteWindows.Registry
    private let bar: () -> NSMenu?
    private let aiEnabled: () -> Bool
    private let beep: () -> Void
    /// Runs work once no menu is open.
    private let onceMenusClose: (@escaping @MainActor () -> Void) -> Void

    init(
        windows: CommandPaletteWindows.Registry = CommandPaletteWindows.registry,
        bar: @escaping () -> NSMenu? = { NSApp.mainMenu },
        aiEnabled: @escaping () -> Bool = { AIFeatures.isEnabledNow },
        beep: @escaping () -> Void = { NSSound.beep() },
        // The run loop is in another mode while a menu is open.
        onceMenusClose: @escaping (@escaping @MainActor () -> Void) -> Void = { work in
            RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated(work) }
        }
    ) {
        self.windows = windows
        self.bar = bar
        self.aiEnabled = aiEnabled
        self.beep = beep
        self.onceMenusClose = onceMenusClose
    }

    var context: LampMenuContext { windows.menuContext(aiEnabled: aiEnabled()) }

    func rows(for words: String) -> [LampMenuBar.FoundRow] {
        LampMenuBar.found(words, in: context) { name in
            NSApplication.shared.searchString(
                words, inUserInterfaceItemString: name,
                range: NSRange(location: 0, length: (name as NSString).length), found: nil
            )
        }
    }

    /// Chooses the row itself, where it is on.
    func choose(_ found: LampMenuBar.FoundRow) {
        var menu = bar()
        for title in found.menus {
            menu = menu?.items.first { $0.title == title }?.submenu
            menu.map(bringUpToDate)
        }
        guard let menu, let row = menu.items.firstIndex(where: {
            found.names.contains($0.title) && !$0.isHidden && !$0.isAlternate
        }), menu.items[row].isEnabled else { return beep() }
        menu.performActionForItem(at: row)
    }

    /// As opening the menu does: SwiftUI leaves its rows as they were until
    /// then. Asked for the Window menu's, it takes out AppKit's.
    private func bringUpToDate(_ menu: NSMenu) {
        if menu !== NSApp?.windowsMenu { menu.delegate?.menuNeedsUpdate?(menu) }
        menu.update()
    }

    // MARK: - The system's side

    /// Asked away from the main thread, where the menus can't be read.
    nonisolated func searchForItems(
        withSearch words: String, resultLimit: Int, matchedItemHandler answer: @escaping ([Any]) -> Void
    ) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { answer(Array(self.rows(for: words).prefix(resultLimit))) }
        }
    }

    nonisolated func localizedTitles(forItem item: Any) -> [String] {
        (item as? LampMenuBar.FoundRow).map { $0.menus + [$0.title] } ?? []
    }

    /// The search field has the keys while Help is open, and a row is off
    /// until its window has them again.
    nonisolated func performAction(forItem item: Any) {
        guard let found = item as? LampMenuBar.FoundRow else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.onceMenusClose { self.choose(found) } }
        }
    }
}

extension CommandPaletteWindows.Registry {
    /// The window in front and its place, for the rows that only read those:
    /// none while something covers it.
    var placeContext: LampMenuContext { placeContext(of: uncovered) }

    /// Those, and the study pane of the library window that a command goes
    /// to, which can be behind another kind of window.
    var studyContext: LampMenuContext { studyContext(of: uncovered) }

    func studyContext(aiEnabled: Bool) -> LampMenuContext {
        var context = studyContext
        context.aiEnabled = aiEnabled
        return context
    }

    private func placeContext(of host: CommandPaletteWindows.Host?) -> LampMenuContext {
        var context = LampMenuContext()
        context.window = host?.kind ?? .none
        context.place = host?.place
        return context
    }

    private func studyContext(of host: CommandPaletteWindows.Host?) -> LampMenuContext {
        var context = placeContext(of: host)
        if let pane = library?.pane {
            context.study = pane.study
            context.isStudyColumnOpen = pane.isOpen
        }
        return context
    }

    /// By its place in the list: two pins can share a title.
    var recentPinRows: [LampMenuContext.Row] {
        (library?.recentPins ?? []).enumerated().map { .init(id: "\($0)", title: $1.title) }
    }

    /// What the bar's rows are named from: the window in front, even while
    /// something else has the keys.
    func menuContext(aiEnabled: Bool) -> LampMenuContext {
        var context = studyContext(of: front)
        context.aiEnabled = aiEnabled
        context.pinnable = front?.pinnable
        context.itemInFront = front?.itemInFront
        context.recentPins = recentPinRows
        context.selectedVerse = front?.selectedVerse ?? .none
        context.linksStudyScrolling = library?.scrollLink?.isLinked ?? ReaderScrollLink.isLinked()
        context.step = front?.steps?.kind ?? .none
        context.steps = front?.steps?.ends ?? .init()
        context.bibleBooks = front?.steps?.bibleBooks ?? .init()
        context.tabs = front?.tabs
        context.text = front?.text
        context.translations = library?.translations ?? []
        context.canAddCompanion = front?.companions.canAdd == true
        context.canSwapCompanion = front?.companions.canSwap == true
        context.canSave = front?.canSave == true
        context.writing = front?.writing()
        context.formatTarget = formatTarget(in: front)
        context.lastWriting = shelf.lastWriting
        context.openRecent = shelf.openRecent
        context.todaysReadings = shelf.todaysReadings(
            reading: front?.kind == .library && front?.place == .reader ? front?.planReading : nil)
        context.canReadAloud = front?.canReadAloud == true
        context.isReadingAloud = readingAloud.isOn
        context.history = library?.history ?? .init()
        context.readingHistory = (library?.visits ?? []).enumerated().map { .init(id: "\($0)", title: $1.title) }
        return context
    }
}
