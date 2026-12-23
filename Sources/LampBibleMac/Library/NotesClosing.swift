import Foundation
import LampCore
import LampModuleKit

/// Saves the unsaved notes of the panes that go together, and says which
/// notes would still be lost: a tab's pane, every tab's in a window, or
/// every window's as Lamp quits.
///
/// Every page hands over its words first, and each save or picture on its way
/// is waited for. A page that doesn't answer is given up on after
/// `PageReleaseReads.patience`, and what its draft already has is saved. A
/// save or a picture is given up on after `LampPendingWrites.patience`, as
/// quitting gives up on any write. Nothing holds up another verse's note.
///
/// Two panes' drafts of one note that say different things are saved by
/// neither, since nobody has said which to keep.
@MainActor
final class NotesClosing {
    /// What is going: a tab or a window, or Lamp itself.
    enum Exit { case closing, quitting }

    @MainActor struct Note {
        let pane: StudyPaneState
        let draft: PersonalNoteDraft
        fileprivate var place: Place { Place(pane: ObjectIdentifier(pane), note: draft.key) }
    }
    fileprivate struct Place: Hashable {
        let pane: ObjectIdentifier
        let note: NoteDraftKey
    }
    private struct Work: Hashable {
        let place: Place
        let isPicture: Bool
    }
    private struct Wait {
        let id = UUID()
        var isOver = false
    }

    typealias Panes = [(pane: StudyPaneState, verse: Int?)]
    private var panes: Panes
    /// The panes there are now, where those opened meanwhile go too.
    private let panesNow: (() -> Panes)?
    private let exit: Exit
    private let model: LibraryModel
    private var answer: (([Note]) -> Void)?
    /// What each draft held when it was last saved here. The same words aren't tried twice.
    private var tried: [Place: PersonalNoteDraft.Fields] = [:]
    /// The drafts where something failed meanwhile.
    private var failed: Set<Place> = []
    private var waits: [Work: Wait] = [:]
    /// The drafts at work since their pages were last read. What was typed or linked meanwhile may be only on the page.
    private var stale: Set<Place> = []
    /// The drafts whose page didn't answer. It isn't asked again.
    private var silent: Set<Place> = []
    /// Having waited for more than the first reads, it reads every page again: any may have been typed in since.
    private var hasWaited = false
    /// The pages last asked for their words, all at once.
    private var lastRead: Set<Place> = []

    /// Answers with the notes that would still be lost, in the order of
    /// `panes` and each pane's `verse` first: at once where there is nothing to
    /// wait for. A tab or window asked to close again before it has answered
    /// does nothing more. Quitting always has its answer. A pane that `panesNow`
    /// has and `panes` hadn't is taken in once, so only the reader can go on adding to them.
    static func save(
        _ panes: Panes, for exit: Exit, model: LibraryModel, panesNow: (() -> Panes)? = nil,
        then answer: @escaping ([Note]) -> Void
    ) {
        guard exit == .quitting || !panes.contains(where: \.pane.isClosing) else { return }
        let closing = NotesClosing(panes, for: exit, model: model, panesNow: panesNow, then: answer)
        for (pane, _) in panes { pane.closings.append(closing) }
        closing.read(closing.notes)
        closing.step()
    }

    private init(
        _ panes: Panes, for exit: Exit, model: LibraryModel, panesNow: (() -> Panes)?, then answer: @escaping ([Note]) -> Void
    ) {
        (self.panes, self.exit, self.model, self.panesNow, self.answer) = (panes, exit, model, panesNow, answer)
    }

    /// Takes in the panes opened since the last step, whose pages were never read.
    private func takeNewPanes() {
        for new in panesNow?() ?? [] where !panes.contains(where: { $0.pane === new.pane }) {
            panes.append(new)
            new.pane.closings.append(self)
            guard new.pane.hasNotesToSettle else { continue }
            stale.formUnion(new.pane.keptNoteDrafts.map { Note(pane: new.pane, draft: $0).place })
            hasWaited = true
        }
    }

    private var notes: [Note] {
        panes.flatMap { pane, _ in pane.keptNoteDrafts.map { Note(pane: pane, draft: $0) } }
    }

    func failed(_ draft: PersonalNoteDraft, in pane: StudyPaneState) {
        failed.insert(Note(pane: pane, draft: draft).place)
    }

    func hasFailed(_ draft: PersonalNoteDraft) -> Bool {
        notes.contains { $0.draft === draft && failed.contains($0.place) }
    }

    /// Goes on as far as it can. Each change to a draft brings it back here (`StudyPaneState.noteDraftChanged`).
    func step() {
        guard answer != nil else { return }
        takeNewPanes()
        let notes = notes
        notes.forEach(follow)
        let ready = notes.filter { canBeSaved($0, among: notes) }
        let unread = ready.filter { stale.contains($0.place) }
        guard unread.isEmpty else {
            read(unread)
            return step()
        }
        var saving: Set<NoteDraftKey> = []
        // One of several that say the same is saved, and then the others have nothing to write.
        for note in ready where !saving.contains(note.draft.key) {
            tried[note.place] = note.draft.current
            if isContested(note, among: notes) {
                note.draft.refuse(.differsInAnotherTab)
            } else {
                saving.insert(note.draft.key)
                note.draft.submit(studyPane: note.pane, model: model, unasked: true)
            }
        }
        guard ready.isEmpty else { return step() }
        guard !notes.contains(where: isAwaited) else { return }
        guard !hasWaited else {
            hasWaited = false
            read(notes)
            return step()
        }
        // A page that has answered can be typed in while the others are waited for. Only the one with the
        // caret can, so that one is read last, by itself.
        let typedIn = notes.filter { $0.draft.isTypedIn && !silent.contains($0.place) }
        guard typedIn.isEmpty || lastRead.count == 1 && lastRead == Set(typedIn.map(\.place)) else {
            read(typedIn)
            return step()
        }
        finish(notes)
    }

    /// Notes what the draft is doing, and starts the wait for it.
    private func follow(_ note: Note) {
        let draft = note.draft
        if draft.owesWords {
            // One let go of, rather than read here, may take long.
            if draft.isPageOwed { hasWaited = true }
        } else if draft.isUnread, silent.insert(note.place).inserted {
            hasWaited = true
        }
        for (isPicture, isOnItsWay) in [(false, draft.isSaving), (true, draft.isAttaching)] {
            let work = Work(place: note.place, isPicture: isPicture)
            guard isOnItsWay else {
                waits[work] = nil
                continue
            }
            if waits[work] == nil {
                let wait = Wait()
                waits[work] = wait
                note.pane.pageReads.schedule(note.pane.pendingWrites.patience) { [weak self] in
                    guard self?.waits[work]?.id == wait.id else { return }
                    self?.waits[work]?.isOver = true
                    self?.step()
                }
            }
            if waits[work]?.isOver != true {
                hasWaited = true
                stale.insert(note.place)
            }
        }
    }

    private func read(_ notes: [Note]) {
        stale.subtract(notes.map(\.place))
        let open = notes.filter { $0.draft.isOnAPage && !silent.contains($0.place) }
        lastRead = Set(open.map(\.place))
        for note in open { note.draft.readPage() }
    }

    private func isWaiting(for note: Note, picture isPicture: Bool) -> Bool {
        (isPicture ? note.draft.isAttaching : note.draft.isSaving)
            && waits[Work(place: note.place, isPicture: isPicture)]?.isOver != true
    }

    private func isAwaited(_ note: Note) -> Bool {
        note.draft.owesWords || isWaiting(for: note, picture: false) || isWaiting(for: note, picture: true)
    }

    private func canBeSaved(_ note: Note, among notes: [Note]) -> Bool {
        let draft = note.draft
        guard draft.hasWordsToSave, !draft.isSaving, !draft.owesWords, !isWaiting(for: note, picture: true),
              tried[note.place] != draft.current, draft.declined != draft.current else { return false }
        return !notes.contains { other in
            guard other.draft !== draft, other.draft.reference == draft.reference else { return false }
            // A save given up on can still land, over whatever was saved meanwhile.
            let isBusy = isAwaited(other) || other.draft.isSaving
            if other.draft.key == draft.key { return isBusy }
            // A note whose module has gone is added under the one in My Notes, which is therefore saved first.
            return !draft.isInMyNotes && other.draft.isInMyNotes && (isBusy || canBeSaved(other, among: notes))
        }
    }

    private func isContested(_ note: Note, among notes: [Note]) -> Bool {
        notes.contains { other in
            other.draft !== note.draft && other.draft.key == note.draft.key && other.draft.hasWordsNotBeingSaved
                && other.draft.declined != other.draft.current && !other.draft.current.isSameNote(as: note.draft.current)
        }
    }

    private func finish(_ notes: [Note]) {
        let answer = answer
        self.answer = nil
        for (pane, _) in panes { pane.closings.removeAll { $0 === self } }
        let lost = notes.filter { note in
            if failed.contains(note.place), note.draft.errorMessage != nil { return true }
            if exit == .closing { return note.draft.isLostByClosing }
            return note.draft.isLostByQuitting(beside: notes.map(\.draft).filter { $0.key == note.draft.key })
        }
        for note in lost where exit == .closing ? note.draft.isUnread : note.draft.mayMissTyping { note.draft.failToRead() }
        answer?(panes.flatMap { pane, verse in
            let lost = lost.filter { $0.pane === pane }, onVerse = lost.filter { $0.draft.reference == verse }
            let first = onVerse.first { $0.draft.key.module == pane.noteTarget.map { LampExactID($0.id) } } ?? onVerse.first
            return (first.map { [$0] } ?? []) + lost.filter { $0.draft !== first?.draft }
        })
    }
}
