import AppKit
import AVFoundation
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI
import UniformTypeIdentifiers

struct ReaderReferenceActions: Equatable {
    /// The library view that made the actions; nil for the default, which does
    /// nothing. A view's actions reach its own state, which is the same however
    /// often it is redrawn, so each redraw's actions do what the last did.
    /// Compared by owner, a redraw isn't an environment change for every view
    /// beneath it. That holds only while every action reaches state: one that
    /// captured a plain value would keep the first value it was made with.
    let owner: ObjectIdentifier?
    let openInCurrent: (Int) -> Void
    let openInNewTab: (Int) -> Void
    /// Whether this view can put a passage in a tab of its own. A standalone
    /// window has no tabs to open one in, and a button that cannot do what it
    /// says is worse than one that isn't there.
    var opensTabs = true
    var go: (LibraryRoute) -> Void = { _ in }
    /// A link to a place elsewhere in the app, opened in this window: a
    /// book's section, in Books (the owner's call, M4).
    var openPlace: (LampApplicationLink) -> Void = { _ in }
    /// A commentary link followed through this window's reader and pane, as
    /// one request (`CommentaryLinkRoute`): the pane's Open in Reader, and a
    /// book's link with the destination Books read, its lookup the request's
    /// token (`origin`) to the end.
    var followCommentary: (
        CommentaryLinkRoute.Target, _ pending: CommentaryLinkRoute.Pending?, _ origin: @escaping () -> Bool
    ) -> Void = { _, _, _ in }
    /// A commentary request begun at a click, before its link is read: the
    /// tab and token Books carries through its read (Codex, round 4). Nil
    /// where this window has no reader.
    var beginCommentaryLink: () -> CommentaryLinkRoute.Pending? = { nil }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner
    }
}

extension ReaderReferenceActions {
    /// These actions for a passage opened from a reader showing a plan
    /// reading: one outside every reading leaves plan mode first, so the
    /// reader can show it, here or in a new tab (`CommentaryReaderMove`'s
    /// one plan rule, as a commentary link follows it). `planReadings` and
    /// `leavePlan` are read when a passage is opened.
    func leavingPlan(
        planReadings: @escaping () -> [ClosedRange<Int>]?, leavePlan: @escaping () -> Void
    ) -> ReaderReferenceActions {
        let current = openInCurrent
        let newTab = openInNewTab
        func leaveIfOutside(_ reference: Int) {
            if case .leavePlanAndOpen = CommentaryReaderMove.opening(reference, planReadings: planReadings()) { leavePlan() }
        }
        return ReaderReferenceActions(
            owner: owner,
            openInCurrent: { leaveIfOutside($0); current($0) },
            openInNewTab: { leaveIfOutside($0); newTab($0) },
            opensTabs: opensTabs,
            go: go, openPlace: openPlace,
            followCommentary: followCommentary,
            beginCommentaryLink: beginCommentaryLink
        )
    }
}

extension ReaderReferenceActions {
    /// `leavingPlan(planReadings:leavePlan:)` for a window's plan reading,
    /// read when a passage is opened: the reader's note panel and the study
    /// pane alike.
    func leavingPlan(
        _ plan: @escaping () -> PlanReadingMode?, leavePlan: @escaping () -> Void
    ) -> ReaderReferenceActions {
        leavingPlan(planReadings: { plan()?.readingRanges }, leavePlan: leavePlan)
    }
}

private struct ReaderReferenceActionsKey: EnvironmentKey {
    static let defaultValue = ReaderReferenceActions(
        owner: nil,
        openInCurrent: { _ in },
        openInNewTab: { _ in }
    )
}

extension EnvironmentValues {
    var readerReferenceActions: ReaderReferenceActions {
        get { self[ReaderReferenceActionsKey.self] }
        set { self[ReaderReferenceActionsKey.self] = newValue }
    }
}

/// Results a study tool looked up lately, most recent last, by what was
/// asked. Nothing observes it: it is read when a tool is asked for something,
/// and written when an answer arrives.
@MainActor
final class StudyPaneRecents {
    private let capacity: Int
    private var entries: [(key: AnyHashable, value: Any)] = []

    init(capacity: Int) {
        self.capacity = capacity
    }

    func value<Value>(for key: AnyHashable, as type: Value.Type = Value.self) -> Value? {
        entries.last { $0.key == key }?.value as? Value
    }

    func keep(_ value: Any, for key: AnyHashable) {
        entries.removeAll { $0.key == key }
        entries.append((key, value))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }
}

/// What the Study and View menus ask of a library window.
enum StudyRequest: Equatable {
    case tool(LampStudyPane.Tool)
    /// Something else to pin beside the Reader.
    case pin(LampPinnedItem)
    /// The pinned item, or the one pinned before it.
    case pinned, previousPin
    /// The place that holds the pinned item.
    case openPin
    /// The chosen verse's note, ready to write.
    case note
    /// The study tools or the chat, shown or hidden: View's.
    case toggleTools, toggleChat
}

@MainActor @Observable
final class StudyPaneState {
    /// What the tools looked up lately, so a tab chosen again shows its
    /// entry or its commentary at once rather than looking it up afresh.
    /// Shared by a window's tabs (`ReaderTabPool`).
    @ObservationIgnored let recents: StudyPaneRecents
    /// Analyses apart, and fewer: one holds the verses of a common key,
    /// about a megabyte.
    @ObservationIgnored let recentAnalyses: StudyPaneRecents
    @ObservationIgnored let recentArticles: StudyPaneRecents
    /// Where this tab's pin or analysis was scrolled when it was let go.
    @ObservationIgnored let scrollMemory: ReaderScrollMemory
    /// Whether this pane's tab is the one on screen, set by the window's
    /// `ReaderTabPool`. Callbacks read this live. The host updates the
    /// incoming inspector and leaves the outgoing one laid out as it is.
    @ObservationIgnored var isOnScreen = true {
        didSet {
            if oldValue != isOnScreen { isSelectedTab = isOnScreen }
            if !isOnScreen {
                cancelArticleRead()
            } else if !oldValue {
                appearance += 1
            }
            if oldValue != isOnScreen { noteSightChanged() }
        }
    }

    // Kept views that must react to departure as well as arrival observe this.
    private(set) var isSelectedTab = true

    // Chat covers the page in place. Only leaving the tab gives it back.
    var showsPinnedWriting: Bool { isSelectedTab }

    @ObservationIgnored let recentPins: LampRecentPins
    private(set) var study = LampStudyPane() {
        didSet { if oldValue.isChatOpen != study.isChatOpen { noteSightChanged() } }
    }
    private(set) var isOpen = false

    init(
        recents: StudyPaneRecents? = nil, recentAnalyses: StudyPaneRecents? = nil,
        recentArticles: StudyPaneRecents? = nil, defaults: UserDefaults = ReaderTabSessionStore.store,
        scrollDefaults: UserDefaults? = nil
    ) {
        scrollMemory = ReaderScrollMemory(defaults: scrollDefaults, keyPrefix: "reader.tabs.studyScroll.")
        self.recents = recents ?? StudyPaneRecents(capacity: 24)
        self.recentAnalyses = recentAnalyses ?? StudyPaneRecents(capacity: 4)
        self.recentArticles = recentArticles ?? StudyPaneRecents(capacity: 4)
        recentPins = LampRecentPins(defaults: defaults)
    }

    var column: ReaderSidebar? {
        get { isOpen ? (study.isChatOpen ? .chat : .study) : nil }
        set {
            isOpen = newValue != nil
            if study.isChatOpen != (newValue == .chat) {
                apply(newValue == .chat ? .openChat : .closeChat)
            }
            if !isOpen { cancelArticleRead() }
        }
    }

    /// A tool that deferred a read in a hidden tab can resume when the
    /// tab returns. Only arriving publishes a change.
    private(set) var appearance = 0
    var studyAppearance: Int? {
        let current = appearance
        return isOnScreen && !study.isChatOpen ? current : nil
    }

    /// Only the uncovered pane takes part in the window's scroll link.
    var isStudyOnScreen: Bool { studyAppearance != nil }

    func showsChat(chatID: UUID?, fallback: ReaderSidebar) -> Bool {
        chatID != nil && (column ?? fallback) == .chat
    }

    func ensureSelectedTabHasChat(in tabs: inout ReaderTabCollection, aiEnabled: Bool, start: () -> UUID) {
        guard aiEnabled, column == .chat, tabs.selectedTab?.chatID == nil else { return }
        tabs.updateSelected(chatID: start())
    }

    func applyAISetting(enabled: Bool) {
        if !enabled { closeChat() }
    }

    func adoptTabSidebar(_ sidebar: ReaderTabSidebar, adoptingPane: Bool, defaultTool: String, aiEnabled: Bool) {
        if adoptingPane {
            adopt(sidebar, defaultTool: defaultTool, aiEnabled: aiEnabled)
        } else {
            // A kept tab can have been out of sight when AI was turned off.
            applyAISetting(enabled: aiEnabled)
        }
    }

    func toggleTools() { column = column == .study ? nil : .study }

    func toggleChat(aiEnabled: Bool) {
        if column == .chat {
            closeChat()
        } else if aiEnabled {
            column = .chat
        }
    }

    func closeChat() {
        if column == .chat { column = .study }
    }

    /// The reader and command palette address tools by their saved IDs.
    var tool: String {
        get { study.tool.rawValue }
        set { apply(.showTool(LampStudyPane.Tool(rawValue: newValue) ?? .commentary)) }
    }

    /// Carries out the actions in order as one change: nothing between them
    /// is shown.
    func apply(_ actions: LampStudyPane.Action...) {
        var next = study
        var toRecord: [LampPinnedItem] = []
        for action in actions {
            let change = next.applying(action)
            next = change.pane
            toRecord = change.toRecord + toRecord
        }
        guard next != study else { return }
        supersedeLinks()
        scrollMemory.selectPin(next.pinPassage)
        study = next
        if study.showing != .tool(.lexicon) { dropLookupMark() }
        recentPins.record(toRecord)
    }

    /// Shows what the Study menu asks for, in an open column, and says
    /// whether it did: a pin that has gone since its row was drawn, or a step
    /// back that has, leaves the pane as it is.
    @discardableResult
    func follow(_ request: StudyRequest) -> Bool {
        switch request {
        case .tool(let tool): apply(.showTool(tool))
        case .pinned:
            guard study.pinned != nil else { return false }
            apply(.showPinned)
        case .previousPin:
            guard study.pinned != nil, !study.backSteps.isEmpty else { return false }
            // Core goes back only from a pin on show.
            apply(.showPinned, .back)
        case .pin, .openPin, .note, .toggleTools, .toggleChat: return false
        }
        column = .study
        return true
    }

    /// Lets go of the pin, and leaves Chat open where it covers it: core
    /// leaves everything under Chat as it is.
    func unpin() {
        if study.isChatOpen { apply(.closeChat, .unpin, .openChat) } else { apply(.unpin) }
    }

    func pinBesideReader(_ item: LampPinnedItem) {
        guard item.kind != .unknown else { return }
        apply(.pin(item))
        column = .study
    }

    func replacementLine(for item: LampPinnedItem) -> String? {
        guard let previous = study.applying(.pin(item)).replaced else { return nil }
        return "Replaces \(previous.title), which stays in Recent Pins."
    }

    /// A verse whose note was asked for from the reader (Add Note), opened
    /// ready to write rather than as the one-line prompt an empty note is.
    var noteToCompose: Int?

    /// Counts the notes being saved, so that quitting waits for them.
    @ObservationIgnored var pendingWrites = LampPendingWrites.shared
    /// Where the reads of its notes' pages are counted, and every wait for its notes is timed.
    @ObservationIgnored var pageReads = PageReleaseReads.shared

    private struct KeptNoteDraft {
        let draft: PersonalNoteDraft
        let hold: OpenNoteEditors.Hold
        var editors = 0
    }
    // Not observed, because an editor opens its draft while its row is being drawn.
    @ObservationIgnored private var noteDrafts: [NoteDraftKey: KeptNoteDraft] = [:]
    /// The notes holding words that aren't saved, whether or not an editor
    /// shows them. It changes only as a note joins or leaves, so the pane
    /// isn't redrawn at each keystroke.
    private(set) var unsavedNotes: Set<NoteDraftKey> = []
    /// The notes with nothing unsaved where something failed out of sight, and hasn't been seen.
    private(set) var failedNotes: Set<NoteDraftKey> = []

    /// Whether letting this pane go would lose words, a save or picture still
    /// on its way, or word of one that failed.
    var holdsUnsavedNotes: Bool { noteDrafts.values.contains { $0.draft.wouldLoseWork } }

    /// The draft for a verse's note in one module: one an editor shows, or
    /// one kept because it could lose something.
    func noteDraft(on reference: Int, in moduleID: String) -> PersonalNoteDraft? {
        noteDrafts[NoteDraftKey(reference, moduleID)]?.draft
    }

    /// The unsaved draft to show for a verse, the chosen module's first.
    func unsavedDraft(on reference: Int, preferring moduleID: String) -> PersonalNoteDraft? {
        let keys = unsavedNotes.filter { $0.reference == reference }.sorted()
        let key = keys.first { $0.module == LampExactID(moduleID) } ?? keys.first
        return key.flatMap { noteDrafts[$0]?.draft }
    }

    /// Gives an editor its draft. Each call is matched by `closeNoteDraft`.
    func openNoteDraft(on reference: Int, in target: NoteTarget) -> PersonalNoteDraft {
        let key = NoteDraftKey(reference, target.id)
        if let kept = noteDrafts[key] {
            // A module made again under the same ID starts with none of the old one's drafts.
            if kept.draft.target.editors === target.editors {
                noteDrafts[key]?.editors += 1
                return kept.draft
            }
            forgetNoteDraft(key)
        }
        let draft = PersonalNoteDraft(reference: reference, target: target, reads: pageReads)
        draft.pane = self
        target.editors.notes.add(self)
        noteDrafts[key] = KeptNoteDraft(draft: draft, hold: OpenNoteEditors.Hold(reference), editors: 1)
        return draft
    }

    func closeNoteDraft(_ draft: PersonalNoteDraft) {
        guard noteDrafts[draft.key]?.draft === draft else { return }
        noteDrafts[draft.key]?.editors -= 1
        if noteDrafts[draft.key]?.editors == 0 {
            draft.rowsInSight = []
            draft.stopWaitingForLoad()
            // Looked at again once its page has answered, or is given up on.
            draft.reads.whenSettled(draft.pageKey) { [weak draft] in
                if let draft { draft.pane?.noteDraftChanged(draft) }
            }
        }
        noteDraftChanged(draft)
    }

    /// Lists the draft as unsaved or not, and lets it go once no editor shows
    /// it and it has nothing to lose. A verse held for no reason would stop
    /// sync from removing a deleted note's pictures.
    fileprivate func noteDraftChanged(_ draft: PersonalNoteDraft) {
        let key = draft.key
        guard let kept = noteDrafts[key], kept.draft === draft else { return }
        if draft.hasUnsavedEdits {
            if !unsavedNotes.contains(key) { unsavedNotes.insert(key) }
        } else if unsavedNotes.contains(key) {
            unsavedNotes.remove(key)
        }
        if draft.hasUnseenError, !draft.hasUnsavedEdits {
            if !failedNotes.contains(key) { failedNotes.insert(key) }
        } else if failedNotes.contains(key) {
            failedNotes.remove(key)
        }
        if kept.editors == 0, !draft.wouldLoseWork, !draft.isOnAPage { noteDrafts[key] = nil }
        stepClosings()
    }

    /// On the next turn, since a tab isn't closed from inside a draft's own change.
    private func stepClosings() {
        for closing in closings { DispatchQueue.main.async { closing.step() } }
    }

    private func forgetNoteDraft(_ key: NoteDraftKey) {
        noteDrafts[key] = nil
        if unsavedNotes.contains(key) { unsavedNotes.remove(key) }
        if failedNotes.contains(key) { failedNotes.remove(key) }
        // Nothing the draft still does comes back here, so one waiting for it would wait for ever.
        stepClosings()
    }

    private func noteSightChanged() {
        for kept in noteDrafts.values { kept.draft.sightChanged() }
    }

    private func hasUnsavedNotes(in moduleID: String) -> Bool {
        unsavedNotes.contains { $0.module == LampExactID(moduleID) }
    }

    func targetHasUnsavedNotes(in model: LibraryModel) -> Bool { hasUnsavedNotes(in: target(in: model).id) }

    /// Has every open page hand over what it hasn't reported yet, for a tab
    /// about to go out of sight.
    func readNotePages() {
        for kept in noteDrafts.values { kept.draft.readPage() }
    }

    // MARK: Closing and quitting

    /// The closings that take this pane, one for its tab or window and one for Lamp.
    @ObservationIgnored var closings: [NotesClosing] = []

    var isClosing: Bool { !closings.isEmpty }

    /// Every draft the pane keeps, by verse and module.
    var keptNoteDrafts: [PersonalNoteDraft] { noteDrafts.sorted { $0.key < $1.key }.map(\.value.draft) }

    /// Whether any note has words to save, a page or a save to wait for, or a failure nobody has seen.
    var hasNotesToSettle: Bool { noteDrafts.values.contains { $0.draft.hasWorkToSettle } }

    fileprivate func noteFailed(_ draft: PersonalNoteDraft) {
        for closing in closings { closing.failed(draft, in: self) }
    }

    /// Opens the chosen verse's note, ready to write, beside the text. The
    /// words chosen with it, if any, begin a new note as a quotation.
    func composeNote(on reference: Int, quoting quote: String? = nil, in reader: ReaderWorkspace, model: LibraryModel) {
        noteQuote = quote.map { NoteQuote(reference: reference, text: $0) }
        noteToCompose = reference
        // A column that opens narrows the reader, which wraps again: the verse
        // is kept in sight once it settles. One that turns from the chat keeps
        // its width, and starts nothing to wait for.
        reader.verseToKeepInView = column == nil ? reference : nil
        let note = NoteDraftKey(reference, target(in: model).id)
        noteToWrite = note
        bringIntoView(note)
    }

    /// The note asked for, until its editor has the caret.
    var noteToWrite: NoteDraftKey?

    /// The note to go to and scroll to, until the notes have done so.
    fileprivate(set) var noteToBringIntoView: NoteDraftKey?

    /// Shows a note with something to lose, whatever tool, pin or chat is in its place.
    func bringIntoView(_ note: NoteDraftKey) {
        noteToBringIntoView = note
        apply(.showTool(.notes))
        column = .study
    }

    /// Turns the pane to a kept draft's own module, so choosing its verse
    /// shows the draft rather than the verse's note in another module.
    func showUnsavedNote(_ draft: PersonalNoteDraft) {
        noteTarget = draft.target
    }

    /// Words chosen in the reader to begin that verse's new note, quoted.
    struct NoteQuote: Equatable {
        let reference: Int
        let text: String
    }
    var noteQuote: NoteQuote?

    /// The verse whose empty note was opened from its prompt.
    var composingReference: Int?
    // Pin the editor to this pane's choice, including before the first read.
    // Keep the name for the recovery notice after the module has gone.
    private(set) var noteTarget: NoteTarget? {
        // The module left stays told of this pane, which can still be saving a draft in it.
        didSet { noteTarget?.editors.notes.add(self) }
    }

    func closeNotes(in group: LibraryModel.ModuleEditors, model: LibraryModel) {
        for (key, kept) in noteDrafts where kept.draft.target.editors === group { forgetNoteDraft(key) }
        guard noteTarget?.editors === group else { return }
        noteQuote = nil
        noteToCompose = nil
        composingReference = nil
        noteNotice = nil
        noteTarget = NoteTarget(LampPersonalModule.notes.id, in: model)
    }

    private(set) var noteNotice: String? { didSet { moduleBeingDeleted = nil } }
    /// The module `noteNotice` says is being deleted, if that is what it says.
    @ObservationIgnored private weak var moduleBeingDeleted: LibraryModel.ModuleEditors?

    /// However it ended, the module is no longer being deleted.
    func moduleDeletionEnded(_ group: LibraryModel.ModuleEditors) {
        if moduleBeingDeleted === group { noteNotice = nil }
    }

    func target(in model: LibraryModel) -> NoteTarget {
        noteTarget ?? NoteTarget(model.preferredNoteModuleID, in: model)
    }

    /// Settles the pane on a module that can be written in. Nobody asked for
    /// this change, so it waits while the module has unsaved notes: one of
    /// them may be the editor being typed in.
    func resolveNoteTarget(in model: LibraryModel, firstRead: Bool = false) {
        guard !targetHasUnsavedNotes(in: model) else { return }
        if noteTarget == nil || firstRead {
            let preferred = model.preferredNoteModuleID
            noteTarget = NoteTarget(model.editors(in: preferred).closedHere ? LampPersonalModule.notes.id : preferred, in: model)
        } else if let noteTarget {
            self.noteTarget = NoteTarget(noteTarget.pickerID(in: model).string, in: model)
        }
    }

    // A verse link opens the whole note group, and turns the pane to the
    // module of the note asked for. Unsaved notes keep their own module.
    func showVerseNotes(moduleID: String? = nil, in model: LibraryModel) {
        if let moduleID { _ = showNoteModule(moduleID, in: model) }
        apply(.showTool(.notes))
        column = .study
    }

    private func showNoteModule(_ id: String, in model: LibraryModel) -> Bool {
        let editors = model.editors(in: id)
        guard !editors.closedHere else {
            noteNotice = "“\(model.noteModuleName(id))” is being deleted."
            moduleBeingDeleted = editors
            editors.notes.add(self)
            return false
        }
        noteTarget = NoteTarget(id, in: model)
        noteNotice = nil
        return true
    }

    /// False, with a notice saying why, for a module being deleted.
    @discardableResult
    func chooseNoteModule(_ id: String, in model: LibraryModel, seed: NoteQuote? = nil) -> Bool {
        guard showNoteModule(id, in: model) else { return false }
        model.preferredNoteModuleID = id
        if let seed { noteQuote = seed }
        return true
    }

    func hasNoteInTarget(_ reference: Int, in model: LibraryModel) -> Bool {
        let id = target(in: model).pickerID(in: model)
        if id.string == LampPersonalModule.notes.id { return model.hasPersonalNote(for: reference) }
        return model.editableNotesByReference[reference]?.contains { LampExactID($0.moduleID) == id } == true
    }

    enum NoteSave {
        /// Written where it was meant to go. Nil when an empty save removed the note.
        case stored(LampVerseNote?)
        /// Its module had gone, so it went to My Notes.
        case recovered
        /// Its module was deleted here, and the note with it.
        case discarded
        /// Left alone by a save nobody asked for: the stored note isn't the one the words were begun from.
        case changed(LampVerseNote?)
        /// Left alone by a save nobody asked for, since it had no words.
        case blank
    }

    enum NoteSaving {
        /// By the reader, over whatever is stored. The note is the one the
        /// draft was last told of. Where the module has gone, a rescue of any
        /// other is kept, with these words under it.
        case chosen(over: LampVerseNote?)
        /// By Lamp as a tab, a window or Lamp itself goes, over this note only.
        case unasked(over: LampVerseNote?)

        var held: LampVerseNote? {
            switch self {
            case .chosen(let held), .unasked(let held): held
            }
        }
    }

    /// Tells the other tabs' and windows' drafts of a note just stored, so that
    /// one with unsaved words says it was changed elsewhere before its Save
    /// replaces it. This pane's own draft hears from its save.
    private func tellDrafts(
        of note: LampVerseNote?, on reference: Int, in target: NoteTarget, besideOwn: Bool = true, onlyUnsaved: Bool = false,
        holdsRecovery: Bool = false
    ) {
        for pane in target.editors.notes.allObjects where !besideOwn || pane !== self {
            guard let draft = pane.noteDraft(on: reference, in: target.id), draft.hasUnsavedEdits || !onlyUnsaved else { continue }
            draft.hear(of: note, holdsRecovery: holdsRecovery)
        }
    }

    /// What became of a note just saved.
    private enum Kept {
        case stored(LampVerseNote)
        case deleted
        /// It couldn't be read, or went with its module.
        case unknown
    }

    /// Reads a note just saved, to tell the other drafts of. A save ends some
    /// time after its note is stored, and by then sync may have stored a newer
    /// version, which they may have read. Told of the one saved after that, a
    /// draft would show it again, or take the reader's words for stored.
    private func kept(on reference: Int, in target: NoteTarget, _ model: LibraryModel) async -> Kept {
        do {
            if let stored = try await model.personalNote(for: reference, moduleID: target.id) { return .stored(stored) }
            guard target.id != LampPersonalModule.notes.id else { return .deleted }
            return try await model.library.editableModule(id: target.id) == nil ? .unknown : .deleted
        } catch {
            return .unknown
        }
    }

    /// Where what is stored isn't known, the drafts are left as they are. Each
    /// reads the note as its editor returns, or as Lamp saves it.
    private func tellDrafts(ofNoteSavedOn reference: Int, in target: NoteTarget, _ model: LibraryModel) async {
        switch await kept(on: reference, in: target, model) {
        case .stored(let note): tellDrafts(of: note, on: reference, in: target)
        case .deleted: tellDrafts(of: nil, on: reference, in: target)
        case .unknown: break
        }
    }

    @discardableResult
    func saveNote(
        in model: LibraryModel, to destination: NoteTarget, reference: Int, title: String?, content: String,
        verseReferences: [Int], footnotes: [LampVerseFootnote], mediaJSON: String? = nil,
        saving: NoteSaving = .chosen(over: nil)
    ) async throws -> NoteSave {
        guard !destination.editors.closedHere else { return .discarded }
        do {
            if case .unasked(let held) = saving {
                let edit = LampLibrary.VerseNoteEdit(title: title, content: content, verseReferences: verseReferences,
                                                     footnotes: footnotes, mediaJSON: mediaJSON)
                switch try await model.savePersonalNote(edit, reference: reference, moduleID: destination.id, over: held) {
                case .saved(let note):
                    destination.editors.recoveredNotes = [:]
                    await tellDrafts(ofNoteSavedOn: reference, in: destination, model)
                    noteNotice = nil
                    return .stored(note)
                case .changed(let stored): return .changed(stored)
                case .blank: return .blank
                }
            }
            let note = try await model.savePersonalNote(
                reference: reference, moduleID: destination.id, title: title, content: content,
                verseReferences: verseReferences, footnotes: footnotes, mediaJSON: mediaJSON)
            destination.editors.recoveredNotes = [:]
            await tellDrafts(ofNoteSavedOn: reference, in: destination, model)
            noteNotice = nil
            return .stored(note)
        } catch LampLibraryError.moduleNotFound(let id) where id != LampPersonalModule.notes.id
            && LampExactID.same(id, destination.id) {
            let editors = destination.editors, myNotes = NoteTarget(LampPersonalModule.notes.id, in: model)
            // One at a time, so that each knows what the last one came to.
            while let earlier = editors.recoveries[reference] { _ = await earlier.result }
            guard !editors.closedHere else { return .discarded }
            let note = LampVerseNote(
                moduleID: id, reference: reference, title: title, content: content,
                verseReferences: verseReferences, footnotes: footnotes, mediaJSON: mediaJSON)
            if case .unasked(let held) = saving, let earlier = editors.recoveredNotes[reference] {
                // A recovery replaces the one before it. Another tab's may only be
                // replaced by a draft that has been told of it, or says the same. My
                // Notes may have lost those words since, so they are recovered again,
                // which writes nothing where it still has them.
                let isKnown = try LampLibrary.saysTheSame(earlier, note)
                    || held.map { try LampLibrary.saysTheSame(earlier, $0) } == true
                guard isKnown else { return .changed(earlier) }
            }
            let recovering = Task { @MainActor in
                // Before anything that waits for it goes on.
                defer { editors.recoveries[reference] = nil }
                var recovery = try await model.recoverNote(note, over: saving.held)
                if recovery.note != nil { editors.recoveredNotes[reference] = note }
                if recovery.note != nil, case .stored(let note) = await self.kept(on: reference, in: myNotes, model) {
                    recovery.note = note
                }
                return recovery
            }
            editors.recoveries[reference] = recovering
            let recovery = try await recovering.value
            if let stored = recovery.note {
                tellDrafts(of: note, on: reference, in: destination, onlyUnsaved: true)
                tellDrafts(of: stored, on: reference, in: myNotes, besideOwn: false, holdsRecovery: true)
            }
            let unsaid = noteDraft(on: reference, in: destination.id)?.movedToMyNotes(as: note)
            // Another unsaved note keeps the pane on the missing module until it is saved too,
            // since it may be the one being typed in.
            // Announce recovery even if the pane has since made another choice.
            if LampExactID.same(target(in: model).id, destination.id), !hasUnsavedNotes(in: destination.id) {
                chooseNoteModule(LampPersonalModule.notes.id, in: model)
            }
            let message = recovery.note != nil
                ? "\(destination.name) was deleted, so this note was saved in My Notes."
                : "\(destination.name) was deleted, so the empty note was discarded."
            let addition = recovery.appended ? " It was added under the existing note." : ""
            let lostPictures = recovery.droppedPictures
            let notice = message + addition + (lostPictures ? " Its pictures could not be kept." : "")
            // The pane's own line would go with it, so the note itself says what was lost, and keeps the pane until it has.
            let isSaidByNote = isClosing && (lostPictures || unsaid != nil)
            if !isSaidByNote { noteNotice = notice }
            let said = [isSaidByNote ? notice : nil, unsaid].compactMap { $0 }
            if !said.isEmpty {
                let recovered = openNoteDraft(on: reference, in: myNotes)
                recovered.fail(said.joined(separator: " "))
                closeNoteDraft(recovered)
            }
            return .recovered
        }
    }

    enum ArticleState {
        case page(DictionaryArticlePage)
        case notFound
        /// The open article's dictionary no longer has it. Shown as not
        /// found, and looked for again when the dictionary changes.
        case gone(DictionaryArticlePlace)
    }
    var articleState: ArticleState? {
        didSet { articleCopy = article.flatMap { page in copiesAtLink?.first { $0.moduleID == page.place.moduleID } } }
    }
    var article: DictionaryArticlePage? {
        guard case .page(let page) = articleState else { return nil }
        return page
    }
    /// The article to read again when its dictionary changes.
    var articlePlace: DictionaryArticlePlace? {
        switch articleState {
        case .page(let page): page.place
        case .gone(let place): place
        case .notFound, nil: nil
        }
    }
    /// The installed copies of the dictionaries, once this pane has been on
    /// screen.
    @ObservationIgnored var installedCopies: (@MainActor () -> [DictionaryBrowseKey]?)?
    /// Those copies as the latest link was followed, before its page was read.
    @ObservationIgnored private var copiesAtLink: [DictionaryBrowseKey]?
    /// The dictionary's copy that the open article is at least as new as.
    /// Nil where that isn't known, and the article is then read again.
    @ObservationIgnored private var articleCopy: DictionaryBrowseKey?
    @ObservationIgnored var rereadArticle = DictionaryArticlePage.reread
    var articleTrail: [DictionaryArticlePlace] = []
    var articleSerial = 0
    @ObservationIgnored var articleTask: Task<Void, Never>?
    var dictionaryQuery = ""
    var dictionaryLookup: DictionaryLookup?
    /// The reader's words the entry showing was looked up from
    /// (`ReaderLookupMarker`); nil for a lookup made anywhere else, and once
    /// the reader or this pane has moved on. Set only with the lookup itself,
    /// so any other lookup, from anywhere, takes it away or moves it.
    private(set) var lookupMark: ReaderLookupMark?
    /// The analyses opened over the dictionary entry, the one showing last.
    /// Empty while the entry itself is showing.
    var analysisKeys: [String] = []
    /// The place the commentary pane was sent to, which it shows apart from
    /// the reader: a front-matter section, or a note the reader's chapter
    /// does not show (`CommentaryPaneContent.resolve`); nil while it follows
    /// the reader's chapter.
    var commentaryPlace: CommentaryPlace?

    /// The verse the commentary pane's chapter lands on when it comes back
    /// from a place, where the reason it came back named one; taken once,
    /// by the pane, as it shows that verse's chapter.
    @ObservationIgnored private(set) var commentaryLanding: Int?

    /// The place the pane lands on once, by the first document up that
    /// draws it: a link's note or block, at home or away. Observed, so a
    /// landing in the document already up is made at once.
    private(set) var placeLanding: CommentaryPlaceLanding?
    @ObservationIgnored private var landingSerial = 0
    /// The commentary links this tab's pane is following (Codex, round 2):
    /// each one followed (`beginLink`), from the pane, its bar or from
    /// outside, overtakes any still being read, and so does a return to the
    /// reader for a reason of the person's (Back, another commentary, a
    /// verse chosen) or another kind of link followed (`supersedeLinks`).
    /// One overtaken lands nowhere.
    @ObservationIgnored private var linkLookups = BookPlaceLookups()

    func cancelArticleRead() {
        articleTask?.cancel()
        articleTask = nil
    }

    /// Reads the open article again where `installed` is another copy of its
    /// dictionary. The page on screen stays until the new one is read, then
    /// changes in place, with no new landing. Another article shown
    /// meanwhile, or the caller's task cancelled, drops the read.
    func refreshArticle(installed: DictionaryBrowseKey, library: LampLibrary) async {
        guard let place = articlePlace, place.moduleID == installed.moduleID, articleCopy != installed else { return }
        let serial = articleSerial
        let page: DictionaryArticlePage?
        // A failed read is no sign that the entry has gone.
        do { page = try await rereadArticle(place, library, article) } catch { return }
        guard !Task.isCancelled, articleSerial == serial, articlePlace == place else { return }
        if let page {
            recentArticles.keep(page, for: page.place)
            articleState = .page(page)
        } else {
            articleState = .gone(place)
        }
        articleCopy = installed
    }

    /// A place link begun in this tab overtakes the ones before.
    func beginLink() -> BookPlaceLookups.Lookup {
        cancelArticleRead()
        copiesAtLink = installedCopies?()
        return linkLookups.begin()
    }

    /// Whether `link` is still the latest followed in this tab.
    func isLatestLink(_ link: BookPlaceLookups.Lookup) -> Bool {
        linkLookups.isLatest(link)
    }

    /// Whether a link this pane began may still land in it: the latest, and
    /// its tab the one on screen. One whose tab was left while it was read
    /// lands nowhere, in this pane or another (Codex, round 3).
    func isLinkWanted(_ link: BookPlaceLookups.Lookup) -> Bool {
        isLatestLink(link) && isOnScreen
    }

    /// Any link still being read lands nowhere.
    func supersedeLinks() {
        cancelArticleRead()
        linkLookups.supersede()
    }

    /// Takes the commentary pane back from a place to the reader's chapter,
    /// for `reason`: the one way it ends "away", called by each thing that
    /// is a reason (`CommentaryReturnReason`) and by nothing else. A verse
    /// chosen again, which changes no verse number, is a reason as much as a
    /// new one (found by Codex); Read Aloud's focus moving verse by verse is
    /// none.
    ///
    /// Returns whether the pane was showing a place: one whose commentary is
    /// among `installedCommentaryIDs` (`CommentaryPaneContent.isShown`). The
    /// place's commentary is the pane's while it shows, whichever the
    /// preference names (the owner's call, M4). A place whose commentary was
    /// removed is cleared, but was not showing, so nothing lands and nothing
    /// reports a return (found by Codex). The reader arriving at a chapter
    /// that shows the note lands on it there; no other return lands on the
    /// place, which is not landed on again.
    @discardableResult
    func returnToReader(
        because reason: CommentaryReturnReason, installedCommentaryIDs: [String]
    ) -> Bool {
        // The person left the place: a link still being read is not where
        // to go (Codex, round 2). The reader arriving is a link's own end.
        if reason != .readerArrived { supersedeLinks() }
        guard let place = commentaryPlace else {
            // A new verse or commentary choice supersedes any pending landing.
            if reason == .commentaryPicked || reason.landingVerse != nil {
                commentaryLanding = nil
                placeLanding = nil
            }
            return false
        }
        let showing = CommentaryPaneContent.isShown(place, installed: installedCommentaryIDs)
        commentaryPlace = nil
        commentaryLanding = showing ? reason.landingVerse : nil
        if showing, reason == .readerArrived {
            land(on: place)
        } else {
            placeLanding = nil
        }
        return showing
    }

    /// Whether the commentary pane shows a place now, apart from the reader.
    func isAway(installedCommentaryIDs: [String]) -> Bool {
        study.showing == .tool(.commentary)
            && CommentaryPaneContent.isShown(commentaryPlace, installed: installedCommentaryIDs)
    }

    /// Sends the commentary pane to a front-matter section, from its top:
    /// the one way a section is chosen in the pane (the way in, an inline
    /// section link, the contents menu, Previous and Next), each a choice
    /// that overtakes a link still being read (Codex, round 4).
    func showCommentary(_ place: CommentaryFrontMatterPlace) {
        supersedeLinks()
        commentaryPlace = .frontMatter(place, block: nil)
        commentaryLanding = nil
        placeLanding = nil
    }

    /// Sends the commentary pane to `place`, a link's, and lands on it: at
    /// home, where the note is in a chapter the reader's shows, in the
    /// commentary `homeModuleID` (the pane then still follows the reader);
    /// else away, at the note's page or the section.
    ///
    /// `drawn` says whether the home document up for the reader's chapter
    /// draws a note, nil where none is up (`CommentaryPaneContent.isHome`).
    func showCommentary(
        _ place: CommentaryPlace, homeModuleID: String?, shown: [LampVersification.Chapter],
        drawn: (CommentaryNotePlace) -> Bool? = { _ in nil }
    ) {
        commentaryLanding = nil
        if case .note(let note) = place,
           CommentaryPaneContent.isHome(note, homeModuleID: homeModuleID, shown: shown, drawn: drawn(note)) {
            commentaryPlace = nil
        } else {
            commentaryPlace = place
        }
        land(on: place)
    }

    /// The reader's chapter now shows `shown` in the commentary
    /// `homeModuleID`: away at a note those chapters show, the pane goes
    /// home and lands on it (`CommentaryReturnReason.readerArrived`).
    @discardableResult
    func readerShows(
        _ shown: [LampVersification.Chapter], homeModuleID: String?, installedCommentaryIDs: [String],
        drawn: (CommentaryNotePlace) -> Bool? = { _ in nil }
    ) -> Bool {
        guard case .note(let note)? = commentaryPlace,
              CommentaryPaneContent.isHome(note, homeModuleID: homeModuleID, shown: shown, drawn: drawn(note), confirmed: true)
        else { return false }
        return returnToReader(because: .readerArrived, installedCommentaryIDs: installedCommentaryIDs)
    }

    /// A landing on `place`, a new one.
    private func land(on place: CommentaryPlace) {
        landingSerial += 1
        placeLanding = CommentaryPlaceLanding(place: place, serial: landingSerial)
    }

    /// The landing `serial` is made: it is not made again.
    func landingMade(_ serial: Int) {
        if placeLanding?.serial == serial { placeLanding = nil }
    }

    /// The verse to land on, once, by a chapter document drawn beside the
    /// reader's chapter of `reference` (its first row's, or for the English
    /// chapters another numbering covers, the reader's own: the landing is
    /// a verse of the reader's); nil, the landing kept, for any other.
    /// A chapter changed while away left the last chapter's document up
    /// while the new one was read, and that document took the landing
    /// (found by Codex).
    func takeCommentaryLanding(inChapterOf reference: Int?) -> Int? {
        guard let landing = commentaryLanding, let reference,
              LampBibleReferenceFormatter.components(of: landing).book == LampBibleReferenceFormatter.components(of: reference).book,
              LampBibleReferenceFormatter.components(of: landing).chapter == LampBibleReferenceFormatter.components(of: reference).chapter
        else { return nil }
        commentaryLanding = nil
        return landing
    }

    /// Takes up a tab's pane. A tab that has never chosen a tool starts on
    /// `defaultTool`, and one saved with a tool since removed — the
    /// translation tab, which side by side replaced — on the commentary.
    func adopt(_ sidebar: ReaderTabSidebar, defaultTool: String, aiEnabled: Bool = true) {
        study = sidebar.studyPane(defaultTool: defaultTool, aiEnabled: aiEnabled)
        scrollMemory.selectPin(study.pinPassage)
        isOpen = sidebar.pane != nil
        clearArticles()
        dictionaryQuery = sidebar.dictionaryQuery
        dictionaryLookup = sidebar.dictionaryKeys.isEmpty
            ? nil
            : DictionaryLookup(keys: sidebar.dictionaryKeys, word: sidebar.dictionaryWord)
        analysisKeys = sidebar.analysisKeys
        lookupMark = nil
    }

    /// Shows a word's entry, putting away any analysis opened over the last
    /// one: a word clicked in the reader is asked about from the start.
    /// `mark` is the reader's words it was clicked on, where it was.
    func lookUp(_ lookup: DictionaryLookup, mark: ReaderLookupMark? = nil) {
        clearArticles()
        dictionaryLookup = lookup
        analysisKeys = []
        apply(.showTool(.lexicon))
        lookupMark = mark
    }

    /// Shows the entry for a word looked up through the library, beside
    /// `reader`: the words it was clicked on are marked only where they
    /// are this tab's reader's. A request queued in one tab can be taken up
    /// by another, chosen before the first's pane appeared, which shows the
    /// entry and marks nothing (found by Codex).
    func lookUp(_ request: DictionaryLookupRequest, in reader: ReaderWorkspace) {
        lookUp(
            DictionaryLookup(keys: request.keys, word: request.word, subKeys: request.subKeys),
            mark: request.markedReader == ObjectIdentifier(reader) ? request.lookupMark : nil
        )
    }

    /// The mark the reader draws: only while this pane is on screen beside
    /// it (`isStudyShown`) showing the dictionary, and the entry the mark
    /// was made with is still the one up. A query typed in its place drops
    /// the lookup, and with it the mark.
    func shownLookupMark(isStudyShown: Bool) -> ReaderLookupMark? {
        guard isStudyShown, study.showing == .tool(.lexicon), dictionaryLookup != nil else { return nil }
        return lookupMark
    }

    /// The reader's words are no longer what the entry answers: the pane
    /// closed, the chapter, translation or column changed.
    func dropLookupMark() {
        if lookupMark != nil { lookupMark = nil }
    }

    /// Every write, including a delayed typed query, snapshots the whole pane.
    func record(in tabs: inout ReaderTabCollection) {
        var sidebar = ReaderTabSidebar(
            dictionaryQuery: dictionaryQuery,
            dictionaryKeys: dictionaryLookup?.keys ?? [],
            dictionaryWord: dictionaryLookup?.word,
            analysisKeys: analysisKeys
        )
        sidebar.setStudyPane(study, isOpen: isOpen)
        tabs.updateSelected(sidebar: sidebar)
    }

    func closeTab(_ id: UUID, in tabs: inout ReaderTabCollection) -> ReaderLocation? {
        if id == tabs.selectedID { record(in: &tabs) }
        let closed = tabs.closeWithRecent(id)
        recentPins.record(closed.toRecord)
        return closed.location
    }
}

extension DictionaryArticlePage {
    /// Reads an article again, given the page on screen.
    typealias Reread = @MainActor (DictionaryArticlePlace, LampLibrary, DictionaryArticlePage?) async throws -> DictionaryArticlePage?

    static let reread: Reread = { try await read($0, library: $1, current: $2) }
}

struct StudyInspectorView: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var scrollLink: ReaderScrollLink
    /// The tab's reader, to tell whether this is the pane a lookup is for.
    @EnvironmentObject private var reader: ReaderWorkspace
    @Environment(StudyPaneState.self) private var pane
    let isPresented: Bool
    /// Writes the pane back to its tab once typing in the dictionary has
    /// paused. Called from here because only this view watches the field;
    /// the window watching it would redraw at every keystroke.
    let recordTypedQuery: () -> Void
    /// The translation this window's reader is in, which an analysis opened
    /// here lists the verses of.
    var readerTranslationID: String?
    let choosePin: () -> Void

    private static let scrollLinkButtonWidth: CGFloat = 16

    private struct ArticleCopy: Equatable {
        let serial: Int
        let installed: DictionaryBrowseKey
    }

    /// The open article and its dictionary's installed copy; nil out of
    /// sight, where nothing is read until the pane is back.
    private var articleCopy: ArticleCopy? {
        guard isPresented, pane.isStudyOnScreen, let place = pane.articlePlace else { return nil }
        return ArticleCopy(serial: pane.articleSerial, installed: model.dictionaryBrowseKey(place.moduleID.string))
    }

    /// Only tools that follow the verse can scroll with the reader.
    private var tabSupportsScrollLink: Bool {
        if case .tool(let tool) = pane.study.showing { return tool != .lexicon }
        return false
    }

    var body: some View {
        @Bindable var pane = pane
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                StudyToolPicker(pane: pane)
                Spacer(minLength: 0)

                Button {
                    scrollLink.isLinked.toggle()
                } label: {
                    Label(
                        scrollLink.isLinked ? "Unlink Scrolling" : "Link Scrolling",
                        systemImage: scrollLink.isLinked ? "link.circle.fill" : "link.circle"
                    )
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: Self.scrollLinkButtonWidth)
                .disabled(!tabSupportsScrollLink)
                .help(scrollLinkHelp)

                Divider().frame(height: 18)
                StudyPinControl(choose: choosePin)
            }
            .padding(.horizontal, StudyPaneMetrics.contentInset)
            // The reader chat takes this column in its place, and its setup
            // row is a pane header's height; the tabs take the same, so
            // switching between the two does not move the line under them.
            .frame(height: LampMetrics.paneHeaderHeight)

            Divider()

            if case .tool(let tool) = pane.study.showing {
                HStack(spacing: 6) {
                    Image(systemName: tool.followIcon)
                    Text(tool.followLine)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, StudyPaneMetrics.contentInset)
                .padding(.vertical, 9)
                Divider()
            }

            switch pane.study.showing {
            case .pinned(let item):
                StudyPinnedItemView(item: item)
            case .tool(.lexicon):
                // The entry stays built beneath an analysis opened over it, so
                // Back returns to it as it was left — scrolled where it was —
                // rather than looking the word up again.
                ZStack {
                    LexiconInspector(
                        appearance: isPresented ? pane.studyAppearance : nil,
                        query: $pane.dictionaryQuery,
                        lookup: $pane.dictionaryLookup,
                        analyse: { pane.analysisKeys = [$0] }
                    )
                    .opacity(pane.analysisKeys.isEmpty && pane.articleState == nil ? 1 : 0)
                    .disabled(pane.articleState != nil)
                    .allowsHitTesting(pane.analysisKeys.isEmpty && pane.articleState == nil)
                    .accessibilityHidden(!pane.analysisKeys.isEmpty || pane.articleState != nil)
                    if pane.articleState != nil {
                        DictionaryArticleReader(page: pane.article)
                            .id(pane.article?.place.scrollPassage)
                            .task(id: articleCopy) { [articleCopy] in
                                guard let articleCopy else { return }
                                await pane.refreshArticle(installed: articleCopy.installed, library: model.library)
                            }
                    }
                    if !pane.analysisKeys.isEmpty {
                        StudyAnalysisView(
                            keys: $pane.analysisKeys,
                            translationID: readerTranslationID
                        )
                    }
                }
            case .tool(.verse):
                VerseInspectorView { keys, word, subKeys in
                    // The dictionary pane seeds the field from the lookup itself;
                    // clearing the query here would read as the user typing.
                    pane.lookUp(DictionaryLookup(keys: keys, word: word, subKeys: subKeys))
                }
            case .tool(.notes):
                NotesInspectorView().modifier(StudyNoteLinks())
            case .tool(.commentary):
                CommentaryInspectorView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            ReaderNativeContextMenuAugmenter(
                entries: [],
                openLink: { _ in },
                showsLinkCursor: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: pane.dictionaryQuery) {
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            if pane.isOnScreen { recordTypedQuery() }
        }
        .onAppear {
            let model = model
            pane.installedCopies = { [weak model] in model?.dictionaryInventory.revisions }
            // Inspector content can exist while its column is hidden. Leave the
            // request pending until the presented instance can retain the lookup.
            guard isPresented, isLookupDestination else { return }
            adoptDictionaryLookup(model.dictionaryLookupRequest)
        }
        .onChange(of: model.dictionaryLookupRequest) { _, request in
            guard isPresented, isLookupDestination else { return }
            adoptDictionaryLookup(request)
        }
        .onChange(of: isPresented) { _, presented in
            guard presented, isLookupDestination else { return }
            adoptDictionaryLookup(model.dictionaryLookupRequest)
        }
    }

    /// Whether a word looked up is this pane's to show. The request is the
    /// library's, one for the whole app: it belongs to the tab on screen in
    /// the window being used, not to a tab kept out of sight or to a window
    /// behind.
    private var isLookupDestination: Bool {
        pane.isOnScreen && (model.activeReader == nil || model.activeReader === reader)
    }

    private var scrollLinkHelp: String {
        if case .pinned = pane.study.showing { return "Pinned items don’t follow the passage" }
        guard tabSupportsScrollLink else {
            return "Lexicon follows a tapped word"
        }
        return scrollLink.isLinked
            ? "Stop this panel following the reader"
            : "Keep this panel on the verse you are reading"
    }

    private func adoptDictionaryLookup(_ request: DictionaryLookupRequest?) {
        guard let request, !request.keys.isEmpty else { return }
        pane.lookUp(request, in: reader)
        model.consumeDictionaryLookupRequest(request)
    }
}

/// Content that is still the last answer while a newer one is on its way.
///
/// Dimmed rather than removed: emptying the pane to a spinner and refilling it
/// is the lurch itself, and a reader who clicked a second word would rather see
/// the first word's entries fade for a moment than watch the column blank. Not
/// animated — these are hosted text views, and fading a column of them every
/// frame costs an offscreen buffer per frame for no gain.
private struct SupersededContent: ViewModifier {
    let isSuperseded: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isSuperseded ? 0.4 : 1)
            .allowsHitTesting(!isSuperseded)
    }
}

enum StudyPaneMetrics {
    /// The inset every study pane begins at, whatever it is showing.
    ///
    /// One number for all four panes and all of their states, because a pane
    /// spends a moment loading before it has anything to show: if the spinner
    /// and the entries it becomes start at different heights, the pane lurches
    /// as each lookup lands. Panes that use `VerseAnchoredScrollView` reach this
    /// through that view; the dictionary applies it to its own scroll views.
    static let contentInset: CGFloat = 16
}

extension View {
    /// Pins a study pane's empty or loading state to the top of the column.
    ///
    /// `ContentUnavailableView` and a labelled `ProgressView` both take all the
    /// height offered and centre themselves in it, which in a tall narrow column
    /// leaves the message floating in the middle and moves it every time the
    /// window resizes. Sizing to the content first gives the alignment something
    /// to act on.
    func studyPaneState() -> some View {
        fixedSize(horizontal: false, vertical: true)
            // Level with the first line of a loaded pane, so a state that stands
            // in for content hands over to it without anything moving.
            .padding(.top, StudyPaneMetrics.contentInset)
            .padding(.horizontal, StudyPaneMetrics.contentInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct NoteTarget {
    let editors: LibraryModel.ModuleEditors
    let id: String
    let name: String

    @MainActor init(_ id: String, in model: LibraryModel) {
        self.id = id
        self.name = model.noteModuleName(id)
        editors = model.editors(in: id)
    }

    @MainActor func pickerID(in model: LibraryModel) -> LampExactID {
        model.editableNoteModules.contains { LampExactID.same($0.id, id) }
            ? LampExactID(id) : LampExactID(LampPersonalModule.notes.id)
    }

    func message(for error: Error) -> String {
        if case LampLibraryError.moduleNotFound = error { return "The notes module “\(name)” is no longer available." }
        return error.localizedDescription
    }
}

/// One verse's note in one module, which is what a draft belongs to.
struct NoteDraftKey: Hashable, Comparable {
    let reference: Int
    let module: LampExactID

    init(_ reference: Int, _ moduleID: String) {
        self.reference = reference
        module = LampExactID(moduleID)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.reference, lhs.module.string) < (rhs.reference, rhs.module.string)
    }
}

/// A verse in the current chapter that has something to show in the notes panel.
struct NoteGroup: Identifiable {
    let id: Int
    let endReference: Int?
    /// Nil for a verse the translation being read leaves out, whose notes
    /// are the verse's all the same.
    let verse: LampVerse?
    let hasPersonalNote: Bool
    let editableNotes: [LampVerseNote]
    var hasOwnNote: Bool { hasPersonalNote || !editableNotes.isEmpty }
    let installedNotes: [LampVerseNote]

    func preview(in moduleID: String) -> LampVerseNote? {
        if let selected = editableNotes.first(where: { LampExactID.same($0.moduleID, moduleID) }) { return selected }
        // nil lets the card load My Notes.
        return hasPersonalNote ? nil : editableNotes.first ?? installedNotes.first
    }

    func needsEditor(composing: Int?, requested: Int?, isUnsaved: Bool) -> Bool {
        hasOwnNote || !installedNotes.isEmpty || composing == id || requested == id || isUnsaved
    }
}

private enum NoteEditorField: Hashable {
    case title
    case footnote(UUID)
}

struct NotesInspectorView: View {
    /// The commentary pane's commentary, which says whether a verse chosen
    /// here takes that pane back from front matter.
    @AppStorage("studyInspector.commentaryModuleID") private var preferredCommentaryID = ""
    @EnvironmentObject private var model: LibraryModel
    /// The tab's own reader, for its chapter and its verse: kept out of
    /// sight, a pane must go on showing its tab's, not follow the library to
    /// another tab's and drop what was written in it.
    @EnvironmentObject private var reader: ReaderWorkspace
    @Environment(StudyPaneState.self) private var studyPane
    @Environment(\.readerReferenceActions) private var referenceActions
    /// The reader's names for colours and styles, by set, for the chapter's
    /// highlights list.
    @State private var themesBySet: [String: [LampHighlightTheme]] = [:]
    @State private var isExporting = false
    @State private var exportedURL: URL?
    @State private var transferStatus: String?
    @State private var exportError: String?
    @State private var reloadToken = UUID()
    private var hasUnsavedNotes: Bool { !studyPane.unsavedNotes.isEmpty }
    private var target: NoteTarget { studyPane.target(in: model) }

    /// The note whose editor is open: the selected verse's, in the chosen
    /// module. Nil while reading, and for a verse in another chapter.
    private var shownNote: NoteDraftKey? {
        guard !isReadingNotes, let reference = reader.selectedVerseReference, isInChapter(reference) else { return nil }
        return NoteDraftKey(reference, target.id)
    }
    private var shownNoteIsUnsaved: Bool { shownNote.map(studyPane.unsavedNotes.contains) ?? false }
    private var shownDraft: PersonalNoteDraft? {
        shownNote.flatMap { studyPane.noteDraft(on: $0.reference, in: $0.module.string) }
    }
    /// The verse whose new note is open with unsaved words.
    private var newNoteReference: Int? {
        shownNoteIsUnsaved && shownDraft?.isSavedNote == false ? shownNote?.reference : nil
    }

    private func isInChapter(_ reference: Int) -> Bool {
        guard let chapter = reader.chapter else { return false }
        let place = LampBibleReferenceFormatter.components(of: reference)
        return place.book == chapter.book.id && place.chapter == chapter.number
    }

    /// The notes to read rather than to write: each drawn as it reads, with
    /// none of the editor, the highlight palette or the range around it.
    @AppStorage("notes.readingMode") private var isReadingNotes = false

    /// Every verse in the chapter worth a card: one that already carries a note of
    /// either kind, plus whichever verse is selected — so the panel is a chapter to
    /// scroll through rather than a single form, and there is always somewhere to
    /// start writing.
    private var groups: [NoteGroup] {
        guard let chapter = reader.chapter else { return [] }
        let verses = Dictionary(uniqueKeysWithValues: chapter.verses.map { ($0.id, $0) })
        // The chapter's verses, and any verse it leaves out that has notes or
        // is selected: a note written while reading another translation, or a
        // verse chosen from the companion side by side.
        // And any verse with a note typed but not saved, which may be its first.
        let unsaved = isReadingNotes ? [] : Set(studyPane.unsavedNotes.map(\.reference))
        var references = Set(verses.keys).union(model.notedReferences).union(unsaved)
        if let selected = reader.selectedVerseReference { references.insert(selected) }
        return references.sorted().compactMap { reference in
            guard isInChapter(reference) else { return nil }
            let installed = model.installedNotes(for: reference)
            let editable = model.editableNotesByReference[reference] ?? []
            let hasPersonal = model.hasPersonalNote(for: reference)
            let isSelected = reader.selectedVerseReference == reference
            guard hasPersonal || !editable.isEmpty || !installed.isEmpty || isSelected
                || unsaved.contains(reference) else { return nil }
            return NoteGroup(
                id: reference,
                endReference: (editable + installed).flatMap(\.verseReferences).max(),
                verse: verses[reference],
                hasPersonalNote: hasPersonal,
                editableNotes: editable,
                installedNotes: installed
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topLines
            Group {
                if reader.chapter == nil {
                    ContentUnavailableView(
                        "No Chapter Selected",
                        systemImage: "note.text",
                        description: Text("Open a Bible chapter to read and write notes on it.")
                    )
                    .studyPaneState()
                } else {
                    let groups = groups
                    VStack(spacing: 0) {
                        if groups.isEmpty {
                            ContentUnavailableView(
                                "No Notes in This Chapter",
                                systemImage: "note.text",
                                description: Text("Click a verse number in the reader to add a note or highlight.")
                            )
                            .studyPaneState()
                        } else {
                            VerseAnchoredScrollView(
                                anchors: groups.map { VerseAnchor(reference: $0.id, endReference: $0.endReference) },
                                focusedReference: reader.selectedVerseReference,
                                relayout: isReadingNotes ? 1 : 0,
                                landing: studyPane.noteToBringIntoView?.reference,
                                landed: { studyPane.noteToBringIntoView = nil }
                            ) {
                                ForEach(groups) { group in
                                    // Give the lazy stack one stable scroll target per verse.
                                    // Swapping a preview for an editor directly in the stack
                                    // can leave the previous editor mounted instead.
                                    VStack(alignment: .leading, spacing: 0) {
                                        noteCard(group)
                                    }
                                    .id(group.id)
                                }
                                if !isReadingNotes {
                                    chapterHighlights
                                }
                            }
                        }

                        Divider()
                        footer
                    }
                }
            }
        }
        // A note editor waiting before a verse is chosen, and after each one,
        // so choosing one never waits for a web view.
        .onAppear {
            studyPane.resolveNoteTarget(in: model)
            TipTapEditorPool.shared.prewarm(libraryRootURL: model.library.rootURL, compact: true)
        }
        .onChange(of: model.hasReadLibrary) { _, loaded in
            studyPane.resolveNoteTarget(in: model, firstRead: loaded)
        }
        .onChange(of: model.editableNoteModules) { _, _ in studyPane.resolveNoteTarget(in: model) }
        .onChange(of: studyPane.targetHasUnsavedNotes(in: model)) { _, unsaved in
            if !unsaved { studyPane.resolveNoteTarget(in: model) }
        }
        // A new note come back to stays open if its words are then cleared.
        .onChange(of: newNoteReference, initial: true) { _, reference in
            if let reference { studyPane.composingReference = reference }
        }
        .onChange(of: studyPane.noteToBringIntoView, initial: true) { _, note in
            guard let note else { return }
            isReadingNotes = false
            if let draft = studyPane.noteDraft(on: note.reference, in: note.module.string) { goTo(draft) }
        }
    }

    private func goTo(_ draft: PersonalNoteDraft) {
        isReadingNotes = false
        studyPane.showUnsavedNote(draft)
        if isInChapter(draft.reference) {
            reader.focusVerse(draft.reference)
        } else {
            referenceActions.openInCurrent(draft.reference)
        }
        studyPane.returnToReader(because: .verseChosen(draft.reference),
                                 installedCommentaryIDs: model.commentaries.map(\.id))
    }

    /// Above the notes rather than over them, so a card scrolls out of sight
    /// before it reaches these words.
    @ViewBuilder
    private var topLines: some View {
        let elsewhere = studyPane.unsavedNotes.filter { $0 != shownNote }.sorted()
        let failed = studyPane.failedNotes.filter { $0 != shownNote }.sorted()
        if studyPane.noteNotice != nil || !elsewhere.isEmpty || !failed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let notice = studyPane.noteNotice { Text(notice) }
                if !elsewhere.isEmpty {
                    notesLine("Unsaved:", elsewhere, help: "Go to this note, which has words you haven’t saved")
                }
                if !failed.isEmpty {
                    notesLine("Couldn’t finish:", failed, help: "Go to this note, which says what went wrong")
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
        }
    }

    /// Names notes whose editors aren't open, each a link to its verse.
    private func notesLine(_ heading: String, _ notes: [NoteDraftKey], help: String) -> some View {
        WrappingRow(spacing: 6) {
            Text(heading)
                .foregroundStyle(Color.lampSecondaryText)
            ForEach(notes, id: \.self) { note in
                if let draft = studyPane.noteDraft(on: note.reference, in: note.module.string) {
                    let verse = LampBibleReferenceFormatter.describeRange(from: note.reference, to: note.reference)
                    Button(note.module == LampExactID(target.id) ? verse : "\(verse) (\(draft.target.name))") {
                        goTo(draft)
                    }
                    .buttonStyle(.lampText(.lampLink))
                    .help(help)
                }
            }
        }
    }

    @ViewBuilder
    private func noteCard(_ group: NoteGroup) -> some View {
        let unsaved = studyPane.unsavedDraft(on: group.id, preferring: target.id)
        if isReadingNotes {
            NoteReadingCard(group: group, reloadToken: reloadToken) { id in
                if let id, !studyPane.chooseNoteModule(id, in: model) { return }
                reader.focusVerse(group.id)
                studyPane.returnToReader(because: .verseChosen(group.id), installedCommentaryIDs: model.commentaries.map(\.id))
                isReadingNotes = false
            }
        } else if group.id == reader.selectedVerseReference,
                  !group.needsEditor(composing: studyPane.composingReference, requested: studyPane.noteToCompose,
                                     isUnsaved: shownNoteIsUnsaved || shownDraft?.hasUnseenError == true) {
            // A verse with no note yet: a line offering one, not an empty
            // editor, which stood over the chapter's highlights and pushed
            // them out of sight.
            HStack(alignment: .firstTextBaseline) {
                Text(LampBibleReferenceFormatter.describeRange(from: group.id, to: group.id))
                    .font(.headline)
                Spacer()
                Button("Add a Note", systemImage: "square.and.pencil") {
                    studyPane.composingReference = group.id
                }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
                .help("Write a note on this verse")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .lampCard(padding: 14)
        } else if group.id == reader.selectedVerseReference {
            PersonalNoteEditor(
                reference: group.id,
                verse: group.verse,
                target: target,
                editableNotes: group.editableNotes,
                hasPersonalNote: group.hasPersonalNote,
                installedNotes: group.installedNotes,
                reloadToken: reloadToken
            )
        } else {
            Button {
                if let unsaved { studyPane.showUnsavedNote(unsaved) }
                reader.focusVerse(group.id)
                studyPane.returnToReader(because: .verseChosen(group.id), installedCommentaryIDs: model.commentaries.map(\.id))
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(LampBibleReferenceFormatter.describeRange(
                            from: group.id,
                            to: group.endReference ?? group.id
                        ))
                        .font(.headline)
                        Spacer()
                        if unsaved != nil {
                            Text("Unsaved")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.lampSecondaryText)
                        }
                        if group.hasOwnNote {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(.orange)
                        }
                        if !group.installedNotes.isEmpty {
                            Image(systemName: "books.vertical")
                                .foregroundStyle(.purple)
                        }
                    }
                    if let unsaved {
                        NotePreviewText(title: unsaved.current.title, content: unsaved.current.content, ifEmpty: "No text")
                    } else if let preview = group.preview(in: target.id) {
                        // The note as a reader would hear it, not as it is
                        // written: three lines of raw Markdown spend one of
                        // them on a picture's filename.
                        Text(WritingStatistics.snippet(from: preview.content, limit: 200))
                            .font(.callout)
                            .foregroundStyle(Color.lampSecondaryText)
                            .lineLimit(3)
                    } else if group.hasPersonalNote {
                        PersonalNotePreview(reference: group.id, reloadToken: reloadToken)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Filled, unlike the same note in Read mode: here it is a
                // container to pick between, as the verse cards are, and not
                // a column of text being read.
                .lampCard(padding: 14)
                .contentShape(RoundedRectangle(cornerRadius: LampMetrics.cardRadius))
            }
            .buttonStyle(.plain)
            .help("Edit the note on this verse")
        }
    }

    /// The chapter's highlights, each with its colour and the words it
    /// marks, so they can be seen and gone to from the pane, rather than only
    /// found by scrolling the text. All of the reader's highlights are a
    /// search away.
    @ViewBuilder
    private var chapterHighlights: some View {
        let rows = highlightRows
        if !rows.isEmpty, let chapter = reader.chapter {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Highlights in \(chapter.book.name) \(chapter.number)", systemImage: "highlighter")
                        .lampSectionHeading()
                    Spacer()
                    Button("All Highlights") {
                        reader.requestedSearchTab = SearchTab(kind: .highlights)
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .foregroundStyle(.tint)
                    .help("Every highlight, in Search")
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.highlight.id) { index, row in
                        if index > 0 { Divider().padding(.leading, 18) }
                        highlightRow(row, chapter: chapter)
                    }
                }
                .lampCard(padding: 6)
            }
            .padding(.top, 6)
            .task(id: Set(rows.map(\.highlight.setID))) {
                var loaded: [String: [LampHighlightTheme]] = [:]
                for setID in Set(rows.map(\.highlight.setID)) {
                    loaded[setID] = (try? await model.library.highlightThemes(setID: setID)) ?? []
                }
                if loaded != themesBySet { themesBySet = loaded }
            }
        }
    }

    private func themeName(of highlight: LampVerseHighlight) -> String? {
        let hex = (highlight.color ?? "FFCC00").trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        return themesBySet[highlight.setID]?.first { $0.color == hex && $0.style == highlight.style }?.name
    }

    private var highlightRows: [(verse: LampVerse, highlight: LampVerseHighlight)] {
        guard let chapter = reader.chapter else { return [] }
        return chapter.verses.flatMap { verse in
            model.personalHighlights(for: verse.id, in: reader.selectedTranslationID)
                .sorted { $0.startOffset < $1.startOffset }
                .map { (verse, $0) }
        }
    }

    /// The words a highlight marks, with an ellipsis where it begins or ends
    /// inside the verse: the verse whole read as though all of it was marked.
    private func markedWords(_ highlight: LampVerseHighlight, in verse: LampVerse) -> String {
        let characters = Array(verse.text)
        let start = min(max(highlight.startOffset, 0), characters.count)
        let end = min(max(highlight.endOffset, start), characters.count)
        let words = String(characters[start..<end]).trimmingCharacters(in: .whitespaces)
        return (start > 0 ? "…" : "") + words + (end < characters.count ? "…" : "")
    }

    private func highlightRow(
        _ row: (verse: LampVerse, highlight: LampVerseHighlight),
        chapter: LampChapter
    ) -> some View {
        let isSelected = reader.selectedVerseReference == row.verse.id
        let color = Color(lampHex: row.highlight.color ?? "FFCC00") ?? .yellow
        return Button {
            reader.focusVerse(row.verse.id)
            studyPane.returnToReader(because: .verseChosen(row.verse.id), installedCommentaryIDs: model.commentaries.map(\.id))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color)
                    .frame(width: 4, height: 14)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text("\(chapter.number):\(row.verse.number)")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 34, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    if let theme = themeName(of: row.highlight) {
                        Text(theme)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Text(markedWords(row.highlight, in: row.verse))
                        .font(.callout)
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                isSelected ? AnyShapeStyle(Color.primary.opacity(0.07)) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Go to verse \(row.verse.number)")
    }

    @ViewBuilder
    private var footer: some View {
        HStack {
            // `LampSegmentedPicker`, not the system's, which fills the
            // chosen segment with the accent: ColorRules.md names a choice
            // among modes as the one place the accent does not go, and this
            // is one. It was the last pane still on the system control.
            LampSegmentedPicker(
                "Notes",
                selection: $isReadingNotes,
                items: [
                    .init(id: true, title: "Read", systemImage: "book"),
                    .init(id: false, title: "Edit", systemImage: "square.and.pencil"),
                ]
            )
            // Reading would put away an editor holding unsaved words.
            .disabled(shownNoteIsUnsaved)
            .help(shownNoteIsUnsaved
                ? "Save or revert this note before reading"
                : "Read the chapter’s notes, or edit them")
            if isExporting {
                ProgressView()
                    .controlSize(.small)
            } else if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let exportedURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                } label: {
                    Label("Exported", systemImage: "checkmark.circle")
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Show \(exportedURL.lastPathComponent) in Finder")
            } else if let transferStatus {
                Label(transferStatus, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu("Study Data", systemImage: "arrow.up.arrow.down.square") {
                Menu("Notes for \(currentBookName)") {
                    Button("JSON…") { export(.notes, format: .json) }
                    Button("Lamp Module…") { export(.notes, format: .lamp) }
                }
                Menu("Highlights for \(model.selectedTranslation?.abbreviation ?? "Translation")") {
                    Button("JSON…") { export(.highlights, format: .json) }
                    Button("Lamp Module…") { export(.highlights, format: .lamp) }
                }
                Divider()
                Button("Import Study Data…", systemImage: "square.and.arrow.down") {
                    importStudyData()
                }
            }
            .lampMenu()
            .disabled(hasUnsavedNotes || isExporting)
            .help(hasUnsavedNotes
                ? "Save or revert your unsaved notes before transferring study data"
                : "Import or export personal study data")
            .fixedSize()
        }
        .padding()
        // The pane is a secondary one, so its controls are compact — the rule
        // on `LampButtonMetrics`. On the row, so the toggle and the menu
        // cannot drift apart.
        .controlSize(.small)
    }

    private var currentBookName: String {
        reader.chapter?.book.name ?? "Current Book"
    }

    private func export(_ kind: PersonalStudyExportKind, format: PersonalStudyExportFormat) {
        guard let bookNumber = reader.chapter?.book.id,
              let translationID = reader.selectedTranslationID else { return }
        isExporting = true
        exportError = nil
        exportedURL = nil
        transferStatus = nil
        Task {
            do {
                let document: LampPortableStudyDocument
                switch kind {
                case .notes:
                    document = try await model.library.personalNotesDocument(bookNumber: bookNumber)
                case .highlights:
                    document = try await model.library.personalHighlightsDocument(
                        translationID: translationID
                    )
                }

                let panel = NSSavePanel()
                panel.title = format == .json ? "Export Study Data" : "Export Lamp Module"
                panel.prompt = "Export"
                panel.nameFieldStringValue = format == .json
                    ? document.suggestedJSONFilename
                    : document.suggestedModuleFilename
                panel.allowedContentTypes = format == .json
                    ? [.json]
                    : [UTType(exportedAs: "com.neus.lamp-bible.lamp", conformingTo: .data)]
                panel.canCreateDirectories = true

                guard panel.runModal() == .OK, let destinationURL = panel.url else {
                    isExporting = false
                    return
                }
                try await Task.detached(priority: .userInitiated) {
                    switch format {
                    case .json:
                        let hasSecurityScope = destinationURL.startAccessingSecurityScopedResource()
                        defer {
                            if hasSecurityScope { destinationURL.stopAccessingSecurityScopedResource() }
                        }
                        try document.jsonData.write(to: destinationURL, options: .atomic)
                    case .lamp:
                        _ = try LampModuleCompiler().compile(
                            data: document.jsonData,
                            sourceFilename: document.suggestedJSONFilename,
                            destinationURL: destinationURL
                        )
                    }
                }.value
                exportedURL = destinationURL
            } catch {
                exportError = error.localizedDescription
            }
            isExporting = false
        }
    }

    private func importStudyData() {
        let panel = NSOpenPanel()
        panel.title = "Import Personal Study Data"
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json, .data]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let sourceURLs = panel.urls
        isExporting = true
        exportError = nil
        exportedURL = nil
        transferStatus = nil
        Task {
            do {
                var importedCount = 0
                var skippedCount = 0
                for sourceURL in sourceURLs {
                    let result = try await model.library.importPersonalStudyData(from: sourceURL)
                    importedCount += result.importedCount
                    skippedCount += result.skippedCount
                }
                transferStatus = skippedCount == 0
                    ? "Imported \(importedCount)"
                    : "Imported \(importedCount), kept \(skippedCount) existing"
            } catch {
                exportError = error.localizedDescription
            }
            // The files before one that failed are in.
            model.reloadCurrentChapterStudyData()
            // The open editor is keyed on this, so it picks up whatever the
            // import wrote over the note it is showing.
            reloadToken = UUID()
            isExporting = false
        }
    }
}

/// A module's note drawn as it was written.
///
/// It was printed as its source — `![tomb](media/TOMB)`, `[Romans
/// 8:1](lampbible://…)`, `**weight**` — because a note was one `Text`. A
/// notes module is written the way a writing is, so it is shown by the same
/// renderer: its pictures appear, its scripture links are links, and its
/// headings and lists have their shape back.
///
/// The pictures resolve against the module rather than a verse. A module
/// declares them once at its root and its notes point at them by id, which is
/// what `noteMediaOwnerID(of:)` answers; a note of the reader's own is one
/// per verse and keyed by it.
private struct InstalledNoteContent: View {
    let note: LampVerseNote
    let libraryRootURL: URL

    /// The pane's own text, not the reader's prose settings: this is a panel
    /// beside the chapter rather than something read at length, and a note
    /// set two sizes above the labels around it fights them.
    private static let fontSize = 13.0
    private static let lineSpacing = 3.0

    var body: some View {
        // Markers are shown as ¹ ² ³ in reading order, whatever the module
        // labelled them, with the definitions beneath. Not linked: a link
        // needs somewhere to scroll to, and each note here is a few lines
        // with its notes already in view.
        let numbered = LampDevotionalFootnotes.numbered(
            content: note.content,
            footnotes: note.footnotes.isEmpty
                ? nil
                : LampPersonalMarkdownWriter.footnoteDefinitions(
                    note.footnotes.map { (id: $0.id, content: $0.content) }
                )
        )
        VStack(alignment: .leading, spacing: 10) {
            DevotionalContentView(
                markdown: LampDevotionalFootnotes.displayContent(numbered),
                libraryRootURL: libraryRootURL,
                devotionalID: LampLibrary.noteMediaOwnerID(of: note),
                // Decoded one entry at a time, so a reference this Lamp
                // cannot read costs its own picture and not the rest.
                mediaReferences: LampMediaReference.list(fromJSON: note.mediaJSON),
                mediaScope: .note,
                fontSize: Self.fontSize,
                lineSpacing: Self.lineSpacing,
                typeface: .sansSerif,
                // The title is already the line above this.
                titleShownAbove: note.title
            )
            if !numbered.footnotes.isEmpty {
                DevotionalFootnoteList(
                    footnotes: numbered.footnotes,
                    fontSize: Self.fontSize - 1,
                    lineSpacing: Self.lineSpacing,
                    typeface: .sansSerif
                )
            }
        }
    }
}

/// A verse's notes to read: the personal note as it reads, then any
/// installed ones, with none of the editor's controls. A selected verse with
/// no note says so, so a click in the reader always lands somewhere.
/// A note folded to a row: its title and first lines, so the chapter's
/// notes can be told apart without switching to Read. Every row said only
/// "Personal note".
private struct PersonalNotePreview: View {
    @EnvironmentObject private var model: LibraryModel
    let reference: Int
    let reloadToken: UUID
    @State private var note: LampVerseNote?

    var body: some View {
        NotePreviewText(title: note?.title ?? "", content: note?.content, ifEmpty: "Personal note")
        .task(id: model.personalNoteLoad(reference, token: reloadToken)) {
            note = try? await model.personalNote(for: reference)
        }
    }
}

/// A folded note's title and first lines.
private struct NotePreviewText: View {
    let title: String
    let content: String?
    let ifEmpty: String

    var body: some View {
        let words = content.map { WritingStatistics.snippet(from: $0, limit: 200) } ?? ""
        VStack(alignment: .leading, spacing: 3) {
            if !title.isEmpty {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
            }
            if !words.isEmpty || title.isEmpty {
                Text(words.isEmpty ? ifEmpty : words)
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
                    .lineLimit(title.isEmpty ? 3 : 2)
            }
        }
    }
}

struct NoteModuleHeading: View {
    let modules: [LampEditableModule]
    @Binding var selection: LampExactID
    var showFallback = false

    var body: some View {
        if modules.isEmpty && !showFallback {
            Label("Personal Note", systemImage: "note.text")
                .lampSectionHeading()
        } else {
            HStack {
                Text("Write in")
                LampMenuPicker(
                    "Write in", selection: $selection,
                    items: [.init(id: LampExactID(LampPersonalModule.notes.id), title: LampPersonalModule.notes.name)]
                        + modules.map { .init(id: LampExactID($0.id), title: $0.name) }
                )
                .controlSize(.small)
            }
        }
    }
}

struct NamedNote: Identifiable {
    let note: LampVerseNote
    let name: String
    var id: LampExactID { LampExactID(note.moduleID) }

    @MainActor static func rows(
        personal: LampVerseNote?, editable: [LampVerseNote], excluding moduleID: String?, model: LibraryModel
    ) -> [NamedNote] {
        ([personal].compactMap { $0 } + editable).compactMap { note in
            if let moduleID, LampExactID(note.moduleID) == LampExactID(moduleID) { return nil }
            return NamedNote(note: note, name: model.noteModuleName(note.moduleID))
        }
    }
}

struct OtherNotes: View {
    @EnvironmentObject private var model: LibraryModel
    let rows: [NamedNote]
    var canEdit = true
    let edit: (String) -> Void

    var body: some View {
        ForEach(rows) { row in
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.name).font(.headline)
                    Spacer()
                    Button("Edit") { edit(row.note.moduleID) }
                        .buttonStyle(.lampText)
                        .disabled(!canEdit)
                }
                if let title = row.note.title { Text(title).font(.title3.weight(.semibold)) }
                InstalledNoteContent(note: row.note, libraryRootURL: model.library.rootURL)
            }
        }
    }
}

private struct NoteReadingCard: View {
    @EnvironmentObject private var model: LibraryModel
    let group: NoteGroup
    let reloadToken: UUID
    let edit: (String?) -> Void
    @State private var personalNote: LampVerseNote?
    @State private var hasLoaded = false

    private var lastReference: Int {
        max(personalNote?.verseReferences.max() ?? group.id, group.endReference ?? group.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(LampBibleReferenceFormatter.describeRange(from: group.id, to: lastReference))
                    .font(.headline)
                Spacer()
                Button("Edit", systemImage: "square.and.pencil") { edit(nil) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.lampText)
                    .help(personalNote == nil ? "Write a note on this verse" : "Edit the note on this verse")
            }

            if !model.editableNoteModules.isEmpty {
                OtherNotes(rows: NamedNote.rows(
                    personal: personalNote, editable: group.editableNotes, excluding: nil, model: model)
                ) { edit($0) }
            } else if let personalNote {
                VStack(alignment: .leading, spacing: 6) {
                    if let title = personalNote.title {
                        Text(title)
                            .font(.title3.weight(.semibold))
                    }
                    InstalledNoteContent(note: personalNote, libraryRootURL: model.library.rootURL)
                }
            }

            ForEach(Array(group.installedNotes.enumerated()), id: \.element.id) { index, note in
                if personalNote != nil || !group.editableNotes.isEmpty || index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.noteModuleName(note.moduleID))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let title = note.title {
                        Text(title)
                            .font(.headline)
                    }
                    InstalledNoteContent(note: note, libraryRootURL: model.library.rootURL)
                }
            }

            if hasLoaded, personalNote == nil, group.editableNotes.isEmpty, group.installedNotes.isEmpty {
                Text("No note on this verse.")
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The hairline alone, with no fill: notes are read at length, and a
        // card lifted off the pane under a column of text makes it harder to
        // read, not easier. The hairline still says where one note ends and
        // the next begins — and it is there whether or not the verse is
        // chosen, since an accent ring round the chosen one drew more than it
        // said.
        .lampCard(padding: 16, filled: false)
        .task(id: model.personalNoteLoad(group.id, token: reloadToken)) {
            personalNote = group.hasPersonalNote ? try? await model.personalNote(for: group.id) : nil
            hasLoaded = true
        }
    }
}

struct NoteMediaDestination {
    let reference: Int
    let moduleID: String

    var ownerID: String {
        moduleID == LampPersonalModule.notes.id
            ? LampLibrary.noteMediaOwnerID(reference)
            : LampLibrary.noteModuleMediaOwnerID(moduleID)
    }

    func store(_ url: URL, in library: LampLibrary) async throws -> URL {
        try await library.storeNotePicture(url, destination: self)
    }
}

private extension LampLibrary {
    // Check and copy in one actor turn so deletion cannot slip between them.
    func storeNotePicture(_ url: URL, destination: NoteMediaDestination) throws -> URL {
        let id = destination.moduleID
        if id != LampPersonalModule.notes.id, try editableModule(id: id)?.kind != .notes {
            throw LampLibraryError.moduleNotFound(id)
        }
        return try storePersonalMedia(from: url, scope: .note, ownerID: destination.ownerID)
    }
}

extension LampLibrary {
    /// Deletes a verse's note if `isAsked` says the stored one is the note the
    /// question was about, and returns it if not. Read and deleted in one actor
    /// turn, so a note sync brings in can't slip between them.
    func deleteNote(
        on reference: Int, in moduleID: String, if isAsked: @Sendable (LampVerseNote) -> Bool
    ) throws -> LampVerseNote? {
        if let stored = try verseNotes(reference: reference, moduleID: moduleID).first, !isAsked(stored) { return stored }
        return try setPersonalVerseNote(reference: reference, moduleID: moduleID, content: "",
                                        verseReferences: [reference], footnotes: [])
    }
}

/// Several windows can edit the same verse. A module editor can also
/// recover its draft in My Notes if the module disappears.
@MainActor
enum OpenNoteEditors {
    private static var editors: [UUID: Int] = [:]

    static var verses: Set<Int> { Set(editors.values) }

    @MainActor
    final class Hold {
        private let token = UUID()

        init(_ verse: Int) {
            editors[token] = verse
        }

        isolated deinit {
            editors[token] = nil
        }

        // A save or copy keeps its original verse even if the editor moves or closes.
        @discardableResult
        func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
            Task {
                defer { withExtendedLifetime(self) {} }
                await work()
            }
        }
    }
}

/// Keeps a verse's draft open for as long as SwiftUI keeps its editor. The web
/// page's callbacks keep a copy of the editor after it closes, so this stays
/// out of the editor itself.
@MainActor
private final class OpenNoteDraft: ObservableObject {
    let draft: PersonalNoteDraft
    private weak var pane: StudyPaneState?

    init(on reference: Int, in target: NoteTarget, pane: StudyPaneState) {
        draft = pane.openNoteDraft(on: reference, in: target)
        self.pane = pane
    }

    isolated deinit {
        pane?.closeNoteDraft(draft)
    }
}

private struct WithOpenNoteDraft<Content: View>: View {
    @StateObject private var open: OpenNoteDraft
    private let content: (PersonalNoteDraft) -> Content

    init(
        on reference: Int, in target: NoteTarget, pane: StudyPaneState,
        @ViewBuilder content: @escaping (PersonalNoteDraft) -> Content
    ) {
        _open = StateObject(wrappedValue: OpenNoteDraft(on: reference, in: target, pane: pane))
        self.content = content
    }

    var body: some View { content(open.draft) }
}

/// The words being written for one verse's note in one module. The pane keeps
/// it (`StudyPaneState.openNoteDraft`), so it outlives the editor's row.
@MainActor @Observable
final class PersonalNoteDraft {
    /// Everything a save writes. Two are equal only when spelled the same,
    /// byte for byte, as core tells notes apart.
    struct Fields: Equatable {
        var title = ""
        var content = ""
        /// Every verse the note covers: a stored note's own list, whatever chapter or translation is open.
        var verseReferences: [Int]
        var footnotes: [NoteFootnoteDraft] = []
        // Keeping the original JSON preserves fields written by newer versions.
        var mediaJSON: String?

        /// An empty note on one verse.
        init(on reference: Int) { verseReferences = [reference] }

        init(_ note: LampVerseNote?, on reference: Int) {
            self.init(on: reference)
            guard let note else { return }
            title = note.title ?? ""
            content = note.content
            verseReferences = note.verseReferences
            footnotes = note.footnotes.map(NoteFootnoteDraft.init)
            mediaJSON = note.mediaJSON
        }

        static func == (a: Fields, b: Fields) -> Bool {
            a.verseReferences == b.verseReferences && a.title.isSpelled(like: b.title) && a.content.isSpelled(like: b.content)
                && LampExactID.same(a.mediaJSON, b.mediaJSON) && a.footnotes == b.footnotes
        }

        /// Takes each of `new`'s fields where this one is still `old`'s.
        mutating func replace(_ old: Fields, with new: Fields) {
            if title.isSpelled(like: old.title) { title = new.title }
            if content.isSpelled(like: old.content) { content = new.content }
            if verseReferences == old.verseReferences { verseReferences = new.verseReferences }
            if footnotes == old.footnotes { footnotes = new.footnotes }
            if LampExactID.same(mediaJSON, old.mediaJSON) { mediaJSON = new.mediaJSON }
        }

        /// Whether saving these over `stored` would change nothing, as core compares notes.
        func saysTheSame(as stored: Fields) -> Bool {
            var edit = self
            // A save with no pictures leaves the stored ones.
            edit.mediaJSON = mediaJSON ?? stored.mediaJSON
            return !hasFootnoteWithoutID && (try? LampLibrary.saysTheSame(stored.note, edit.note)) == true
        }

        /// Whether either of two drafts could be saved over the other without changing it.
        func isSameNote(as other: Fields) -> Bool {
            self == other || saysTheSame(as: other) && other.saysTheSame(as: self)
        }

        /// These fields alone as a note, for that comparison.
        private var note: LampVerseNote {
            LampVerseNote(reference: 0, title: title, content: content, verseReferences: verseReferences,
                          footnotes: footnotes.compactMap(\.lampFootnote), mediaJSON: mediaJSON)
        }

        /// Whether a footnote has words and no ID. It can't be stored, so a save leaves its words out.
        var hasFootnoteWithoutID: Bool {
            footnotes.contains {
                $0.lampFootnote == nil && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }

        /// Whether they hold no words, as core finds none in a blank edit.
        var isBlank: Bool {
            !hasFootnoteWithoutID && LampLibrary.VerseNoteEdit(
                title: title, content: content, footnotes: footnotes.compactMap(\.lampFootnote)).isEmpty
        }
    }

    let reference: Int
    let target: NoteTarget
    /// Where the reads of its pages are counted (`StudyPaneState.pageReads`).
    let reads: PageReleaseReads
    var key: NoteDraftKey { NoteDraftKey(reference, target.id) }
    var isInMyNotes: Bool { target.id == LampPersonalModule.notes.id }
    var destination: NoteMediaDestination { NoteMediaDestination(reference: reference, moduleID: target.id) }
    // Weak, because the pane keeps its drafts.
    @ObservationIgnored fileprivate weak var pane: StudyPaneState?
    /// The page showing this draft, for a picture whose copy ends after its editor has closed or changed.
    @ObservationIgnored fileprivate weak var page: TipTapEditorCoordinator?
    /// The pages showing this draft, each until it has handed over its last words.
    @ObservationIgnored private var openPages: Set<ObjectIdentifier> = []

    var current: Fields { didSet { changed() } }
    private(set) var saved: Fields
    /// The stored note this draft was last in step with, or was last told of.
    @ObservationIgnored private var base: LampVerseNote?
    /// The stored note these words were begun from, the only one a save nobody asked for may replace.
    @ObservationIgnored private var origin: LampVerseNote?
    /// What a save in flight is writing.
    @ObservationIgnored private var submitted: Fields?
    /// Counts the saves and deletions that have ended, so a read begun before one can be told from a later one.
    @ObservationIgnored private(set) var finishedWrites = 0
    /// Counts the reads of the stored note offered to this draft, so an older one can't follow a newer.
    @ObservationIgnored private var takes = 0
    var seed: StudyPaneState.NoteQuote?
    var seededContent = ""
    /// Why a save failed, until one doesn't.
    private(set) var saveError: String? {
        didSet {
            if saveError == nil { refusal = nil }
            errorChanged()
        }
    }
    /// What else failed: a picture, a deletion or a read.
    private(set) var otherError: String? {
        didSet {
            if otherError == nil { saysWhyKept = false }
            errorChanged()
        }
    }

    /// Why a save nobody asked for wasn't tried: only the reader can settle these.
    enum Refusal {
        case differsInAnotherTab, footnoteWithoutID

        var message: String {
            switch self {
            case .differsInAnotherTab:
                "This note is open in another tab with different words, so neither was saved. Save the one you want to keep."
            case .footnoteWithoutID:
                "A footnote in this note has words but no ID, so the note was not saved. Give the footnote an ID or remove it, then save."
            }
        }
    }
    @ObservationIgnored private(set) var refusal: Refusal?
    var errorMessage: String? {
        get {
            let said = [otherError, saveError].compactMap { $0 }
            return said.isEmpty ? nil : said.joined(separator: " ")
        }
        set {
            otherError = newValue
            saveError = nil
        }
    }
    /// Something failed out of sight. True until an editor that shows the message goes out of sight.
    private(set) var hasUnseenError = false
    /// The editor rows that have this draft and are scrolled into sight.
    @ObservationIgnored fileprivate var rowsInSight: Set<UUID> = [] { didSet { sightChanged() } }
    /// Whether an editor in sight, in the tab on screen, has this draft.
    @ObservationIgnored private var isShown = false
    /// The times its page has been asked for its words and hasn't answered.
    @ObservationIgnored private var pageReads = 0
    /// Whether its page, last asked for its words, didn't give them.
    @ObservationIgnored private var pageIsUnread = false
    /// The page that was last said not to have given its words.
    @ObservationIgnored private weak var failedPage: TipTapEditorCoordinator?
    /// The words the reader chose to lose by quitting. Lamp doesn't save them by itself unless they are added to.
    @ObservationIgnored private(set) var declined: Fields?
    /// The stored note has changed since these words were begun, and Save would replace that change.
    private(set) var changedElsewhere = false
    /// That change added the reader's own words, from a module that has gone.
    /// Quitting then doesn't offer to replace it.
    @ObservationIgnored private(set) var otherHoldsRecovery = false
    /// Counts the times it was told of one, so that a save clears only what came before it.
    @ObservationIgnored private var recoveriesHeard = 0
    /// False until the stored note is first read. Nothing may be typed before then.
    private(set) var hasLoaded = false
    var isLoading = true
    var isSaving = false {
        didSet {
            if oldValue, !isSaving { finishedWrites += 1 }
            if isSaving, countedWrites == nil {
                countedWrites = pane?.pendingWrites
                countedWrites?.begin()
            } else if !isSaving {
                countedWrites?.end()
                countedWrites = nil
            }
            changed()
        }
    }
    /// Where the save on its way is counted.
    @ObservationIgnored private var countedWrites: LampPendingWrites?
    var isAttaching = false { didSet { changed() } }
    var confirmingDeletion = false
    /// The stored note the question before a deletion was asked about.
    @ObservationIgnored private var askedToDelete: LampVerseNote?
    var noteToDelete: LampVerseNote? { askedToDelete ?? base }
    /// Whether `otherError` says why the note wasn't deleted. The changed note is taken next, and leaves it said.
    @ObservationIgnored private var saysWhyKept = false
    private(set) var editorID = UUID()
    /// What was last saved in My Notes because the module had gone, and the
    /// pages that showed it. One can still be typed in until it is taken down.
    /// `begun` is what the draft held when one gave more.
    @ObservationIgnored private var moved: (words: Fields, note: LampVerseNote, pages: Set<UUID>, begun: String?)?

    init(reference: Int, target: NoteTarget, reads: PageReleaseReads = .shared) {
        self.reference = reference
        self.reads = reads
        self.target = target
        current = Fields(on: reference)
        saved = Fields(on: reference)
    }

    private func changed() {
        pane?.noteDraftChanged(self)
    }

    private func errorChanged() {
        guard hasUnseenError, errorMessage == nil else { return }
        hasUnseenError = false
        changed()
    }

    fileprivate func sightChanged() {
        let wasShown = isShown
        isShown = !rowsInSight.isEmpty && pane?.isStudyOnScreen == true
        guard wasShown, !isShown, hasUnseenError else { return }
        hasUnseenError = false
        changed()
    }

    /// Says that something asked for here failed. A note that can't be read
    /// isn't told this way: it is read again whenever its editor returns.
    func fail(_ message: String, toSave: Bool = false) {
        if toSave {
            saveError = message
        } else if hasUnseenError, let otherError {
            if !otherError.contains(message) { self.otherError = "\(otherError) \(message)" }
        } else {
            otherError = message
        }
        hasUnseenError = !isShown
        pane?.noteFailed(self)
        changed()
    }

    /// Whether word of a failure has to stay: nobody has seen it, it says why the
    /// note wasn't deleted, or it failed as its tab, its window or Lamp goes.
    private var keepsError: Bool { hasUnseenError || saysWhyKept || pane?.closings.contains { $0.hasFailed(self) } == true }

    /// Says why the note wasn't deleted.
    func failToDelete(_ message: String) {
        fail(message)
        saysWhyKept = true
    }

    /// Leaves the words unsaved, and says why.
    func refuse(_ refusal: Refusal) {
        fail(refusal.message, toSave: true)
        self.refusal = refusal
    }

    /// Says that a page may have held words it never gave.
    func failToRead() {
        failedPage = page
        fail(Self.unreadPage)
    }
    private static let unreadPage = "Lamp couldn’t read what was last typed in this note, so some of it may be missing."

    var isSavedNote: Bool {
        !saved.title.isEmpty || !saved.content.isEmpty || !saved.footnotes.isEmpty || saved.mediaJSON != nil
    }

    var isBusy: Bool { isLoading || isSaving || isAttaching }
    // The stored note's read isn't counted: one cancelled as its editor closed never ends.
    var wouldLoseWork: Bool { hasUnsavedEdits || hasUnseenError || isSettling || mayMissTyping }
    /// Unsaved, and not blank: a note whose words were cleared is left as it is stored.
    var hasWordsToSave: Bool { hasUnsavedEdits && !current.isBlank }
    /// Whether a page, open or let go, was asked for its words and hasn't answered.
    var owesWords: Bool { pageReads > 0 || isPageOwed }
    /// Whether a page let go still owes its last words.
    var isPageOwed: Bool {
        reads.isOwed(pageKey)
            || moved?.pages.contains { reads.isOwed(Self.pageKey($0)) } == true
    }
    /// Whether a page still owes its words, or a save or a picture is on its way.
    private var isSettling: Bool { isSaving || isAttaching || owesWords }
    var hasWorkToSettle: Bool { hasWordsToSave || isSettling || isOnAPage || isFailureUnseen }
    /// Whether its open page, last asked for its words, didn't give them.
    var isUnread: Bool { pageIsUnread && isOnAPage }
    /// A failure that is in sight has been told.
    private var isFailureUnseen: Bool { hasUnseenError && !isShown }
    var isLostByClosing: Bool { hasWordsToSave || isSettling || isUnread || isFailureUnseen }
    /// A save on its way is waited for, since quitting can't take it back.
    /// It may be that of the same words in one of `others`, the note's drafts in other tabs.
    func isLostByQuitting(beside others: [PersonalNoteDraft]) -> Bool {
        hasWordsNotBeingSaved && !others.contains { $0.isSaving && $0.submitted?.isSameNote(as: current) == true }
            || isAttaching || mayMissTyping || isFailureUnseen
    }
    /// Whether the page that didn't answer may have been typed in. One that never had the caret wasn't.
    var mayMissTyping: Bool { isUnread && page?.mayHoldTyping == true }
    /// Whether its open page has the caret, or had it since it was last read.
    var isTypedIn: Bool { isOnAPage && page?.mayHoldTyping == true && page?.hasLoadedContent == true }
    /// Whether it has words that no save on its way will write.
    var hasWordsNotBeingSaved: Bool {
        hasWordsToSave && !(isSaving && submitted.map { $0 == current } != false)
    }
    /// Whether a page may still hold words it hasn't reported. SwiftUI can
    /// close the editor before it takes the page down, so that alone doesn't tell.
    var isOnAPage: Bool { !openPages.isEmpty }
    // A note that arrived by sync shares its verse's picture folder with a
    // draft begun here, so deleting it would take the draft's pictures.
    var blocksDeletion: Bool { isBusy || (!isSavedNote && current.mediaJSON != nil) }
    var canDelete: Bool { isSavedNote && !blocksDeletion }

    /// Names this draft's page, which is read into these words, and no other
    /// verse's, as it is let go (`TipTapEditorView.documentKey`).
    var pageKey: String { Self.pageKey(editorID) }
    private static func pageKey(_ page: UUID) -> String { "note/\(page)" }

    /// `letGo` runs once the page is taken down, which isn't when its row
    /// scrolls out of sight: a lazy stack keeps the page of a row it hides.
    func pageOpened(_ page: TipTapEditorCoordinator, letGo: @escaping () -> Void = {}) {
        self.page = page
        let id = ObjectIdentifier(page), key = page.documentKey ?? pageKey
        openPages.insert(id)
        page.onDetached = { [weak self, weak page] in
            letGo()
            let mayHoldTyping = page?.mayHoldTyping == true
            // It was asked for its last words as it was let go. One that never answers is given up on.
            self?.reads.whenSettled(key) { [weak self, page] in
                guard let self else { return }
                openPages.remove(id)
                if mayHoldTyping, page?.owesLastWords == true, takesWords(fromPage: key) {
                    // It has gone, so no later read can bring them.
                    failedPage = nil
                    fail(Self.unreadPage)
                }
                changed()
            }
        }
    }

    /// Not from the page of a note since deleted.
    private func takesWords(fromPage key: String) -> Bool {
        key == pageKey || moved?.pages.contains { Self.pageKey($0) == key } == true
    }

    /// Brings the words the page hasn't reported here, for as long as it takes or until it is given up on.
    func readPage() {
        guard let page, isOnAPage else { return }
        pageReads += 1
        // One with nothing loaded answers at once, and gives nothing.
        let isRead = page.canBeRead
        page.flush(answered: { [weak self, weak page] isKnown in
            guard let self else { return }
            pageReads -= 1
            pageIsUnread = !isKnown
            if isKnown, isRead, let page, failedPage === page, otherError == Self.unreadPage { otherError = nil }
            changed()
        })
    }

    /// Returns once a page let go has handed over its last words, or has been given up on.
    func lastPageSettled() async {
        await withCheckedContinuation { settled in
            reads.whenSettled(pageKey) { settled.resume() }
        }
    }

    func editorContent(for page: UUID) -> Binding<String> {
        Binding(get: {
            page != self.editorID && self.moved?.pages.contains(page) == true ? self.moved!.words.content : self.current.content
        }, set: { text in
            if page == self.editorID { self.current.content = text } else { self.takeLate(text, from: page) }
        })
    }

    /// Takes what was typed in a page after its words were sent to My Notes.
    /// The draft has all its words again, to be saved over those.
    private func takeLate(_ text: String, from page: UUID) {
        guard let moved, moved.pages.contains(page), !text.isSpelled(like: moved.words.content) else { return }
        var words = moved.words
        words.content = text
        // What was begun here since stays, above it.
        let begun = moved.begun ?? (hasUnsavedEdits ? [current.title, current.content] : [])
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        self.moved = (words, moved.note, moved.pages, begun)
        if !begun.isEmpty { words.content = begun + "\n\n" + text }
        base = moved.note
        origin = moved.note
        saved = Fields(moved.note, on: reference)
        changedElsewhere = false
        current = words
    }

    /// The title as its text field has it.
    var titleField: String {
        get { current.title }
        set { current.title = current.title.taking(newValue, orAsSaved: saved.title) }
    }

    var isSeededOnly: Bool {
        !seededContent.isEmpty
            && current.content.trimmingCharacters(in: .whitespacesAndNewlines)
                == seededContent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasUnsavedEdits: Bool {
        var comparison = current
        if isSeededOnly { comparison.content = saved.content }
        return comparison != saved
    }

    /// Makes the draft the stored note, whatever was typed. A note read again goes through `take`.
    func load(_ note: LampVerseNote?) {
        base = note
        origin = note
        saved = Fields(note, on: reference)
        seed = nil
        seededContent = ""
        hasLoaded = true
        isLoading = false
        if !keepsError { errorMessage = nil }
        takeSaved()
    }

    /// Takes the stored note as read again, without losing what was typed.
    /// `writes` is `finishedWrites` when the read began: one that overlaps
    /// this draft's own save may hold the note from before it.
    func take(_ note: LampVerseNote?, readAfter writes: Int) {
        countTake(readAfter: writes)
        guard hasLoaded else { return load(note) }
        guard canTake(note, readAfter: writes) else { return }
        guard hasUnsavedEdits else { return load(note) }
        learn(note)
        changed()
    }

    /// A read from before the last save isn't a later one than any other.
    private func countTake(readAfter writes: Int) {
        if writes == finishedWrites { takes += 1 }
    }

    /// Has these words stand beside another stored note, which Save would replace and Revert would show.
    private func learn(_ note: LampVerseNote?) {
        let stored = Fields(note, on: reference)
        base = note
        if current.saysTheSame(as: stored) {
            var same = current
            same.mediaJSON = same.mediaJSON ?? stored.mediaJSON
            origin = note
            saved = same
            current = same
            changedElsewhere = false
            // They are its own now.
            otherHoldsRecovery = false
        } else {
            saved = stored
            changedElsewhere = true
        }
    }

    /// Returns what lets the next save nobody asks for replace the version
    /// held now, once the reader has said to keep these words. One stored
    /// since then isn't replaced.
    func keepingTheseWords() -> () -> Void {
        let held = base, writes = finishedWrites
        return { [self] in
            if hasUnsavedEdits, writes == finishedWrites { origin = held }
        }
    }

    /// Takes the stored note as another draft has just saved it. A read begun before then is older.
    func hear(of note: LampVerseNote?, holdsRecovery: Bool) {
        // Said before its page has given its last words, which may be its only ones, and whatever its own save comes to.
        if holdsRecovery {
            otherHoldsRecovery = true
            recoveriesHeard += 1
        }
        guard !isSaving else { return }
        finishedWrites += 1
        let writes = finishedWrites
        if let page, isOnAPage, !hasUnsavedEdits {
            // Counted as a read of the page, which giving it the note would overtake.
            pageReads += 1
            Task {
                await take(note, readAfter: writes, into: page)
                if !hasUnsavedEdits { otherHoldsRecovery = false }
                pageReads -= 1
                changed()
            }
        } else {
            take(note, readAfter: writes)
            if !hasUnsavedEdits { otherHoldsRecovery = false }
        }
    }

    private func canTake(_ note: LampVerseNote?, readAfter writes: Int) -> Bool {
        // Its module has gone and its words are in My Notes, so finding no note in the module is no news.
        if note == nil, let recovered = target.editors.recoveredNotes[reference], let base,
           (try? LampLibrary.saysTheSame(recovered, base)) == true { return false }
        return !isSaving && writes == finishedWrites && isNews(note)
    }

    /// Takes the stored note while a page shows this draft. The page is read
    /// first, then given the note only if nothing was typed since that read:
    /// if something was, it stays on the page and comes back here as an edit.
    func take(_ note: LampVerseNote?, readAfter writes: Int, into page: TipTapEditorCoordinator) async {
        countTake(readAfter: writes)
        let take = takes
        var page = page
        await withCheckedContinuation { read in page.flush { read.resume() } }
        while reads.isOwed(pageKey) {
            // It is being let go: its last words come after that read, and before any typed in the next page.
            await lastPageSettled()
            page = self.page ?? page
            await withCheckedContinuation { read in page.flush { read.resume() } }
        }
        // A later read of the note may have been taken meanwhile.
        guard take == takes else { return }
        let replacesText = canTake(note, readAfter: writes) && !hasUnsavedEdits
            && !(note?.content ?? "").isSpelled(like: current.content)
        let begunFrom = origin, before = current, heldRecovery = otherHoldsRecovery
        self.take(note, readAfter: writes)
        guard replacesText else { return }
        // In the same turn, so no redraw gives the page this text outright.
        page.replaceIfUnchanged(current.content) { [weak self] replaced in
            guard let self, !replaced else { return }
            // What was typed belongs to the note from before, so the rest of that note stays with it.
            var kept = current
            kept.replace(saved, with: before)
            kept.content = current.content
            current = kept
            origin = begunFrom
            changedElsewhere = true
            otherHoldsRecovery = heldRecovery
        }
    }

    /// Whether a stored note says anything the last one didn't, as core
    /// compares them. A save that changes nothing still changes the date.
    func isNews(_ note: LampVerseNote?) -> Bool {
        guard let note, let base else { return (note == nil) != (base == nil) }
        return (try? LampLibrary.saysTheSame(note, base)) != true
    }

    /// Its editor has closed, taking any read with it.
    fileprivate func stopWaitingForLoad() {
        if hasLoaded { isLoading = false }
    }

    func revert() {
        errorMessage = nil
        takeSaved()
    }

    func decline() { declined = current }
    func takeBackDecline() { declined = nil }

    private func takeSaved() {
        declined = nil
        origin = base
        otherHoldsRecovery = false
        changedElsewhere = false
        current = saved
    }

    func requestDeletion() {
        guard canDelete else { return }
        askedToDelete = base
        confirmingDeletion = true
    }

    func cancelDeletion() {
        confirmingDeletion = false
    }

    var rangeEndVerse: Int {
        (current.verseReferences.isEmpty ? [reference] : current.verseReferences)
            .map { LampBibleReferenceFormatter.components(of: $0).verse }.max()!
    }

    /// Has the note cover the verse itself, though the translation being read
    /// may leave it out, and the verses on through `end`. Choosing the range
    /// it has changes nothing.
    func cover(through end: Int, in chapter: LampChapter) {
        guard end != rangeEndVerse else { return }
        current.verseReferences = [reference] + chapter.verses
            .filter { $0.id > reference && $0.id / 1_000 == reference / 1_000 && $0.number <= end }.map(\.id)
    }

    /// The note's media, decoded for the editor. A reference it cannot read
    /// is left out rather than failing the lot: one bad entry should cost
    /// its own picture, not the note.
    var mediaReferences: [LampMediaReference] {
        guard let mediaJSON = current.mediaJSON, let data = mediaJSON.data(using: .utf8) else { return [] }
        // Entry by entry, which is what the comment always claimed and the
        // code did not: decoding the array in one go made a single
        // unreadable entry — a media type this Lamp has no name for — return
        // nothing at all. Every other picture then lost its id mapping, and
        // the next save rewrote those links as filenames.
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return []
        }
        return entries.compactMap { entry in
            guard let body = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
            return try? JSONDecoder().decode(LampMediaReference.self, from: body)
        }
    }

    /// Copies a picture into the note's folder, then lists it and links it
    /// where the caret is.
    @discardableResult
    func attachPicture(_ sourceURL: URL, in library: LampLibrary) -> Task<Void, Never> {
        isAttaching = true
        return OpenNoteEditors.Hold(reference).run { [self] in
            defer { isAttaching = false }
            do {
                let stored = try await destination.store(sourceURL, in: library)
                let label = sourceURL.deletingPathExtension().lastPathComponent
                let dimensions: (width: Int, height: Int)?
                if let image = NSImage(contentsOf: stored),
                   let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    dimensions = (bitmap.width, bitmap.height)
                } else {
                    dimensions = nil
                }
                let media = LampMediaReference(
                    type: .image,
                    filename: stored.lastPathComponent,
                    mimeType: UTType(filenameExtension: stored.pathExtension)?.preferredMIMEType
                        ?? "application/octet-stream",
                    size: try? stored.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                    width: dimensions?.width,
                    height: dimensions?.height,
                    alt: label
                )
                current.mediaJSON = try LampPortableDevotionalMedia.appending(media, to: current.mediaJSON)
                // Its link would otherwise go in ahead of the last words of a page just let go, which are then refused.
                await lastPageSettled()
                if let page, page.page != nil, page.hasLoadedContent {
                    page.updateRichMediaIDs(Set(mediaReferences.map(\.id)))
                    page.insertImage(mediaID: media.id, caption: label, localURL: stored)
                } else {
                    // The verse was left while the picture was copied, so there is no caret to put it at.
                    let caption = label.filter { !"[]\\".contains($0) }
                    let text = current.content
                    current.content = text + (text.isEmpty ? "" : "\n\n") + "![\(caption)](media/\(media.id))"
                }
            } catch LampLibraryError.moduleNotFound {
                fail("\(target.name) was deleted. Its pictures could not be kept. Save the note in My Notes before attaching a picture.")
            } catch {
                fail(target.message(for: error))
            }
        }
    }

    typealias PageRead = (_ then: @escaping () -> Void) -> Void

    /// Saves what the page holds. TipTap reports typing on a debounce, so a
    /// save straight after a keystroke has the page bring its words here first.
    /// A page that can't answer brings none, which is not an emptied note.
    @discardableResult
    func save(reading page: PageRead?, studyPane: StudyPaneState, model: LibraryModel) -> Task<Void, Never> {
        guard let page else { return submit(studyPane: studyPane, model: model) }
        isSaving = true
        return OpenNoteEditors.Hold(reference).run { [self] in
            await withCheckedContinuation { read in page { read.resume() } }
            await submit(studyPane: studyPane, model: model).value
        }
    }

    /// `unasked` is a save Lamp makes by itself. It writes nothing blank, and
    /// nothing over a note changed since these words were begun.
    @discardableResult
    func submit(studyPane: StudyPaneState, model: LibraryModel, unasked: Bool = false) -> Task<Void, Never> {
        if unasked, current.hasFootnoteWithoutID {
            refuse(.footnoteWithoutID)
            return Task {}
        }
        let submitted = current
        let footnotes = submitted.footnotes.compactMap(\.lampFootnote)
        self.submitted = submitted
        let heard = recoveriesHeard
        isSaving = true
        // Nobody has just looked at the note, so word of anything else that failed stays.
        if unasked { saveError = nil } else { errorMessage = nil }
        let saving: StudyPaneState.NoteSaving = unasked ? .unasked(over: origin) : .chosen(over: base)
        return OpenNoteEditors.Hold(reference).run { [self] in
            defer {
                self.submitted = nil
                isSaving = false
            }
            do {
                let save = try await studyPane.saveNote(
                    in: model, to: target, reference: reference,
                    title: submitted.title,
                    content: submitted.content,
                    verseReferences: submitted.verseReferences,
                    footnotes: footnotes,
                    mediaJSON: submitted.mediaJSON,
                    saving: saving
                )
                if case .discarded = save {
                    fail("“\(target.name)” is being deleted, so this note was not saved.", toSave: true)
                }
                if case .changed(let stored) = save { learn(stored) }
                guard case .stored(let note) = save else { return }
                base = note
                origin = note
                declined = nil
                changedElsewhere = false
                // One told of since the save began may have come after it.
                if heard == recoveriesHeard { otherHoldsRecovery = false }
                seededContent = ""
                seed = nil
                // As it was stored, or empty where a blank save removed it. The
                // focused page may already hold more typing than it has reported,
                // so it stays mounted, and only what was submitted is replaced.
                saved = Fields(note, on: reference)
                current.replace(submitted, with: saved)
            } catch {
                fail(target.message(for: error), toSave: true)
            }
        }
    }

    /// Its module had gone, so its words were saved in My Notes, as `note`.
    /// With more typed since they were submitted, or a picture on its way, the
    /// draft stays, and its next save replaces them. Otherwise it is cleared,
    /// and returns what else failed and hasn't been said.
    fileprivate func movedToMyNotes(as note: LampVerseNote) -> String? {
        let words = submitted ?? current
        guard current == words, !isAttaching else {
            base = note
            origin = note
            saved = words
            changedElsewhere = false
            return nil
        }
        let unsaid = keepsError ? otherError : nil
        let pages = (moved?.pages ?? []).union([editorID])
        clearAfterDeletion()
        moved = (words, note, pages, nil)
        return unsaid
    }

    func clearAfterDeletion() {
        moved = nil
        // A new web editor drops undo history and rejects late typing from the deleted note.
        editorID = UUID()
        errorMessage = nil
        load(nil)
    }
}

/// One choice of Save for the note an editor shows. It keeps nothing: what it
/// finds as the page answers decides whether anything is saved.
@MainActor
struct NoteSavePress {
    let draft: PersonalNoteDraft
    let pane: StudyPaneState
    let reader: ReaderWorkspace
    let model: LibraryModel

    /// Not while its pane closes, nor once another tool, verse or module is
    /// chosen, before that is drawn.
    var isOnScreen: Bool {
        draft.hasLoaded && !draft.isLoading && pane.isOpen && pane.isSelectedTab && pane.isStudyOnScreen
            && pane.study.showing == .tool(.notes) && reader.selectedVerseReference == draft.reference
            && LampExactID.same(pane.target(in: model).id, draft.target.id)
    }

    /// With nothing reported yet, the page is only asked, and the draft isn't
    /// saving: it can be deleted, or take another tab's note, meanwhile. What
    /// the page brings is saved only in the same note, with nothing written,
    /// heard or still to be read since. Otherwise it stays, unsaved.
    func callAsFunction(reading page: PersonalNoteDraft.PageRead?) {
        guard draft.hasLoaded, !draft.isLoading, !draft.isSaving else { return }
        if draft.hasUnsavedEdits {
            draft.save(reading: page, studyPane: pane, model: model)
            return
        }
        guard let page else { return }
        let editor = draft.editorID, writes = draft.finishedWrites
        page {
            // A deletion that fails keeps the editor, but counts as a write.
            guard draft.editorID == editor, draft.finishedWrites == writes, isOnScreen, !draft.isSaving,
                  !draft.owesWords, !draft.changedElsewhere, draft.hasUnsavedEdits else { return }
            draft.save(reading: nil, studyPane: pane, model: model)
        }
    }
}

struct NoteDeletion {
    let reference: Int
    let target: NoteTarget
    let draft: PersonalNoteDraft?
    var fromReader = false
    /// When the note the reader's menu asked about was last changed.
    var modified: Date? = nil

    /// The reader's menu can ask about a verse the editor isn't showing.
    var question: String { "Delete the note on \(LampBibleReferenceFormatter.describeRange(from: reference, to: reference))?" }

    @MainActor var isEnabled: Bool { draft?.blocksDeletion != true }

    /// The reader's menu can ask about a draft that isn't on screen.
    @MainActor var takesUnsavedWords: Bool { fromReader && draft?.isSavedNote == true && draft?.hasUnsavedEdits == true }

    @MainActor var explanation: String {
        let kept = target.id == LampPersonalModule.notes.id
            ? "The note, its pictures and its footnotes will be deleted."
            : "The note, its pictures and its footnotes will be removed from “\(target.name)”."
        return kept + (takesUnsavedWords ? " So will the words you haven’t saved." : "")
            + (takesPicturesElsewhere ? " Unsaved changes to this note in another tab or window will lose their pictures." : "")
    }

    /// Whether another pane has an unsaved draft of this note with pictures.
    /// Only My Notes loses them: a notes module keeps its pictures until it is deleted.
    @MainActor private var takesPicturesElsewhere: Bool {
        target.id == LampPersonalModule.notes.id && target.editors.notes.allObjects.contains { pane in
            guard let other = pane.noteDraft(on: reference, in: target.id), other !== draft else { return false }
            return other.isAttaching || (other.hasUnsavedEdits && other.current.mediaJSON != nil)
        }
    }

    /// Deletes the note the question was about. One changed since, on another
    /// device or in another tab, is left, and this says so.
    @MainActor @discardableResult
    func confirm(in model: LibraryModel) -> Task<Void, Never>? {
        guard !target.editors.closedHere, isEnabled else { return nil }
        // A note can arrive by sync after the editor opened empty. Its new draft is independent.
        let editingSavedNote = draft?.isSavedNote == true
        let asked = fromReader ? nil : draft?.noteToDelete, modified = modified
        draft?.isSaving = true
        return OpenNoteEditors.Hold(reference).run {
            defer { draft?.isSaving = false }
            do {
                let kept = try await model.deletePersonalNote(reference: reference, moduleID: target.id) { stored in
                    // Sync can date the same words again, so a note that was read is compared by what it says.
                    if let asked { return (try? LampLibrary.saysTheSame(stored, asked)) == true }
                    return modified == nil || stored.lastModified == modified
                }
                if kept != nil {
                    let verse = LampBibleReferenceFormatter.describeRange(from: reference, to: reference)
                    let message = "The note on \(verse) was changed elsewhere, so it was not deleted."
                    if let draft, !fromReader { draft.failToDelete(message) } else { model.errorMessage = message }
                } else if editingSavedNote {
                    draft?.clearAfterDeletion()
                }
            } catch {
                if let draft, !fromReader { draft.fail(target.message(for: error)) }
                else { model.errorMessage = target.message(for: error) }
            }
        }
    }
}

extension View {
    func noteDeletionDialog(_ deletion: NoteDeletion?, isPresented: Binding<Bool>, in model: LibraryModel) -> some View {
        confirmationDialog(deletion?.question ?? "Delete this note?", isPresented: isPresented,
                           titleVisibility: .visible, presenting: deletion) { item in
            Button("Delete Note", role: .destructive) { item.confirm(in: model) }
            Button("Cancel", role: .cancel) { item.draft?.cancelDeletion() }
        } message: { item in
            Text(item.explanation)
        }
    }
}

struct PersonalNoteEditor: View {
    @Environment(StudyPaneState.self) private var studyPane
    let reference: Int
    /// Nil for a verse the translation being read leaves out: it can carry a
    /// note, and nothing to highlight.
    let verse: LampVerse?
    let target: NoteTarget
    let editableNotes: [LampVerseNote]
    let hasPersonalNote: Bool
    let installedNotes: [LampVerseNote]
    let reloadToken: UUID

    var body: some View {
        WithOpenNoteDraft(on: reference, in: target, pane: studyPane) { draft in
            NoteDraftEditor(draft: draft, editableNotes: editableNotes, hasPersonalNote: hasPersonalNote,
                            installedNotes: installedNotes, reloadToken: reloadToken)
        }
        // Another verse or module is another draft, and a page of its own.
        .id(NoteDraftKey(reference, target.id))
    }
}

private struct NoteDraftEditor: View {
    @EnvironmentObject private var model: LibraryModel
    /// The tab's own reader, for its chapter and its verse: kept out of
    /// sight, a pane must go on showing its tab's, not follow the library to
    /// another tab's and drop what was written in it.
    @EnvironmentObject private var reader: ReaderWorkspace
    @EnvironmentObject private var scrollLink: ReaderScrollLink
    @Environment(StudyPaneState.self) private var studyPane
    @Bindable var draft: PersonalNoteDraft
    private var reference: Int { draft.reference }
    private var target: NoteTarget { draft.target }
    private var moduleID: String { target.id }
    let editableNotes: [LampVerseNote]
    let hasPersonalNote: Bool
    let installedNotes: [LampVerseNote]
    let reloadToken: UUID

    @State private var otherPersonalNote: LampVerseNote?
    @State private var editorCoordinator: TipTapEditorCoordinator?
    @State private var editorSelection = TipTapSelectionState()
    @State private var editorIsReady = false
    @State private var editorIsFocused = false
    /// Whether the page has lost the caret and may hold typing it has yet to report.
    @State private var editorIsUnread = false
    @State private var editorHeight = NoteEditorMetrics.minimumHeight
    @State private var rowID = UUID()
    /// Counts the times a note was found to have changed, whichever it was.
    @State private var noteChanges = 0
    /// The `reloadToken` of the last load that ended.
    @State private var loadedToken: UUID?
    @FocusState private var focusedField: NoteEditorField?

    private var verseNumber: Int { LampBibleReferenceFormatter.components(of: reference).verse }
    private var rangeEndReference: Int { reference - verseNumber + max(draft.rangeEndVerse, verseNumber) }
    private var hasUnsavedEdits: Bool { draft.hasUnsavedEdits }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(LampBibleReferenceFormatter.describeRange(from: reference, to: rangeEndReference))
                    .font(.title3.weight(.bold))
                Spacer()
                if draft.isLoading { ProgressView().controlSize(.small) }
            }

            VStack(alignment: .leading, spacing: 10) {
                NoteModuleHeading(
                    modules: model.editableNoteModules,
                    selection: Binding(get: { target.pickerID(in: model) }, set: { switchModule($0.string) }),
                    showFallback: moduleID != LampPersonalModule.notes.id || studyPane.noteNotice != nil
                )
                .disabled(draft.isBusy)
                TextField("Title (optional)", text: $draft.titleField)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.noteFieldStroke))
                    .focused($focusedField, equals: .title)
                    .disabled(!draft.hasLoaded)
                noteEditor
            }

            if let chapter = reader.chapter {
                // One row, the picker's own label saying what it sets: a
                // heading over it as well cost the chapter's highlights list
                // its room.
                //
                // The first verse is the one the note is on, which is what
                // keys it; only the last is chosen. A menu of numbers, not of
                // "Verses 5–6", "Verses 5–7"… to the chapter's end, which read
                // as one long list of ranges to hunt down.
                // Said as the range it makes, and shown in the heading too:
                // "Note covers verse 29 to [29]" read as a stepper to puzzle
                // out.
                HStack(spacing: 6) {
                    Text("Covers")
                        .foregroundStyle(Color.lampSecondaryText)
                    LampMenuPicker(
                        "Verses the note covers",
                        selection: Binding(get: { draft.rangeEndVerse }, set: { draft.cover(through: $0, in: chapter) }),
                        items: ([verseNumber] + chapter.verses.map(\.number).filter { $0 > verseNumber })
                            .map {
                                .init(
                                    id: $0,
                                    title: $0 == verseNumber
                                        ? "This verse only"
                                        : "Verses \(verseNumber)–\($0)"
                                )
                            }
                    )
                    .controlSize(.small)
                }
                .disabled(!draft.hasLoaded)
            }

            // Notes don't add footnotes; one a note already has stays here to
            // edit or remove, so nothing written is hidden.
            if !draft.current.footnotes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Footnotes", systemImage: "text.append")
                        .lampSectionHeading()
                    ForEach($draft.current.footnotes) { $footnote in
                        HStack(alignment: .top, spacing: 8) {
                            TextField("ID", text: $footnote.idField)
                                .frame(width: 52)
                            TextField("Footnote", text: $footnote.contentField, axis: .vertical)
                                .lineLimit(2...5)
                                .focused($focusedField, equals: .footnote(footnote.id))
                            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                draft.current.footnotes.removeAll { $0.id == footnote.id }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            OtherNotes(
                rows: NamedNote.rows(
                    personal: otherPersonalNote, editable: editableNotes, excluding: moduleID, model: model),
                canEdit: !draft.isBusy,
                edit: switchModule
            )

            if !installedNotes.isEmpty {
                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    Label("Installed Notes", systemImage: "books.vertical")
                        .lampSectionHeading()
                    ForEach(installedNotes) { note in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(model.noteModuleName(note.moduleID))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            if let title = note.title {
                                Text(title)
                                    .font(.headline)
                            }
                            InstalledNoteContent(
                                note: note,
                                libraryRootURL: model.library.rootURL
                            )
                        }
                    }
                }
            }

            if draft.changedElsewhere, hasUnsavedEdits {
                Label("This note was changed elsewhere. Save keeps your version. Revert shows the other.",
                      systemImage: "arrow.triangle.branch")
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
            }

            if let errorMessage = draft.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if hasUnsavedEdits || draft.isSaving || draft.isSavedNote {
                HStack {
                    if !hasUnsavedEdits, draft.isSavedNote {
                        Label("Saved", systemImage: "checkmark.circle")
                            .font(.callout)
                            .foregroundStyle(Color.lampSecondaryText)
                        Spacer()
                    }
                    if draft.isSavedNote {
                        Button("Delete Note…", systemImage: "trash", action: draft.requestDeletion)
                            .font(.callout)
                            .buttonStyle(.lampText(.lampSecondaryText))
                            .controlSize(.small)
                            .disabled(!draft.canDelete)
                    }
                    if hasUnsavedEdits || draft.isSaving {
                        Spacer()
                        Button("Revert", action: draft.revert)
                            .disabled(!hasUnsavedEdits || draft.isSaving)
                        saveButton
                    }
                }
            }
        }
        .noteDeletionDialog(NoteDeletion(reference: reference, target: target, draft: draft),
                            isPresented: $draft.confirmingDeletion, in: model)
        .onChange(of: draft.editorID) { _, _ in
            editorCoordinator = nil
            editorIsFocused = false
            editorIsUnread = false
            editorIsReady = false
            editorSelection = TipTapSelectionState()
            editorHeight = NoteEditorMetrics.minimumHeight
        }
        // Recovery replaces this editor. Do not accept another edit between
        // submitting its snapshot and loading the merged note.
        .disabled(draft.isSaving)
        .modifier(TakesSave(canSave: takesSave, save: save))
        .lampCard(padding: 16)
        // Told of here rather than from what the model lists for the chapter
        // being read: this pane's window may be behind another, on its own
        // chapter, and what is listed of My Notes is only its dates.
        .onReceive(model.notesAndHighlightsChanged) { noteChanges += 1 }
        .task(id: NoteEditorLoad(reference: reference, token: reloadToken, changes: noteChanges, isSaving: draft.isSaving)) {
            await load()
        }
        .task(id: model.personalNoteLoad(reference, token: reloadToken)) {
            let note = hasPersonalNote && moduleID != LampPersonalModule.notes.id
                ? try? await model.personalNote(for: reference) : nil
            if !Task.isCancelled { otherPersonalNote = note }
        }
        .onChange(of: takesCaret, initial: true) { _, takes in
            guard takes else { return }
            studyPane.noteToWrite = nil
            editorCoordinator?.takeCaret()
        }
        // Words chosen while this verse's editor is already open.
        .onChange(of: studyPane.noteQuote) { _, _ in
            if !draft.isLoading { takeQuote() }
        }
        // Typing reflows this card, and a reflow is indistinguishable from a scroll
        // to the link — without pausing it the reader would drift off the verse
        // being written about. The web editor is opaque to `@FocusState`, so it
        // reports its own caret focus.
        .onChange(of: focusedField) { _, field in
            scrollLink.isSuspended = field != nil || editorIsFocused
        }
        .onChange(of: editorIsFocused) { _, focused in
            scrollLink.isSuspended = focused || focusedField != nil
        }
        // Scrolled back into sight, the editor may still have the keyboard.
        .onAppear {
            if editorIsFocused || focusedField != nil { scrollLink.isSuspended = true }
            draft.rowsInSight.insert(rowID)
        }
        .onDisappear {
            scrollLink.isSuspended = false
            draft.rowsInSight.remove(rowID)
        }
    }

    /// Whether this is the note asked for, with its page ready to write in.
    private var takesCaret: Bool {
        studyPane.noteToWrite == draft.key && editorIsReady && editorCoordinator != nil && draft.hasLoaded && !draft.isLoading
    }

    private var saveButton: some View {
        Button(draft.isSaving ? "Saving…" : "Save") {
            save()
        }
        .buttonStyle(.lampProminent)
        .controlSize(.small)
        .disabled(!hasUnsavedEdits || draft.isSaving || draft.isLoading)
    }

    /// Whether File's Save is this note's: it is on screen, and has words to
    /// save or may have, since its page tells of typing only after a pause.
    /// Not while it is saved or deleted: what is typed meanwhile is offered
    /// again after. Hidden, a note keeps its words unsaved in its tab, as it
    /// does while another verse is chosen, and they are saved as the tab or
    /// its window closes (`NotesClosing`).
    private var takesSave: Bool {
        press.isOnScreen && !draft.isSaving
            && (hasUnsavedEdits || editorIsFocused || editorIsUnread || focusedField != nil)
    }

    private var press: NoteSavePress { NoteSavePress(draft: draft, pane: studyPane, reader: reader, model: model) }

    private func load() async {
        // Until its save or deletion ends, a draft takes no note. This runs again then.
        guard !draft.isSaving else { return }
        // Read again only because some note changed, the editor shows nothing
        // and goes on taking Save unless this one did.
        let isAsked = loadedToken != reloadToken
        if isAsked { draft.isLoading = true }
        // A cancelled load has been replaced by one still running, so the
        // draft goes on waiting for that one.
        defer { if !Task.isCancelled { draft.isLoading = false } }
        // A failed save's error stays with the words it left unsaved.
        // So does word of something that failed while the verse was away.
        if isAsked, !hasUnsavedEdits, !draft.hasUnseenError { draft.errorMessage = nil }
        let writes = draft.finishedWrites
        do {
            let note = try await model.personalNote(for: reference, moduleID: moduleID)
            // This draft belongs to the verse and module. Selection can leave
            // and return without SwiftUI starting another load for it.
            guard !Task.isCancelled else { return }
            if note == nil, draft.hasLoaded, !draft.isInMyNotes, draft.isNews(note),
               try await model.library.editableModule(id: moduleID) == nil {
                // The note went with its module. The words stay, for a save to recover in My Notes.
                if !Task.isCancelled { loadedToken = reloadToken }
                return
            }
            guard !Task.isCancelled else { return }
            if draft.hasLoaded, draft.isNews(note) {
                draft.isLoading = true
                // A page may hold typing it hasn't reported, which the changed
                // note would replace as though nothing had been typed.
                await draft.lastPageSettled()
                guard !Task.isCancelled else { return }
            }
            if draft.hasLoaded, draft.isNews(note), let editorCoordinator {
                await draft.take(note, readAfter: writes, into: editorCoordinator)
                guard !Task.isCancelled else { return }
            } else {
                draft.take(note, readAfter: writes)
            }
            loadedToken = reloadToken
            takeQuote()
        } catch {
            guard !Task.isCancelled else { return }
            loadedToken = nil
            // It must not replace word of something else that hasn't been seen.
            if !draft.hasUnseenError { draft.errorMessage = target.message(for: error) }
        }
    }

    /// Begins a new, untouched note with the words the reader chose, quoted.
    /// A note already written, or one being written, is left as it is.
    private func takeQuote() {
        guard LampExactID.same(studyPane.target(in: model).id, moduleID),
              let quote = studyPane.noteQuote, quote.reference == reference else { return }
        studyPane.noteQuote = nil
        let untouched = !draft.isSavedNote && draft.current.title.isEmpty
            && (draft.current.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.isSeededOnly)
        guard untouched else { return }
        draft.seed = quote
        draft.seededContent = quote.text
            .components(separatedBy: .newlines)
            .map { "> " + $0 }
            .joined(separator: "\n") + "\n\n"
        draft.current.content = draft.seededContent
    }

    private func save() {
        let isUnread = $editorIsUnread
        press(reading: editorCoordinator.map { page in
            { then in
                page.flush {
                    isUnread.wrappedValue = isUnread.wrappedValue && page.mayHoldTyping
                    then()
                }
            }
        })
    }

    /// The same visual editor the devotional editor uses, in its compact layout so
    /// it grows with the note instead of scrolling inside the notes column.
    private var noteEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                noteFormatButton("Bold", systemImage: "bold", isActive: editorSelection.bold) {
                    editorCoordinator?.applyStyle(.bold)
                }
                noteFormatButton("Italic", systemImage: "italic", isActive: editorSelection.italic) {
                    editorCoordinator?.applyStyle(.italic)
                }
                noteFormatButton(
                    "Bulleted List",
                    systemImage: "list.bullet",
                    isActive: editorSelection.bulletList
                ) {
                    editorCoordinator?.applyStyle(.bullet)
                }
                noteFormatButton(
                    "Numbered List",
                    systemImage: "list.number",
                    isActive: editorSelection.orderedList
                ) {
                    editorCoordinator?.applyStyle(.numberedList)
                }
                noteFormatButton("Quote", systemImage: "text.quote", isActive: editorSelection.blockquote) {
                    editorCoordinator?.applyStyle(.quote)
                }
                if editorSelection.link {
                    noteFormatButton("Remove Link", systemImage: "link", isActive: true) {
                        editorCoordinator?.removeLink()
                    }
                }
                noteFormatButton("Attach Image", systemImage: "photo", isActive: false) {
                    attachImage()
                }
                .disabled(draft.isAttaching)
                Spacer()
            }
            .disabled(!editorIsReady || !draft.hasLoaded)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(.background.tertiary)

            Divider()

            let editorID = draft.editorID
            TipTapEditorView(
                markdownContent: draft.editorContent(for: editorID),
                fontSize: NoteEditorMetrics.fontSize,
                mediaScopeID: draft.destination.ownerID,
                mediaScope: .note,
                libraryRootURL: model.library.rootURL,
                isVisible: true,
                mediaReferences: draft.mediaReferences,
                compactLayout: true,
                // The page takes typing whatever SwiftUI disables around it.
                viewMode: draft.hasLoaded ? .edit : .read,
                placeholder: "Add your notes...",
                lineBreaks: true,
                documentKey: draft.pageKey,
                reads: draft.reads,
                // Each callback takes only the state it sets. One that kept the
                // whole editor would keep the pane, whose drafts hold their verses.
                onCoordinatorReady: { [weak draft = draft, page = $editorCoordinator, isReady = $editorIsReady,
                                       selection = $editorSelection, height = $editorHeight,
                                       isFocused = $editorIsFocused, isUnread = $editorIsUnread] coordinator in
                    page.wrappedValue = coordinator
                    draft?.pageOpened(coordinator) { [weak coordinator] in
                        // The callbacks keep this state, which keeps the page they belong to.
                        coordinator?.onReady = nil
                        coordinator?.onDetached = nil
                        coordinator?.onSelectionChanged = nil
                        coordinator?.onContentHeightChanged = nil
                        coordinator?.onFocusChanged = nil
                        guard page.wrappedValue === coordinator else { return }
                        page.wrappedValue = nil
                        isReady.wrappedValue = false
                        isFocused.wrappedValue = false
                        isUnread.wrappedValue = false
                        selection.wrappedValue = TipTapSelectionState()
                    }
                    isReady.wrappedValue = true
                    coordinator.onSelectionChanged = { latest in
                        DispatchQueue.main.async { selection.wrappedValue = latest }
                    }
                    coordinator.onContentHeightChanged = { latest in
                        DispatchQueue.main.async { height.wrappedValue = NoteEditorMetrics.clamped(latest) }
                    }
                    coordinator.onFocusChanged = { [weak coordinator] latest in
                        DispatchQueue.main.async { isFocused.wrappedValue = latest }
                        // It says that the caret has gone at once, and what was typed
                        // before that only after its pause. So it is asked.
                        guard let coordinator, !latest, coordinator.mayHoldTyping else { return }
                        isUnread.wrappedValue = true
                        coordinator.flush { [weak coordinator] in
                            guard let coordinator, page.wrappedValue === coordinator else { return }
                            isUnread.wrappedValue = coordinator.mayHoldTyping
                        }
                    }
                }
            )
            .id(editorID)
            .frame(height: editorHeight)
        }
        // A well set into the card, the same as the title field above it, and
        // an edge that holds on it: the system's separator all but vanished.
        // `windowBackgroundColor` is a step *below* the card in both
        // appearances, which is what a field set into one should be — it is
        // not standing in for the window here. The editor's page shows it
        // through, being transparent.
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.noteFieldStroke)
        }
    }

    /// Puts a picture in the note: copied into the note's own media folder,
    /// recorded in its media list, and linked where the cursor is.
    ///
    /// The same shape as a writing's attach, through the same editor — which
    /// is why this is short. What notes lacked was a folder to keep the file
    /// in and a list to record it in, not the means to show it.
    private func attachImage() {
        let panel = NSOpenPanel()
        panel.title = "Attach Image"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        draft.attachPicture(sourceURL, in: model.library)
    }

    private func noteFormatButton(
        _ title: String,
        systemImage: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .padding(4)
            .background(
                isActive ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 5)
            )
            .help(title)
    }

    private func switchModule(_ id: String) {
        guard !draft.isBusy else { return }
        // Words typed here stay in this module, unsaved. A quote nothing was added to moves on.
        // TipTap may still have a keystroke waiting for its debounce.
        func choose() {
            studyPane.chooseNoteModule(id, in: model, seed: draft.isSeededOnly && !hasUnsavedEdits ? draft.seed : nil)
        }
        guard let editorCoordinator else { return choose() }
        editorCoordinator.flush {
            guard reader.selectedVerseReference == reference else { return }
            choose()
        }
    }
}

extension LibraryModel {
    func personalNoteLoad(_ reference: Int, token: UUID) -> NoteEditorLoad {
        NoteEditorLoad(reference: reference, token: token, hasNote: hasPersonalNote(for: reference),
                       modified: personalNoteModified[reference])
    }

    /// When a verse's note in one module last changed, as last read for its chapter.
    func noteModified(on reference: Int, in moduleID: String) -> Date? {
        if moduleID == LampPersonalModule.notes.id { return personalNoteModified[reference] }
        return editableNotesByReference[reference]?.first { LampExactID.same($0.moduleID, moduleID) }?.lastModified
    }
}

struct NoteEditorLoad: Hashable {
    let reference: Int
    let token: UUID
    var hasNote = false
    var modified: Date? = nil
    /// The changes to notes heard of by an open editor, and whether its own
    /// save or deletion is under way: what is stored is read as each ends.
    var changes = 0
    var isSaving = false
}

/// The visual note editor grows with its content, within bounds: tall enough to
/// invite writing when empty, and capped so a long note still leaves the rest of
/// the card reachable — past the cap the editor scrolls itself.
private enum NoteEditorMetrics {
    static let fontSize = 14.0
    /// About four lines: an empty note's editor at 150 pushed the chapter's
    /// highlights out of the pane, and the editor grows as the note does.
    static let minimumHeight: CGFloat = 92
    static let maximumHeight: CGFloat = 520

    static func clamped(_ height: Double) -> CGFloat {
        min(max(CGFloat(height), minimumHeight), maximumHeight)
    }
}

/// A footnote the note was loaded with, as the inspector edits it. Until it is
/// edited it saves exactly as loaded: an imported footnote can have no text,
/// and a save that dropped it would write back less than it read. Rows are
/// keyed by `id`, not the footnote ID the user types, which an import doesn't
/// keep unique. Two rows are equal when they say the same, spelled the same.
struct NoteFootnoteDraft: Identifiable, Equatable {
    let id = UUID()
    let loaded: LampVerseFootnote
    var footnoteID: String
    var content: String

    init(_ footnote: LampVerseFootnote) {
        loaded = footnote
        footnoteID = footnote.id
        content = footnote.content
    }

    /// The ID and the words as their text fields have them.
    var idField: String {
        get { footnoteID }
        set { footnoteID = footnoteID.taking(newValue, orAsSaved: loaded.id) }
    }
    var contentField: String {
        get { content }
        set { content = content.taking(newValue, orAsSaved: loaded.content) }
    }

    var lampFootnote: LampVerseFootnote? {
        guard !footnoteID.isSpelled(like: loaded.id) || !content.isSpelled(like: loaded.content) else { return loaded }
        let trimmedID = footnoteID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedContent.isEmpty else { return nil }
        return LampVerseFootnote(id: trimmedID, kind: loaded.kind, content: content)
    }

    static func == (a: NoteFootnoteDraft, b: NoteFootnoteDraft) -> Bool {
        a.footnoteID.isSpelled(like: b.footnoteID) && a.content.isSpelled(like: b.content)
            && LampExactID.same(a.loaded.kind, b.loaded.kind)
    }
}

private extension String {
    /// Whether `other` has the same bytes: `==` takes two spellings of an
    /// accent for one. Asked at each keystroke, so it compares whole texts at once.
    func isSpelled(like other: String) -> Bool {
        utf8.withContiguousStorageIfAvailable { mine in
            other.utf8.withContiguousStorageIfAvailable {
                mine.count == $0.count && (mine.isEmpty || memcmp(mine.baseAddress!, $0.baseAddress!, mine.count) == 0)
            }
        }.flatMap { $0 } ?? utf8.elementsEqual(other.utf8)
    }

    /// What a text field's words make of this one. A field composes its
    /// accents when it is only clicked in, and that alone is no edit.
    func taking(_ typed: String, orAsSaved saved: String) -> String {
        typed == self ? self : typed == saved ? saved : typed
    }
}

private enum PersonalStudyExportKind: Sendable {
    case notes
    case highlights
}

private enum PersonalStudyExportFormat: Sendable {
    case json
    case lamp
}

/// What the dictionary pane is currently answering.
///
/// A lookup arrives from clicking a word in the reader and is answered by key; a
/// search is typed and is answered by matching text. Keeping them apart is the
/// whole point — `searchDictionaries` matches the query against definition bodies
/// too, and Strong's dictionaries cite each other constantly, so searching for
/// `H7225` returns every entry that merely *mentions* it.
struct DictionaryLookup: Equatable {
    let keys: [String]
    let word: String?
    /// The word's lettered numbers, case kept: where in what `keys` find to
    /// open (`LampSubMeaning`). Empty for a lookup that has none.
    var subKeys: [String] = []

    /// The lettered number of one of `keys`, if the word has one: a lettered
    /// number is its own plain key and one letter.
    func subKey(for key: String) -> String? {
        subKeys.lazy.compactMap { LampSubMeaning.key(for: key, strongs: key, subKey: $0) }.first
    }
}

private struct DictionarySearchRequest: Hashable {
    let query: String
    let plan: DictionaryPaneSearch
}

extension DictionaryPaneSearch {
    init(shelf: LampDictionaryShelf, picked: String?, terms: [String], lexicons: [LampInstalledModule],
         greek: String, hebrew: String) {
        let defaults = Self.defaults(for: terms) { language in
            let compatible = lexicons.filter { $0.biblicalOriginalLanguage == language }
            let preferred = language == .greek ? greek : hebrew
            if compatible.contains(where: { LampExactID.same($0.id, preferred) }) { return preferred }
            return LampModuleSelection.ordered(
                compatible, preferredIDs: language.preferredDictionaryIDs, id: \.id
            ).first?.id
        }
        self.init(shelf: shelf, picked: picked, defaults: defaults)
    }

    @MainActor static func keys(for key: String, model: LibraryModel) async throws -> [String] {
        let mapped = try await model.lexiconMappings(sourceKey: key)
        return [key, StrongsKey.normalized(key)] + mapped
    }

    static func defaults(for terms: [String], dictionary: (BiblicalOriginalLanguage) -> String?) -> [String] {
        let languages = Set(terms.compactMap(BiblicalOriginalLanguage.inferred(from:)))
        let requestedLanguages = languages.isEmpty ? Set(BiblicalOriginalLanguage.allCases) : languages
        return requestedLanguages.compactMap(dictionary)
    }
}

private struct DictionaryLookupRequestKey: Hashable {
    let keys: [String]
    /// Two words with the same key can lead to different headwords.
    let word: String?
    /// Part of the request: H1254A and H1254B find the same entries and open
    /// them at different places.
    let subKeys: [String]
    let moduleIDs: Set<LampExactID>
}

/// One source lexicon key and its exact entries, including entries reached
/// through a bundled lexicon mapping such as Strong's Hebrew to BDB.
private struct DictionaryKeySection: Identifiable, Equatable {
    let id: String
    let entries: [LampDictionaryResult]
    /// Entries that only mention the key in their definition text. Kept, but folded
    /// away, so a dictionary that spells its keys differently still shows something.
    let mentions: [LampDictionaryResult]
    /// Where among `entries` the word's lettered number opens, if anywhere.
    var pick: LampSubMeaning.Pick? = nil
}

/// The entry, and the sense row in it, a lookup's pick scrolls to: the first
/// section's that has one. A new value each time, so the same pick asked for
/// again scrolls again.
private struct DictionaryPickLanding: Equatable {
    let entryAnchor: String
    let rowAnchor: String?
    private let serial = UUID()

    fileprivate init?(sections: [DictionaryKeySection], lookup: DictionaryLookup) {
        guard let section = sections.first(where: { $0.pick != nil }), let pick = section.pick,
              section.entries.contains(where: { $0.moduleID == pick.moduleID && $0.entryID == pick.entryID })
        else { return nil }
        let entry = Self.anchor(section: section.id, moduleID: pick.moduleID, entryID: pick.entryID, lookup: lookup)
        entryAnchor = entry
        rowAnchor = pick.outlineRow.map { Self.rowAnchor(entry: entry, row: $0) }
    }

    /// The first entry, for a lookup with no pick: it opens at the top, and
    /// not where the last word's pick had scrolled the reused pane to.
    fileprivate init?(topOf sections: [DictionaryKeySection], lookup: DictionaryLookup) {
        guard let section = sections.first(where: { !$0.entries.isEmpty }), let entry = section.entries.first
        else { return nil }
        entryAnchor = Self.anchor(section: section.id, moduleID: entry.moduleID, entryID: entry.entryID, lookup: lookup)
        rowAnchor = nil
    }

    /// An entry's scroll id: by section too, as one entry can answer two keys,
    /// and by the lookup's lettered numbers, so a word looked up with others
    /// builds its entries anew. Kept, an entry folded away under the last
    /// word stayed folded, and its sense row was not there to scroll to
    /// (found by Codex).
    static func anchor(section: String, moduleID: String, entryID: String, lookup: DictionaryLookup?) -> String {
        "\(section)|\(moduleID)|\(entryID)|" + (lookup?.subKeys.joined(separator: ",") ?? "")
    }

    /// The scroll id of row `row` of the entry's outline.
    static func rowAnchor(entry: String, row: Int) -> String {
        "\(entry)#\(row)"
    }
}

private extension LampDictionaryResult {
    var lexiconRowID: [LampExactID] { [LampExactID(moduleID), LampExactID(entryID)] }
}

private extension LampInstalledModule {
    var exactDictionaryID: LampExactID { LampExactID(id) }
}

@MainActor @Observable
final class LexiconCatalog {
    private(set) var loaded: (inventory: DictionaryBrowser.Inventory, catalog: DictionaryCatalog?)?

    func appear(_ inventory: DictionaryBrowser.Inventory, read: () async throws -> DictionaryCatalog) async {
        if let loaded, loaded.inventory == inventory, loaded.catalog != nil { return }
        let catalog = try? await read()
        guard !Task.isCancelled else { return }
        loaded = (inventory, catalog)
    }
}

private struct LexiconInspector: View {
    private struct Request: Equatable {
        let appearance: Int
        let inventory: DictionaryBrowser.Inventory
    }

    let appearance: Int?
    @EnvironmentObject private var model: LibraryModel
    @Binding var query: String
    @Binding var lookup: DictionaryLookup?
    let analyse: (String) -> Void
    @State private var catalogs = LexiconCatalog()

    var body: some View {
        let inventory = model.dictionaryInventory
        Group {
            if let loaded = catalogs.loaded, loaded.inventory == inventory {
                if let catalog = loaded.catalog {
                    DictionaryInspectorView(catalog: catalog, query: $query, lookup: $lookup, analyse: analyse)
                } else {
                    ContentUnavailableView("Lexicons Unavailable", systemImage: "character.book.closed")
                        .studyPaneState()
                }
            } else {
                ProgressView().studyPaneState()
            }
        }
        .task(id: appearance.map { Request(appearance: $0, inventory: inventory) }) {
            guard appearance != nil else { return }
            await catalogs.appear(inventory) { try await model.dictionaryCatalog(for: inventory) }
        }
    }
}

private struct DictionaryInspectorView: View {
    let catalog: DictionaryCatalog
    private var lexicons: [LampInstalledModule] {
        catalog.lexicons(in: model.dictionaries)
    }

    @EnvironmentObject private var model: LibraryModel
    @Environment(StudyPaneState.self) private var studyPane
    @Binding var query: String
    @Binding var lookup: DictionaryLookup?
    /// Opens a Strong's key's analysis over the entry.
    let analyse: (String) -> Void
    @AppStorage("commentary.fontSize") private var fontSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    @AppStorage("studyInspector.greekDictionaryModuleID") private var preferredGreekModuleID = ""
    @AppStorage("studyInspector.hebrewDictionaryModuleID") private var preferredHebrewModuleID = ""
    @State private var moduleID: LampExactID?
    @State private var results: [LampDictionaryResult] = []

    @State private var sections: [DictionaryKeySection] = []
    @State private var errorMessage: String?
    /// The lookup `sections` belongs to, which is not always the one being asked
    /// for: a lookup in flight leaves the last answered one on screen rather than
    /// emptying the pane, so the word, its keys and its entries stay put until
    /// there is something to put in their place.
    @State private var displayedLookup: DictionaryLookup?
    /// What this view put in the field on the user's behalf — nothing, when a
    /// lookup empties it. Typing is meant to abandon the lookup, and emptying
    /// the field for one is not typing.
    @State private var seededQuery: String?
    /// The requests whose results are actually on screen. Empty results only mean
    /// "nothing found" once the matching request has finished; until then they mean
    /// "not asked yet", and the two must not look alike.
    @State private var completedLookupRequest: DictionaryLookupRequestKey?
    @State private var completedSearchRequest: DictionarySearchRequest?
    /// Where a lookup just answered opens, once: the entry or sense its
    /// lettered number picks. Cleared once scrolled to.
    @State private var pickLanding: DictionaryPickLanding?

    private var searchRequest: DictionarySearchRequest {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return DictionarySearchRequest(query: query, plan: searchPlan(for: [trimmed]))
    }

    private var lookupRequest: DictionaryLookupRequestKey? {
        lookup.map {
            DictionaryLookupRequestKey(
                keys: $0.keys, word: $0.word,
                subKeys: $0.subKeys,
                moduleIDs: searchPlan(for: $0.keys).entries
            )
        }
    }

    private var overrideModuleID: String? {
        guard let moduleID, lexicons.contains(where: { LampExactID($0.id) == moduleID }) else { return nil }
        return moduleID.string
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                TextField("Word, lemma, or Strong’s number", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        // Submitting the seeded key means "search this text", so the
                        // lookup has to go; otherwise there is nothing to submit.
                        clearLookup(keepingQuery: true)
                    }

                HStack(spacing: 8) {
                    if lexicons.count > 1 {
                        Picker("Lexicon", selection: Binding(
                            get: { overrideModuleID.map(LampExactID.init) },
                            set: {
                                studyPane.cancelArticleRead()
                                moduleID = $0
                            }
                        )) {
                            Text("Default Lexicons").tag(LampExactID?.none)
                            ForEach(lexicons, id: \.exactDictionaryID) { dictionary in
                                Text(dictionary.name).tag(Optional(dictionary.exactDictionaryID))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        // A menu picker sizes to its widest title and ignores a
                        // wider frame. Keep its leading edge aligned with search.
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }

                    TextSizeMenu(
                        fontSize: $fontSize,
                        lineSpacing: $lineSpacing,
                        typeface: $typeface,
                        defaultTypeface: .commentaryDefault,
                        previewContextAmount: $previewContextAmount,
                        fontScale: .commentaryText,
                        lineSpacingScale: .commentaryLineSpacing,
                        help: "Choose shared text appearance and scripture preview context"
                    )
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.iconOnly)
                    .frame(width: 24)
                }
            }
            .padding()

            Divider()

            if let shown = displayedLookup ?? lookup {
                lookupHeader(shown)
                Divider()
            }

            content
        }
        .onChange(of: query) { _, newValue in
            // Typing is a search, and a search replaces whatever word was looked up.
            // Emptying the field for a lookup is not typing.
            guard newValue != seededQuery else { return }
            studyPane.cancelArticleRead()
            clearLookup(keepingQuery: true)
        }
        // A tab chosen again shows its entry in this update, from the recent
        // ones, rather than the last tab's until a lookup returns.
        .onChange(of: lookupRequest, initial: true) { _, request in
            showRecentLookup(request)
        }
        .onChange(of: searchRequest, initial: true) { _, request in
            showRecentSearch(request)
        }
        .task(id: lookupRequest) {
            await loadLookup()
        }
        .task(id: searchRequest) {
            await loadSearch()
        }
    }

    /// The entry the header names: the first exact entry of the first key,
    /// once the lookup has one.
    private var headwordEntry: LampDictionaryResult? {
        sections.lazy.compactMap(\.entries.first).first
    }

    /// The word under study, given room of its own between the controls and the
    /// entries so it reads as the subject of the pane rather than another field.
    ///
    /// Once an entry is in, the header is the entry's headword, set large in
    /// the original language, with its transliteration, key and part of speech
    /// under it, as a lexicon heads an article. The entries below then need not
    /// repeat any of it; before, the key was printed three times in a row and
    /// the Greek squeezed in beside a long source badge.
    @ViewBuilder
    private func lookupHeader(_ lookup: DictionaryLookup) -> some View {
        if let entry = headwordEntry {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(entry.lemma)
                            .font(.system(size: dictionaryFontSize + 13, weight: .medium, design: .serif))
                            .textSelection(.enabled)
                        if let key = lookup.keys.first(where: { LampStrongsKey.typedKey($0) != nil }) {
                            PronounceButton(key: key)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let transliteration = entry.transliteration {
                            Text(transliteration)
                                .font(.system(size: dictionaryFontSize, design: typeface.design).italic())
                                .foregroundStyle(Color.lampSecondaryText)
                        }
                        // A label here, not a link, so in the secondary grey
                        // with its name: in purple beside the accent and the
                        // link blue it was a third accent in one line.
                        Text("Strong’s " + lookup.keys.joined(separator: " · "))
                            .font(.system(size: dictionaryFontSize - 1, weight: .medium))
                            .foregroundStyle(Color.lampSecondaryText)
                        if let partOfSpeech = entry.senses.lazy.compactMap(\.partOfSpeech).first {
                            Text(partOfSpeech)
                                .font(.system(size: dictionaryFontSize - 1))
                                .foregroundStyle(Color.lampSecondaryText)
                        }
                    }
                    .textSelection(.enabled)
                    if let word = lookup.word, word.caseInsensitiveCompare(entry.lemma) != .orderedSame {
                        Text("Looked up from “\(word)”")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if isAwaitingLookup {
                    ProgressView()
                        .controlSize(.small)
                        .help("Looking up \(lookupKeyList)")
                }
                Spacer(minLength: 0)
                analyseButton(lookup)
                clearLookupButton
            }
            .padding(.horizontal)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            plainLookupHeader(lookup)
        }
    }

    /// The keys of a lookup that have an analysis: Strong's numbers, and not
    /// the morphology codes a word can also be tagged with.
    private func analysableKeys(_ lookup: DictionaryLookup) -> [String] {
        var seen = Set<String>()
        return lookup.keys.compactMap(LampStrongsKey.typedKey).filter {
            !$0.hasPrefix("TH") && seen.insert($0).inserted
        }
    }

    /// Where the word is used and how it is rendered, opened here over the
    /// entry rather than in Search, so the passage stays beside it. A word
    /// tagged with more than one number offers each.
    @ViewBuilder
    private func analyseButton(_ lookup: DictionaryLookup) -> some View {
        let keys = analysableKeys(lookup)
        if keys.count == 1, let key = keys.first {
            Button("Analyse", systemImage: "chart.bar.xaxis") { analyse(key) }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
                .help("Analyse \(key): where it is used and how it is translated")
        } else if keys.count > 1 {
            Menu {
                ForEach(keys, id: \.self) { key in
                    Button("Analyse \(key)") { analyse(key) }
                }
            } label: {
                Label("Analyse", systemImage: "chart.bar.xaxis")
            }
            .menuStyle(.button)
            .buttonStyle(.lampSecondary)
            .controlSize(.small)
            .fixedSize()
            .help("Analyse one of these numbers")
        }
    }

    private var clearLookupButton: some View {
        Button("Clear", systemImage: "xmark.circle.fill") {
            clearLookup(keepingQuery: false)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(Color.lampSecondaryText)
        .help("Stop showing this word and search instead")
    }

    /// The header while there is no entry to name: the word clicked, or the
    /// keys asked for.
    private func plainLookupHeader(_ lookup: DictionaryLookup) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let word = lookup.word {
                    Text(word)
                        .font(.system(
                            size: dictionaryFontSize + 5,
                            weight: .semibold,
                            design: typeface.design
                        ))
                        .textSelection(.enabled)
                    Text(lookup.keys.joined(separator: " · "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    Text(lookup.keys.joined(separator: " · "))
                        .font(.title3.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                }
            }

            if isAwaitingLookup {
                ProgressView()
                    .controlSize(.small)
                    .help("Looking up \(lookupKeyList)")
            }

            Spacer(minLength: 0)

            analyseButton(lookup)
            clearLookupButton
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        if lexicons.isEmpty {
            ContentUnavailableView(
                "No Lexicon Installed",
                systemImage: "character.book.closed",
                description: Text("Install a lexicon .lamp module from the Modules section.")
            )
            .studyPaneState()
        } else if let errorMessage {
            ContentUnavailableView(
                "Lookup Failed",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
            .studyPaneState()
        } else if lookup != nil {
            // Keyed on the request rather than on a plain in-flight flag, which
            // is still false for the first render after a lookup arrives — its
            // `.task` has not run yet. `sections` is empty at that moment too,
            // and `[].allSatisfy` is vacuously true, so the branch below used to
            // announce "Not in Any Lexicon" before the search had begun. When
            // the lookup is what opens the study column, that wrong answer is what
            // you watch slide in, replaced by real entries a moment later.
            //
            // Only the first lookup empties the pane. After that there are
            // entries worth keeping, and the spinner in the header carries the
            // news on its own — see `isAwaitingLookup`.
            if isAwaitingLookup, displayedLookup == nil {
                ProgressView("Looking Up…")
                    .studyPaneState()
            } else if sections.allSatisfy({ $0.entries.isEmpty && $0.mentions.isEmpty }) {
                ContentUnavailableView(
                    "Not in Any Lexicon",
                    systemImage: "character.book.closed",
                    description: Text("No installed lexicon has an entry for \(lookupKeyList).")
                )
                .studyPaneState()
            } else {
                // A ScrollView rather than a List, and not for looks. `List` is
                // `NSTableView` inside an `NSScrollView`; an AppKit view hosted
                // that deep does not follow a SwiftUI layout animation, so while
                // the study column slid in, the results stayed where they would
                // finish and simply appeared. Every other study pane already uses
                // a plain scroll view, which is why only this one misbehaved.
                let headword = headwordEntry?.lemma
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                            ForEach(sections) { section in
                                Section {
                                    ForEach(section.entries) { result in
                                        let anchor = DictionaryPickLanding.anchor(
                                            section: section.id, moduleID: result.moduleID, entryID: result.entryID,
                                            lookup: displayedLookup ?? lookup
                                        )
                                        dictionaryResult(result, isExpanded: true, headword: headword, rowAnchor: anchor)
                                            .id(anchor)
                                    }
                                    if !section.mentions.isEmpty {
                                        DisclosureGroup(
                                            section.entries.isEmpty
                                                ? "No exact entry — \(referencingEntriesLabel(section.mentions.count))"
                                                : referencingEntriesLabel(section.mentions.count)
                                        ) {
                                            ForEach(section.mentions) { result in
                                                dictionaryResult(result)
                                            }
                                        }
                                        .disclosureGroupStyle(LampDisclosureStyle())
                                        .font(.caption)
                                    }
                                } header: {
                                    // Only where there are several keys to tell
                                    // apart: with one, the header above names it.
                                    if sections.count > 1 {
                                        Text(section.id)
                                            .font(.caption.monospaced().weight(.semibold))
                                            .foregroundStyle(Color.lampOriginalLanguage)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 4)
                                            .background(.bar)
                                    }
                                }
                            }
                            if headwordEntry != nil, let word = (displayedLookup ?? lookup)?.word {
                                LexiconBridge(word: word, catalog: catalog)
                                    .id(word)
                            }
                        }
                        .padding(StudyPaneMetrics.contentInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // A tab chosen again goes back to where its entry was read.
                        .background {
                            if studyPane.articleState == nil {
                                ScrollMemoryLink(memory: studyPane.scrollMemory, passage: scrollPassage(displayedLookup ?? lookup))
                            }
                        }
                    }
                    .modifier(SupersededContent(isSuperseded: isAwaitingLookup))
                    .task(id: pickLanding) {
                        guard let landing = pickLanding else { return }
                        // To the entry first: a lazy stack builds only the entries
                        // it shows, and a sense's row is inside its entry. Then,
                        // once that entry is laid out, to the sense.
                        proxy.scrollTo(landing.entryAnchor, anchor: .top)
                        if let row = landing.rowAnchor {
                            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                            proxy.scrollTo(row, anchor: .top)
                        }
                        pickLanding = nil
                    }
                }
            }
        } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emptyDictionary
        } else if isAwaitingSearch, results.isEmpty {
            // Same reasoning as the lookup above: "no results" is only true once a
            // search has actually run, and this one is debounced by 200 ms. With
            // results already up, those stay rather than flashing away between
            // keystrokes.
            ProgressView("Searching…")
                .studyPaneState()
        } else if results.isEmpty {
            ContentUnavailableView.search(text: query)
                .studyPaneState()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(results, id: \.lexiconRowID) { result in
                        dictionaryResult(result)
                            .contextMenu {
                                if let key = LampStrongsKey.typedKey(result.key), !key.hasPrefix("TH") {
                                    Button("Analyse \(key)", systemImage: "chart.bar.xaxis") { analyse(key) }
                                }
                            }
                    }
                }
                .padding(StudyPaneMetrics.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(SupersededContent(isSuperseded: isAwaitingSearch))
        }
    }

    private var emptyDictionary: some View {
        ContentUnavailableView(
            "Lexicon Lookup",
            systemImage: "character.book.closed",
            description: Text("Click a linked word in the reader, or search by English word, lemma, transliteration, or key such as G3056.")
        )
        .studyPaneState()
    }

    /// True while the pane has been asked for something it has not answered yet.
    private var isAwaitingLookup: Bool {
        lookup != nil && completedLookupRequest != lookupRequest
    }

    private var isAwaitingSearch: Bool {
        lookup == nil
            && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && completedSearchRequest != searchRequest
    }

    private var dictionaryFontSize: Double {
        LampTextScale.commentaryText.clamped(fontSize)
    }

    private var dictionaryLineSpacing: Double {
        LampTextScale.commentaryLineSpacing.clamped(lineSpacing)
    }

    private func dictionaryResult(
        _ result: LampDictionaryResult,
        isExpanded: Bool = false,
        headword: String? = nil,
        rowAnchor: String? = nil
    ) -> some View {
        DictionaryResultView(
            result: result,
            isExpanded: isExpanded,
            headword: headword,
            rowAnchor: rowAnchor,
            fontSize: dictionaryFontSize,
            lineSpacing: dictionaryLineSpacing,
            typeface: typeface
        )
        // Claims the column's full width. Without it the entry sizes to its text,
        // the stack around it is only as wide as its widest row, and a scroll view
        // centres content narrower than itself — so definitions ended up as a
        // floating centred block instead of a left-aligned column.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lookupKeyList: String {
        lookup?.keys.joined(separator: ", ") ?? ""
    }

    private func referencingEntriesLabel(_ count: Int) -> String {
        count == 1 ? "Referenced by 1 other entry" : "Referenced by \(count) other entries"
    }

    private func searchPlan(for terms: [String]) -> DictionaryPaneSearch {
        DictionaryPaneSearch(
            shelf: catalog.shelf, picked: overrideModuleID, terms: terms, lexicons: lexicons,
            greek: preferredGreekModuleID, hebrew: preferredHebrewModuleID
        )
    }

    /// Drops the lookup without letting `onChange(of: query)` mistake the seeded
    /// key for something the user typed.
    private func clearLookup(keepingQuery: Bool) {
        seededQuery = nil
        if !keepingQuery { query = "" }
        lookup = nil
        displayedLookup = nil
        sections = []
    }

    /// Loads a lookup in two passes: the definitions the word actually has, then
    /// the entries that merely cite it.
    ///
    /// The second pass is a full-text search across the selected lexicons and
    /// costs about as much as everything else combined, but it only feeds a
    /// disclosure group that starts collapsed. Waiting for it before showing
    /// anything meant the pane finished arriving before it had a word in it.
    private func loadLookup() async {
        guard let lookup else {
            sections = []
            displayedLookup = nil
            return
        }
        let request = lookupRequest
        // Already on screen from the recent lookups: the entries cannot have
        // changed, since a dictionary installed or removed is another request.
        if let request, completedLookupRequest == request,
           studyPane.recents.value(for: request, as: [DictionaryKeySection].self) != nil {
            return
        }
        // No in-flight guard here, deliberately. `.task(id:)` fires twice for one
        // unchanged id, and skipping the second pass left the pane spinning for
        // good whenever the first was then cancelled: nothing set
        // `completedLookupRequest`, and the id never changed again to retrigger it.
        // The duplicate is cheap now that mappings are cached, and a wasted query
        // is much better than a loader that never resolves.

        // The field is emptied for a lookup rather than filled with its keys:
        // the header under it names the word and its key, and the key put in
        // the field came up selected in the accent whenever the field had the
        // keyboard, which every judge read as an error. Typing still starts a
        // search, which replaces the lookup.
        seededQuery = ""
        if !query.isEmpty { query = "" }
        errorMessage = nil

        var exactKeysByKey: [String: Set<String>] = [:]
        var loaded: [DictionaryKeySection] = []
        do {
            for key in lookup.keys {
                try Task.checkCancellation()
                let plan = searchPlan(for: [key])
                // Through the model, so this picks up the query already started by
                // the click that asked for the lookup.
                let exactKeys = try await DictionaryPaneSearch.keys(for: key, model: model)
                exactKeysByKey[key] = Set(exactKeys.map { $0.uppercased() })
                let exactEntries = try await plan.exact(exactKeys, library: model.library)
                // The lettered number says where in these to open: a sense
                // that names it, else the entry its own mapping row names.
                var pick: LampSubMeaning.Pick?
                if let subKey = lookup.subKey(for: key) {
                    let letteredTargets = try await model.lexiconMappings(sourceKey: subKey)
                    pick = LampSubMeaning.pick(subKey: subKey, entries: exactEntries, letteredTargets: letteredTargets)
                }
                loaded.append(DictionaryKeySection(id: key, entries: exactEntries, mentions: [], pick: pick))
            }
            // A lookup asked for since has the pane: this one's answer, come
            // back from an await after it, must not replace that one's.
            try Task.checkCancellation()
            sections = loaded
            displayedLookup = lookup
            completedLookupRequest = request
            // A tab taken up again goes back to where it was read instead.
            if !studyPane.scrollMemory.isRestoring(scrollPassage(lookup)) {
                pickLanding = DictionaryPickLanding(sections: loaded, lookup: lookup)
                    ?? DictionaryPickLanding(topOf: loaded, lookup: lookup)
            }
            if let request { studyPane.recents.keep(loaded, for: request) }
        } catch is CancellationError {
            return
        } catch {
            // A lookup asked for since has the pane; its own answer stands.
            if Task.isCancelled { return }
            errorMessage = error.localizedDescription
            sections = []
            displayedLookup = lookup
            completedLookupRequest = request
            return
        }

        // Second pass. The definitions are already on screen, so this only adds
        // the cross-references — and any entry whose dictionary spells the key
        // differently, which is why it can still contribute to `entries`.
        var refined: [DictionaryKeySection] = []
        do {
            for section in loaded {
                try Task.checkCancellation()
                let key = section.id
                let matches = try await searchPlan(for: [key]).search(key, library: model.library, limit: 60)
                var seenEntryIDs = Set<String>()
                let entries = (section.entries + matches.filter { StrongsKey.matches($0.key, key) })
                    .filter { seenEntryIDs.insert($0.id).inserted }
                let exactKeySet = exactKeysByKey[key] ?? []
                refined.append(DictionaryKeySection(
                    id: key,
                    entries: entries,
                    mentions: matches.filter {
                        !exactKeySet.contains($0.key.uppercased())
                            && !seenEntryIDs.contains($0.id)
                    },
                    pick: section.pick
                ))
            }
            try Task.checkCancellation()
            sections = refined
            if let request { studyPane.recents.keep(refined, for: request) }
        } catch is CancellationError {
            return
        } catch {
            // The definitions stand on their own; a failed cross-reference search
            // is not worth replacing them with an error.
        }
    }

    /// Puts a lookup made lately back on screen at once.
    private func showRecentLookup(_ request: DictionaryLookupRequestKey?) {
        guard let request, let lookup, completedLookupRequest != request,
              let recent = studyPane.recents.value(for: request, as: [DictionaryKeySection].self)
        else { return }
        // As a lookup does: the field is emptied, which is not typing.
        seededQuery = ""
        if !query.isEmpty { query = "" }
        errorMessage = nil
        sections = recent
        displayedLookup = lookup
        completedLookupRequest = request
        // A word looked up again opens at its pick as before; a tab chosen
        // again goes back to where it was read instead.
        if !studyPane.scrollMemory.isRestoring(scrollPassage(lookup)) {
            pickLanding = DictionaryPickLanding(sections: recent, lookup: lookup)
                ?? DictionaryPickLanding(topOf: recent, lookup: lookup)
        }
    }

    /// What the scroll memory keeps a lookup's place under: its keys, which
    /// say what is on screen. Not its lettered numbers, which only say where
    /// it first opened, and which a tab taken up again doesn't keep: under
    /// them, a relaunched tab's place was never found (found by Codex).
    private func scrollPassage(_ lookup: DictionaryLookup?) -> String {
        "dictionary:" + (lookup?.keys.joined(separator: ",") ?? "")
    }

    /// Puts a search made lately back on screen at once.
    private func showRecentSearch(_ request: DictionarySearchRequest) {
        guard lookup == nil, completedSearchRequest != request,
              let recent = studyPane.recents.value(for: request, as: [LampDictionaryResult].self)
        else { return }
        errorMessage = nil
        results = recent
        completedSearchRequest = request
    }

    private func loadSearch() async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A lookup owns the field's text; leave its in-flight progress alone.
        guard lookup == nil else {
            results = []
            return
        }
        guard !trimmedQuery.isEmpty else {
            results = []
            completedSearchRequest = searchRequest
            return
        }
        let request = searchRequest
        if completedSearchRequest == request,
           studyPane.recents.value(for: request, as: [LampDictionaryResult].self) != nil {
            return
        }
        errorMessage = nil
        do {
            try await Task.sleep(for: .milliseconds(200))
            // Assigned only once there is an answer, so the rows already up stay
            // put between keystrokes instead of flashing away and back.
            let rows = try await request.plan.search(trimmedQuery, library: model.library)
            guard !Task.isCancelled, lookup == nil, request == searchRequest else { return }
            results = rows
            studyPane.recents.keep(rows, for: request)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, lookup == nil, request == searchRequest else { return }
            errorMessage = error.localizedDescription
            results = []
        }
        completedSearchRequest = request
    }
}

struct VerseFootnoteRequest: Equatable, Sendable {
    let translationID: String
    let book: Int
    let chapter: Int
    let reference: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.book == rhs.book && lhs.chapter == rhs.chapter
            && LampExactID.same(lhs.translationID, rhs.translationID)
    }

    func read(library: LampLibrary) async throws -> [LampVerseFootnote] {
        try await library.verseStudyData(moduleID: translationID, reference: reference)?.footnotes ?? []
    }
}

struct VerseStudyRequest {
    private let study: LampVerseStudy?
    let footnoteRequest: VerseFootnoteRequest?

    init(chapter: LampChapter?, reference: Int?, canonicalCrossReferenceOrder: Bool) {
        guard let chapter, let verse = chapter.verses.first(where: { $0.id == reference }) else {
            study = nil
            footnoteRequest = nil
            return
        }
        study = LampVerseStudy(
            bookName: chapter.book.name, chapterNumber: chapter.number, verse: verse,
            canonicalCrossReferenceOrder: canonicalCrossReferenceOrder
        )
        footnoteRequest = verse.hasFootnotes ? VerseFootnoteRequest(
            translationID: chapter.translationID, book: chapter.book.id, chapter: chapter.number, reference: verse.id
        ) : nil
    }

    func groups(footnotes: [LampVerseFootnote] = []) -> [LampVerseStudy.Group] {
        study?.groups(footnotes: footnotes) ?? []
    }
}

private struct VerseInspectorView: View {
    @EnvironmentObject private var model: LibraryModel
    /// The tab's own reader, for its chapter and its verse: kept out of
    /// sight, a pane must go on showing its tab's, not follow the library to
    /// another tab's and drop what was written in it.
    @EnvironmentObject private var reader: ReaderWorkspace
    @AppStorage("reader.showStrongsHints") private var showStrongsHints = true
    @AppStorage("reader.crossReferences.canonicalOrder") private var canonicalCrossReferenceOrder = false
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    @State private var loaded: (request: VerseFootnoteRequest, notes: [LampVerseFootnote], error: String?)?
    /// The word's keys, the word, and its lettered numbers.
    let openDictionary: ([String], String?, [String]) -> Void

    var body: some View {
        let request = VerseStudyRequest(
            chapter: reader.chapter, reference: reader.selectedVerseReference,
            canonicalCrossReferenceOrder: canonicalCrossReferenceOrder
        )
        let key = request.footnoteRequest
        let current = loaded?.request == key ? loaded : nil
        let groups = request.groups(footnotes: current?.notes ?? [])
        Group {
            if reader.chapter == nil {
                ContentUnavailableView(
                    "No Chapter Selected",
                    systemImage: "text.book.closed",
                    description: Text("Open a Bible chapter to inspect its translation notes and original-language links.")
                )
                .studyPaneState()
            } else if reader.selectedVerseReference == nil {
                ContentUnavailableView(
                    "No Verse Chosen",
                    systemImage: "hand.tap",
                    description: Text("Click a verse in the reader to see its translation notes, original-language words and cross-references.")
                )
                .studyPaneState()
            } else if let missing = missingVerse {
                ContentUnavailableView(
                    missing.title,
                    systemImage: "text.book.closed",
                    description: Text(missing.detail)
                )
                .studyPaneState()
            } else {
                VerseAnchoredScrollView(
                    anchors: groups.map { VerseAnchor(reference: $0.id) },
                    focusedReference: reader.selectedVerseReference
                ) {
                    ForEach(groups) { group in
                        verseGroupView(group)
                            .id(group.id)
                    }
                    if let error = current?.error {
                        ContentUnavailableView(
                            "Verse Unavailable", systemImage: "exclamationmark.triangle",
                            description: Text(error)
                        )
                    }
                }
                .overlay {
                    if groups.isEmpty && current?.error == nil {
                        if key != nil && current == nil {
                            ProgressView("Loading Verse…")
                                .studyPaneState()
                        } else {
                            ContentUnavailableView(
                                "No Verse Notes",
                                systemImage: "text.book.closed",
                                description: Text("The selected translation has no footnotes or lexical annotations for \(contextDescription).")
                            )
                            .studyPaneState()
                        }
                    }
                }
            }
        }
        .task(id: key) {
            guard let key else { return }
            await load(key)
        }
    }

    @ViewBuilder
    private func verseGroupView(_ group: LampVerseStudy.Group) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Plain, and not a button. The pane holds the verse being read and
            // no other, so the accent marked it out from nothing and the tap
            // selected what was already selected. The Commentary pane draws the
            // same reference the same way.
            Text(group.title)
                .font(.title3.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)

            if !group.footnotes.isEmpty {
                StudySection(title: "Translation Notes", systemImage: "note.text") {
                    ForEach(group.footnotes) { footnote in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(footnote.id)
                                    .font(.caption.monospaced().weight(.semibold))
                                if let kind = footnote.kind {
                                    Text(kind.capitalized)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            // Styled, as the reader's panel draws it.
                            ReaderFootnoteText(
                                footnote: footnote, translationID: reader.chapter?.translationID ?? "",
                                lookupID: "\(group.id)|\(footnote.id)"
                            )
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            if !group.lexical.isEmpty {
                StudySection(title: "Original Language", systemImage: "character.book.closed") {
                    // A table rather than a flow of chips: each English phrase
                    // level with its Greek or Hebrew and its number, the three
                    // in columns, so the eye runs down the original words and
                    // across to what they were translated as. Wrapped chips
                    // put the pairs at uneven places on uneven lines.
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 0) {
                        // Named columns, so the table explains itself.
                        GridRow {
                            Text("Translation")
                            Text(originalLanguageName(group.lexical))
                            if showStrongsHints {
                                Text("Strong’s").gridColumnAlignment(.trailing)
                            }
                        }
                        .lampSectionHeading()
                        .padding(.bottom, 6)
                        ForEach(Array(group.lexical.enumerated()), id: \.element.id) { index, annotation in
                            Divider().gridCellUnsizedAxes(.horizontal)
                            lexicalRow(annotation)
                        }
                    }
                    if group.lexical.contains(where: { $0.lemma == nil || $0.lemma == $0.text }) {
                        Text("— no original form in this module’s tagging")
                            .font(.callout)
                            .foregroundStyle(Color.lampSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !group.scripture.isEmpty {
                StudySection(title: "Cross-References", systemImage: "arrow.triangle.branch") {
                    ForEach(group.scripture) { annotation in
                        if let reference = annotation.startReference,
                           let description = annotation.scriptureDescription {
                            ScriptureReferenceButton(link: LampScriptureLink(
                                text: description,
                                startReference: reference,
                                endReference: annotation.endReference
                            ), contextAmount: previewContextAmount)
                        }
                    }
                }
            }
        }
    }

    /// One word of the verse: what the translation says, the original word
    /// with its parsing under it, and its number, which opens the entry.
    private func lexicalRow(_ annotation: LampVerseAnnotation) -> some View {
        GridRow {
            Text(annotation.text ?? annotation.lemma ?? "Word")
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 140, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let lemma = annotation.lemma, lemma != annotation.text {
                    Text(lemma)
                        .font(.system(size: 20, design: .serif))
                        .textSelection(.enabled)
                } else {
                    // Kept as a place in the column, so a word the module
                    // gives no original for does not pull its row out of line.
                    Text("—")
                        .font(.system(size: 20, design: .serif))
                        .foregroundStyle(Color.lampSecondaryText)
                        .accessibilityLabel("No original word given")
                }
                // The word's English in this verse, where the text gives it
                // (TAHOT, TAGNT): the original word's own translation,
                // beside the parsing it was translated by.
                if let gloss = annotation.gloss {
                    Text(gloss)
                        .font(.callout)
                        .foregroundStyle(Color.lampProse)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let morphology = annotation.morphology {
                    Text(morphology)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.lampSecondaryText)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showStrongsHints, let strongs = annotation.strongs {
                StrongsTagButton(
                    key: strongs,
                    lemma: annotation.lemma,
                    open: {
                        // Each key apart, so each can open at its lettered
                        // number; as written, as this pane always asked, so a
                        // dictionary keyed G0026 still answers (found by Codex).
                        let keys = strongs.split { $0 == "," || $0 == ";" || $0 == "|" || $0.isWhitespace }
                            .map(String.init)
                            .filter { !StrongsKey.readerLookupKeys([$0]).isEmpty }
                        let lookupKeys = keys.isEmpty ? [strongs] : keys
                        openDictionary(
                            lookupKeys, annotation.text ?? annotation.lemma,
                            LexiconLookupLink.subKeys(for: lookupKeys, in: [annotation])
                        )
                    }
                )
                .gridColumnAlignment(.trailing)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .padding(.vertical, 8)
    }

    /// "Greek" or "Hebrew" for the original-language column, from the
    /// numbers' prefix; "Original" where they don't say.
    private func originalLanguageName(_ annotations: [LampVerseAnnotation]) -> String {
        let prefixes = Set(annotations.compactMap { $0.strongs?.first?.uppercased() })
        if prefixes == ["G"] { return "Greek" }
        if prefixes == ["H"] { return "Hebrew" }
        return "Original"
    }

    private func load(_ request: VerseFootnoteRequest) async {
        do {
            let notes = try await request.read(library: model.library)
            guard !Task.isCancelled else { return }
            loaded = (request, notes, nil)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loaded = (request, [], error.localizedDescription)
        }
    }

    private var contextDescription: String {
        guard let reference = reader.selectedVerseReference else { return "the verse being read" }
        return model.describeVerse(reference, in: reader.chapter?.translationID)
    }

    /// What to say when the chosen verse isn't in the chapter this pane reads:
    /// one the translation leaves out, which side by side can show from the
    /// companion, or one in another chapter of a reading that spans several.
    /// Saying the translation has no notes for the chapter would be false.
    private var missingVerse: (title: String, detail: String)? {
        guard let chapter = reader.chapter,
              let reference = reader.selectedVerseReference,
              !chapter.verses.contains(where: { $0.id == reference })
        else { return nil }
        let place = LampBibleReferenceFormatter.components(of: reference)
        let verse = model.describeVerse(reference, in: chapter.translationID)
        if place.book == chapter.book.id, place.chapter == chapter.number {
            let translation = model.translations.first { $0.id == chapter.translationID }
            return (
                "Not in This Translation",
                // The full name: a short one like "ASVs", with its s for
                // Strong's, reads as a plural in a sentence.
                "The \(translation?.name ?? "translation being read") has no \(verse)."
            )
        }
        return (
            "Verse Not Open",
            "\(verse) is in a chapter that isn't open for study. Click its verse number to open it."
        )
    }
}

private struct StudySection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .lampSectionHeading()
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .lampCard(padding: 14)
        }
    }
}

/// Says a Strong's word aloud.
///
/// Not from its spelling: an English voice reads "agápē" as the English
/// "agape", and the Hebrew voice ignores vowel points. Core gives the word in
/// IPA, which a voice says as written, or — for Greek, when the reader has
/// chosen Modern Greek in Settings — the word itself for a Greek voice. The
/// right-click menu says it the other way without changing the setting. Shown
/// only once there is something to say.
struct PronounceButton: View {
    let key: String

    @EnvironmentObject private var model: LibraryModel
    @AppStorage("reader.readAloud.voice") private var readAloudVoice = ""
    @AppStorage(LampPronunciation.GreekReading.preferenceKey) private var greekReading = ""
    @State private var entries: [LampDictionaryResult] = []

    private func utterance(_ reading: LampPronunciation.GreekReading) -> LampPronunciation.Utterance? {
        LampPronunciation.utterance(forKey: key, entries: entries, greekReading: reading)
    }

    var body: some View {
        // A ZStack, not a Group: a Group hands its modifiers to its children,
        // and with no button yet it has none, so the task that finds the
        // pronunciation never ran and the button never appeared.
        ZStack {
            let reading = LampPronunciation.GreekReading.resolved(
                greekReading, hasGreekVoice: WordSpeaker.hasGreekVoice)
            if let spoken = utterance(reading) {
                Button {
                    WordSpeaker.shared.say(spoken, voiceIdentifier: readAloudVoice)
                } label: {
                    Image(systemName: "speaker.wave.2")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(Self.label(spoken))
                .accessibilityLabel(Self.label(spoken))
                .contextMenu {
                    if spoken.greekReading != nil {
                        ForEach(LampPronunciation.GreekReading.allCases, id: \.self) { other in
                            Button("Say in \(other.title)") {
                                if let said = utterance(other) {
                                    WordSpeaker.shared.say(said, voiceIdentifier: readAloudVoice)
                                }
                            }
                            .disabled(other == .modern && !WordSpeaker.hasGreekVoice)
                        }
                    }
                }
            }
        }
        .task(id: key) {
            entries = []
            entries = (try? await model.library.dictionaryEntries(keys: [key])) ?? []
        }
    }

    private static func label(_ spoken: LampPronunciation.Utterance) -> String {
        spoken.greekReading.map { "Say \(spoken.word) aloud, \($0.title)" } ?? "Say \(spoken.word) aloud"
    }
}

/// One voice for every word said, so a second click stops the first word
/// rather than talking over it.
@MainActor
final class WordSpeaker {
    static let shared = WordSpeaker()
    private let synthesizer = AVSpeechSynthesizer()

    /// Whether a voice is installed that can read Modern Greek.
    static var hasGreekVoice: Bool {
        AVSpeechSynthesisVoice(language: LampPronunciation.greekVoiceLanguage) != nil
    }

    /// The reader's Read Aloud voice says IPA when it is English — the IPA
    /// keeps to English sounds — and otherwise the best installed English
    /// voice does; a modern reading goes to the best Greek one.
    func say(_ spoken: LampPronunciation.Utterance, voiceIdentifier: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(attributedString: spoken.text)
        utterance.voice = SpeechVoices.voice(language: spoken.voiceLanguage, stored: voiceIdentifier)
        synthesizer.speak(utterance)
    }
}

struct DictionaryResultView: View {
    let result: LampDictionaryResult
    /// Expanded for a looked-up word, where there are only a handful of entries and
    /// the definition is the thing you came for; collapsed in a search result list.
    var isExpanded = false
    /// The headword the pane's header already shows. An entry for the same
    /// word leads with its source alone rather than printing the word, and
    /// its key, again.
    var headword: String?
    /// False where something around the entry already names it, as the
    /// Strong's pane's dictionary menu does: the entry is then only its
    /// senses, always open, with nothing to fold it away by.
    var showsSummary = true
    /// The entry's scroll id, which each outline row's is made from
    /// (`DictionaryPickLanding.rowAnchor`); nil where nothing scrolls to a sense.
    var rowAnchor: String? = nil
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface

    @State private var isShowingDetail: Bool?

    private var repeatsHeadword: Bool {
        headword.map { $0.caseInsensitiveCompare(result.lemma) == .orderedSame } ?? false
    }

    private var isDetailShown: Bool { isShowingDetail ?? isExpanded }

    /// Built from a button and a conditional body rather than a `DisclosureGroup`.
    /// That control indents its content by a fixed, sizeable amount on macOS, which
    /// is fine for a settings row and wrong for a definition — it left the text as
    /// a narrow column floating in the middle of the pane, with no way to turn the
    /// inset off. The definition starts at the pane's own left edge, under the
    /// chevron: in a column this narrow, the indent past it cost a word a line.

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsSummary {
                Button {
                    isShowingDetail = !isDetailShown
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isDetailShown ? 90 : 0))
                            .frame(width: 10)
                        summaryLabel
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if isDetailShown || !showsSummary {
                detail
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isDetailShown)
    }

    /// The senses as the lexicon prints them: each sense's mark in a gutter
    /// of its own, so its text starts at one edge and the marks can be run
    /// down by eye, and the senses under it indented beneath it.
    private var detail: some View {
        let rows = result.outline
        let marks = DictionaryOutlineMarks.marks(for: result)
        // Where any row is marked every row keeps the gutter, so an unmarked
        // sense's text still starts inside its parent's.
        let keepsGutter = marks.contains { $0 != nil }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    if row.depth == 0 {
                        Divider().padding(.vertical, 20)
                    } else {
                        Spacer().frame(height: 12)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    if let mark = marks[index] {
                        Text(mark.text)
                            .font(row.depth == 0
                                ? .system(size: fontSize + 3, weight: .bold).monospacedDigit()
                                : .system(size: fontSize, weight: .semibold, design: typeface.design))
                            .foregroundStyle(.primary)
                            .frame(minWidth: 16, alignment: .leading)
                            .accessibilityLabel(mark.isNumber ? "Sense \(mark.text)" : mark.text)
                    } else if keepsGutter {
                        Text(verbatim: " ")
                            .font(.system(size: fontSize))
                            .frame(minWidth: 16, alignment: .leading)
                            .accessibilityHidden(true)
                    }
                    senseText(row.sense)
                }
                .padding(.leading, DictionaryOutlineMarks.indent(forDepth: row.depth))
                .id(rowAnchor.map { DictionaryPickLanding.rowAnchor(entry: $0, row: index) } ?? "\(index)")
            }
        }
        .padding(.vertical, 8)
        .lineSpacing(lineSpacing)
    }

    @ViewBuilder
    private func senseText(_ sense: LampDictionarySense) -> some View {
                // Placed once for every field and the list after them: an entry
                // such as BDB's longest carries over 1,500 links.
                let layout = ScriptureLinkPlacement.layout(
                    sense.scriptureLinks, entryLinks: sense.dictionaryLinks, drawing: drawnTexts(of: sense)
                )
                VStack(alignment: .leading, spacing: 7) {
                    // The header gives the first sense's part of speech; a
                    // sense that only repeats it says nothing new.
                    if let partOfSpeech = sense.partOfSpeech,
                       !(repeatsHeadword && partOfSpeech == result.senses.lazy.compactMap(\.partOfSpeech).first) {
                        Text(partOfSpeech)
                            .font(.system(size: max(fontSize - 1, 10)).italic())
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                    if let gloss = layout.drawn(.gloss) {
                        linkedText(gloss, sense: sense)
                            .font(.system(size: fontSize, weight: .semibold, design: typeface.design))
                    }
                    if let shortDefinition = layout.drawn(.shortDefinition) {
                        linkedText(shortDefinition, sense: sense)
                            .font(.system(size: fontSize, design: typeface.design))
                            .foregroundStyle(Color.lampProse)
                    }
                    if let definition = layout.drawn(.definition) {
                        linkedText(definition, sense: sense)
                            .font(.system(size: fontSize, design: typeface.design))
                            .foregroundStyle(Color.lampProse)
                    }
                    if let derivation = layout.drawn(.derivation) {
                        linkedText(derivation, sense: sense)
                            .font(.system(size: max(fontSize - 1, 9), design: typeface.design))
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                    if let usage = layout.drawn(.usage) {
                        linkedText(usage, sense: sense)
                            .font(.system(size: max(fontSize - 1, 9), design: typeface.design))
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                    // The links no field took, printed after the sense so every
                    // passage can be reached: those its `references` list beside
                    // the text, and any whose words weren't found or whose place
                    // was taken.
                    let unmatchedScripture = layout.unplaced
                    let unmatchedDictionary = layout.unplacedEntries
                    if !unmatchedScripture.isEmpty || !unmatchedDictionary.isEmpty {
                        ScriptureLinkedText(
                            text: "",
                            links: [],
                            dictionaryModuleID: result.moduleID,
                            appendedLinks: unmatchedScripture,
                            appendedDictionaryLinks: unmatchedDictionary
                        )
                        .font(.system(size: max(fontSize - 1, 9), design: typeface.design))
                    }
                }
    }

    @ViewBuilder
    private var summaryLabel: some View {
        if repeatsHeadword {
            // The header names the word; the entry names where it is from.
            Text(result.moduleName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.vertical, 4)
        } else {
            searchSummaryLabel
        }
    }

    private var searchSummaryLabel: some View {
    VStack(alignment: .leading, spacing: 4) {
            HStack {
                // Which dictionary this came from leads the row: with several
                // installed, the same key yields several entries, and the source
                // is the only thing that tells them apart.
                Text(result.moduleName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Text(result.key)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(Color.lampOriginalLanguage)
                Text(result.lemma)
                    .font(.system(size: fontSize + 2, weight: .semibold, design: typeface.design))
                Spacer()
            }
            if let transliteration = result.transliteration {
                Text(transliteration)
                    .font(.system(size: max(fontSize - 1, 9), design: typeface.design).italic())
                    .foregroundStyle(.secondary)
            }
            // A preview of the definition, and only useful as one: `summary` is the
            // first sense's short definition, which is the same text the detail
            // opens with. Showing it while the entry is expanded prints it twice.
            if !isDetailShown, let summary = result.summary {
                Text(LampBidiNumbers.holdingLeftToRight(summary))
                    .font(.system(size: max(fontSize - 1, 9), design: typeface.design))
                    .lineLimit(2)
            }
    }
        .padding(.vertical, 4)
        .lineSpacing(lineSpacing)
    }

    /// One field of a sense, after its label if it has one, with the
    /// field's own styles and the links placed in it.
    private func linkedText(
        _ drawn: ScriptureLinkPlacement.DrawnField,
        sense: LampDictionarySense
    ) -> some View {
        ScriptureLinkedText(
            text: drawn.text,
            links: [],
            placedLinks: drawn.placed,
            placedEntryLinks: drawn.placedEntries,
            dictionaryLinks: sense.dictionaryLinks,
            dictionaryModuleID: result.moduleID,
            styles: sense.styles.filter { $0.field == drawn.field },
            stylePrefix: drawn.prefix,
            field: drawn.field,
            holdsLeftToRight: true
        )
    }

    /// Each field `senseText` draws, as it draws it: the text after any
    /// label, and the label's length in scalars.
    private func drawnTexts(
        of sense: LampDictionarySense
    ) -> [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] {
        var texts: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)] = []
        func add(_ field: LampDictionaryStyle.Field, _ text: String?, label: String = "") {
            guard let text else { return }
            texts.append((field, label + text, label.unicodeScalars.count))
        }
        add(.gloss, sense.gloss)
        if let shortDefinition = sense.shortDefinition,
           LampDictionarySenseText.showsShortDefinition(shortDefinition, beside: sense.definition) {
            add(.shortDefinition, shortDefinition)
        }
        add(.definition, sense.definition)
        add(.derivation, sense.derivation, label: "Derivation: ")
        add(.usage, sense.usage, label: "Usage: ")
        return texts
    }

}

/// A chapter's commentary as read: its pages, and their fingerprint, worked
/// out with them away from the main actor and kept with them in the recents.
struct CommentaryRead: Sendable {
    let pages: [LampCommentaryPage]
    /// Each commentary's pictures and recordings for the chapter, which its
    /// blocks draw.
    let media: [String: CommentaryModuleMedia]
    let content: Int

    /// Reads `request` for the commentary `moduleID`: one `commentaryPages`
    /// call per chapter shown, in that chapter's own book, with the passages
    /// earlier chapters start only for chapters another numbering covers
    /// (`CommentaryChapterRequest.includesEarlierPassages`); then the
    /// volume's media for each book the pages are in, which its blocks
    /// name, kept in `Media/Commentaries/<module>`. None read is none drawn:
    /// each block says its file is missing. An English reader's chapter is
    /// one page and one book, read as it always was.
    ///
    /// Fingerprinted away from the main actor, as that reads every unit's
    /// blocks and references, which core 6.2b works out on a first read.
    /// The page a note is filed on, in its commentary, as a chapter's own
    /// page is read: its chapter, or with none the book's page of no
    /// chapter (`commentaryPages` with a nil chapter), and the volume's
    /// media.
    static func read(page: CommentaryUnitPage, library: LampLibrary, commentaryIDs: [String]) async throws -> CommentaryRead {
        let pages = try await library.commentaryPages(
            bookNumber: page.bookNumber, chapterNumber: page.chapterNumber, moduleIDs: [page.moduleID]
        )
        return await read(pages: pages, books: [page.bookNumber], moduleID: page.moduleID, library: library, commentaryIDs: commentaryIDs)
    }

    static func read(
        _ request: CommentaryChapterRequest, moduleID: String, library: LampLibrary, commentaryIDs: [String]
    ) async throws -> CommentaryRead {
        var pages: [LampCommentaryPage] = []
        for page in request.pages {
            pages += try await library.commentaryPages(
                bookNumber: page.book,
                chapterNumber: page.chapter,
                moduleIDs: [moduleID],
                includingEarlierPassages: request.includesEarlierPassages
            )
        }
        return await read(pages: pages, books: request.books, moduleID: moduleID, library: library, commentaryIDs: commentaryIDs)
    }

    /// `pages` with the media of `books`, fingerprinted.
    private static func read(
        pages: [LampCommentaryPage], books: [Int], moduleID: String, library: LampLibrary, commentaryIDs: [String]
    ) async -> CommentaryRead {
        var items: [LampBookMedia] = []
        for book in books {
            items += (try? await library.commentaryMedia(moduleID: moduleID, bookNumber: book)) ?? []
        }
        let root = library.rootURL
        let media = [moduleID: CommentaryModuleMedia(
            items: items,
            folders: LampBookMediaFiles.libraryFolders(
                libraryRootURL: root, moduleID: moduleID, kind: .commentary, otherModulesOfKind: commentaryIDs
            ),
            libraryRootURL: root
        )]
        let read = pages
        return await Task.detached(priority: .userInitiated) {
            CommentaryRead(pages: read, media: media, content: CommentaryDocument.contentFingerprint(of: read, media: media))
        }.value
    }
}

/// Each translation's numbering as the commentary pane reads it
/// (`CommentaryReaderNumbering`), by the translation's id and the revision
/// of its file: a pane made anew has its reader's on its first frame rather
/// than waiting a read, and a translation installed again under the same id
/// is read again, not mapped by the numbering it had.
@MainActor
enum CommentaryNumberings {
    struct Key: Hashable {
        let translation: LampExactID
        let revision: CommentaryModuleRevision?
    }

    private static var known: [Key: CommentaryReaderNumbering] = [:]

    static func known(_ key: Key) -> CommentaryReaderNumbering? {
        known[key]
    }

    /// The numbering of `translationID`, read from the library: its
    /// versification and the psalm titles it keeps as verses. A failed read
    /// of either is, for now, the English scheme or no titles, and isn't
    /// kept, so the next pane reads it again (the phone's rule).
    static func read(_ key: Key, translationID: String, library: LampLibrary) async -> CommentaryReaderNumbering {
        if let numbering = known[key] { return numbering }
        let versification = try? await library.versification(moduleID: translationID)
        let titles = try? await library.titleVerses(moduleID: translationID)
        let numbering = CommentaryReaderNumbering(
            versification: versification ?? .standard(.english), titleVerses: titles ?? []
        )
        if versification != nil, titles != nil { known[key] = numbering }
        return numbering
    }
}

/// A commentary note opened from its marker.
private struct CommentaryShownNote: Identifiable {
    let id = UUID()
    let footnote: BookReaderFootnote
    let document: BookSectionReaderDocument
}

/// A unit's note in a popover: its number and its words, their links and
/// markers live; a marker in it opens that note in its place.
private struct CommentaryNotePopover: View {
    let note: CommentaryShownNote
    let fontSize: Double
    let typeface: ProseTypeface
    let libraryRootURL: URL
    let open: (CommentaryShownNote) -> Void
    let presentImage: (NSImage, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note.document.number(for: note.footnote.id).map { "Note \($0)" } ?? "Note")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                // Its words, then the pictures and recordings it places, by
                // the document's one lookup: a note may hold only a picture.
                BookProseView(
                    content: note.footnote.content.annotatedText,
                    media: BookProseView.media(in: note.footnote.content.annotatedText, document: note.document),
                    document: note.document,
                    moduleID: note.document.moduleID,
                    libraryRootURL: libraryRootURL,
                    selectFootnote: { open(CommentaryShownNote(footnote: $0, document: note.document)) },
                    presentImage: presentImage
                )
                .font(.system(size: max(fontSize - 1, 11), design: typeface.design))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
    }
}

/// A picture in a commentary block, shown large.
private struct CommentaryPresentedImage: Identifiable {
    let id = UUID()
    let image: NSImage
    let caption: String
}

/// A front-matter read (`CommentaryFrontMatterReadKey`) at the pane's type.
private struct CommentaryFrontMatterRequest: Hashable {
    let key: CommentaryFrontMatterReadKey
    let style: CommentaryTextStyle

    var place: CommentaryFrontMatterPlace { key.place }
}

/// A note's page read while away, at the pane's type, under the name the
/// bar gives it.
private struct CommentaryAwayRequest: Hashable {
    let page: CommentaryUnitPage
    /// The commentary's installed revision: installed again, it is read
    /// again.
    let revision: CommentaryModuleRevision?
    let style: CommentaryTextStyle
    let title: String
}

/// A note's page as read and built: its document (nil for a page with no
/// units), or why it could not be read.
private struct CommentaryAwayShown {
    let request: CommentaryAwayRequest
    let document: CommentaryDocument?
    let failure: String?
}

/// A front-matter place as read and built: its load, its document (nil
/// for a section not found), or why it could not be read.
private struct CommentaryFrontMatterShown {
    let request: CommentaryFrontMatterRequest
    let load: CommentaryFrontMatterLoad?
    let document: CommentaryDocument?
    let failure: String?
}

private struct CommentaryInspectorView: View {
    @EnvironmentObject private var model: LibraryModel
    /// The tab's own reader, for its chapter and its verse: kept out of
    /// sight, a pane must go on showing its tab's, not follow the library to
    /// another tab's and drop what was written in it.
    @EnvironmentObject private var reader: ReaderWorkspace
    @Environment(StudyPaneState.self) private var studyPane
    @Environment(\.readerReferenceActions) private var referenceActions
    /// The request answered by the pages on screen or in the recent cache.
    @State private var shownRequest: CommentaryChapterRequest?
    @AppStorage("studyInspector.commentaryModuleID") private var preferredModuleID = ""
    @AppStorage("commentary.fontSize") private var fontSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    /// The chapter's page of each commentary asked for: its units, and the
    /// units above them it lacks, which name the section it opens inside.
    @State private var pages: [LampCommentaryPage] = []
    /// The commentary's media for the chapter, read with `pages`.
    @State private var media: [String: CommentaryModuleMedia] = [:]
    @State private var presentedImage: CommentaryPresentedImage?
    @State private var shownNote: CommentaryShownNote?
    @State private var noteAnchor = CGRect.zero
    /// The chapter `pages` are for, named when they were read: the reader's
    /// own moves on a moment before its units do.
    @State private var unitsTitle = ""
    /// What `pages` say, fingerprinted when they were read, so a commentary
    /// reinstalled with the same units but new words, or under another
    /// section, is not drawn from the cache.
    @State private var unitsContent = 0
    /// The reader's chapter `pages` were read beside, where they are the
    /// chapters another numbering covers (`CommentaryChapterRequest.readerChapter`).
    @State private var unitsReader: LampVersification.Chapter?
    /// The reader's translation's numbering, as last read, and the
    /// translation and revision it was read for.
    @State private var numbering: (key: CommentaryNumberings.Key, value: CommentaryReaderNumbering)?
    /// The verse sync at the reader's chapter, worked out once a chapter.
    @State private var readerSync: CommentaryReaderSync?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @EnvironmentObject private var scrollLink: ReaderScrollLink
    /// The chapter as drawn, built away from the main thread.
    @State private var document: CommentaryDocument?
    /// The passage previewed, and the translation it is in, set together.
    @State private var peek: StudyPeek?
    @State private var peekAnchor = CGRect.zero
    @State private var preview: CommentaryShownPreview?
    @State private var previewAnchor = CGRect.zero
    /// The way into the reader's book's front matter.
    @State private var entry = CommentaryFrontMatterEntry()
    /// The front-matter place last read, kept up while the next is read.
    @State private var frontMatter: CommentaryFrontMatterShown?
    /// The note's page last read while away, kept up while the next is read.
    @State private var away: CommentaryAwayShown?
    /// The request `pages` were read for: the home document is the reader's
    /// chapter's only while it is the request up.
    @State private var pagesRequest: CommentaryChapterRequest?

    /// The commentary the pane shows: a place's while away, else the one
    /// the preference names (`activeModuleID`).
    private var paneModuleID: String? {
        CommentaryPaneContent.paneCommentaryID(
            place: studyPane.commentaryPlace, preferred: preferredModuleID,
            installed: model.commentaries.map(\.id)
        )
    }

    /// One commentary at a time. Interleaving several turns a chapter into a wall of
    /// competing voices, and with the panel grouped by verse there is no running
    /// order that keeps any one commentary readable.
    private var activeModuleID: String? {
        CommentaryPaneContent.activeCommentaryID(preferred: preferredModuleID, installed: model.commentaries.map(\.id))
    }

    /// The whole chapter loads at once, deliberately: a panel that only held the
    /// selected verse would have nothing to scroll through, and reloading on every
    /// verse would make following the reader a stutter of database reads.
    /// The chapters are those the reader's chapter covers in the English
    /// numbering every commentary is keyed to, read once the reader's
    /// numbering is (`CommentaryChapterRequest.beside`).
    private var request: CommentaryChapterRequest {
        .beside(
            book: reader.chapter?.book.id,
            chapter: reader.chapter?.number,
            moduleID: activeModuleID,
            numbering: readerNumbering
        )
    }

    /// The reader's translation and its file's revision: what its numbering
    /// is read for.
    private var numberingKey: CommentaryNumberings.Key? {
        reader.chapter.map {
            CommentaryNumberings.Key(
                translation: LampExactID($0.translationID), revision: model.translationRevision(of: $0.translationID)
            )
        }
    }

    /// The reader's numbering, once read: this pane's own read, or one any
    /// pane made of the same translation and revision.
    private var readerNumbering: CommentaryReaderNumbering? {
        guard let key = numberingKey else { return nil }
        if let numbering, numbering.key == key { return numbering.value }
        return CommentaryNumberings.known(key)
    }

    /// What the verse sync is worked out from: the reader's numbering, once
    /// read, and its chapter.
    private struct ReaderSyncKey: Equatable {
        let numbering: CommentaryNumberings.Key?
        let read: Bool
        let book: Int?
        let chapter: Int?
        let verses: [Int]
    }

    private var readerSyncKey: ReaderSyncKey {
        ReaderSyncKey(
            numbering: numberingKey, read: readerNumbering != nil,
            book: reader.chapter?.book.id, chapter: reader.chapter?.number,
            verses: reader.displayedVerseIDs
        )
    }

    var body: some View {
        let visible = studyPane.isStudyOnScreen
        let chapter = visible ? request : nil
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                let choices = model.commentaries
                if choices.count > 1 {
                    Picker("Commentary", selection: Binding(
                        // The commentary shown: a place's while away.
                        get: { paneModuleID ?? "" },
                        set: { chosen in
                            guard chosen != paneModuleID else { return }
                            model.setDefaultCommentary(chosen)
                            studyPane.returnToReader(because: .commentaryPicked, installedCommentaryIDs: model.commentaries.map(\.id))
                        }
                    )) {
                        ForEach(choices) { commentary in
                            Text(commentaryName(commentary)).tag(commentary.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Spacer(minLength: 0)

                TextSizeMenu(
                    fontSize: $fontSize,
                    lineSpacing: $lineSpacing,
                    typeface: $typeface,
                    defaultTypeface: .commentaryDefault,
                    previewContextAmount: $previewContextAmount,
                    fontScale: .commentaryText,
                    lineSpacingScale: .commentaryLineSpacing,
                    help: "Choose commentary text appearance and scripture preview context"
                )
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                // The commentary picker is greedy enough to squeeze a menu that
                // sizes itself out of the row altogether.
                .frame(width: 24)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider()

            if case .frontMatter(let place) = paneContent {
                frontMatterBar(place)
                Divider()
            } else if case .away(let note) = paneContent {
                awayBar(note)
                Divider()
            } else if paneContent != .noCommentary, let way = entry.way {
                entryRow(way)
                Divider()
            }

            panelContent
        }
        // The way into the reader's book's front matter, read once a
        // commentary and book: a chapter of the same book reads nothing.
        .task(id: visible ? entryKey : nil) {
            guard visible else { return }
            let library = model.library
            await entry.show(entryKey) { moduleID, bookNumber in
                try await library.commentaryFrontMatterSections(moduleID: moduleID, bookNumber: bookNumber)
            }
        }
        .task(id: visible ? frontMatterRequest : nil) { if visible { await loadFrontMatter() } }
        .task(id: visible ? awayRequest : nil) { if visible { await loadAway() } }
        // A note sent from outside the pane (a link Lamp is opened with,
        // Search, a book) is at home where the reader's chapter shows it.
        .onChange(of: studyPane.commentaryPlace) { _, _ in
            guard !request.awaitsNumbering else { return }
            studyPane.readerShows(
                request.pages, homeModuleID: request.moduleID, installedCommentaryIDs: model.commentaries.map(\.id),
                drawn: homeDrawn
            )
        }
        // The reader's chapter's document, built after the reader arrived:
        // a note it draws is at home (Codex, round 2).
        .onChange(of: document?.key) { _, _ in
            guard !request.awaitsNumbering else { return }
            studyPane.readerShows(
                request.pages, homeModuleID: request.moduleID, installedCommentaryIDs: model.commentaries.map(\.id),
                drawn: homeDrawn
            )
        }
        // The reader's numbering, read once a translation and revision.
        .task(id: visible ? numberingKey : nil) {
            guard visible, let key = numberingKey, let translationID = reader.chapter?.translationID else { return }
            let read = await CommentaryNumberings.read(key, translationID: translationID, library: model.library)
            guard !Task.isCancelled, key == numberingKey else { return }
            numbering = (key, read)
        }
        .onChange(of: visible ? readerSyncKey : nil, initial: true) { _, key in
            guard let key else { return }
            guard let numbering = readerNumbering, let book = key.book, let chapter = key.chapter else {
                readerSync = nil
                return
            }
            readerSync = CommentaryReaderSync(
                mapping: numbering.verseMapping(book: book, chapter: chapter), loaded: Set(key.verses),
                // The translation, by its id's bytes and revision, and the chapter.
                source: (key.numbering.map { "\(Array($0.translation.string.utf8))|\(String(describing: $0.revision))" } ?? "")
                    + "|\(book)|\(chapter)"
            )
        }
        // A tab chosen again shows its chapter's commentary in this update,
        // from the recent ones, rather than the last tab's until it is read.
        .onChange(of: chapter, initial: true) { _, request in
            guard let request else { return }
            // The reader arriving at a chapter that shows the note the pane
            // is away at takes it home, landed on the note (the owner's call).
            if !request.awaitsNumbering {
                studyPane.readerShows(
                    request.pages, homeModuleID: request.moduleID, installedCommentaryIDs: model.commentaries.map(\.id),
                    drawn: homeDrawn
                )
            }
            guard shownRequest != request else { return }
            guard let recent = studyPane.recents.value(for: request, as: CommentaryRead.self) else {
                shownRequest = nil
                return
            }
            pages = recent.pages
            media = recent.media
            unitsTitle = contextDescription
            unitsContent = recent.content
            unitsReader = request.readerChapter
            pagesRequest = request
            errorMessage = nil
            isLoading = false
            shownRequest = request
        }
        .task(id: chapter) {
            guard let request = chapter else { return }
            guard request.bookNumber != nil, request.chapterNumber != nil,
                  let moduleID = request.moduleID else {
                pages = []
                return
            }
            // The reader's numbering is still being read: which chapters to
            // show is not known yet, and its raw number may be another psalm.
            guard !request.awaitsNumbering else {
                isLoading = true
                return
            }
            // Already up from the recent ones: a chapter's commentary cannot
            // change without the module, which would be another request.
            guard shownRequest != request else { return }
            isLoading = true
            errorMessage = nil
            let title = contextDescription
            do {
                // Set with the pages it is of, so the document's key never
                // pairs them with another chapter's.
                let read = try await CommentaryRead.read(
                    request, moduleID: moduleID, library: model.library, commentaryIDs: model.commentaries.map(\.id)
                )
                guard !Task.isCancelled else { return }
                self.pages = read.pages
                self.media = read.media
                unitsTitle = title
                unitsContent = read.content
                unitsReader = request.readerChapter
                pagesRequest = request
                shownRequest = request
                studyPane.recents.keep(read, for: request)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                pages = []
            }
            isLoading = false
        }
        .task(id: visible ? documentKey : nil) {
            guard visible else { return }
            let key = documentKey
            guard !units.isEmpty else { return }
            if let kept = CommentaryDocumentCache.document(for: key) {
                document = kept
                return
            }
            let pages = pages
            let media = media
            let built = await Task.detached(priority: .userInitiated) {
                CommentaryDocument.build(title: key.title, pages: pages, style: key.style, media: media, reader: key.reader)
            }.value
            // Kept even when the chapter moved on meanwhile, so coming back
            // to it finds it built; shown only if it is still the one up.
            CommentaryDocumentCache.keep(built)
            if !Task.isCancelled, built.key == documentKey { document = built }
        }
    }

    /// The units of `pages`, in their order.
    private var units: [LampCommentaryUnit] { pages.flatMap(\.units) }

    /// What the drawn chapter is made from: its pages, as shown, and the type.
    private var documentKey: CommentaryDocument.Key {
        CommentaryDocument.Key(
            title: unitsTitle,
            unitIDs: units.map(\.id),
            content: unitsContent,
            style: CommentaryTextStyle(fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface),
            reader: unitsReader
        )
    }

    private func commentaryName(_ commentary: LampInstalledModule) -> String {
        commentary.abbreviation.map { "\($0) — \(commentary.name)" } ?? commentary.name
    }

    /// What the pane shows: a front-matter place it was sent to, or the
    /// reader's chapter (`CommentaryPaneContent.resolve`).
    private var paneContent: CommentaryPaneContent {
        .resolve(
            place: studyPane.commentaryPlace, homeModuleID: activeModuleID,
            installedModuleIDs: model.commentaries.map(\.id), hasChapter: reader.chapter != nil,
            shown: request.pages,
            // The one home check, as the state's transitions take it.
            drawn: { if case .note(let note)? = studyPane.commentaryPlace { homeDrawn(note) } else { nil } }()
        )
    }

    /// The book the reader is in, for the entry: its chapter's, or the one
    /// chosen while its chapter loads.
    private var readerBookNumber: Int? { reader.chapter?.book.id ?? reader.selectedBookNumber }

    private var style: CommentaryTextStyle {
        CommentaryTextStyle(fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface)
    }

    /// The one identity of a read: a place and its commentary's installed
    /// revision.
    private func readKey(_ place: CommentaryFrontMatterPlace) -> CommentaryFrontMatterReadKey {
        CommentaryFrontMatterReadKey(place: place, revision: model.commentaryRevision(of: place.moduleID))
    }

    /// The entry's read: the reader's book in the pane's commentary.
    private var entryKey: CommentaryFrontMatterReadKey? {
        guard let activeModuleID, let book = request.entryBook ?? readerBookNumber else { return nil }
        return readKey(CommentaryFrontMatterPlace(moduleID: activeModuleID, bookNumber: book))
    }

    private var frontMatterRequest: CommentaryFrontMatterRequest? {
        guard case .frontMatter(let place) = paneContent else { return nil }
        return CommentaryFrontMatterRequest(key: readKey(place), style: style)
    }

    private func open(_ place: CommentaryFrontMatterPlace) {
        studyPane.showCommentary(place)
    }

    /// Reads the place asked for off the main actor, builds its document
    /// away from it, or takes it from the built ones, and puts it up if it
    /// is still the one asked for.
    private func loadFrontMatter() async {
        guard let request = frontMatterRequest, frontMatter?.request != request else { return }
        let library = model.library
        let commentaryIDs = model.commentaries.map(\.id)
        do {
            let load = try await CommentaryFrontMatterReader.load(request.place, library: library, commentaryIDs: commentaryIDs)
            try Task.checkCancellation()
            let key = await Task.detached(priority: .userInitiated) {
                CommentaryDocument.frontMatterKey(of: load, style: request.style)
            }.value
            var document = key.flatMap(CommentaryDocumentCache.document(for:))
            if document == nil, key != nil {
                document = await Task.detached(priority: .userInitiated) {
                    CommentaryDocument.build(frontMatter: load, style: request.style)
                }.value
                if let document { CommentaryDocumentCache.keep(document) }
            }
            guard !Task.isCancelled, request == frontMatterRequest else { return }
            frontMatter = CommentaryFrontMatterShown(request: request, load: load, document: document, failure: nil)
        } catch {
            guard !Task.isCancelled, request == frontMatterRequest else { return }
            frontMatter = CommentaryFrontMatterShown(request: request, load: nil, document: nil, failure: error.localizedDescription)
        }
    }

    /// The document in the pane: the front matter last built while the
    /// pane is sent there, kept up while the next is read; else the
    /// chapter's, as long as it has commentary.
    private var displayedDocument: CommentaryDocument? {
        switch paneContent {
        case .frontMatter(let place):
            // The last one read stays up while the next is, only in the same
            // commentary and book: another's links would open places there.
            guard let shown = frontMatter, shown.load?.standsIn(for: place) == true else { return nil }
            return shown.document
        case .chapter:
            guard !(isLoading && units.isEmpty), errorMessage == nil, !units.isEmpty else { return nil }
            // Until a new chapter is built, which is a moment, the last one
            // stays up rather than the pane going blank and its place lost.
            return CommentaryDocumentCache.document(for: documentKey) ?? document
        case .away:
            // Only the page asked for: another page's would land elsewhere.
            guard let shown = away, shown.request == awayRequest else { return nil }
            return shown.document
        case .noChapter, .noCommentary:
            return nil
        }
    }

    // MARK: Away at a note

    /// The page of the note the pane is away at, at the pane's type.
    private var awayRequest: CommentaryAwayRequest? {
        guard case .away(let note) = paneContent else { return nil }
        return CommentaryAwayRequest(
            page: note.page, revision: model.commentaryRevision(of: note.moduleID), style: style,
            title: placeName(note.page)
        )
    }

    /// Where the pane is while away: "Malachi 4", or "Malachi" for the
    /// page of no chapter, in the commentary's numbering.
    private func placeName(_ page: CommentaryUnitPage) -> String {
        let book = model.bookName(page.bookNumber, in: reader.chapter?.translationID)
        return page.chapterNumber.map { "\(book) \($0)" } ?? book
    }

    /// Reads the note's page off the main actor, builds it away from it, or
    /// takes it from the built ones, and puts it up if it is still the one
    /// asked for.
    private func loadAway() async {
        guard let request = awayRequest, away?.request != request else { return }
        do {
            let read = try await CommentaryRead.read(
                page: request.page, library: model.library, commentaryIDs: model.commentaries.map(\.id)
            )
            try Task.checkCancellation()
            let key = CommentaryDocument.Key(
                title: request.title, unitIDs: read.pages.flatMap(\.units).map(\.id), content: read.content,
                style: request.style, away: request.page
            )
            var document = CommentaryDocumentCache.document(for: key)
            if document == nil, !read.pages.flatMap(\.units).isEmpty {
                let built = await Task.detached(priority: .userInitiated) {
                    CommentaryDocument.build(title: key.title, pages: read.pages, style: key.style, media: read.media, away: key.away)
                }.value
                CommentaryDocumentCache.keep(built)
                document = built
            }
            guard !Task.isCancelled, request == awayRequest else { return }
            away = CommentaryAwayShown(request: request, document: document, failure: nil)
        } catch {
            guard !Task.isCancelled, request == awayRequest else { return }
            away = CommentaryAwayShown(request: request, document: nil, failure: error.localizedDescription)
        }
    }

    /// While away at a note: the way back to the reader's chapter, where
    /// the pane is, and Open in Reader, where the reader's translation has
    /// the note's passage (`readerOpens`).
    private func awayBar(_ note: CommentaryNotePlace) -> some View {
        // Offered by the one rule a link moves the reader by: where the
        // reader's translation holds the passage (Codex, round 2).
        let chapterCounts = Dictionary(reader.books.map { ($0.id, $0.chapterCount) }, uniquingKeysWith: { first, _ in first })
        let offered = note.startReference.map { start in
            readerNumbering?.readerMove(start, through: note.endReference, chapterCounts: chapterCounts) ?? .stay
        } ?? .stay
        return HStack(spacing: 6) {
            Button {
                studyPane.returnToReader(because: .back, installedCommentaryIDs: model.commentaries.map(\.id))
            } label: {
                Label(reader.chapter.map { "Back to \($0.book.name) \($0.number)" } ?? "Back", systemImage: "chevron.backward")
                    .lineLimit(1)
            }
            .help("Return to the commentary on the reader's chapter")

            Spacer(minLength: 0)

            Text(placeName(note.page))
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 0)

            if offered != .stay {
                Button("Open in Reader") {
                    // One request, as any commentary link from outside the
                    // pane: the reader moves there (leaving a plan reading
                    // that cannot show it), and arriving at a chapter that
                    // draws the note takes the pane home, landed on it.
                    referenceActions.followCommentary(.destination(.place(.note(note))), nil, { true })
                }
                .help("Open this note's passage in the reader")
            }
        }
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: Links

    /// A place a link in the pane names, read by core's resolver, opened
    /// where it is: a note or front matter in the pane (at home, or away),
    /// a passage's preview where the resolver found no note, a book's
    /// section in Books (the owner's call), and else `otherwise`, the link's
    /// web address. The last link followed wins: one still being read when
    /// another is followed opens nothing.
    ///
    /// `cited`: a see-note citation, whose `otherwise` previews its own
    /// passage; where the resolver finds no note it is that passage, not
    /// the target's, that is previewed (Codex, round 3).
    private func openPlace(
        _ link: LampApplicationLink, at rect: CGRect, cited: ScriptureAnnotationLink? = nil,
        otherwise: @escaping @MainActor () -> Void
    ) {
        if let place = DictionaryArticlePlace(link: link) {
            studyPane.openStudyEntry(place, model: model, command: BookLinkActions.commandClick, show: {
                peekAnchor = rect
                peek = $0
            }, otherwise: otherwise)
            return
        }
        // Bound to this tab's pane, whose link it is: Back, another
        // commentary, a verse chosen or a newer link overtakes it, and its
        // tab no longer on screen drops it (Codex, round 3).
        let pane = studyPane
        let lookup = pane.beginLink()
        func stillWanted() -> Bool { pane.isLinkWanted(lookup) }
        let library = model.library
        if case .book = link {
            // Books only where the book still has the section; else the
            // link's web address (Codex, round 2).
            let bookIDs = model.modules.filter { $0.kind == .book }.map(\.id)
            Task {
                let opens = await CommentaryBookLink.opens(link, bookIDs: bookIDs) { try await library.bookSections(moduleID: $0) }
                guard stillWanted() else { return }
                opens ? referenceActions.openPlace(link) : otherwise()
            }
            return
        }
        let installed = model.commentaries.map(\.id)
        Task {
            let destination = try? await CommentaryLinkReader.read(link, installed: installed) {
                try await library.resolveCommentaryLink($0)
            }
            guard stillWanted() else { return }
            /// A passage previewed where no note opens: a see-note
            /// citation's own, else the one the resolver gives, in the
            /// reader's numbering and translation (Codex, rounds 2 to 4).
            @MainActor func previewFallback(_ resolved: (start: Int, end: Int?)?) {
                switch CommentaryPreview.fallbackAction(
                    cited: cited.map { ($0.startReference, $0.endReference) }, resolved: resolved,
                    in: readerNumbering, translationID: reader.chapter?.translationID
                ) {
                case .preview(let shown):
                    previewAnchor = rect
                    preview = CommentaryShownPreview(target: shown)
                case .linkOwnWay:
                    otherwise()
                case .nothing:
                    // A citation the reader's translation has no verse for:
                    // no preview, never the raw English reference in another
                    // numbering (Codex, round 5).
                    break
                }
            }
            switch destination {
            case .place(let place)?:
                pane.showCommentary(place, homeModuleID: activeModuleID, shown: request.pages, drawn: homeDrawn)
            case .passage(let start, let end)?:
                previewFallback((start, end))
            case .missingSection(let section)?:
                // M3's "Section Not Found", under the bar.
                pane.showCommentary(.frontMatter(section, block: nil), homeModuleID: activeModuleID, shown: request.pages)
            case nil:
                if cited != nil { previewFallback(nil) } else { otherwise() }
            }
        }
    }

    /// Whether the home document up for the reader's chapter draws `note`;
    /// nil where none for that chapter is up yet (`CommentaryPaneContent.isHome`).
    private func homeDrawn(_ note: CommentaryNotePlace) -> Bool? {
        guard !request.awaitsNumbering, pagesRequest == request else { return nil }
        if units.isEmpty { return false }
        guard let home = CommentaryDocumentCache.document(for: documentKey) ?? (document?.key == documentKey ? document : nil)
        else { return nil }
        return home.location(of: .note(note)) != nil
    }

    /// The way into the reader's book's front matter, above its chapter's
    /// commentary or the word that it has none.
    private func entryRow(_ way: (title: String, place: CommentaryFrontMatterPlace)) -> some View {
        Button {
            open(way.place)
        } label: {
            Label(way.title, systemImage: "text.book.closed")
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.lampLink)
        .font(.callout)
        .help("Open \(way.title)")
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    /// While the pane shows front matter: the way back to the reader's
    /// chapter, the book's contents, and the sections before and after.
    private func frontMatterBar(_ place: CommentaryFrontMatterPlace) -> some View {
        // Only an outline of the book asked for: while another book's place
        // is read, the menu and arrows wait for its own.
        let navigation = frontMatter?.load?.navigation(toward: place)
        let contents = navigation?.contents
        let shownID = navigation?.shownSectionID
        return HStack(spacing: 6) {
            Button {
                studyPane.returnToReader(because: .back, installedCommentaryIDs: model.commentaries.map(\.id))
            } label: {
                Label(reader.chapter.map { "Back to \($0.book.name) \($0.number)" } ?? "Back", systemImage: "chevron.backward")
                    .lineLimit(1)
            }
            .help("Return to the commentary on the reader's chapter")

            Spacer(minLength: 0)

            if let contents, !contents.sections.isEmpty {
                Menu {
                    ForEach(Array(contents.sections.enumerated()), id: \.offset) { _, section in
                        let isShown = shownID.map { LampExactID($0) == LampExactID(section.sectionID) } ?? false
                        Button {
                            open(place.at(section.sectionID))
                        } label: {
                            if isShown {
                                Label(menuTitle(section, in: contents), systemImage: "checkmark")
                            } else {
                                Text(menuTitle(section, in: contents))
                            }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .lampMenu()
                .help("Front matter contents")
            }

            if let navigation, navigation.shownSectionID != nil {
                Button {
                    navigation.previous.map { open(place.at($0.sectionID)) }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(navigation.previous == nil)
                .help(navigation.previous.map { "Previous: \($0.title)" } ?? "Previous section")
                Button {
                    navigation.next.map { open(place.at($0.sectionID)) }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(navigation.next == nil)
                .help(navigation.next.map { "Next: \($0.title)" } ?? "Next section")
            }
        }
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    /// A section's title in the contents menu, set in by its place in the
    /// outline.
    private func menuTitle(_ section: LampCommentaryFrontMatterSection, in contents: LampCommentaryFrontMatterContents) -> String {
        String(repeating: "\u{2003}", count: contents.ancestors(of: section.sectionID).count) + section.title
    }

    @ViewBuilder
    private var panelContent: some View {
        Group {
            // One pane for the chapter and for front matter, so going
            // between them is the pane's own change of document.
            if let shown = displayedDocument {
                textPane(shown)
            } else {
                paneState
            }
        }
    }

    /// What stands in for the text when there is none to show.
    @ViewBuilder
    private var paneState: some View {
        switch paneContent {
        case .noCommentary:
            let hidden = model.modules.contains { $0.kind == .commentary }
            ContentUnavailableView(
                hidden ? "All Commentaries Hidden" : "No Commentary Installed",
                systemImage: "text.book.closed",
                description: Text(hidden ? "Show a commentary in Modules." : "Install a commentary .lamp module from the Modules section.")
            )
            .studyPaneState()
        case .noChapter:
            ContentUnavailableView(
                "No Chapter Selected",
                systemImage: "book",
                description: Text("Open a Bible chapter to view its commentary.")
            )
            .studyPaneState()
        case .away:
            if let shown = away, shown.request == awayRequest {
                if let failure = shown.failure {
                    ContentUnavailableView(
                        "Commentary Failed",
                        systemImage: "exclamationmark.triangle",
                        description: Text(failure)
                    )
                    .studyPaneState()
                } else {
                    ContentUnavailableView(
                        "No Commentary Here",
                        systemImage: "text.book.closed",
                        description: Text(shown.request.title)
                    )
                    .studyPaneState()
                }
            } else {
                ProgressView("Loading Commentary…")
                    .studyPaneState()
            }
        case .frontMatter:
            if let shown = frontMatter, shown.request == frontMatterRequest {
                if let failure = shown.failure {
                    ContentUnavailableView(
                        "Front Matter Failed",
                        systemImage: "exclamationmark.triangle",
                        description: Text(failure)
                    )
                    .studyPaneState()
                } else {
                    // A section the book does not hold, a list of none, or
                    // a book with no front matter: never a blank pane.
                    ContentUnavailableView(
                        "Section Not Found",
                        systemImage: "book.closed",
                        description: Text("This section isn't in the front matter of \(activeCommentaryName).")
                    )
                    .studyPaneState()
                }
            } else {
                ProgressView("Loading Front Matter…")
                    .studyPaneState()
            }
        case .chapter:
            if isLoading && units.isEmpty {
                ProgressView("Loading Commentary…")
                    .studyPaneState()
            } else if let errorMessage {
                ContentUnavailableView(
                    "Commentary Failed",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .studyPaneState()
            } else if units.isEmpty {
                ContentUnavailableView(
                    "No Commentary Here",
                    systemImage: "text.book.closed",
                    description: Text(contextDescription)
                )
                .studyPaneState()
            }
        }
    }

    private var activeCommentaryName: String {
        model.commentaries.first { $0.id == paneModuleID }.map(commentaryName) ?? "this commentary"
    }

    /// The text pane, with the popovers and sheet its links open.
    private func textPane(_ shown: CommentaryDocument) -> some View {
        CommentaryTextPane(
            document: shown,
            focusedReference: reader.selectedVerseReference,
            scrollLink: scrollLink,
            pane: studyPane,
            openLink: { url, rect in
                studyPane.supersedeLinks()
                guard let link = LampScriptureLink(previewURL: url) else { return }
                previewAnchor = rect
                preview = CommentaryShownPreview(link: link)
            },
            presentImage: { image, caption in
                presentedImage = CommentaryPresentedImage(image: image, caption: caption)
            },
            showNote: { footnote, document, rect in
                noteAnchor = rect
                shownNote = CommentaryShownNote(footnote: footnote, document: document)
            },
            openSection: { open($0) },
            readerSync: readerSync,
            openPlace: { link, rect, cited, otherwise in openPlace(link, at: rect, cited: cited, otherwise: otherwise) },
            followed: { studyPane.supersedeLinks() },
            landing: studyPane.placeLanding
        )
        .background {
            Color.clear.popover(
                item: $peek,
                attachmentAnchor: peekAnchor == .zero ? .rect(.bounds) : .rect(.rect(peekAnchor))
            ) { StudyPeekPopover(entry: $0) }
        }
        // On a view of its own, so it and the reference preview
        // each have a popover.
        .background {
            Color.clear.popover(
                item: $shownNote,
                attachmentAnchor: noteAnchor == .zero ? .rect(.bounds) : .rect(.rect(noteAnchor))
            ) { note in
                CommentaryNotePopover(
                    note: note, fontSize: fontSize, typeface: typeface,
                    libraryRootURL: model.library.rootURL,
                    open: { shownNote = $0 },
                    presentImage: { image, caption in
                        shownNote = nil
                        presentedImage = CommentaryPresentedImage(image: image, caption: caption)
                    }
                )
                // A note's places open as the pane's text's do, the note
                // put away.
                .environment(\.bookLinkActions, BookLinkActions(
                    opensDictionaryURLs: true,
                    open: { link, otherwise in
                        shownNote = nil
                        openPlace(link, at: noteAnchor, otherwise: otherwise)
                    },
                    followed: { studyPane.supersedeLinks() },
                    // Its own passage, previewed in the pane, the note put
                    // away.
                    openCitation: { link, cited, _ in
                        shownNote = nil
                        openPlace(link, at: noteAnchor, cited: cited) {}
                    }
                ))
            }
        }
        .sheet(item: $presentedImage) { item in
            VStack(spacing: 14) {
                HStack {
                    Spacer()
                    Button("Done") { presentedImage = nil }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.lampProminent)
                }
                Image(nsImage: item.image)
                    .resizable()
                    .scaledToFit()
                if !item.caption.isEmpty {
                    Text(item.caption).font(.headline)
                }
            }
            .padding(24)
            .frame(minWidth: 780, minHeight: 600)
        }
        .popover(
            item: $preview,
            attachmentAnchor: previewAnchor == .zero ? .rect(.bounds) : .rect(.rect(previewAnchor))
        ) { shown in
            ScriptureReferencePopover(
                link: shown.link,
                contextAmount: previewContextAmount,
                translationID: shown.translationID
            )
        }
    }

    private var contextDescription: String {
        guard let chapter = reader.chapter else { return "Current passage" }
        return "\(chapter.book.name) \(chapter.number)"
    }
}

/// Annotated prose in commentary and dictionary senses. A pinned entry follows
/// a link in place and sends a scripture reference to the reader.
private struct ScriptureLinkedText: View {
    @Environment(\.dictionaryLinkKind) private var dictionaryLinkKind
    @Environment(\.insidePinnedArticle) private var insidePin
    @Environment(\.bookLinkActions) private var articleActions
    @Environment(\.lampSearchHighlight) private var searchHighlight
    let text: String
    let links: [LampScriptureLink]
    /// Where `links` go, where the caller has placed them already: a
    /// lexicon's sense places every field's at once. Ranges into `text`.
    var placedLinks: [ScriptureLinkPlacement.Placed]?
    /// The same for `dictionaryLinks`, which then serve only to name a
    /// tapped key's entry.
    var placedEntryLinks: [ScriptureLinkPlacement.EntryPlaced]?
    var dictionaryLinks: [LampDictionaryLink] = []
    var dictionaryModuleID: String?
    var appendedLinks: [LampScriptureLink] = []
    var appendedDictionaryLinks: [LampDictionaryLink] = []
    /// A dictionary field's bold, italic and Greek or Hebrew stretches,
    /// counted from `stylePrefix` scalars into `text`.
    var styles: [LampDictionaryStyle] = []
    var stylePrefix = 0
    /// The lexicon field `text` draws, whose links core places by their
    /// words in it; nil for a commentary's text.
    var field: LampDictionaryStyle.Field?
    /// For an English lexicon, whose senses can open on a Hebrew word.
    var holdsLeftToRight = false
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.previewContextAmount") private var previewContextAmount = ScripturePreviewContextAmount.oneVerse
    @State private var preview: LinkedTextPreview?
    @State private var hoverLocation: CGPoint?
    @State private var previewAnchor = CGRect.zero

    var body: some View {
        Text(attributedText)
            .textSelection(.enabled)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                case .ended:
                    hoverLocation = nil
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "lampbible",
                      let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                    return .systemAction
                }
                previewAnchor = hoverLocation.map {
                    CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2)
                } ?? .zero
                switch url.host {
                case "read":
                    guard let link = LampScriptureLink(previewURL: url) else { return .systemAction }
                    if insidePin, let passage = ScriptureAnnotationLink(
                        startReference: link.startReference, endReference: link.endReference
                    ) {
                        articleActions.followed()
                        articleActions.previewPassage?(passage)
                    } else {
                        preview = .scripture(link)
                    }
                    return .handled
                case LampScriptureLink.passageListHost:
                    let passages = LampScriptureLink.passages(fromListURL: url)
                    guard !passages.isEmpty else { return .systemAction }
                    preview = passages.count == 1 ? .scripture(passages[0]) : .passages(passages)
                    return .handled
                case "dictionary":
                    guard let key = components.queryItems?
                        .first(where: { $0.name == "key" })?.value else {
                        return .systemAction
                    }
                    let availableLinks = dictionaryLinks + appendedDictionaryLinks
                    let link = availableLinks.first {
                        $0.key.caseInsensitiveCompare(key) == .orderedSame
                    } ?? LampDictionaryLink(key: key)
                    if insidePin, let dictionaryModuleID {
                        let place = DictionaryArticlePlace(moduleID: dictionaryModuleID, key: key)
                        articleActions.open(place.link) { preview = .dictionary(link, moduleID: dictionaryModuleID) }
                    } else {
                        preview = .dictionary(link, moduleID: dictionaryModuleID)
                    }
                    return .handled
                default:
                    return .systemAction
                }
            })
            .popover(
                item: $preview,
                attachmentAnchor: previewAnchor == .zero
                    ? .rect(.bounds)
                    : .rect(.rect(previewAnchor))
            ) { preview in
                switch preview {
                case .scripture(let link):
                    ScriptureReferencePopover(
                        link: link,
                        contextAmount: previewContextAmount
                    )
                case .passages(let links):
                    ScripturePassageListPopover(
                        links: links,
                        contextAmount: previewContextAmount
                    )
                case .dictionary(let link, let moduleID):
                    DictionaryReferencePopover(
                        link: link,
                        preferredModuleID: moduleID
                    )
                }
            }
    }

    private var attributedText: AttributedString {
        var result = AttributedString(text)
        // Before the links, which colour their own words over a style's.
        for range in LampDictionaryStyling.apply(styles, after: stylePrefix, to: &result) {
            result[range].foregroundColor = .lampOriginalLanguage
        }
        var occupiedRanges: [Range<String.Index>] = []

        for placed in placedLinks ?? ScriptureLinkPlacement.place(links, in: text, field: field, offset: stylePrefix) {
            guard let attributedRange = attributedRange(for: placed.range, in: result),
                  let url = LampScriptureLink.inlineURL(listing: placed.links) else { continue }
            result[attributedRange].link = url
            markLink(&result[attributedRange])
            occupiedRanges.append(placed.range)
        }

        for placed in placedEntryLinks ?? [] {
            guard let attributedRange = attributedRange(for: placed.range, in: result),
                  let url = placed.link.inlineURL else { continue }
            result[attributedRange].link = url
            markLink(&result[attributedRange], entry: placed.link)
            occupiedRanges.append(placed.range)
        }

        for link in placedEntryLinks == nil ? dictionaryLinks : [] {
            guard let stringRange = ScriptureLinkPlacement.firstAvailableRange(
                of: link.inlineLabel,
                in: text,
                occupiedRanges: occupiedRanges
            ),
                  let attributedRange = attributedRange(for: stringRange, in: result),
                  let url = link.inlineURL else { continue }
            result[attributedRange].link = url
            markLink(&result[attributedRange], entry: link)
            occupiedRanges.append(stringRange)
        }

        if !appendedLinks.isEmpty {
            if !text.isEmpty { result.append(AttributedString(" ")) }
            result.append(AttributedString("("))
            for (index, group) in ScriptureLinkPlacement.groupedByLabel(appendedLinks).enumerated() {
                if index > 0 { result.append(AttributedString("; ")) }
                var label = AttributedString(group[0].inlineLabel)
                if let url = LampScriptureLink.inlineURL(listing: group) {
                    label.link = url
                    label.foregroundColor = .lampLink
                }
                result.append(label)
            }
            result.append(AttributedString(")"))
        }

        if !appendedDictionaryLinks.isEmpty {
            if !text.isEmpty || !appendedLinks.isEmpty { result.append(AttributedString(" ")) }
            result.append(AttributedString("("))
            for (index, link) in appendedDictionaryLinks.enumerated() {
                if index > 0 { result.append(AttributedString("; ")) }
                var label = AttributedString(link.inlineLabel)
                if let url = link.inlineURL {
                    label.link = url
                    label.foregroundColor = link.entryColor(in: dictionaryLinkKind)
                }
                result.append(label)
            }
            result.append(AttributedString(")"))
        }

        // A search's words, where the entry was opened from a search hit.
        if let searchHighlight { result.lampMarkMatches(of: searchHighlight) }
        // Last, since a mark moves the offsets everything above used.
        LampBidiNumbers.holdLeftToRight(in: &result)
        if holdsLeftToRight { LampDictionaryStyling.holdLeftToRight(&result) }
        return result
    }

    /// Passages and Bible-dictionary entries use link blue. Lexicon
    /// references and Strong’s numbers use original-language purple.
    private func markLink(_ run: inout AttributedSubstring, entry: LampDictionaryLink? = nil) {
        run.foregroundColor = entry?.entryColor(in: dictionaryLinkKind) ?? .lampLink
    }

    private func attributedRange(
        for stringRange: Range<String.Index>,
        in attributed: AttributedString
    ) -> Range<AttributedString.Index>? {
        guard let lowerBound = AttributedString.Index(stringRange.lowerBound, within: attributed),
              let upperBound = AttributedString.Index(stringRange.upperBound, within: attributed) else {
            return nil
        }
        return lowerBound..<upperBound
    }
}

private enum LinkedTextPreview: Identifiable {
    case scripture(LampScriptureLink)
    case passages([LampScriptureLink])
    case dictionary(LampDictionaryLink, moduleID: String?)

    var id: String {
        switch self {
        case .scripture(let link): "scripture:\(link.id)"
        case .passages(let links): "passages:" + links.map(\.id).joined(separator: ",")
        case .dictionary(let link, let moduleID):
            "dictionary:\(moduleID ?? "any"):\(link.id)"
        }
    }
}

extension LampScriptureLink {
    var inlineLabel: String {
        if let label = text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty {
            return label
        }
        return displayDescription
    }

    var inlineURL: URL? {
        var components = URLComponents()
        components.scheme = "lampbible"
        components.host = "read"
        components.queryItems = [
            URLQueryItem(name: "reference", value: String(startReference)),
        ]
        if let endReference {
            components.queryItems?.append(
                URLQueryItem(name: "end", value: String(endReference))
            )
        }
        return components.url
    }

    /// The host of a passage list's URL: one label the source prints for
    /// several passages, as a lexicon writes "7:21, 28".
    static let passageListHost = "passages"

    /// One link's `inlineURL`, or for several sharing one label a URL that
    /// carries every passage, so each can be reached from it.
    static func inlineURL(listing links: [LampScriptureLink]) -> URL? {
        guard links.count > 1 else { return links.first?.inlineURL }
        var components = URLComponents()
        components.scheme = "lampbible"
        components.host = passageListHost
        components.queryItems = links.map { link in
            URLQueryItem(
                name: "passage",
                value: link.endReference.map { "\(link.startReference)-\($0)" } ?? String(link.startReference)
            )
        }
        return components.url
    }

    /// The passages a list's URL carries, in its order; empty for any
    /// other URL.
    static func passages(fromListURL url: URL) -> [LampScriptureLink] {
        guard url.scheme == "lampbible", url.host == passageListHost,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return [] }
        return items.compactMap { item in
            guard item.name == "passage", let value = item.value else { return nil }
            let bounds = value.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(bounds.count), let start = Int(bounds[0]) else { return nil }
            guard bounds.count == 2 else { return LampScriptureLink(startReference: start) }
            guard let end = Int(bounds[1]) else { return nil }
            return LampScriptureLink(startReference: start, endReference: end)
        }
    }

    /// The reference an `inlineURL` stands for.
    init?(previewURL url: URL) {
        guard url.scheme == "lampbible", url.host == "read",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let reference = items.first(where: { $0.name == "reference" })?.value.flatMap(Int.init)
        else { return nil }
        self.init(
            startReference: reference,
            endReference: items.first(where: { $0.name == "end" })?.value.flatMap(Int.init)
        )
    }
}

/// Where a text's passage links go. A lexicon's annotation is one tap
/// target, however many passages its list gives ("7:21, 28"), and goes on
/// the very words core says it marks in the field drawn; one placed in
/// another field is left to that field. Any other link goes, as always, at
/// the first place its label stands that no earlier link has taken; a
/// commentary's link whose label has no place left joins the earlier one
/// with that label rather than being dropped.
enum ScriptureLinkPlacement {
    struct Placed: Equatable {
        let range: Range<String.Index>
        let links: [LampScriptureLink]
    }

    /// `field`: the lexicon field `text` draws, nil for a commentary's
    /// text. `offset`: how many scalars of `text` come before the field's
    /// own, such as a "Usage: " label, which a link's range does not count.
    static func place(
        _ links: [LampScriptureLink],
        in text: String,
        field: LampDictionaryStyle.Field? = nil,
        offset: Int = 0
    ) -> [Placed] {
        placeAll(links, entryLinks: [], in: text, field: field, offset: offset).passages
    }

    /// An entry link placed in a text, such as a Strong's number a
    /// derivation names.
    struct EntryPlaced: Equatable {
        let range: Range<String.Index>
        let link: LampDictionaryLink
    }

    /// A field's passage and entry links placed together: first every link
    /// core gave a place, which doesn't move, so where one kind lands never
    /// depends on where the other did; then the rest by their words, the
    /// passages first, in the places left.
    static func placeAll(
        _ links: [LampScriptureLink],
        entryLinks: [LampDictionaryLink],
        in text: String,
        field: LampDictionaryStyle.Field?,
        offset: Int
    ) -> (passages: [Placed], entries: [EntryPlaced]) {
        func belongs(_ linkField: LampDictionaryStyle.Field?) -> Bool {
            guard let field, let linkField else { return true }
            return linkField == field
        }
        let units = annotations(links).filter { belongs($0[0].field) }
        let entries = entryLinks.filter { belongs($0.field) }
        let resolved = stringRanges(
            of: units.map { field != nil && $0[0].field == field ? $0[0].range : nil }
                + entries.map { field != nil && $0.field == field ? $0.range : nil },
            after: offset, in: text
        )
        var occupied: [Range<String.Index>] = []
        var placed: [(range: Range<String.Index>, label: String, links: [LampScriptureLink])] = []
        var placedEntries: [EntryPlaced] = []
        var unplaced: [[LampScriptureLink]] = []
        var unplacedEntries: [LampDictionaryLink] = []
        // Where core placed one is where it is: one colliding with another
        // is printed after the text, not moved to the same words somewhere
        // the source didn't mark.
        for (index, unit) in units.enumerated() {
            if let range = resolved[index] {
                if !occupied.contains(where: { $0.overlaps(range) }) {
                    placed.append((range, unit[0].inlineLabel, unit))
                    occupied.append(range)
                }
            } else {
                unplaced.append(unit)
            }
        }
        for (index, entry) in entries.enumerated() {
            if let range = resolved[units.count + index] {
                if !occupied.contains(where: { $0.overlaps(range) }) {
                    placedEntries.append(EntryPlaced(range: range, link: entry))
                    occupied.append(range)
                }
            } else {
                unplacedEntries.append(entry)
            }
        }
        // Words are looked for in the field's own text, never in a heading
        // the app prints before it ("Usage: ").
        let scalars = text.unicodeScalars
        let fieldStart = scalars.index(scalars.startIndex, offsetBy: min(max(offset, 0), scalars.count))
        // A list with no words of its own goes passage by passage, each by
        // its own name: the first's name isn't the list's.
        let byWords = unplaced.flatMap { unit in
            unit.count > 1 && !hasOwnWords(unit[0]) ? unit.map { [$0] } : [unit]
        }
        for unit in byWords {
            let label = unit[0].inlineLabel
            if let range = firstAvailableRange(of: label, in: text, from: fieldStart, occupiedRanges: occupied) {
                placed.append((range, label, unit))
                occupied.append(range)
            } else if unit[0].annotation == nil,
                      let index = placed.lastIndex(where: { $0.label == label && $0.links[0].annotation == nil }) {
                placed[index].links += unit
            }
        }
        for entry in unplacedEntries {
            if let range = firstAvailableRange(of: entry.inlineLabel, in: text, from: fieldStart, occupiedRanges: occupied) {
                placedEntries.append(EntryPlaced(range: range, link: entry))
                occupied.append(range)
            }
        }
        return (
            placed.sorted { $0.range.lowerBound < $1.range.lowerBound }
                .map { Placed(range: $0.range, links: $0.links) },
            placedEntries.sorted { $0.range.lowerBound < $1.range.lowerBound }
        )
    }

    /// The links the drawn fields and the list after them should see. A
    /// short definition isn't drawn where the definition opens with it, and
    /// its links aren't moved onto the definition's words: moved, one could
    /// take words the definition marks for another passage or entry. One
    /// that only repeats a link of the definition is dropped; any other has
    /// no field to go in and is printed after the sense.
    static func placeable(
        _ links: [LampScriptureLink], drawing fields: Set<LampDictionaryStyle.Field>
    ) -> [LampScriptureLink] {
        guard !fields.contains(.shortDefinition) else { return links }
        let defined = Set(links.filter { $0.field == .definition }.map(\.passageID))
        // A whole annotation goes or stays, so a list ("7:21, 28") the
        // definition gives only part of is listed whole, not cut down to a
        // label that names passages it doesn't open.
        let repeated = Set(annotations(links.filter { $0.field == .shortDefinition })
            .filter { unit in unit.allSatisfy { defined.contains($0.passageID) } }
            .flatMap { $0.map(\.id) })
        return links.filter { $0.field != .shortDefinition || !repeated.contains($0.id) }
    }

    static func placeable(
        _ links: [LampDictionaryLink], drawing fields: Set<LampDictionaryStyle.Field>
    ) -> [LampDictionaryLink] {
        guard !fields.contains(.shortDefinition) else { return links }
        func entry(_ link: LampDictionaryLink) -> [String?] { [link.key, link.text] }
        let defined = Set(links.filter { $0.field == .definition }.map(entry))
        return links.filter { $0.field != .shortDefinition || !defined.contains(entry($0)) }
    }

    /// A field of a sense as drawn: its text after any label, the label's
    /// length in scalars, and the links placed in it.
    struct DrawnField {
        let field: LampDictionaryStyle.Field
        let text: String
        let prefix: Int
        let placed: [Placed]
        var placedEntries: [EntryPlaced] = []
    }

    /// A sense's links placed in every field it draws, and those none took.
    struct Layout {
        let fields: [DrawnField]
        let unplaced: [LampScriptureLink]
        var unplacedEntries: [LampDictionaryLink] = []

        func drawn(_ field: LampDictionaryStyle.Field) -> DrawnField? {
            fields.first { $0.field == field }
        }
    }

    static func layout(
        _ links: [LampScriptureLink],
        entryLinks: [LampDictionaryLink] = [],
        drawing drawn: [(field: LampDictionaryStyle.Field, text: String, prefix: Int)]
    ) -> Layout {
        let drawnFields = Set(drawn.map(\.field))
        let links = placeable(links, drawing: drawnFields)
        let entryLinks = placeable(entryLinks, drawing: drawnFields)
        var taken: Set<String> = []
        var takenEntries: Set<String> = []
        let fields = drawn.map { field, text, prefix in
            let placed = placeAll(links, entryLinks: entryLinks, in: text, field: field, offset: prefix)
            for spot in placed.passages { taken.formUnion(spot.links.map(\.id)) }
            takenEntries.formUnion(placed.entries.map(\.link.id))
            return DrawnField(
                field: field, text: text, prefix: prefix,
                placed: placed.passages, placedEntries: placed.entries
            )
        }
        return Layout(
            fields: fields,
            unplaced: links.filter { !taken.contains($0.id) },
            unplacedEntries: entryLinks.filter { !takenEntries.contains($0.id) }
        )
    }

    /// Whether the source printed words for the link, which a list's
    /// passages share; without them its label is its own passage's name.
    static func hasOwnWords(_ link: LampScriptureLink) -> Bool {
        !(link.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// The links as tap targets, in the order each first comes: all of one
    /// annotation's passages together, and each link no annotation gave on
    /// its own.
    static func annotations(_ links: [LampScriptureLink]) -> [[LampScriptureLink]] {
        var units: [[LampScriptureLink]] = []
        var unitOfAnnotation: [Int: Int] = [:]
        for link in links {
            if let annotation = link.annotation, let index = unitOfAnnotation[annotation] {
                units[index].append(link)
            } else {
                if let annotation = link.annotation { unitOfAnnotation[annotation] = units.count }
                units.append([link])
            }
        }
        return units
    }

    /// Ranges counted in scalars from `offset` into `text`, as String
    /// ranges, in one walk through the text however many there are; nil
    /// for one that is empty, runs past the text, or starts or ends inside
    /// a character (between a CR and its LF), which can't be drawn.
    static func stringRanges(
        of ranges: [Range<Int>?], after offset: Int, in text: String
    ) -> [Range<String.Index>?] {
        let scalars = text.unicodeScalars
        var resolved = [Range<String.Index>?](repeating: nil, count: ranges.count)
        guard offset >= 0 else { return resolved }
        let order = ranges.indices
            .filter { ranges[$0].map { $0.lowerBound >= 0 && !$0.isEmpty } ?? false }
            .sorted { ranges[$0]!.lowerBound < ranges[$1]!.lowerBound }
        var cursor = scalars.startIndex
        var cursorOffset = 0
        for index in order {
            let range = ranges[index]!
            let start = offset + range.lowerBound
            while cursorOffset < start, cursor < scalars.endIndex {
                scalars.formIndex(after: &cursor)
                cursorOffset += 1
            }
            guard cursorOffset == start, cursor < scalars.endIndex else { break }
            var upper = cursor
            var length = 0
            while length < range.count, upper < scalars.endIndex {
                scalars.formIndex(after: &upper)
                length += 1
            }
            guard length == range.count else { continue }
            // Without edge spaces, a separator two annotations side by side
            // share or the CR of a line break, the same set a label is
            // trimmed of, trimmed scalar by scalar
            // before the ends are checked against the characters.
            var first = cursor
            var end = upper
            let space = CharacterSet.whitespacesAndNewlines
            while first < end, space.contains(scalars[first]) { scalars.formIndex(after: &first) }
            while end > first, space.contains(scalars[scalars.index(before: end)]) { scalars.formIndex(before: &end) }
            guard first < end,
                  let lower = String.Index(first, within: text),
                  let upperBound = String.Index(end, within: text) else { continue }
            resolved[index] = lower..<upperBound
        }
        return resolved
    }

    /// Links printed apart from the text: one entry for each annotation,
    /// and one for each label among the links no annotation gave, in the
    /// order each first comes.
    static func groupedByLabel(_ links: [LampScriptureLink]) -> [[LampScriptureLink]] {
        var groups: [[LampScriptureLink]] = []
        var groupOfKey: [String: Int] = [:]
        for link in links {
            let key = hasOwnWords(link)
                ? link.annotation.map { "annotation:\($0)" } ?? "label:" + link.inlineLabel
                : "label:" + link.inlineLabel
            if let index = groupOfKey[key] {
                groups[index].append(link)
            } else {
                groupOfKey[key] = groups.count
                groups.append([link])
            }
        }
        return groups
    }

    static func firstAvailableRange(
        of label: String,
        in text: String,
        from start: String.Index? = nil,
        occupiedRanges: [Range<String.Index>]
    ) -> Range<String.Index>? {
        guard !label.isEmpty else { return nil }
        for options: String.CompareOptions in [[], [.caseInsensitive]] {
            var searchRange = (start ?? text.startIndex)..<text.endIndex
            while let range = text.range(of: label, options: options, range: searchRange) {
                // A match whose ends aren't character boundaries can't be
                // drawn as a link: passed over rather than counted placed.
                if !occupiedRanges.contains(where: { $0.overlaps(range) }),
                   String.Index(range.lowerBound, within: text) != nil,
                   String.Index(range.upperBound, within: text) != nil {
                    return range
                }
                guard range.upperBound < text.endIndex else { break }
                searchRange = range.upperBound..<text.endIndex
            }
        }
        return nil
    }
}

/// A passage list's previews: the passages its one label stands for, each
/// chosen by name above the passage shown.
private struct ScripturePassageListPopover: View {
    let links: [LampScriptureLink]
    let contextAmount: ScripturePreviewContextAmount
    @State private var chosen = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UnderlinedTabs(
                label: "Passage",
                items: links.indices.map { index in
                    (id: index, title: LampBibleReferenceFormatter.describeRange(
                        from: links[index].startReference,
                        to: links[index].endReference ?? links[index].startReference
                    ))
                },
                selection: $chosen
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)
            // A preview of its own for each passage, so a load still running
            // for the one left cannot show its error over the one chosen.
            ScriptureReferencePopover(
                link: links[min(chosen, links.count - 1)],
                contextAmount: contextAmount
            )
            .id(chosen)
        }
        .frame(width: 420)
    }
}

private extension LampDictionaryLink {
    var inlineLabel: String {
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        return key
    }

    var inlineURL: URL? {
        var components = URLComponents()
        components.scheme = "lampbible"
        components.host = "dictionary"
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        return components.url
    }
}

struct ScriptureReferenceButton: View {
    let link: LampScriptureLink
    let contextAmount: ScripturePreviewContextAmount
    @State private var isShowingPreview = false

    var body: some View {
        Button(link.displayDescription) {
            isShowingPreview = true
        }
        // A reference sits in the text and opens the passage, so it is a link
        // rather than one of the app's own controls.
        .buttonStyle(.lampText(.lampLink))
        .popover(isPresented: $isShowingPreview) {
            ScriptureReferencePopover(
                link: link,
                contextAmount: contextAmount
            )
        }
    }
}

/// A passage previewed in the commentary pane, with the translation it is
/// in where the pane mapped it into one (nil: the translation selected).
private struct CommentaryShownPreview: Identifiable {
    let id = UUID()
    let link: LampScriptureLink
    let translationID: String?

    init(link: LampScriptureLink, translationID: String? = nil) {
        self.link = link
        self.translationID = translationID
    }

    init(target: CommentaryPreviewTarget) {
        self.init(
            link: LampScriptureLink(startReference: target.start, endReference: target.end), translationID: target.translationID
        )
    }
}

struct ScriptureReferencePopover: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerReferenceActions) private var referenceActions
    @EnvironmentObject private var model: LibraryModel
    let link: LampScriptureLink
    let contextAmount: ScripturePreviewContextAmount
    /// The translation `link`'s verses are numbered in, where its host
    /// mapped them into one; nil reads the one selected.
    var translationID: String? = nil
    /// The panel's text, whatever opened this: see `StudyPanelText`.
    private var panel = StudyPanelText()
    private var typeface: ProseTypeface { panel.typeface }
    private var lineSpacing: Double { panel.lineSpacing }
    @AppStorage("reader.layoutMode") private var readerLayoutMode = ReaderLayoutMode.continuousParagraphs
    @State private var chapters: [LampChapter] = []
    @State private var errorMessage: String?
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(referenceDescription)
                    .font(.headline)
                if let translation {
                    Text(translation.abbreviation ?? translation.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)

            Divider()

            Group {
                if isLoading {
                    ProgressView("Loading passage…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Passage Unavailable",
                        systemImage: "book.closed",
                        description: Text(errorMessage)
                    )
                    .frame(minHeight: 150)
                } else if previewSections.isEmpty {
                    ContentUnavailableView(
                        "Passage Unavailable",
                        systemImage: "book.closed",
                        description: Text("No verses were found for this reference.")
                    )
                    .frame(minHeight: 150)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(previewSections) { section in
                                    VStack(alignment: .leading, spacing: 10) {
                                        if previewSections.count > 1 {
                                            Text(section.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .padding(.leading, 28)
                                        }

                                        previewSection(section)
                                    }
                                }

                            }
                            .padding(16)
                        }
                        .frame(maxHeight: 340)
                        .task(id: previewScrollID) {
                            // The macOS scroll view ignores a target installed in
                            // the same update unless layout gets one turn first.
                            await Task.yield()
                            proxy.scrollTo(link.startReference, anchor: .center)
                        }
                    }
                }
            }

            Divider()

            // Offered only where something is listening. The default actions
            // do nothing, so in a view that never supplied its own these were
            // two buttons that looked like the way to the passage and were not.
            if referenceActions.owner != nil {
                HStack {
                    Button("Open in Current View") {
                        referenceActions.openInCurrent(link.startReference)
                        dismiss()
                    }
                    if referenceActions.opensTabs {
                        Spacer()
                        Button("Open in New Tab", systemImage: "plus.square.on.square") {
                            referenceActions.openInNewTab(link.startReference)
                            dismiss()
                        }
                        .buttonStyle(.lampProminent)
                        .controlSize(.small)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 420)
        .task(id: loadID) {
            await loadPassage()
        }
    }

    private var translation: LampInstalledModule? {
        Self.translation(translationID, installed: model.translations, selected: model.selectedTranslation)
    }

    /// The translation a preview reads: the one its host named with the
    /// passage, by its id's bytes, never the selected one apart from it
    /// (Codex, round 3); with none named, the one selected, else the first.
    static func translation(
        _ id: String?, installed: [LampInstalledModule], selected: LampInstalledModule?
    ) -> LampInstalledModule? {
        if let id { return installed.first { LampExactID($0.id) == LampExactID(id) } }
        return selected ?? installed.first
    }

    private var referenceDescription: String {
        LampBibleReferenceFormatter.describeRange(
            from: link.startReference,
            to: link.endReference ?? link.startReference
        )
    }

    private var loadID: String {
        "\(translation?.id ?? "none"):\(link.startReference):\(link.endReference ?? link.startReference)"
    }

    private var previewScrollID: String {
        let chapterIdentity = chapters.map {
            "\($0.book.id).\($0.number).\($0.verses.count)"
        }.joined(separator: ",")
        return "\(loadID):\(readerLayoutMode.rawValue):\(chapterIdentity)"
    }

    @ViewBuilder
    private func previewSection(_ section: ScripturePreviewSection) -> some View {
        if readerLayoutMode.drawsVerseRows {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(section.verses) { item in
                    verseRow(item)
                        .id(item.verse.id)
                }
            }
        } else {
            continuousPreview(section)
        }
    }

    private func verseRow(_ item: ScripturePreviewVerse) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.verse.number.formatted())
                .font(panel.font(size: max(9, panel.fontSize - 4), weight: .semibold))
                .foregroundStyle(
                    item.isContext
                        ? Color.secondary.opacity(0.55)
                        : Color.secondary
                )
                .frame(minWidth: 20, alignment: .trailing)
            Text(item.verse.text)
                .font(panel.font())
                .lineSpacing(lineSpacing)
                .foregroundStyle(
                    item.isContext
                        ? Color.secondary.opacity(0.8)
                        : Color.primary
                )
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func continuousPreview(_ section: ScripturePreviewSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(section.paragraphs) { paragraph in
                continuousText(paragraph.verses)
                    .padding(.vertical, 3)
                    .overlay {
                        referenceAnchor(in: paragraph)
                    }
            }
        }
    }

    @ViewBuilder
    private func referenceAnchor(in paragraph: ScripturePreviewParagraph) -> some View {
        if let progress = referenceProgress(in: paragraph) {
            GeometryReader { geometry in
                Color.clear
                    .frame(width: 1, height: 1)
                    .position(
                        x: 0,
                        y: min(max(geometry.size.height * progress, 0), geometry.size.height)
                    )
                    .id(link.startReference)
            }
            .allowsHitTesting(false)
        }
    }

    private func referenceProgress(in paragraph: ScripturePreviewParagraph) -> CGFloat? {
        guard let startIndex = paragraph.verses.firstIndex(where: {
            $0.verse.id == link.startReference
        }) else { return nil }
        let characterCounts = paragraph.verses.map {
            $0.verse.text.count + String($0.verse.number).count + 1
        }
        let precedingCount = characterCounts[..<startIndex].reduce(0, +)
        let totalCount = max(characterCounts.reduce(0, +), 1)
        return CGFloat(precedingCount) / CGFloat(totalCount)
    }

    private func continuousText(_ verses: [ScripturePreviewVerse]) -> some View {
        Text(scriptureParagraphText(verses, typeface: typeface, numberSize: max(9, panel.fontSize - 4)))
            .font(panel.font())
            .lineSpacing(lineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isSingleChapterReference: Bool {
        let start = LampBibleReferenceFormatter.components(of: link.startReference)
        let end = LampBibleReferenceFormatter.components(
            of: max(link.endReference ?? link.startReference, link.startReference)
        )
        return start.book == end.book && start.chapter == end.chapter
    }

    private var previewSections: [ScripturePreviewSection] {
        let endReference = max(link.endReference ?? link.startReference, link.startReference)
        if isSingleChapterReference, let chapter = chapters.first {
            let references = ScripturePreviewContextResolver.references(
                in: chapter.verses.map(\.id),
                from: link.startReference,
                to: endReference,
                contextAmount: contextAmount
            )
            let versesByReference = Dictionary(uniqueKeysWithValues: chapter.verses.map {
                ($0.id, $0)
            })
            let previewVerses = references.compactMap { reference -> ScripturePreviewVerse? in
                guard let verse = versesByReference[reference.reference] else { return nil }
                return ScripturePreviewVerse(verse: verse, isContext: reference.isContext)
            }
            guard !previewVerses.isEmpty else { return [] }
            return [makePreviewSection(chapter: chapter, verses: previewVerses)]
        }

        return chapters.compactMap { chapter in
            let verses = chapter.verses
                .filter { $0.id >= link.startReference && $0.id <= endReference }
                .map { ScripturePreviewVerse(verse: $0, isContext: false) }
            guard !verses.isEmpty else { return nil }
            return makePreviewSection(chapter: chapter, verses: verses)
        }
    }

    private func makePreviewSection(
        chapter: LampChapter,
        verses: [ScripturePreviewVerse]
    ) -> ScripturePreviewSection {
        let versesByReference = Dictionary(uniqueKeysWithValues: verses.map {
            ($0.verse.id, $0)
        })
        let paragraphs = ReaderParagraphPlanner.paragraphs(in: chapter).compactMap {
            paragraph -> ScripturePreviewParagraph? in
            let includedVerses = paragraph.verses.compactMap {
                versesByReference[$0.id]
            }
            guard !includedVerses.isEmpty else { return nil }
            return ScripturePreviewParagraph(
                id: paragraph.id,
                verses: includedVerses
            )
        }
        return ScripturePreviewSection(
            id: chapter.book.id * 1_000 + chapter.number,
            title: "\(chapter.book.name) \(chapter.number)",
            verses: verses,
            paragraphs: paragraphs
        )
    }

    @MainActor
    private func loadPassage() async {
        guard let translation else {
            chapters = []
            errorMessage = "Install a translation to preview scripture references."
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        chapters = []
        do {
            let books = try await model.library.translationBooks(moduleID: translation.id)
            try Task.checkCancellation()
            let locations = ReaderPassageChapterPlanner.locations(
                from: link.startReference,
                to: max(link.endReference ?? link.startReference, link.startReference),
                books: books.map {
                    ReaderBookStructure(bookNumber: $0.id, chapterCount: $0.chapterCount)
                }
            )
            guard !locations.isEmpty else {
                errorMessage = "This scripture reference is invalid."
                isLoading = false
                return
            }

            var loadedChapters: [LampChapter] = []
            for location in locations {
                try Task.checkCancellation()
                loadedChapters.append(try await model.library.chapter(
                    moduleID: translation.id,
                    bookNumber: location.bookNumber,
                    chapterNumber: location.chapterNumber
                ))
            }
            try Task.checkCancellation()
            chapters = loadedChapters
        } catch is CancellationError {
            return
        } catch {
            chapters = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

/// Verses run together as a paragraph, each after its number: the study
/// column's scripture, in a preview or in a linked translation. Verses there
/// only for context are quieter.
private func scriptureParagraphText(
    _ verses: [ScripturePreviewVerse],
    typeface: ProseTypeface,
    numberSize: CGFloat
) -> AttributedString {
    var result = AttributedString()
    for (index, item) in verses.enumerated() {
        if index > 0 { result.append(AttributedString(" ")) }

        var number = AttributedString("\(item.verse.number) ")
        number.font = .system(size: numberSize, weight: .semibold, design: typeface.design)
        number.foregroundColor = item.isContext
            ? Color.secondary.opacity(0.55)
            : Color.secondary
        result.append(number)

        var text = AttributedString(item.verse.text)
        text.foregroundColor = item.isContext
            ? Color.secondary.opacity(0.8)
            : Color.primary
        result.append(text)
    }
    return result
}

private struct ScripturePreviewSection: Identifiable {
    let id: Int
    let title: String
    let verses: [ScripturePreviewVerse]
    let paragraphs: [ScripturePreviewParagraph]
}

private struct ScripturePreviewParagraph: Identifiable {
    let id: Int
    let verses: [ScripturePreviewVerse]
}

private struct ScripturePreviewVerse: Identifiable {
    let verse: LampVerse
    let isContext: Bool

    var id: Int { verse.id }
}

/// A Strong's number in the Verse pane: the entry in a popover, beside the
/// word, with the dictionary pane a button away rather than the only place
/// the number could go.
///
/// Its own view, holding whether its popover shows, so each row's number
/// opens its own; the popover is handed everything it draws.
private struct StrongsTagButton: View {
    let key: String
    let lemma: String?
    let open: () -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(StudyPaneState.self) private var pane
    @State private var isShowingEntry = false

    var body: some View {
        Button(key) {
            let route = StudyEntryRoute.decide(insidePin: false, command: BookLinkActions.commandClick, kind: .lexicon)
            if route == .pin {
                pane.pinStrongs(key, model: model)
            } else {
                pane.supersedeLinks()
                isShowingEntry.toggle()
            }
        }
            .font(.body.monospacedDigit())
            // A Strong's number is a link, but of one kind, kept apart
            // from the verse references it sits among.
            .buttonStyle(.lampText(.lampOriginalLanguage))
            .help("Show \(key)")
            .popover(isPresented: $isShowingEntry, arrowEdge: .leading) {
                DictionaryReferencePopover(
                    link: LampDictionaryLink(text: lemma, key: key),
                    preferredModuleID: nil,
                    openInDictionary: open
                )
            }
    }
}

private struct DictionaryReferencePopover: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: LibraryModel
    let link: LampDictionaryLink
    let preferredModuleID: String?
    /// What Open in Lexicon does: the library's lookup, unless the one
    /// opening this has a pane of its own to send it to.
    var openInDictionary: (() -> Void)?
    /// The panel's text, whatever opened this: see `StudyPanelText`.
    private var panel = StudyPanelText()
    @State private var results: [LampDictionaryResult] = []
    @State private var errorMessage: String?
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(link.inlineLabel)
                    .font(.headline)
                if link.inlineLabel.caseInsensitiveCompare(link.key) != .orderedSame {
                    Text(link.key)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)

            Divider()

            Group {
                if isLoading {
                    ProgressView("Loading entry…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Entry Unavailable",
                        systemImage: "character.book.closed",
                        description: Text(errorMessage)
                    )
                    .frame(minHeight: 150)
                } else if results.isEmpty {
                    ContentUnavailableView(
                        "Entry Unavailable",
                        systemImage: "character.book.closed",
                        description: Text("No installed lexicon contains \(link.key).")
                    )
                    .frame(minHeight: 150)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(results) { result in
                                DictionaryPopoverEntryView(
                                    result: result,
                                    fontSize: panel.fontSize,
                                    typeface: panel.typeface,
                                    lineSpacing: panel.lineSpacing
                                )
                                if openInDictionary != nil {
                                    StudyPeekActions(item: result.lexiconPin)
                                }
                                if result.id != results.last?.id { Divider() }
                            }
                        }
                        .padding(16)
                    }
                    .frame(maxHeight: 320)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Open in Lexicon", systemImage: "character.book.closed") {
                    if let openInDictionary {
                        openInDictionary()
                    } else {
                        model.requestDictionaryLookup(keys: [link.key])
                    }
                    dismiss()
                }
                .buttonStyle(.lampProminent)
                .controlSize(.small)
            }
            .padding(12)
        }
        .frame(width: 420)
        .task(id: loadID) {
            await loadEntry()
        }
    }

    private var loadID: String {
        "\(preferredModuleID ?? "any"):\(link.key.uppercased())"
    }

    @MainActor
    private func loadEntry() async {
        isLoading = true
        errorMessage = nil
        do {
            if let preferredModuleID {
                results = try await model.library.dictionaryEntries(
                    keys: [link.key],
                    moduleIDs: [preferredModuleID]
                )
            }
            if results.isEmpty {
                results = try await model.library.dictionaryEntries(keys: [link.key])
            }
        } catch {
            results = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

/// The mark beside each sense of an entry: the lexicon's own label ("1.",
/// "a.", "Qal") wherever it prints any, else a number for each top-level
/// sense where there are several, as a lexicon without labels has always
/// been drawn. A lexicon that labels its senses is never numbered over.
enum DictionaryOutlineMarks {
    struct Mark: Equatable {
        let text: String
        let isNumber: Bool
    }

    /// One for each row of `result.outline`, nil where the row has none.
    static func marks(for result: LampDictionaryResult) -> [Mark?] {
        let rows = result.outline
        if rows.contains(where: { label(of: $0.sense) != nil }) {
            return rows.map { row in label(of: row.sense).map { Mark(text: $0, isNumber: false) } }
        }
        guard result.senses.count > 1 else { return rows.map { _ in nil } }
        var number = 0
        return rows.map { row in
            guard row.depth == 0 else { return nil }
            number += 1
            return Mark(text: "\(number)", isNumber: true)
        }
    }

    /// A popover's heading over its top-level sense at `index`, by the
    /// same rule among the top-level senses it shows.
    static func popoverHeading(for result: LampDictionaryResult, at index: Int) -> String? {
        guard result.senses.indices.contains(index) else { return nil }
        if result.senses.contains(where: { label(of: $0) != nil }) {
            return label(of: result.senses[index])
        }
        return result.senses.count > 1 ? "Sense \(index + 1)" : nil
    }

    /// How far a row sits in from the column's edge: for each of the first
    /// four levels the gutter and its spacing, so a sense's mark stands
    /// under its parent's text, and a narrower step for each level past
    /// them, so a sense still sits in from its parent there without eight
    /// full steps leaving a narrow column a sliver of text.
    static func indent(forDepth depth: Int) -> CGFloat {
        let depth = max(depth, 0)
        return CGFloat(min(depth, 4)) * 25 + CGFloat(max(depth - 4, 0)) * 10
    }

    private static func label(of sense: LampDictionarySense) -> String? {
        let label = sense.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return label.isEmpty ? nil : label
    }
}

private struct DictionaryPopoverEntryView: View {
    let result: LampDictionaryResult
    let fontSize: Double
    let typeface: ProseTypeface
    let lineSpacing: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(result.moduleName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Text(result.lemma)
                    .font(.title3.weight(.semibold))
            }
            if let transliteration = result.transliteration {
                Text(transliteration)
                    .font(.callout.italic())
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(result.senses.enumerated()), id: \.offset) { index, sense in
                VStack(alignment: .leading, spacing: 5) {
                    if let heading = DictionaryOutlineMarks.popoverHeading(for: result, at: index) {
                        Text(heading)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let shortDefinition = sense.shortDefinition {
                        Text(styled(shortDefinition, sense, .shortDefinition))
                    }
                    if let definition = sense.definition,
                       definition != sense.shortDefinition {
                        Text(styled(definition, sense, .definition))
                            .textSelection(.enabled)
                    }
                    if let derivation = sense.derivation {
                        Text(styled(derivation, sense, .derivation, label: "Derivation: "))
                            .font(.system(size: max(9, fontSize - 2)))
                            .foregroundStyle(.secondary)
                    }
                }
                if index < result.senses.count - 1 { Divider() }
            }
        }
        // The definitions at the panel's size; the labels above them keep
        // their own.
        .font(.system(size: fontSize))
        .fontDesign(typeface.design)
        .lineSpacing(lineSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A field with its styles, after its label if it has one.
    private func styled(
        _ text: String,
        _ sense: LampDictionarySense,
        _ field: LampDictionaryStyle.Field,
        label: String = ""
    ) -> AttributedString {
        var value = AttributedString(label + text)
        let styles = sense.styles.filter { $0.field == field }
        for range in LampDictionaryStyling.apply(styles, after: label.unicodeScalars.count, to: &value) {
            value[range].foregroundColor = .lampOriginalLanguage
        }
        LampBidiNumbers.holdLeftToRight(in: &value)
        LampDictionaryStyling.holdLeftToRight(&value)
        return value
    }
}

extension LampStudyPane.Tool {
    var followIcon: String { self == .lexicon ? "hand.tap" : "book" }

    var followLine: String {
        switch self {
        case .commentary, .verse, .notes: "Follows the verse"
        case .lexicon: "Follows a tapped word"
        }
    }
}

struct StudyToolPicker: View {
    let pane: StudyPaneState

    static let tools = LampStudyPane.Tool.allCases.map { (id: $0, title: $0.title) }

    var body: some View {
        UnderlinedTabs(
            label: "Study Tool", items: Self.tools,
            selection: Binding(get: { pane.study.tool }, set: { pane.apply(.showTool($0)) }),
            spacing: pane.study.pinned == nil ? 18 : 12,
            showsSelection: pane.study.showing == .tool(pane.study.tool)
        )
        .font(.system(size: 13))
    }
}

/// The study column's tabs: words with a bar under the chosen one, which sit
/// lighter in a narrow column than a row of segmented buttons. While the
/// column has room for them all; else the same choice as a pop-up menu.
struct UnderlinedTabs<ID: Hashable>: View {
    let label: String
    let items: [(id: ID, title: String)]
    @Binding var selection: ID
    var spacing: CGFloat = 18
    var showsSelection = true
    @State private var hovered: ID?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs.opacity(showsSelection ? 1 : 0.65)

            if showsSelection {
                Picker(label, selection: $selection) {
                    ForEach(items, id: \.id) { item in
                        Text(item.title).tag(item.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            } else {
                Menu("Reader Tools") {
                    ForEach(items, id: \.id) { item in
                        Button(item.title) { selection = item.id }
                    }
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var tabs: some View {
        HStack(spacing: spacing) {
            ForEach(items, id: \.id) { item in
                let isSelected = showsSelection && selection == item.id
                Button {
                    selection = item.id
                } label: {
                    Text(item.title)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.bottom, 6)
                        .overlay(alignment: .bottom) {
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(height: 3)
                                .opacity(isSelected ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(
                    isSelected || hovered == item.id
                        ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText)
                )
                .fontWeight(isSelected ? .semibold : .regular)
                .onHover { isHovering in
                    hovered = isHovering
                        ? item.id : (hovered == item.id ? nil : hovered)
                }
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

private extension Color {
    /// The edge of a note's fields, strong enough to find them on the card
    /// in both appearances.
    static let noteFieldStroke = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.lampIsDark ? NSColor(white: 1, alpha: 0.26) : NSColor(white: 0, alpha: 0.16)
    })
}
