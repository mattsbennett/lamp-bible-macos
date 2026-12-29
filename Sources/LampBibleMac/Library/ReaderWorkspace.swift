#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import AppKit
import Foundation
import Combine
import SwiftUI
import LampCore
import LampModuleKit

/// The column choices shared by the reader and the Bibles shelf.
@MainActor
struct ReaderCompanions: DynamicProperty {
    @AppStorage private var list: String
    @AppStorage private var single: String

    init(store: UserDefaults? = nil) {
        _list = AppStorage(wrappedValue: "", "reader.companionTranslationIDs", store: store)
        _single = AppStorage(wrappedValue: "", "reader.companionTranslationID", store: store)
    }

    /// A single choice applies while the list is empty. Resolve renamed
    /// translations together so two spellings never occupy two columns.
    func chosenIDs(in model: LibraryModel) -> [String] {
        let ids = list.split(separator: ",").map(String.init)
        return LampTranslationID.held(ids.isEmpty && !single.isEmpty ? [single] : ids,
                                       among: model.installedTranslationIDs)
    }

    func choose(_ ids: [String]) {
        list = ids.joined(separator: ",")
        single = ""
    }

    func translations(beside mainID: String?, in model: LibraryModel) -> [LampInstalledModule] {
        let others = model.translations.filter { !LampExactID.same($0.id, mainID) }
        let chosen = chosenIDs(in: model).compactMap { id in
            others.first { LampExactID.same($0.id, id) }
        }
        if chosen.isEmpty { return Array(others.prefix(1)) }
        return Array(chosen.prefix(ReaderParallel.maximumCompanions))
    }

    /// The companions with one more: the first translation not yet read here.
    /// Nil where they are all read, or there is no room for another column.
    func adding(beside mainID: String?, in model: LibraryModel) -> [String]? {
        let ids = translations(beside: mainID, in: model).map(\.id)
        guard ids.count < ReaderParallel.maximumCompanions, let next = model.translations.first(where: { translation in
            !LampExactID.same(translation.id, mainID) && !ids.contains { LampExactID.same($0, translation.id) }
        }) else { return nil }
        return ids + [next.id]
    }

    /// What there is to do with the columns. A single one is read beside the
    /// companions it last had, or the first there is.
    func offer(beside mainID: String?, layout: ReaderLayoutMode, in model: LibraryModel) -> CommandPaletteWindows.Host.Companions {
        guard mainID != nil else { return .init() }
        let count = translations(beside: mainID, in: model).count
        guard layout == .sideBySide else { return .init(canAdd: count > 0) }
        return .init(canAdd: adding(beside: mainID, in: model) != nil, canSwap: count == 1)
    }

    func add(beside mainID: String?, layout: ReaderLayoutChoice, in model: LibraryModel) {
        guard offer(beside: mainID, layout: layout.mode, in: model).canAdd else { return }
        if layout.mode != .sideBySide {
            layout.choose(.sideBySide)
        } else if let ids = adding(beside: mainID, in: model) {
            choose(ids)
        }
    }
}

/// Where one reader window is in scripture, and what it has read for that
/// place.
///
/// A window owns one of these. The library owns what exists — the installed
/// modules, every highlight ever made, the plans — and a workspace owns where
/// you are and whatever had to be read to show it. That line is what lets two
/// windows sit on different chapters without a second copy of the library
/// between them.
///
/// Tabs are places within one workspace, which is why they are not workspaces
/// themselves: a window's tab bar offers somewhere to go, and this says where
/// the window went.
@MainActor
final class ReaderWorkspace: ObservableObject {
    /// A search tab to show as it is: the study pane's way to the reader's
    /// highlights across the library. The root watches this and shows the
    /// search; the pane has no way to reach the sidebar's selection itself,
    /// and this is the object they already share.
    @Published var requestedSearchTab: SearchTab?

    @Published private(set) var selectedTranslationID: String?
    @Published private(set) var selectedBookNumber: Int?
    @Published private(set) var selectedChapterNumber = 1
    @Published private(set) var selectedVerseReference: Int?
    @Published private(set) var books: [LampTranslationBook] = []
    /// What was read for this window's chapter. Its highlights and notes are
    /// handed to the library, which keeps them for every window; what stays
    /// here is the chapter itself.
    @Published private(set) var contents: ReaderChapterContents
    /// The library's `chapterRevision` as `contents` was read. Once the
    /// library has moved on, its marks may no longer be the ones stored.
    private var contentsRevision: Int?
    @Published private(set) var isLoadingChapter = false
    /// A book this tab was sent to that its translation doesn't have:
    /// Matthew in a Septuagint, Genesis in a New Testament. The reader says
    /// so, rather than opening another book as if it had been asked for.
    @Published private(set) var missingBook: Int?
    /// Set for a move that changes the translation itself, which keeps to the
    /// place where the new one has it and otherwise opens its first book in
    /// the same testament. It belongs to that move until a load settles the
    /// book: a quiet refresh before then keeps it, and any other move clears
    /// it.
    private var replacesMissingBook = false
    /// Set with `replacesMissingBook` where the translation read was removed.
    /// The reader didn't move, so where the load lands takes the place of the
    /// stop the tab was at, rather than adding one.
    private var keepsStop = false

    /// The library this workspace reads through. Set once the window has an
    /// environment to take it from, so a workspace exists before it can read.
    private weak var model: LibraryModel?
    private var chapterTask: Task<Void, Never>?
    /// The read under way, or the last one, for a test to wait on.
    var chapterRead: Task<Void, Never>? { chapterTask }
    /// Runs as a chapter's read comes back, before it is taken, for a test.
    @TaskLocal static var afterReadingChapter: (@MainActor @Sendable () async throws -> Void)?
    /// Chapters this window has read lately, so going back to one — a tab
    /// chosen again, mostly — shows it at once rather than "Loading
    /// Chapter…" and a read. It is still read again underneath, quietly:
    /// highlights and notes edited since live in the library, not here.
    private let recentChapters: ReaderRecentChapters

    /// `recentChapters` is shared by the window's tabs (`ReaderTabPool`), so
    /// a tab opened again after it was let go still finds its chapter read.
    init(recentChapters: ReaderRecentChapters? = nil, contents: ReaderChapterContents = .empty) {
        self.contents = contents
        self.recentChapters = recentChapters ?? ReaderRecentChapters()
        readAloudChanges = readAloud.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
    /// Where each tab was scrolled, so choosing it again goes back to where
    /// it was left rather than scrolling to its selected verse.
    let scrollMemory = ReaderScrollMemory()
    /// The text selected in this tab's reader, for its chat to quote.
    let textSelection = ReaderTextSelectionStore()
    /// This tab's reading aloud. Here rather than in the reader view so the
    /// window's toolbar, which is the window's and not the tab's, can work
    /// it; its changes are passed on as this workspace's.
    let readAloud = ReadAloudController()
    private var readAloudChanges: AnyCancellable?
    /// Whether the passage picker hangs from the toolbar for this tab.
    @Published var isChoosingPassage = false
    /// A new tab nothing has been chosen in yet (`ReaderTab.isBlank`): it
    /// shows the passage chooser, reads nothing, and tells the library
    /// nothing, until a passage is chosen in it.
    @Published private(set) var isBlank = false
    /// Whether this is its window's tab on screen, set by `ReaderTabPool`.
    /// Read live, not published: a reader kept out of sight is never handed
    /// a new view, and what the window shares belongs to the one on screen.
    var isOnScreen = true
    /// The window's last reader anchor when this tab went out of sight.
    var savedReaderAnchor: Int?
    /// A verse a note was opened on as the study pane opened: brought back
    /// into sight if the page, wrapped again, left it low or off screen.
    var verseToKeepInView: Int?
    /// The plan belongs to the window. Even a passage sent directly to the
    /// active workspace by another window must move the page drawn over it.
    fileprivate var windowPlan: Binding<PlanReadingMode?> = .constant(nil)
    /// A plan reading's chapters as the reader read them, which the
    /// toolbar reads aloud and moves through.
    @Published var planReadingChapters: [LampChapter] = []
    @Published var loadedPlanReadingRequest: PlanReadingChapterRequest?
    @Published var isLoadingPlanReading = false
    @Published var planReadingError: String?
    /// Back and Forward belong to the tab, even while its page is released.
    fileprivate private(set) var history = ReaderNavigationHistory()
    fileprivate var historyToRestore: ReaderNavigationHistory?

    var chapter: LampChapter? { contents.chapter }

    /// The verse chosen on the page, whose note can be written. A place the
    /// translation hasn't got has a verse and no page.
    var verseForNote: Int? { chapter == nil ? nil : selectedVerseReference }

    /// The verses the reader shows: a plan reading's, where one in this
    /// translation is loaded (its range, which may leave out the start of a
    /// chapter), else its chapter's. What the commentary pane may move the
    /// reader to (0097's `loaded`; Codex, M4 item 1).
    var displayedVerseIDs: [Int] {
        if let request = loadedPlanReadingRequest, !planReadingChapters.isEmpty,
           request.translationID == (chapter?.translationID ?? selectedTranslationID) {
            return planReadingChapters.flatMap { $0.verses.map(\.id) }
        }
        return chapter?.verses.map(\.id) ?? []
    }
    var selectedBook: LampTranslationBook? {
        books.first { $0.id == selectedBookNumber }
    }

    /// Starts a new tab's reader with nothing in it: no chapter read, and
    /// no place taken from the library until a passage is chosen.
    func startBlank(model: LibraryModel) {
        guard self.model == nil else { return }
        self.model = model
        isBlank = true
        // The splash waits for the first chapter, and a window that opens on
        // a new tab reads none: there is nothing to wait for.
        model.markInitialContentLoaded()
    }

    /// Hands the workspace the library, and opens the window's place: the one
    /// given, or else the library's choice.
    ///
    /// Called once the library has been read rather than at init: a
    /// `@StateObject` is made before the view has an environment, and a
    /// chapter read before the library knows its note and highlight modules
    /// would come without them.
    ///
    /// A new tab starts its history here. A tab returning to the pool
    /// resumes its own Back and Forward stacks.
    func start(model: LibraryModel, at location: ReaderLocation?) {
        guard self.model == nil else { return }
        self.model = model
        if let location {
            // A link opened in a new tab starts its own history here.
            let verse = planVerse(for: location.startReference, in: windowPlan)
            // Before the place is opened, which renames the stops in a
            // translation since removed.
            if let historyToRestore { history = historyToRestore }
            open(
                translationID: location.translationID,
                book: location.bookNumber,
                chapter: location.chapterNumber,
                verse: verse
            )
            if historyToRestore != nil {
                historyToRestore = nil
                if let verse { resolveChapterStop(at: verse) }
                return
            }
            history.clear(keeping: ReaderLocation(
                translationID: selectedTranslationID ?? location.translationID, bookNumber: location.bookNumber,
                chapterNumber: selectedChapterNumber, verseReference: verse ?? location.verseReference
            ))
        } else {
            adoptIfUnplaced()
        }
    }

    /// Takes the library's idea of where to start, for a window that has
    /// nowhere of its own yet.
    ///
    /// A first launch, or an empty library that has just had its first
    /// translation installed: the library chooses what to open, and a window
    /// that has not been anywhere follows it. A window already reading
    /// something ignores this, which is the whole point of the window owning
    /// its place.
    func adoptIfUnplaced() {
        // A new tab is empty on purpose, not for want of a place.
        guard let model, !isBlank, selectedTranslationID == nil,
              let translationID = model.selectedTranslationID else { return }
        // The book may be unknown, on a first launch: the translation's first
        // is opened then.
        open(
            translationID: translationID,
            book: model.selectedBookNumber,
            chapter: model.selectedChapterNumber,
            verse: model.selectedVerseReference
        )
        record()
    }

    /// Goes to a place, reading it if this workspace is not there already.
    /// `replacingMissingBook`: see `replacesMissingBook`.
    func open(
        translationID: String?,
        book: Int?,
        chapter: Int,
        verse: Int?,
        replacingMissingBook: Bool = false
    ) {
        // The one funnel every way of opening a passage passes through, and
        // so where a translation named by a restored tab, a saved position
        // or a lamp:// link is resolved against what is installed. For an
        // installed ID this is the ID itself, so the internal callers that
        // already hand over an installed translation are unaffected.
        let translationID = translationID.flatMap { named in
            model.map { LampTranslationID.held(named, among: $0.installedTranslationIDs) ?? named }
                ?? named
        }
        let movedChapter = translationID != selectedTranslationID
            || book != selectedBookNumber
            || chapter != selectedChapterNumber
        selectedTranslationID = translationID
        selectedBookNumber = book
        selectedChapterNumber = max(chapter, 1)
        selectedVerseReference = verse
        guard movedChapter else {
            // Not a move, but a place asked for that a switch still loading
            // was about to replace: read it again as asked. A second switch
            // to the same place leaves the first to finish.
            if replacesMissingBook, !replacingMissingBook {
                replacesMissingBook = false
                loadBooksAndChapter()
            } else {
                mirror()
            }
            return
        }
        replacesMissingBook = replacingMissingBook
        keepsStop = false
        loadBooksAndChapter()
    }

    /// Opens the chapter holding `reference` unless it is the chapter open:
    /// a verse chosen for study in a plan's later chapter makes that chapter
    /// the reader's, which the study tools follow.
    func openChapter(holding reference: Int) {
        guard chapter?.verses.contains(where: { $0.id == reference }) != true else { return }
        moveToReference(reference)
    }

    /// Chooses a verse within the chapter already open.
    func focusVerse(_ reference: Int?) {
        selectedVerseReference = reference
        mirror()
    }

    /// Chooses the verse being read aloud, unless a note has the keyboard: the
    /// words being typed belong to the verse already chosen.
    func followSpokenVerse(_ reference: Int?, link: ReaderScrollLink) {
        guard let reference, reference != selectedVerseReference, !link.isSuspended else { return }
        focusVerse(reference)
    }

    // MARK: - Moving about

    var canNavigateBackward: Bool {
        guard let selectedBookNumber,
              let index = books.firstIndex(where: { $0.id == selectedBookNumber })
        else { return false }
        return selectedChapterNumber > 1 || index > books.startIndex
    }

    var canNavigateForward: Bool {
        guard let book = selectedBook,
              let index = books.firstIndex(where: { $0.id == book.id })
        else { return false }
        return selectedChapterNumber < book.chapterCount
            || index < books.index(before: books.endIndex)
    }

    /// The book before the one open, or after it, among the translation's.
    private func book(forward: Bool) -> LampTranslationBook? {
        guard let index = books.firstIndex(where: { $0.id == selectedBookNumber }) else { return nil }
        let next = index + (forward ? 1 : -1)
        return books.indices.contains(next) ? books[next] : nil
    }

    /// What Go's step pair and the toolbar's buttons move the reader by: its
    /// chapters, and past them its books, or the readings of a plan that is
    /// open. Off while a passage is being read in, whose book may not be
    /// settled yet.
    func steps(in plan: PlanReadingMode?) -> CommandPaletteWindows.Host.Steps {
        guard !isLoadingChapter, !isLoadingPlanReading else { return .init(plan == nil ? .chapter : .planReading, .init()) }
        guard let plan else {
            return .init(
                .chapter, .init(previous: canNavigateBackward, next: canNavigateForward),
                bibleBooks: .init(previous: book(forward: false) != nil, next: book(forward: true) != nil)
            )
        }
        return .init(.planReading, .init(
            previous: plan.reading(forward: false) != nil, next: plan.reading(forward: true) != nil
        ))
    }

    /// Takes the step `steps(in:)` offers, or none where it offers none.
    func step(forward: Bool, in plan: Binding<PlanReadingMode?>) {
        let ends = steps(in: plan.wrappedValue).ends
        guard forward ? ends.next : ends.previous else { return }
        guard let reading = plan.wrappedValue?.reading(forward: forward) else {
            return forward ? navigateForward() : navigateBackward()
        }
        plan.wrappedValue?.activeReadingID = reading.id
        openPlanReading(reading)
    }

    /// Opens the first chapter of the next book, or of the one before, where
    /// `steps(in:)` offers it.
    func stepBook(forward: Bool, in plan: PlanReadingMode?) {
        let books = steps(in: plan).bibleBooks
        guard forward ? books.next : books.previous, let book = book(forward: forward) else { return }
        selectBook(book.id)
    }

    var canGoBackInHistory: Bool { history.canGoBack }
    var canGoForwardInHistory: Bool { history.canGoForward }
    var recentLocations: [ReaderLocation] {
        Array(history.backStack.reversed().prefix(20))
    }

    var currentLocation: ReaderLocation? {
        guard let selectedTranslationID, let selectedBookNumber else { return nil }
        return ReaderLocation(
            translationID: selectedTranslationID,
            bookNumber: selectedBookNumber,
            chapterNumber: selectedChapterNumber,
            verseReference: selectedVerseReference
        )
    }

    /// The selected verse or the chapter's opening, as the main column's
    /// picker and the Bibles shelf switch translations.
    func switchTranslation(to id: String, reading page: LampChapter? = nil, in tab: ReaderWorkspace? = nil) {
        let destination = tab ?? self
        guard !LampExactID.same(destination.selectedTranslationID, id) else { return }
        // Companion settings are shared across tabs, so only trade columns in place.
        if destination === self, let model, let main = page?.translationID ?? selectedTranslationID {
            let companions = model.readerCompanions
            var ids = companions.translations(beside: main, in: model).map(\.id)
            if let slot = ids.firstIndex(where: { LampExactID.same($0, id) }) {
                ids[slot] = main
                companions.choose(ids)
            }
        }
        // While a chapter loads the page can still show the chapter just left.
        let current = page ?? chapter.flatMap {
            $0.book.id == selectedBookNumber && $0.number == selectedChapterNumber ? $0 : nil
        }
        if let reference = selectedVerseReference ?? current?.verses.first?.id {
            destination.moveToReference(reference, translationID: id, switchingTranslation: true)
        } else {
            let book = isBlank ? model?.selectedBookNumber : selectedBookNumber
            let number = isBlank ? model?.selectedChapterNumber ?? 1 : selectedChapterNumber
            destination.open(translationID: id, book: current?.book.id ?? book,
                             chapter: current?.number ?? number, verse: nil, replacingMissingBook: true)
        }
    }

    func selectTranslation(_ moduleID: String) {
        guard selectedTranslationID != moduleID || books.isEmpty else { return }
        selectedTranslationID = moduleID
        selectedBookNumber = nil
        selectedChapterNumber = 1
        selectedVerseReference = nil
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    func selectBook(_ bookNumber: Int) {
        guard selectedBookNumber != bookNumber || chapter == nil else { return }
        selectedBookNumber = bookNumber
        selectedChapterNumber = 1
        selectedVerseReference = nil
        record()
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    func selectChapter(_ chapterNumber: Int) {
        guard chapterNumber > 0, chapterNumber != selectedChapterNumber else { return }
        selectedChapterNumber = chapterNumber
        selectedVerseReference = nil
        record()
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    func selectPassage(translationID: String, bookNumber: Int, chapterNumber: Int) {
        guard !translationID.isEmpty, bookNumber > 0, chapterNumber > 0 else { return }
        if windowPlan.wrappedValue != nil {
            openHistoryLocation(ReaderLocation(
                translationID: translationID, bookNumber: bookNumber, chapterNumber: chapterNumber
            ))
            return
        }
        guard selectedTranslationID != translationID
                || selectedBookNumber != bookNumber
                || selectedChapterNumber != chapterNumber
        else { return }
        selectedTranslationID = translationID
        selectedBookNumber = bookNumber
        selectedChapterNumber = chapterNumber
        selectedVerseReference = nil
        record()
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    /// A blank tab has no translation of its own. A route can arrive
    /// before the tab has started, so the window supplies its library.
    func referenceTranslation(in model: LibraryModel?) -> String? {
        selectedTranslationID ?? model?.selectedTranslationID ?? model?.translations.first?.id
    }

    func readerLocation(for reference: Int, in model: LibraryModel) -> ReaderLocation? {
        guard let translationID = referenceTranslation(in: model) else {
            return nil
        }
        let components = LampBibleReferenceFormatter.components(of: reference)
        return ReaderLocation(
            translationID: translationID,
            bookNumber: components.book,
            chapterNumber: components.chapter,
            verseReference: reference
        )
    }

    /// Any passage chosen outside the page, including a link sent to the
    /// library's active reader.
    func openReference(_ reference: Int, translationID: String? = nil) {
        let target = planVerse(for: reference, in: windowPlan) ?? reference
        moveToReference(target, translationID: translationID)
    }

    /// The plan itself chose the reading, even where two readings overlap.
    func openPlanReading(_ reading: LampPlanReading) {
        resolveChapterStop(at: reading.startReference)
        moveToReference(reading.startReference)
    }

    /// A chapter's opening and the verse the plan uses to show it are one
    /// stop. Keep the verse for Forward, and keep a different verse selected
    /// on the page as the place Back should return to.
    private func resolveChapterStop(at start: Int) {
        guard let current = history.current, current.verseReference == nil,
              current.startReference == start,
              LampExactID.same(current.translationID, selectedTranslationID) else { return }
        let verse = selectedVerseReference ?? start
        let parts = LampBibleReferenceFormatter.components(of: verse)
        let place = ReaderLocation(
            translationID: current.translationID, bookNumber: parts.book,
            chapterNumber: parts.chapter, verseReference: verse
        )
        history = ReaderNavigationHistory(backStack: history.backStack, current: place,
                                          forwardStack: history.forwardStack, capacity: history.capacity)
    }

    /// `switchingTranslation`: the move changes which translation is read,
    /// so a book the new one lacks gives way to its nearest rather than a
    /// notice that it is missing.
    private func moveToReference(
        _ encodedReference: Int,
        translationID: String? = nil,
        switchingTranslation: Bool = false
    ) {
        let parts = LampBibleReferenceFormatter.components(of: encodedReference)
        let translation = translationID ?? referenceTranslation(in: model)
        open(
            translationID: translation,
            book: parts.book,
            chapter: parts.chapter,
            verse: encodedReference,
            replacingMissingBook: switchingTranslation
        )
        // A switch is recorded once its load has settled the book, so back
        // never returns to a place the new translation doesn't have.
        if !switchingTranslation { record() }
    }

    func navigateBackward() {
        guard let selectedBookNumber,
              let index = books.firstIndex(where: { $0.id == selectedBookNumber })
        else { return }
        if selectedChapterNumber > 1 {
            selectedChapterNumber -= 1
        } else if index > books.startIndex {
            let previous = books[books.index(before: index)]
            self.selectedBookNumber = previous.id
            selectedChapterNumber = previous.chapterCount
        } else {
            return
        }
        selectedVerseReference = nil
        record()
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    func navigateForward() {
        guard let selectedBookNumber,
              let index = books.firstIndex(where: { $0.id == selectedBookNumber })
        else { return }
        let book = books[index]
        if selectedChapterNumber < book.chapterCount {
            selectedChapterNumber += 1
        } else if index < books.index(before: books.endIndex) {
            let next = books[books.index(after: index)]
            self.selectedBookNumber = next.id
            selectedChapterNumber = 1
        } else {
            return
        }
        selectedVerseReference = nil
        record()
        replacesMissingBook = false
        loadBooksAndChapter()
    }

    /// Goes back to the passage before in this tab's history, or forward
    /// again, and has `select` bring the Reader up to show it. With nowhere
    /// to go, the window stays where it is.
    func goThroughHistory(forward: Bool, in plan: Binding<PlanReadingMode?>, select: (LibrarySection) -> Void) {
        guard let location = forward ? history.goForward() : history.goBack() else { return }
        show(location, in: plan)
        select(.reader)
    }

    func openHistoryLocation(_ location: ReaderLocation) {
        openHistoryLocation(location, in: windowPlan)
    }

    func openHistoryLocation(_ location: ReaderLocation, in plan: Binding<PlanReadingMode?>) {
        show(location, in: plan)
        record()
    }

    private func show(_ location: ReaderLocation, in plan: Binding<PlanReadingMode?>) {
        let verse = planVerse(for: location.startReference, in: plan)
        open(translationID: location.translationID, book: location.bookNumber,
             chapter: location.chapterNumber, verse: verse ?? location.verseReference)
        // A tab brought back into the plan may still hold a chapter-only stop.
        if let verse { resolveChapterStop(at: verse) }
    }

    /// The window draws its active reading ahead of the tab's chapter.
    /// Leave the plan for a passage outside it. Inside, choose the reading
    /// now and give the page a verse to scroll to even for a whole chapter.
    private func planVerse(for start: Int, in plan: Binding<PlanReadingMode?>) -> Int? {
        guard let mode = plan.wrappedValue else { return nil }
        guard let reading = mode.reading(containing: start) else {
            plan.wrappedValue = nil
            return nil
        }
        if reading.id != mode.activeReadingID {
            plan.wrappedValue?.activeReadingID = reading.id
        }
        return start
    }

    /// Goes to a tab's place. Changing tabs is not a move to record: back
    /// retraces where this window was taken, not which tabs were chosen.
    func openTab(at location: ReaderLocation) {
        apply(location)
    }

    func clearHistory() {
        objectWillChange.send()
        history.clear(keeping: currentLocation)
    }

    /// Goes to a place without recording it, for history, which is already
    /// holding the record.
    private func apply(_ location: ReaderLocation) {
        open(
            translationID: location.translationID,
            book: location.bookNumber,
            chapter: location.chapterNumber,
            verse: location.verseReference
        )
    }

    private func record() {
        guard let location = currentLocation else { return }
        history.visit(location)
    }

    /// The stop the tab is at becomes where it has landed (`keepsStop`).
    private func moveStop() {
        keepsStop = false
        guard let place = currentLocation, history.current?.bookNumber != place.bookNumber
                || history.current?.chapterNumber != place.chapterNumber else { return }
        history = ReaderNavigationHistory(backStack: history.backStack, current: place,
                                          forwardStack: history.forwardStack, capacity: history.capacity)
    }

    /// Tells the library where this window is, when it is the one being used.
    ///
    /// Windows that are not readers — the writing editor, Slide Studio — ask
    /// the library for the current verse, and there is no answer in the data
    /// once several readers disagree. The answer is the reader last used, so
    /// each move reports itself.
    /// Tells the library where this reader is, if it is the one the library
    /// follows. A tab out of sight, or a window behind, finishing a read must
    /// not move the library: its chapter and selection are what the study
    /// pane shows and what a highlight is written against.
    private func mirror() {
        // A new tab has no place to give: the library keeps the last one.
        guard let model, model.activeReader === self, !isBlank, let selectedTranslationID else { return }
        model.adoptActiveReader(
            translationID: selectedTranslationID,
            book: selectedBookNumber,
            chapter: selectedChapterNumber,
            verse: selectedVerseReference,
            books: books,
            contents: contents,
            isCurrent: contentsRevision == model.chapterRevision
        )
    }

    /// Makes this the reader the library follows, and tells it where it is.
    /// Where the library has changed since this window read its chapter, the
    /// chapter is read again under the page: only the reader the library
    /// follows is told of a change.
    func becomeActive(in model: LibraryModel) {
        model.activeReader = self
        guard self.model != nil, !isBlank, selectedTranslationID != nil,
              contentsRevision != model.chapterRevision else { return mirror() }
        loadBooksAndChapter(inPlace: true)
    }

    /// Reads this workspace's chapter again, for when the library beneath it
    /// has changed — a highlight made, a note written, a module installed.
    func reload() {
        recentChapters.removeAll()
        guard !isBlank else { return }
        loadBooksAndChapter()
    }

    /// Reads this workspace's chapter again without the loading state, and
    /// tells the library where it is: for a kept tab shown again, which may
    /// have missed a change while out of sight. Only a change is published.
    func refreshQuietly() {
        guard !isBlank else { return }
        // A chat can bring this tab forward while another tab's plan is open.
        if let location = currentLocation, let verse = planVerse(for: location.startReference, in: windowPlan) {
            if selectedVerseReference != verse { selectedVerseReference = verse }
            resolveChapterStop(at: verse)
        }
        loadBooksAndChapter()
    }

    /// The installed translations have changed. A window behind leaves one
    /// that was removed now, rather than once it comes forward.
    func translationsChanged() {
        guard let model, !isBlank, let selectedTranslationID,
              model.hasRemoved(selectedTranslationID) else { return }
        loadBooksAndChapter()
    }

    /// Goes from a translation that has been removed to `next`, at the same
    /// place, here and in Back and Forward.
    private func leave(_ removed: String, for next: String) {
        selectedTranslationID = next
        // A plan's page stays on its reading, and says so where `next` lacks
        // the book. A switch under way is still one, and is recorded.
        if !replacesMissingBook, windowPlan.wrappedValue == nil {
            replacesMissingBook = true
            keepsStop = true
        }
        func renamed(_ stop: ReaderLocation) -> ReaderLocation {
            guard LampExactID.same(stop.translationID, removed) else { return stop }
            return ReaderLocation(translationID: next, bookNumber: stop.bookNumber,
                                  chapterNumber: stop.chapterNumber, verseReference: stop.verseReference)
        }
        history = ReaderNavigationHistory(
            backStack: history.backStack.map(renamed), current: history.current.map(renamed),
            forwardStack: history.forwardStack.map(renamed), capacity: history.capacity
        )
    }

    /// `inPlace` reads again the place on screen, which stays as it is, with
    /// no loading state, until the read is in. `notFound`: a read has just
    /// found that the translation isn't here (`LibraryModel.hasRemoved`).
    private func loadBooksAndChapter(inPlace: Bool = false, notFound: Bool = false) {
        // Anything read is a passage chosen: a new tab becomes an ordinary one.
        if isBlank { isBlank = false }
        var inPlace = inPlace
        // Every way to a place comes through here, so a tab, a stop in Back
        // or a link in a translation since removed is read in another too.
        if let model, let removed = selectedTranslationID, model.hasRemoved(removed, notFound: notFound) {
            guard let next = model.translationToOpen() else {
                // Nothing to read, and nothing wrong. The place is kept for
                // the next translation installed.
                chapterTask?.cancel()
                if missingBook != nil { missingBook = nil }
                if !books.isEmpty { books = [] }
                if contents != .empty { contents = .empty }
                contentsRevision = model.chapterRevision
                if isLoadingChapter { isLoadingChapter = false }
                model.markInitialContentLoaded()
                return
            }
            leave(removed, for: next)
            inPlace = false
        }
        let replacesMissingBook = replacesMissingBook
        // Asked again below, for the book now wanted.
        if !inPlace, missingBook != nil { missingBook = nil }
        guard let model, let translationID = selectedTranslationID else {
            contents = .empty
            mirror()
            return
        }
        chapterTask?.cancel()
        if inPlace {
            // Nothing to show before the read is in.
        } else if let book = selectedBookNumber,
           let recent = recentChapters.chapter(translationID: translationID, book: book, chapter: selectedChapterNumber) {
            // Shown at once, and read again below without the loading state:
            // the text cannot have changed, but what is marked on it may have.
            if books != recent.books { books = recent.books }
            if contents != recent.contents { contents = recent.contents }
            contentsRevision = recent.revision
            if isLoadingChapter { isLoadingChapter = false }
        } else if !isLoadingChapter {
            isLoadingChapter = true
        }
        // Where this window is, before what it is reading arrives: a move
        // should reach the rest of the app at once, not a chapter later. Not
        // a switch's, whose book is not settled until its books are read.
        if !replacesMissingBook { mirror() }
        chapterTask = Task {
            var revision = model.chapterRevision
            defer {
                if !Task.isCancelled {
                    if isLoadingChapter { isLoadingChapter = false }
                    model.markInitialContentLoaded()
                }
            }
            do {
                let loadedBooks = try await model.library.translationBooks(moduleID: translationID)
                guard !Task.isCancelled, selectedTranslationID == translationID else { return }
                if books != loadedBooks { books = loadedBooks }
                var book = loadedBooks.first { $0.id == selectedBookNumber }
                if book == nil, let requested = selectedBookNumber {
                    guard replacesMissingBook else {
                        // Said, not replaced: back and history still hold
                        // the place asked for.
                        if missingBook != requested { missingBook = requested }
                        if contents != .empty { contents = .empty }
                        contentsRevision = revision
                        mirror()
                        return
                    }
                    // Core's rule, the phone's too: the same testament's first
                    // book, else the first, at chapter 1.
                    let landing = LampTranslationCoverage.landing(
                        book: requested,
                        chapter: selectedChapterNumber,
                        chapterCounts: Dictionary(
                            loadedBooks.map { ($0.id, $0.chapterCount) }, uniquingKeysWith: { first, _ in first })
                    )
                    book = landing.flatMap { place in loadedBooks.first { $0.id == place.book } }
                    if let landing, selectedChapterNumber != landing.chapter { selectedChapterNumber = landing.chapter }
                    // The verse chosen was in the book that isn't here.
                    if selectedVerseReference != nil { selectedVerseReference = nil }
                }
                if missingBook != nil { missingBook = nil }
                book = book ?? loadedBooks.first
                if selectedBookNumber != book?.id { selectedBookNumber = book?.id }
                guard let book else {
                    contents = .empty
                    return
                }
                let chapter = min(max(selectedChapterNumber, 1), book.chapterCount)
                if selectedChapterNumber != chapter {
                    selectedChapterNumber = chapter
                    // The verse chosen was in the chapter that isn't here.
                    if replacesMissingBook, selectedVerseReference != nil { selectedVerseReference = nil }
                }
                if replacesMissingBook {
                    // The switch is settled: recorded and told where it landed.
                    self.replacesMissingBook = false
                    if keepsStop { moveStop() } else { record() }
                    mirror()
                } else if history.current == nil {
                    // A first launch's, whose book wasn't known until now.
                    record()
                }

                var read = ReaderChapterContents.empty
                repeat {
                    // A highlight or note saved while the chapter was being
                    // read may not be in it, and taking the read would hide
                    // it: the chapter is read again.
                    revision = model.chapterRevision
                    read = try await model.chapterContents(
                        translationID: translationID,
                        book: book.id,
                        chapter: selectedChapterNumber
                    )
                    try await Self.afterReadingChapter?()
                } while !Task.isCancelled && revision != model.chapterRevision
                // The window may have moved on while this was being read.
                // Showing it then would put one chapter's highlights over
                // another chapter's words.
                guard !Task.isCancelled,
                      selectedTranslationID == translationID,
                      selectedBookNumber == book.id,
                      read.chapter?.number == selectedChapterNumber
                else { return }
                recentChapters.keep(read, books: loadedBooks, translationID: translationID, revision: revision)
                // Only a change is published: a chapter shown from the recent
                // ones and read again unchanged would otherwise lay the whole
                // passage out a second time.
                if contents != read { contents = read }
                contentsRevision = revision
                // Highlights and notes go to the library, keyed by verse
                // reference, which is unique across the Bible: one made in
                // either window is then seen by both, and by the window that
                // made it without reading the chapter again.
                // Only from the reader the library follows, as `mirror()`:
                // the library keeps one translation's highlights for a
                // chapter, and a tab out of sight on the same chapter in
                // another translation must not swap them for its own.
                if model.activeReader === self { model.absorbChapterContents(read) }
                mirror()
            } catch {
                guard !Task.isCancelled else { return }
                // Removed since the library was last read, as by a sync that
                // is still going: not an error, once there is another to read.
                if case LampLibraryError.moduleNotFound = error, model.hasRemoved(translationID, notFound: true) {
                    loadBooksAndChapter(notFound: true)
                    return
                }
                model.errorMessage = error.localizedDescription
                contents = .empty
                contentsRevision = revision
                // A switch that failed is settled as it stands, and the
                // library told, as any other move would have told it at once.
                if replacesMissingBook {
                    self.replacesMissingBook = false
                    mirror()
                }
            }
        }
    }
}

/// The chapters a window read last, most recent last, a few at most.
@MainActor
final class ReaderRecentChapters {
    private struct Entry {
        let translationID: String
        let books: [LampTranslationBook]
        let contents: ReaderChapterContents
        let revision: Int
    }

    /// Enough for the tabs most people keep open; each holds a chapter's
    /// text and what is marked on it.
    static let capacity = 8
    private var entries: [Entry] = []

    func chapter(translationID: String, book: Int, chapter: Int)
        -> (books: [LampTranslationBook], contents: ReaderChapterContents, revision: Int)? {
        entries.last { entry in
            entry.translationID == translationID
                && entry.contents.chapter?.book.id == book
                && entry.contents.chapter?.number == chapter
        }.map { ($0.books, $0.contents, $0.revision) }
    }

    func keep(_ contents: ReaderChapterContents, books: [LampTranslationBook], translationID: String, revision: Int) {
        guard let read = contents.chapter else { return }
        entries.removeAll { entry in
            entry.translationID == translationID
                && entry.contents.chapter?.book.id == read.book.id
                && entry.contents.chapter?.number == read.number
        }
        entries.append(Entry(translationID: translationID, books: books, contents: contents, revision: revision))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    func removeAll() { entries.removeAll() }

    /// The chapters read lately, the latest first, for a new tab to offer.
    var places: [ReaderLocation] {
        entries.reversed().compactMap { entry in
            entry.contents.chapter.map { chapter in
                ReaderLocation(
                    translationID: entry.translationID,
                    bookNumber: chapter.book.id,
                    chapterNumber: chapter.number
                )
            }
        }
    }
}

/// Where each of a window's tabs was scrolled.
///
/// Choosing a tab used to open its chapter as a jump from search does,
/// scrolling to its selected verse with an animation, so every switch moved
/// the page. Each tab now goes back to the exact offset it was left at, and
/// so does the window's open tab when the app is opened again.
///
/// A plain class: nothing observes it, so scrolling invalidates nothing. The
/// offset is the reader's own scroll view's, read from it and given back to
/// it, so no coordinate is converted. It is put back during the layout that
/// sizes the passage, before the passage is first drawn; put back after,
/// the page showed at its top for a frame and then jumped.
@MainActor
final class ReaderScrollMemory {
    private struct Place: Codable {
        /// The passage the offset was taken in: an offset means nothing in
        /// another chapter.
        let passage: String
        let y: Double
    }

    private struct Pending {
        let place: Place
        let asked: Date
        /// When its passage first appeared. A launch can take seconds to
        /// show a chapter; only once it is there does the wait begin.
        var seen: Date?
    }

    private let defaults: UserDefaults
    /// The reader and the study pane keep separate offsets.
    private let keyPrefix: String
    private weak var scrollView: NSScrollView?
    private var scrollPassage: String?
    private var places: [UUID: Place] = [:]
    private var pending: Pending?
    private var pinPassage: String?
    /// The tab the reader is showing, whose place a settled scroll records.
    private var currentTab: UUID?

    /// The pin and each entry reachable by Back have their own offsets.
    func selectPin(_ passage: String?) {
        guard pinPassage != passage else { return }
        saveCurrent()
        scrollView = nil
        pinPassage = passage
        pending = nil
        if let currentTab, passage != nil { prepare(tab: currentTab) }
    }

    private func pins(for tab: UUID) -> [Place] {
        guard let data = defaults.data(forKey: key(for: tab) + ".pins") else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: data)) ?? []
    }

    init(defaults: UserDefaults? = nil, keyPrefix: String = "reader.tabs.scroll.") {
        self.defaults = defaults ?? ReaderScrollMemory.store
        self.keyPrefix = keyPrefix
    }

    /// Offsets are kept apart from the app's settings. Written to those,
    /// each tab switch woke every view that reads a setting, measured at a
    /// tenth of a switch on the owner's Mac.
    static let store = UserDefaults(suiteName: (Bundle.main.bundleIdentifier ?? "Lamp") + ".scroll-positions")
        ?? .standard

    /// The reader's scroll view, from inside the passage it is showing.
    func register(_ scrollView: NSScrollView, passage: String) {
        self.scrollView = scrollView
        scrollPassage = passage
        if pending?.place.passage == passage, pending?.seen == nil { pending?.seen = Date() }
    }

    /// Notes where a tab is scrolled: the tab being left, or the one being
    /// read when its scrolling settles. Kept across launches.
    func save(tab: UUID) {
        // Not while a tab is being put back: the passage is still at the top
        // it opened at, which is not where anyone left it.
        if let pending, !isStale(pending) { return }
        guard let scrollView, let scrollPassage else { return }
        let place = Place(passage: scrollPassage, y: scrollView.contentView.bounds.origin.y)
        if let pinPassage {
            guard scrollPassage == pinPassage else { return }
            savePin(place, tab: tab)
            return
        }
        guard places[tab]?.passage != place.passage || places[tab]?.y != place.y else { return }
        places[tab] = place
        if let data = try? JSONEncoder().encode(place) {
            defaults.set(data, forKey: key(for: tab))
        }
    }

    private func savePin(_ place: Place, tab: UUID) {
        var saved = pins(for: tab)
        guard saved.first?.passage != place.passage || saved.first?.y != place.y else { return }
        saved.removeAll { $0.passage == place.passage }
        saved.insert(place, at: 0)
        if let data = try? JSONEncoder().encode(Array(saved.prefix(LampStudyPane.backLimit + 1))) {
            defaults.set(data, forKey: key(for: tab) + ".pins")
        }
    }

    /// WebKit answers after the pane may already be showing another pin.
    @MainActor struct WritingPin {
        let memory: ReaderScrollMemory
        let tab: UUID
        let passage: String

        var readKey: String { "scroll.\(tab).\(passage)" }

        var offset: Double? {
            guard memory.currentTab == tab, memory.pinPassage == passage else { return nil }
            memory.pending = nil
            return memory.pins(for: tab).first { $0.passage == passage }?.y
        }

        func save(_ y: Double) {
            guard memory.currentTab == tab else { return }
            memory.savePin(Place(passage: passage, y: y), tab: tab)
        }
    }

    func writingPin(passage: String) -> WritingPin? {
        guard let currentTab, passage == pinPassage else { return nil }
        return WritingPin(memory: self, tab: currentTab, passage: passage)
    }

    /// Records the open tab's place once a scroll has settled, so quitting
    /// — or a crash — keeps it.
    func saveCurrent() {
        if let currentTab { save(tab: currentTab) }
    }

    /// Makes `tab` the one a settled scroll is noted for, with nothing to put
    /// back: a tab opened at a place asked for, not where it was left.
    func track(tab: UUID) {
        currentTab = tab
        pending = nil
    }

    /// A fresh link takes precedence over the offset saved for this tab.
    func cancelRestore() {
        pending = nil
    }

    /// Readies a tab being shown to go back to where it was left: chosen in
    /// the bar, or opened with the window. False when it has no place yet.
    @discardableResult
    func prepare(tab: UUID) -> Bool {
        currentTab = tab
        pending = place(of: tab).map { Pending(place: $0, asked: Date()) }
        return pending != nil
    }

    /// A new workspace reads its offsets from the shared store, including
    /// those for pins in the study pane's Back history.
    func copyOffsets(from source: UUID, to copy: UUID) {
        for suffix in ["", ".pins"] {
            if let data = defaults.data(forKey: key(for: source) + suffix) {
                defaults.set(data, forKey: key(for: copy) + suffix)
            }
        }
    }

    func forget(tab: UUID) {
        if currentTab == tab { currentTab = nil }
        defaults.removeObject(forKey: key(for: tab) + ".pins")
        places[tab] = nil
        defaults.removeObject(forKey: key(for: tab))
    }

    #if DEBUG || LAMP_MEASURE
    /// How far down its passage the page is.
    var offset: CGFloat? { scrollView?.contentView.bounds.minY }
    #endif

    /// Whether `passage` is about to be put back where it was left, so the
    /// reader should not scroll it anywhere itself.
    func isRestoring(_ passage: String) -> Bool {
        guard let pending, !isStale(pending) else { return false }
        return pending.place.passage == passage
    }

    /// Puts the passage back where it was left, once its scroll view is
    /// there and laid out. Asked at each layout until it happens; given up
    /// a moment after the passage appears, so a late layout never jumps the
    /// page.
    func restoreIfReady(passage: String) {
        guard let current = pending, current.place.passage == passage, scrollPassage == passage,
              let scrollView, let document = scrollView.documentView else { return }
        guard !isStale(current) else {
            pending = nil
            return
        }
        // Not until the passage has laid out: before, there is nothing to
        // scroll. A passage now shorter (a wider window) stops at its end.
        let clip = scrollView.contentView
        guard document.frame.height > clip.bounds.height else {
            if document.frame.height > 0 { pending = nil }
            return
        }
        pending = nil
        let bottom = max(document.frame.height - clip.bounds.height, 0)
        let y = min(CGFloat(current.place.y), bottom)
        guard clip.bounds.origin.y != y else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The same, for whatever passage the scroll view is showing: after a
    /// switch between two tabs on one chapter, which lays nothing out anew.
    func restoreIfReady() {
        if let scrollPassage { restoreIfReady(passage: scrollPassage) }
    }

    private func place(of tab: UUID) -> Place? {
        if let pinPassage { return pins(for: tab).first { $0.passage == pinPassage } }
        if let place = places[tab] { return place }
        guard let data = defaults.data(forKey: key(for: tab)),
              let place = try? JSONDecoder().decode(Place.self, from: data) else { return nil }
        places[tab] = place
        return place
    }

    private func isStale(_ pending: Pending) -> Bool {
        if let seen = pending.seen { return Date().timeIntervalSince(seen) > 1.5 }
        return Date().timeIntervalSince(pending.asked) > 30
    }

    private func key(for tab: UUID) -> String { keyPrefix + tab.uuidString }
}

/// A scroll view, handed to a `ReaderScrollMemory` from inside the content it
/// scrolls, which then puts a chosen tab back where it was left as soon as
/// that content has laid out, and notes where it is each time a scroll by
/// hand ends. `passage` names the content, so an offset is only ever put
/// back on what it was taken from.
struct ScrollMemoryLink: NSViewRepresentable {
    let memory: ReaderScrollMemory
    let passage: String

    func makeNSView(context: Context) -> LinkView {
        let view = LinkView()
        view.memory = memory
        view.passage = passage
        return view
    }

    // Runs on every update of the view around it: it only notes the passage.
    func updateNSView(_ view: LinkView, context: Context) {
        if view.passage != passage { view.passage = passage }
    }

    final class LinkView: NSView {
        weak var memory: ReaderScrollMemory?
        var passage = ""
        private weak var observed: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let scrollView = enclosingScrollView else { return }
            memory?.register(scrollView, passage: passage)
            observe(scrollView)
        }

        override func layout() {
            super.layout()
            if let scrollView = enclosingScrollView { memory?.register(scrollView, passage: passage) }
            // In this layout, before the content is first drawn: put back
            // after it, the page showed at its top for a frame and jumped.
            memory?.restoreIfReady(passage: passage)
            // And once more after the pass, for content whose document was
            // not yet its full height when this view was laid out.
            let passage = passage
            DispatchQueue.main.async { [weak self] in
                self?.memory?.restoreIfReady(passage: passage)
            }
        }

        /// A scroll by hand that has ended is where the tab now is.
        private func observe(_ scrollView: NSScrollView) {
            guard observed !== scrollView else { return }
            if let observed {
                NotificationCenter.default.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: observed)
            }
            observed = scrollView
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView
            )
        }

        @objc private func scrollEnded() {
            memory?.saveCurrent()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A window's reader tabs that are kept laid out, so choosing one again
/// shows it at once rather than laying its chapter out anew, which took
/// about a quarter of a second (owner, 2026-11-12: "far too laggy").
///
/// One `ReaderWorkspace` per kept tab; the window's reader is the current
/// one's (`current`), and this object passes on the current one's changes
/// to the window that observes it. Kept tabs out of sight are frozen by the
/// reader's own gate for being hidden (`TranslationReaderView ==`).
///
/// Bounded three ways, as browsers bound background tabs:
/// - at most `capacity` kept, the most recently shown;
/// - one not shown for `unseenLimit` is let go when a tab is next chosen;
/// - all but the current are let go when the system warns that memory is
///   short, and when the installed translations change.
/// A tab whose pane holds unsaved notes is kept through all three, since
/// letting it go would lose them. Only closing the tab lets it go.
///
/// A tab let go opens again as any tab did before: its chapter read (from
/// the recent ones where it can be), at the place it was scrolled to.
@MainActor
final class ReaderTabPool: ObservableObject {
    static let capacity = 8
    static let unseenLimit: TimeInterval = 24 * 60 * 60

    /// The window's reader: the current tab's.
    private(set) var current: ReaderWorkspace
    @Published private(set) var currentID: UUID
    /// The kept tabs, least recently shown first.
    @Published private(set) var keptIDs: [UUID]
    private var workspaces: [UUID: ReaderWorkspace]
    /// Only the bounded navigation stacks of released, still-open tabs.
    private var histories: [UUID: ReaderNavigationHistory] = [:]
    /// Each kept tab's study pane, kept with it, so its entry, its scroll
    /// and the pane's own state are there when it is shown again.
    private var studyPanes: [UUID: StudyPaneState]
    private let studyRecents = StudyPaneRecents(capacity: 24)
    private let studyRecentAnalyses = StudyPaneRecents(capacity: 4)
    private let studyRecentArticles = StudyPaneRecents(capacity: 4)
    private var lastShown: [UUID: Date] = [:]
    /// The size each kept tab was laid out at when it was hidden, so a
    /// window resized meanwhile lays out only the tab on screen.
    private(set) var hiddenSizes: [UUID: CGSize] = [:]
    /// The reader's size as last drawn, noted (not published) by the view.
    var liveSize: CGSize = .zero
    let recentChapters = ReaderRecentChapters()
    private var forwarding: AnyCancellable?
    private var pressure: DispatchSourceMemoryPressure?

    /// How often another tab has come on screen.
    private(set) var changes = 0

    /// What each tab's pane counts its saves and its pages' reads in.
    private let pendingWrites: LampPendingWrites
    private let pageReads: PageReleaseReads

    init(pendingWrites: LampPendingWrites = .shared, pageReads: PageReleaseReads = .shared) {
        (self.pendingWrites, self.pageReads) = (pendingWrites, pageReads)
        let id = UUID()
        let workspace = ReaderWorkspace(recentChapters: recentChapters)
        current = workspace
        currentID = id
        keptIDs = [id]
        workspaces = [id: workspace]
        studyPanes = [:]
        lastShown[id] = Date()
        studyPanes[id] = newStudyPane()
        forward()
        watchMemoryPressure()
    }

    func workspace(for tab: UUID) -> ReaderWorkspace? { workspaces[tab] }
    func studyPane(for tab: UUID) -> StudyPaneState? { studyPanes[tab] }
    /// The window's study pane: the current tab's.
    var currentStudyPane: StudyPaneState { studyPanes[currentID] ?? newStudyPane() }

    private func newStudyPane() -> StudyPaneState {
        let pane = StudyPaneState(recents: studyRecents, recentAnalyses: studyRecentAnalyses, recentArticles: studyRecentArticles)
        (pane.pendingWrites, pane.pageReads) = (pendingWrites, pageReads)
        return pane
    }

    /// Names the workspace the window started with after the tab it turns
    /// out to be showing, once the window's tabs have been read.
    func claimFirst(for tab: UUID, plan: Binding<PlanReadingMode?>) {
        current.windowPlan = plan
        guard tab != currentID else { return }
        workspaces[tab] = workspaces.removeValue(forKey: currentID)
        studyPanes[tab] = studyPanes.removeValue(forKey: currentID)
        lastShown[tab] = lastShown.removeValue(forKey: currentID)
        keptIDs = keptIDs.map { $0 == currentID ? tab : $0 }
        currentID = tab
    }

    /// Makes `tab` the one on screen: kept, it is shown as it was left;
    /// otherwise it gets a workspace of its own, returned as `isNew` for the
    /// window to open at the tab's place.
    @discardableResult
    func show(_ tab: UUID, now: Date = Date()) -> (workspace: ReaderWorkspace, isNew: Bool) {
        if tab != currentID { hiddenSizes[currentID] = liveSize }
        hiddenSizes[tab] = nil
        let isNew = workspaces[tab] == nil
        let workspace = workspaces[tab] ?? ReaderWorkspace(recentChapters: recentChapters)
        if isNew { workspace.historyToRestore = histories.removeValue(forKey: tab) }
        workspace.windowPlan = current.windowPlan
        workspaces[tab] = workspace
        if studyPanes[tab] == nil { studyPanes[tab] = newStudyPane() }
        if tab != currentID {
            changes += 1
            studyPanes[currentID]?.isOnScreen = false
            // Its note's page may hold typing it hasn't reported. The tab is
            // kept until the page has answered.
            studyPanes[currentID]?.readNotePages()
            workspaces[currentID]?.isOnScreen = false
        }
        studyPanes[tab]?.isOnScreen = true
        workspace.isOnScreen = true
        lastShown[tab] = now
        current = workspace
        currentID = tab
        var order = keptIDs.filter { $0 != tab }
        order.append(tab)
        // Let go of what has not been looked at for a day, then of the
        // longest unseen beyond the cap. Never the one being shown.
        let stale = order.filter { id in
            canLetGo(id) && now.timeIntervalSince(lastShown[id] ?? now) > Self.unseenLimit
        }
        stale.forEach(release)
        order.removeAll { stale.contains($0) }
        while order.count > Self.capacity, let index = order.firstIndex(where: canLetGo) {
            release(order.remove(at: index))
        }
        keptIDs = order
        forward()
        objectWillChange.send()
        return (workspace, isNew)
    }

    /// Forgets a tab that has been closed.
    func close(_ tab: UUID) {
        guard tab != currentID else { return }
        release(tab)
        histories[tab] = nil
        keptIDs.removeAll { $0 == tab }
    }

    /// Lets go of every kept tab but the one on screen and any holding unsaved notes.
    func releaseHidden() {
        let hidden = keptIDs.filter(canLetGo)
        guard !hidden.isEmpty else { return }
        hidden.forEach(release)
        keptIDs.removeAll { hidden.contains($0) }
    }

    private func canLetGo(_ tab: UUID) -> Bool {
        tab != currentID && studyPanes[tab]?.holdsUnsavedNotes != true
    }

    /// Keep the tab's place and history without keeping its page.
    private func release(_ tab: UUID) {
        if let workspace = workspaces[tab] {
            workspace.scrollMemory.save(tab: tab)
            let history = workspace.historyToRestore ?? workspace.history
            if history.canGoBack || history.canGoForward { histories[tab] = history }
        }
        studyPanes[tab]?.scrollMemory.save(tab: tab)
        workspaces[tab] = nil
        studyPanes[tab] = nil
        lastShown[tab] = nil
        hiddenSizes[tab] = nil
    }

    /// The window observes this pool, so the current workspace's changes are
    /// passed on as the pool's own. The others', out of sight, are not.
    private func forward() {
        forwarding = current.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.releaseHidden() }
        }
        source.resume()
        pressure = source
    }

    deinit { pressure?.cancel() }
}

/// A window's tabs on an offered module, which wait, saved but unseen, while
/// it isn't held. Once it is, they go back after the window's other tabs, and
/// the tab being read stays the one being read.
struct WaitingReaderTabs {
    /// An offered module has come, and its tabs are not back yet.
    private(set) var areDue = false

    mutating func translationsChanged(from before: [String], to now: [String]) {
        if LampOfferedModule.all.contains(where: { !$0.isHeld(among: before) && $0.isHeld(among: now) }) {
            areDue = true
        }
    }

    /// Returns the tabs put back. A tab still opening has no place yet, and
    /// would be dropped for it, so while there is one they stay due: ask
    /// again as the window's tabs change.
    mutating func putBack(in tabs: inout ReaderTabCollection, holding translationIDs: [String]) -> [UUID] {
        guard areDue, tabs.tabs.allSatisfy({ $0.isBlank || $0.location != nil }) else { return [] }
        areDue = false
        let open = Set(tabs.tabs.map(\.id))
        // An open tab stays, whatever has become of its translation.
        let reading = tabs.tabs.compactMap { $0.location?.translationID }
        tabs.restoreAvailableLocations(translationIDs: Set(translationIDs + reading), fallbackLocation: nil)
        return tabs.tabs.map(\.id).filter { !open.contains($0) }
    }
}

/// A tab or a window saves its notes as it closes, and stays where one can't be saved.
extension ReaderTabPool {
    /// Each kept tab's pane and the verse it is on, the tab on screen first: its note is the one to show.
    var notePanes: [(tab: UUID, pane: StudyPaneState, verse: Int?)] {
        ([currentID] + keptIDs.filter { $0 != currentID }).compactMap { tab in
            studyPane(for: tab).map { (tab, $0, workspace(for: tab)?.selectedVerseReference) }
        }
    }

    /// Runs `close` once the tab's notes are saved, or `keep` with its pane
    /// and a note that closing would lose. At once, unless there is a note to
    /// save, a page has yet to hand over its words or a save is on its way.
    func closeKeepingNotes(
        _ tab: UUID, model: LibraryModel, close: @escaping () -> Void,
        keep: @escaping (StudyPaneState, NoteDraftKey) -> Void
    ) {
        guard let pane = studyPane(for: tab) else { return close() }
        NotesClosing.save([(pane, workspace(for: tab)?.selectedVerseReference)], for: .closing, model: model) { [weak self] lost in
            // Closed meanwhile.
            guard self?.studyPane(for: tab) === pane else { return }
            if let note = lost.first { keep(pane, note.draft.key) } else { close() }
        }
    }

    /// Whether the window can close, as far as is known at once: nothing in
    /// any of its tabs has to be saved. Its tabs' notes are saved together, as
    /// they go together. `closeLater` runs where everything is saved only later,
    /// and not once another tab has been shown: a tab asked already can be
    /// typed in again, and a new one was never asked. `keep` runs for the
    /// first note that would be lost.
    func canCloseWindow(
        model: LibraryModel, closeLater: @escaping () -> Void,
        keep: @escaping (UUID, StudyPaneState, NoteDraftKey) -> Void
    ) -> Bool {
        var isAsking = true, isClear = false
        let asked = changes, panes = notePanes
        NotesClosing.save(panes.map { ($0.pane, $0.verse) }, for: .closing, model: model) { [weak self] lost in
            guard self?.changes == asked else { return }
            if let note = lost.first, let tab = panes.first(where: { $0.pane === note.pane })?.tab {
                keep(tab, note.pane, note.draft.key)
            } else if isAsking {
                isClear = true
            } else {
                closeLater()
            }
        }
        isAsking = false
        return isClear
    }
}

/// Each kept reader tab in an AppKit hosting view of its own, the one on
/// screen shown and the rest hidden at the AppKit level.
///
/// Kept in the window's own SwiftUI tree, a tab out of sight was still part
/// of every layout pass, and showing it again re-ran its body and laid its
/// chapter out again: a switch cost as much as reading the chapter afresh.
/// A hidden NSView is left out of layout and drawing altogether, so showing
/// a kept tab is showing a view that is already laid out.
///
/// The tab on screen is handed its view on every update, as the reader
/// always was, except in the frame it is chosen; a tab going out of sight
/// is left alone until it is shown again.
struct ReaderTabHosts: NSViewRepresentable {
    let keptIDs: [UUID]
    let currentID: UUID
    /// A tab's view. Only the tab on screen is handed its view: one going
    /// out of sight is left as it was, since the window stops what a tab
    /// leaving should stop (`showReaderTab`).
    let content: (_ tab: UUID) -> AnyView

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ container: Container, context: Context) {
        let environment = context.environment
        func view(_ tab: UUID) -> AnyView {
            // Everything the view would have read from the window around
            // it: the library, the scroll link, the study pane and the rest.
            AnyView(content(tab).environment(\.self, environment))
        }
        for (tab, host) in container.hosts where !keptIDs.contains(tab) {
            // Emptied before it goes, so its views disappear as views do and
            // let go of what they registered elsewhere (a chat's queue).
            host.rootView = AnyView(EmptyView())
            host.removeFromSuperview()
            container.hosts[tab] = nil
        }
        // A tab just chosen is shown as it was left, in this frame, and
        // brought up to date in the next: handing it its view now would lay
        // out its update before the switch could be drawn.
        let switchedTo = container.lastCurrentID != currentID ? currentID : nil
        container.lastCurrentID = currentID
        for tab in keptIDs {
            let isCurrent = tab == currentID
            if let host = container.hosts[tab] {
                if isCurrent, tab == switchedTo {
                    container.pendingUpdate = (tab, view(tab))
                    DispatchQueue.main.async { [weak container] in
                        afterNextDraw {
                            guard let container, let pending = container.pendingUpdate,
                                  pending.tab == tab, container.lastCurrentID == tab else { return }
                            container.pendingUpdate = nil
                            container.hosts[tab]?.rootView = pending.view
                        }
                    }
                } else if isCurrent {
                    container.pendingUpdate = nil
                    host.rootView = view(tab)
                }
                host.isHidden = !isCurrent
            } else if isCurrent {
                // Made when first shown: a kept tab never shown here — its
                // column shut while it was open — costs nothing.
                let host = NSHostingView(rootView: view(tab))
                host.sizingOptions = []
                host.translatesAutoresizingMaskIntoConstraints = true
                host.autoresizingMask = [.width, .height]
                host.frame = container.bounds
                container.addSubview(host)
                container.hosts[tab] = host
            }
        }
    }

    final class Container: NSView {
        var hosts: [UUID: NSHostingView<AnyView>] = [:]
        /// The tab on screen at the last update, to tell a switch from any
        /// other update.
        var lastCurrentID: UUID?
        /// A tab just chosen's view, handed over once the switch is drawn.
        /// Superseded by any update that comes first.
        var pendingUpdate: (tab: UUID, view: AnyView)?
        override var isFlipped: Bool { true }
    }
}
