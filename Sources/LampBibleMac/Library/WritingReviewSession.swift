import Foundation
import LampCore
import Observation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// The versions of each writing this Mac has lately seen, in any window: the
/// editor's text as it settles, each body saved, each draft taken in. A mark
/// is anchored in a text, and is placed exactly from that text
/// (`LampWritingReview.carryingToText`, which hashes them off the main
/// actor). One that has gone is still found by its words and context.
///
/// For drawing only. What is written — a save's carry, a clear — carries
/// from the texts its own window held (`WritingReviewSession.texts`): a
/// draft another window took in, not yet saved, is not this one's to
/// carry, and carried from here its new words would be retired for good.
/// Restores made and not yet written down, kept outside any one editor.
///
/// A record owed when the writer closes the window, or moves to another
/// writing, was lost with the view that held it — and nothing was coming
/// back for it, since the writing itself is saved. Kept here, it is tried
/// again whenever that writing is open.
@MainActor
final class WritingReviewObligations {
    /// Nil keeps them for this run alone.
    private let fileURL: URL?
    // Byte keys also survive encoding. JSON object keys decoded as Swift
    // strings would coalesce two distinct writing folders.
    private typealias Restores = [WritingReviewSession.OwedRestore]
    private var owed: [Data: Restores]

    init(fileURL: URL?) {
        self.fileURL = fileURL
        let data = fileURL.flatMap { try? Data(contentsOf: $0) } ?? Data()
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode([Data: Restores].self, from: data) {
            owed = saved
        } else {
            let legacy = (try? decoder.decode([String: Restores].self, from: data)) ?? [:]
            owed = Dictionary(uniqueKeysWithValues: legacy.map { (Data($0.key.utf8), $0.value) })
        }
    }

    // An edit may still be waiting for the page to acknowledge it when
    // its document is renamed. That restore has no entry in the file yet.
    private var awaitingPage: [UUID: WritingReviewKey] = [:]

    func beginRestore(_ id: UUID, for key: WritingReviewKey?) {
        awaitingPage[id] = key
    }

    func endRestore(_ id: UUID) {
        awaitingPage[id] = nil
    }

    func rename(_ old: String, to new: String, writingID: String) {
        for (id, key) in awaitingPage where key.writingID.utf8.elementsEqual(writingID.utf8) && key.document == old {
            awaitingPage[id] = WritingReviewKey(writingID: writingID, document: new)
        }
        guard var list = owed[Data(writingID.utf8)], list.contains(where: { $0.document == old }) else { return }
        for index in list.indices where list[index].document == old { list[index].document = new }
        owed[Data(writingID.utf8)] = list
        write()
    }

    func owe(_ restore: WritingReviewSession.OwedRestore, for writingID: String) {
        owed[Data(writingID.utf8), default: []].append(restore)
        write()
    }

    /// What is owed for a writing, left on disk until it is written
    /// down. Taking it away here and holding the only copy in an editor
    /// lost it to a crash, a quit, or a failure after the window had
    /// gone — which is the whole case these exist for.
    func owing(for key: WritingReviewKey) -> [WritingReviewSession.OwedRestore] {
        (owed[Data(key.writingID.utf8)] ?? []).filter { $0.document == key.document }
    }

    /// Whether the page for a writing can still redo.
    ///
    /// The page says so as its history changes, and on `ready` — where a
    /// fresh page has none — so the host never has to guess. Nothing is
    /// kept dormant for a writing this is false for.


    /// Said when the writer clears, so a record written later does not put
    /// a mark back over a passage they have answered.
    ///
    /// `all` for Mark All as Reviewed, which reads every mark there is,
    /// rather than a clear of some passages, which reads only theirs.
    func wasCleared(for key: WritingReviewKey, all: Bool = false) {
        guard var list = owed[Data(key.writingID.utf8)], !list.isEmpty else { return }
        var changed = false
        for index in list.indices where list[index].document == key.document {
            if !list[index].cleared {
                list[index].cleared = true
                changed = true
            }
            if all, list[index].clearedAll != true {
                list[index].clearedAll = true
                changed = true
            }
        }
        guard changed else { return }
        owed[Data(key.writingID.utf8)] = list
        write()
    }

    // MARK: Clears, one after another

    /// The clears being made for each writing, in the order asked: the write
    /// to its record, then what the clear read of the marks its owed
    /// restores make again. A keep of the writer's edits waits for them, so
    /// it never finishes with a clear asked for that no pass was given.
    private var clearing: [String: Task<Void, Never>] = [:]
    private var clearCounts: [String: (asked: Int, made: Int)] = [:]

    /// `work` for a clear of `writingID`, after any clear asked before it.
    /// Counted as a pending write until it is made, so quitting waits for
    /// what a clear read, as it waits for the clear's own write.
    func clearing(_ writingID: String, _ work: @escaping @MainActor () async -> Void) {
        clearCounts[writingID, default: (0, 0)].asked += 1
        LampPendingWrites.shared.begin()
        let earlier = clearing[writingID]
        clearing[writingID] = Task { @MainActor in
            await earlier?.value
            await work()
            self.clearCounts[writingID, default: (0, 0)].made += 1
            LampPendingWrites.shared.end()
        }
    }

    /// Returns once every clear asked for `writingID` so far is made.
    func clearsMade(for writingID: String) async {
        while let task = clearing[writingID] {
            await task.value
            if clearing[writingID] == task { clearing[writingID] = nil }
        }
    }

    func clears(for writingID: String) -> (asked: Int, made: Int) { clearCounts[writingID] ?? (0, 0) }

    /// What a clear of some passages (`range` in `text`) read of the marks
    /// the owed restores make again over unread words they put back, kept
    /// with each: ids read whole, and the parts cleared of the rest. Worked
    /// out once, at the clear, from the restore itself, whose marks those
    /// are, and in the writing's own text: a copy of the edits kept
    /// meanwhile takes the result (`keptCopyRecord`), and no clear is ever
    /// made again on a record that has gained other marks since.
    ///
    /// `among` names the restores owed when the clear was made: one made
    /// after it is no business of this clear's, though the clear's result
    /// is worked out later.
    func read(_ range: NSRange, in text: String, for key: WritingReviewKey, among ids: Set<UUID>) async {
        let owing = owing(for: key).filter { ids.contains($0.id) }
        guard !owing.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) {
            owing.compactMap { owed in
                WritingReviewSession.remarksRead(by: range, in: text, of: owed).map { (owed.id, $0) }
            }
        }.value
        guard !found.isEmpty, var list = owed[Data(key.writingID.utf8)] else { return }
        for (id, reading) in found {
            // Settled or moved since: nothing of it is owed here.
            guard let at = list.firstIndex(where: { $0.id == id }) else { continue }
            list[at].remarksRead = (list[at].remarksRead ?? []).union(reading.whole)
            // The whole set: what earlier clears cleared in part is carried
            // in it, from the restore's own marks as they stood.
            list[at].remarkClearances = reading.parts
        }
        owed[Data(key.writingID.utf8)] = list
        write()
    }

    /// Said once a Mark All as Reviewed has landed: the restores owed when it
    /// was pressed (`ids`) read every mark they make again.
    func markedAll(for key: WritingReviewKey, among ids: Set<UUID>) {
        guard var list = owed[Data(key.writingID.utf8)] else { return }
        var changed = false
        for index in list.indices where list[index].document == key.document && ids.contains(list[index].id) {
            if list[index].clearedAll != true {
                list[index].clearedAll = true
                changed = true
            }
        }
        guard changed else { return }
        owed[Data(key.writingID.utf8)] = list
        write()
    }

    /// Said once a record is safely written.
    func settled(_ id: UUID, for writingID: String) {
        guard owed[Data(writingID.utf8)]?.contains(where: { $0.id == id }) == true else { return }
        owed[Data(writingID.utf8)]?.removeAll { $0.id == id }
        write()
    }

    // MARK: One write at a time per restore

    /// Restores whose record is being written now, by a retry or by a
    /// save's settle.
    private var writing: Set<UUID> = []

    /// The restore `taken` as it is owed now, taken for a write of its
    /// record, or nil: no longer owed under `key`, or its record already
    /// being written. `wrote(_:)` gives it back once that write has answered
    /// and what it settled is said.
    ///
    /// As owed now, not as the caller took it earlier: a write that finished
    /// meanwhile may have settled some passages or all of it. Written
    /// twice, the history gains the same restore twice, and core trims a
    /// full history to its newest before it drops duplicates, so an
    /// unrelated restore is pushed out.
    func takeForWriting(
        _ taken: WritingReviewSession.OwedRestore, for key: WritingReviewKey
    ) -> WritingReviewSession.OwedRestore? {
        guard !writing.contains(taken.id),
              let now = owed[Data(key.writingID.utf8)]?.first(where: { $0.id == taken.id })
        else { return nil }
        writing.insert(taken.id)
        return now
    }

    func wrote(_ id: UUID) {
        writing.remove(id)
    }

    /// Writes the record of each restore owed under `key` whose writing is
    /// already saved (`bodyCommitted`), and settles each one whose write
    /// lands. `write` calls its second argument once, with whether the
    /// record was written. One being written already is left to that write
    /// (`takeForWriting`); one whose write failed is tried again by the
    /// next retry.
    func retryCommitted(
        for key: WritingReviewKey,
        write: (WritingReviewSession.OwedRestore, @escaping (Bool) -> Void) -> Void
    ) {
        for owed in owing(for: key) where owed.bodyCommitted {
            guard let owing = takeForWriting(owed, for: key) else { continue }
            write(owing) { kept in
                self.wrote(owing.id)
                guard kept else { return }
                self.settled(owing.id, for: key.writingID)
            }
        }
    }

    /// Said when some of an obligation's passages are written and the
    /// rest are not.
    func stillOwed(_ owing: WritingReviewSession.OwedRestore, for writingID: String) {
        var list = owed[Data(writingID.utf8)] ?? []
        if let at = list.firstIndex(where: { $0.id == owing.id }) {
            var current = owing
            current.document = list[at].document
            list[at] = current
        } else {
            var current = owing
            if let key = awaitingPage[owing.id], key.writingID.utf8.elementsEqual(writingID.utf8) {
                current.document = key.document
            }
            list.append(current)
        }
        owed[Data(writingID.utf8)] = list
        write()
    }

    /// The named restores leave a writing whose edits were kept as a copy.
    ///
    /// What the copy's text proved is already in the copy's record, written
    /// with its marks by the pass that saved it (the editor's
    /// `carryReviewMarks`). `waiting` is what that text could not answer
    /// for: owed to the copy now, for a save of it that can.
    ///
    /// Named, not the writing's whole bucket: another window's restore
    /// can be parked under the same writing, and its body is not this
    /// copy's. And not one a save of the writing itself committed
    /// (`bodyCommitted`): that record is the writing's own, which
    /// `retryOwedRecords` still owes it. The copy's record holds it too.
    func keptAsCopy(
        _ ids: Set<UUID>, of writingID: String, as copyID: String,
        waiting: [WritingReviewSession.OwedRestore]
    ) {
        guard !ids.isEmpty, let list = owed[Data(writingID.utf8)] else { return }
        let leaving = Set(list.filter { ids.contains($0.id) && !$0.bodyCommitted }.map(\.id))
        guard !leaving.isEmpty else { return }
        owed[Data(writingID.utf8)] = list.filter { !leaving.contains($0.id) }
        owed[Data(copyID.utf8), default: []].append(contentsOf: waiting.filter { leaving.contains($0.id) })
        write()
    }

    func isEmpty(for writingID: String) -> Bool { (owed[Data(writingID.utf8)] ?? []).isEmpty }

    /// Kept on disk, because the whole point of them is the record that
    /// has not been written yet: quitting took the lot.
    private func write() {
        owed = owed.filter { !$0.value.isEmpty }
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(owed).write(to: fileURL, options: .atomic)
        } catch {
            // Nothing to be done about it here: the records are still
            // owed in memory for as long as this run lasts.
        }
    }
}

/// What a set of review marks is for, which is core's
/// (`LampWritingReviewPlace`): the phone keeps the same texts under the
/// same key, so the key is one type rather than two that agree.
typealias WritingReviewKey = LampWritingReviewPlace

/// The texts this Mac has held, which core keeps
/// (`LampWritingReviewTexts`). The shorthand for a writing's own prose
/// stays here, since it is what every caller outside the editor means.
enum WritingReviewTexts {
    static let shared = LampWritingReviewTexts()
    static let kept = LampWritingReviewTexts.kept
}

extension LampWritingReviewTexts {
    func remember(_ text: String, for writingID: String) {
        remember(text, for: LampWritingReviewPlace(writingID: writingID))
    }

    func known(for writingID: String) -> [String] {
        known(for: LampWritingReviewPlace(writingID: writingID))
    }
}

/// Each run counts as a pending write, so quitting waits.
@MainActor
enum WritingReviewWork {
    static let shared = LampWritingReviewWork {
        LampPendingWrites.shared.begin()
        return { LampPendingWrites.shared.end() }
    }
}

/// The review marks of the writing an editor has open (`LampWritingReview`):
/// what is drawn, how many passages are still to read, and the writer's
/// clears. One per editor, held apart from the editor's view so that none of
/// this is worked out in its body, which is on the typing path.
///
/// The marks file is read again when its date moves — an assistant's turn
/// marked something, or another device's clears arrived by sync — checked
/// about once a second while the writing is open. What to draw is worked out
/// off the main actor, once the text has settled.
///
/// Observed, not published: a view is drawn again for what it reads of
/// this, so the marks drawn after a pause in the typing draw the views that
/// show them (the Markdown view, the toolbar's count), not the whole editor.
/// What is kept for the work is not watched.
@MainActor @Observable
final class WritingReviewSession {
    /// What is still marked, in the writing's Markdown, for the Markdown
    /// editor to draw.
    private(set) var ranges: [NSRange] = []
    /// How many passages are still to read, places words were taken out
    /// among them.
    private(set) var count = 0
    /// Whether anything is still to read: all the editor's toolbar asks,
    /// so marking one passage of several as read draws only the count.
    private(set) var hasMarks = false
    /// The document followed, whose marks these are. The editor can have gone
    /// on to another, or to a recovered copy, which is followed a moment later.
    private(set) var shownKey: WritingReviewKey?
    /// Whether the surface showing the writing has refused the marks.
    ///
    /// The page draws marks by parsing a copy of the Markdown with
    /// markers written into it, and refuses the lot where what it parsed
    /// is not the document it is holding — which a marker inside a
    /// link's address or a run of stars can cause. Refusing is right:
    /// the alternative is marks drawn somewhere they do not belong.
    ///
    /// But refusing silently is not. A writer looking at a document with
    /// nothing marked cannot tell "the assistant changed nothing" from
    /// "the assistant changed this paragraph and nobody can show you".
    /// That is the one thing marks exist to tell them.
    private(set) var isUnshown = false
    /// With `isUnshown`: the page drew some of the marks, and not others.
    /// One mark's markers can make the document another where they fall,
    /// in Markdown nobody foresaw; the page then places the rest without
    /// it, and the writer is told some are missing rather than that none
    /// are drawn.
    private(set) var isPartlyShown = false
    /// The warning stands because the page holds this text and could not
    /// place every mark, not because it held another: typing does not lift
    /// it, since the page keeps what it drew and is not asked again.
    @ObservationIgnored private var isUnplaceable = false
    /// What of those can be put back as the assistant found it, in the
    /// order they stand. Worked out with what is drawn, off the main actor,
    /// so the editor can offer a restore without asking for it: short of
    /// the marks, since a passage the writer has typed into is not offered.
    private(set) var restorable: [LampWritingReview.Restorable] = []
    /// What the writing's agent is told is still marked
    /// (`WritingChatTurns.reviewNote`), for `.lamp/editor.md`: nil only
    /// while marks are off, `unreadReviewNote` until the marks file is first
    /// read. Changes only as the marks are drawn, once the text settles, so
    /// typing writes nothing.
    private(set) var agentNote: String?

    /// The marks as the visual editor takes them, each time they change:
    /// the writing's Markdown with markers, or nil for none, and what a
    /// restore of each marked passage would come to. The page keeps them
    /// through the writer's typing itself, so typing sends nothing.
    @ObservationIgnored var onMarksChanged: ((String?, [LampWritingReview.Change?]) -> Void)?
    /// The marks last sent, for an editor that is ready late.
    @ObservationIgnored private(set) var markedMarkdown: String?
    /// What they were sent for: the document the session was following
    /// when it published them, which the page's answer is checked against.
    @ObservationIgnored private(set) var markedKey: WritingReviewKey?
    /// What was sent with them, one to each marked passage, in the order
    /// they stand — which is the order the page finds its markers in.
    @ObservationIgnored private(set) var markedChanges: [LampWritingReview.Change?] = []

    @ObservationIgnored let engine: LampWritingReviewSession
    private var key: WritingReviewKey? { engine.key }
    var texts: [String] { engine.texts }

    static let checkInterval = LampWritingReviewSession.checkInterval
    static let settleDelay = LampWritingReviewSession.settleDelay

    convenience init(obligations: @escaping @MainActor () -> WritingReviewObligations) {
        self.init(work: WritingReviewWork.shared, texts: WritingReviewTexts.shared, obligations: obligations)
    }

    init(
        work: LampWritingReviewWork, texts: LampWritingReviewTexts,
        obligations: @escaping @MainActor () -> WritingReviewObligations,
        sleep: @escaping LampWritingReviewSession.Sleep = { try await Task.sleep(for: $0) }
    ) {
        engine = LampWritingReviewSession(work: work, texts: texts, hold: {
            LampPendingWrites.shared.begin()
            return { LampPendingWrites.shared.end() }
        }, clearing: { key, clear in
            let obligations = obligations()
            // The restores owed as the clear is made: the only ones it reads.
            let owedNow = Set(obligations.owing(for: key).map(\.id))
            obligations.wasCleared(for: key)
            return { written in
                // After the write to the writing's record, what the clear read of the
                // marks its owed restores make again, which that record does not
                // hold: one after another, so a keep can wait for them. Not for a
                // clear whose write did not land: it read nothing in the writing.
                obligations.clearing(key.writingID) {
                    guard await written.value else { return }
                    switch clear {
                    case .passages(let range, let text):
                        await obligations.read(range, in: text, for: key, among: owedNow)
                    case .all:
                        // That it read every mark is said once its write has landed: a Mark
                        // All that did not land read nothing in the writing, and must not be
                        // taken to have read the marks a copy holds.
                        obligations.markedAll(for: key, among: owedNow)
                    }
                }
            }
        }, sleep: sleep)
        engine.onShown = { [weak self] in self?.publish($0) }
    }

    func follow(
        writingID: String, document: String? = nil, text: String,
        libraryRootURL: URL, isShown: Bool, hasMarks: Bool = true
    ) async {
        await engine.follow(writingID: writingID, document: document, text: text,
                            libraryRootURL: libraryRootURL, isShown: isShown, hasMarks: hasMarks)
    }

    func textChanged(_ text: String) {
        // A new text is a new question. The page may well take the
        // marks for it, and until it has answered there is nothing to
        // warn about — an undo that puts back text the page was happy
        // with would otherwise keep the warning over marks the writer
        // can see.
        //
        // Not where only some were drawn: the page keeps those through
        // typing and is not asked again, so the rest are still missing.
        if isUnshown, !isUnplaceable, text != engine.text { isUnshown = false }
        engine.textChanged(text)
    }

    /// The page would not draw the marks it was sent.
    ///
    /// `askedIn` is what it was sent for. The page answers after a turn
    /// of its own and the writer can open another document meanwhile;
    /// an answer about the outline must not put a warning over the
    /// notes, which may be perfectly well marked.
    func marksRejected(askedIn: WritingReviewKey? = nil) {
        if let askedIn, askedIn != key { return }
        // Said on the first refusal, not the second.
        //
        // A refusal schedules another draw, and that draw makes the
        // same Markdown from the same record — which the page is not
        // even sent, being identical to what it just refused. So a
        // second refusal never comes, and waiting for one left the
        // writer looking at an unmarked document with nothing to say
        // the marks had been turned away.
        //
        // Cleared again the moment anything draws, so a resend that
        // does land takes the warning with it.
        if !isUnshown, count > 0 { isUnshown = true }
        if isPartlyShown { isPartlyShown = false }
        isUnplaceable = false
        engine.marksRejected()
    }

    func marksStale(askedIn: WritingReviewKey? = nil) {
        if let askedIn, askedIn != key { return }
        engine.marksStale()
    }

    /// The page drew them, so there is nothing to warn about.
    ///
    /// Said by the page, not worked out from having ranges to send:
    /// ranges exist in exactly the cases the page turns down, so
    /// clearing on those would clear the warning whenever it was most
    /// deserved.
    func marksDrawn(askedIn: WritingReviewKey? = nil) {
        if let askedIn, askedIn != key { return }
        if isUnshown { isUnshown = false }
        if isPartlyShown { isPartlyShown = false }
        isUnplaceable = false
    }

    /// The page holds this text and could not place every mark. Not a
    /// refusal: nothing is sent again, since the same marks would part the
    /// same way, but the writer is told what is drawn is not all of it —
    /// or, where it drew none, that none are, as when it refuses.
    func marksPartlyDrawn(askedIn: WritingReviewKey? = nil, drawn: Int) {
        if let askedIn, askedIn != key { return }
        if !isUnshown, count > 0 { isUnshown = true }
        let partly = drawn > 0 && count > 0
        if isPartlyShown != partly { isPartlyShown = partly }
        isUnplaceable = count > 0
    }

    func marksNeedResend() {
        engine.marksNeedResend()
    }

    func clear(range: NSRange) {
        engine.clear(range: range)
    }

    /// `askedIn` is the document the page was asked about. The page
    /// answers after a turn of its own, and the writer can open another
    /// meanwhile: an answer let through then clears a passage of a file
    /// nobody touched, which matching the text does not catch — two
    /// documents can begin with the same words.
    func clear(
        markedMarkdown marked: String, pageText: String? = nil, askedIn: WritingReviewKey? = nil,
        wholeBlock: Bool = false
    ) {
        if let askedIn, askedIn != key { return }
        engine.clear(markedMarkdown: marked, pageText: pageText, wholeBlock: wholeBlock)
    }

    func clearAll() { engine.clearAll() }

    func restoring(_ range: NSRange, in text: String? = nil) async -> LampWritingReview.RestoreOutcome? {
        await engine.restoring(range, in: text)
    }

    func restored(_ plan: LampWritingReview.RestorePlan, in from: String, to restored: String) {
        engine.restored(plan, in: from, to: restored)
    }

    func pageRestore(ids: String, pageText: String?) async -> PageRestore? {
        await engine.pageRestore(ids: ids, pageText: pageText)
    }

    func recordRestore(
        _ restore: PageRestore, held: String, for key: WritingReviewKey,
        only marks: Set<UUID>? = nil,
        remarkingUnread: Bool = true, then: @escaping (Bool) -> Void = { _ in }
    ) {
        engine.recordRestore(restore, held: held, for: key, only: marks,
                             remarkingUnread: remarkingUnread, then: then)
    }

    /// The record a copy of a writing's edits is filed with: the writing's
    /// `record`, with the `restores` that the copy's text proves written into
    /// it first, where their marks still stand and their plans were made, as
    /// a save of the writing would have settled them, and the whole carried
    /// into the copy's `text`. Nil where there is nothing to file.
    ///
    /// Worked out from these alone, so a later pass of the keep, filing it
    /// again, comes out the same: nothing recorded earlier is lost, nor
    /// recorded twice. With the passages `saved`, the copy's text before its
    /// picture links were rewritten, could not answer for.
    nonisolated static func keptCopyRecord(
        of record: LampWritingReview, filed: LampWritingReview? = nil, as copyID: String,
        saved: String, current: String, text: String, proseTexts: [String], known: [String],
        relinked: (String) -> String, restores: [OwedRestore]
    ) -> (record: LampWritingReview?, waiting: [OwedRestore], dormant: [UUID: Set<UUID>]) {
        // What the copy's record holds already (`filed`, what earlier passes
        // filed), joined with what the writing's has come to since, as two
        // devices' records are joined: so each pass adds to what was filed,
        // as successive saves of the writing add to its record, and nothing
        // one pass filed (and may have synced out) is dropped by a later one.
        var record = filed.map { $0.merged(with: record) } ?? record
        // Restorations older than core keeps, which the writing's own record
        // may still hold, are not joined back in: a save of the writing
        // prunes them whenever it records.
        let today = Date()
        record.restorations.removeAll { today.timeIntervalSince($0.restoredAt) >= LampWritingReview.restorationWindow }
        // The marks the copy holds before this pass records anything: the
        // only ones a Mark All while the keep ran can have read.
        let present = Set(record.marks.map(\.id))
        // Written down for the writing itself since they were asked for, or by
        // an earlier pass: carried with the rest, and not recorded twice.
        let already = Set(record.restorations.map(\.markID))
        var sources = known
        var waiting: [OwedRestore] = []
        // The passages each restore's text shows undone, in the save and
        // now: let go, as a save of the writing lets them go.
        var dormant: [UUID: Set<UUID>] = [:]
        var recorded = false
        var retiring = false
        for owed in restores {
            // Proved as a save of the writing proves it, by core's decision
            // (`RestorePlan.settlement`).
            // Against what was saved, and against what the writer holds now
            // the save is done (`current`), as a save of the writing is: a
            // passage undone in the save and redone since waits, not let go.
            let answers = owed.restore.plan.standingByMark(from: owed.held, in: saved)
            let now = current == saved ? answers : owed.restore.plan.standingByMark(from: owed.held, in: current)
            let (stands, unknown, undone) = LampWritingReview.RestorePlan.settlement(
                pending: owed.pendingMarks.subtracting(already), inSaved: answers, inCurrent: now
            )
            if !unknown.isEmpty { waiting.append(owed.pending(unknown)) }
            if !undone.isEmpty { dormant[owed.id] = undone }
            // Cleared while owed: the words it puts back are not marked
            // again, and the marks it would make are retired, whether or not
            // it is recorded here. An earlier pass may have filed one before
            // the clear, or another device's recording of this restore may
            // have brought one into the writing's record since, and a copy
            // synced with either keeps it unless this record retires it.
            // Marked All as Reviewed while the keep ran: the marks it made
            // again over words it put back, which an earlier pass filed and the
            // copy holds, were among those read, and are retired, as Mark All
            // retires every mark in the writing. Only those: a mark no pass
            // filed was never there to read, and retiring it would hide the
            // one a later restore of the same words makes; and only for its
            // own passages, still owed or let go by this keep, not one a save
            // of the writing let go before. A clear of some other passage
            // reads none of them, as in the writing, where it touches only
            // the marks it covers.
            //
            // And a clear of some passages reads those its own result names
            // (`remarksRead`, worked out at the clear, from the restore
            // itself): whole, retired; in part, the clearance alone, which
            // touches no mark but its own.
            // Only its own: the marks it could have filed, its passages still
            // owed or let go by this keep. Another restore of the same words,
            // made since, makes a mark of the same id, which this one's
            // reading, of words since undone and let go, has no claim on.
            let own = Set(owed.pendingMarks.union(owed.keptLetGo ?? []).map(LampWritingReview.remarkID(restoring:)))
            var read = (owed.remarksRead ?? []).intersection(own)
            if owed.clearedAll == true { read.formUnion(own) }
            for id in read where present.contains(id) {
                record.marks.removeAll { $0.id == id }
                record.retired.append(LampWritingReview.Retirement(id: id, retiredAt: today))
                retiring = true
            }
            let parts = (owed.remarkClearances ?? []).filter { part in
                own.contains(part.markID) && present.contains(part.markID) && !read.contains(part.markID)
                    && !record.clearances.contains { $0.id == part.id }
            }
            if !parts.isEmpty {
                // In the copy's links, as the copy's marks are.
                record.clearances += parts.map { Self.relinked($0, from: owed.held, by: relinked) }
                // Where they are anchored.
                sources.append(relinked(owed.held))
                retiring = true
            }
            guard !stands.isEmpty else { continue }
            let standing = Set(record.marks.map(\.id))
            record = record.restoringWording(
                owed.restore.plan, from: owed.restore.base, to: owed.held, only: stands,
                remarkingUnread: !owed.cleared,
                carryingFrom: proseTexts + [owed.restore.base, owed.held]
            )
            // The words it put back that the writer had not read are marked
            // again, under ids core takes from the marks restored
            // (`LampWritingReview.remarkID`), so every pass makes the same
            // mark as any other recorder of this restore would. None is kept
            // that names the writing's own picture links, which the copy's
            // text does not hold, so it could never be drawn there: unmarked,
            // as core leaves words it cannot place, rather than marked where
            // nothing stands.
            record.marks.removeAll { mark in
                !standing.contains(mark.id) && mark.pieces.contains { relinked($0.text) != $0.text }
            }
            // Where the restore's fresh marks are anchored.
            sources += [relinked(owed.restore.base), relinked(owed.held)]
            recorded = true
        }
        var carried = record.carryingToText(text, from: sources)
        // Filed where it records a restore, or holds marks or restorations
        // the writing's record did: a restore the writing wrote down for
        // itself since it was asked is one of those, and with no marks left
        // the copy would otherwise get no record of it at all.
        // And where it holds only what the writer read: a retirement or a
        // clearance, from a clear of the writing or of a restore, is what
        // stops a copy synced with an earlier pass's record from keeping
        // the marks it ends, however little else is left.
        guard recorded || retiring || !carried.marks.isEmpty || !carried.restorations.isEmpty
                || !carried.retired.isEmpty || !carried.clearances.isEmpty else {
            return (nil, waiting, dormant)
        }
        carried.writingID = copyID
        return (carried, waiting, dormant)
    }

    /// A clearance worked out in the writing's own text (`owed.held`, whose
    /// picture links name the writing), rewritten for the copy's: its words
    /// and their context relinked, its place moved by what relinking
    /// changed before it, anchored in the relinked text. So it is placed in
    /// the copy as the copy's own marks are, carried from relinked texts.
    nonisolated static func relinked(
        _ clearance: LampWritingReview.Clearance, from held: String, by relinked: (String) -> String
    ) -> LampWritingReview.Clearance {
        let source = held as NSString
        let target = relinked(held)
        let anchor = LampWritingReview.digest(of: target)
        let pieces = clearance.pieces.map { piece -> LampWritingReview.Piece in
            let hint = min(max(0, piece.hint), source.length)
            let moved = (relinked(source.substring(to: hint)) as NSString).length
            return LampWritingReview.Piece(
                text: relinked(piece.text), before: relinked(piece.before), after: relinked(piece.after),
                hint: moved, anchoredIn: piece.anchoredIn == nil ? nil : anchor
            )
        }
        return LampWritingReview.Clearance(
            id: clearance.id, markID: clearance.markID, pieces: pieces,
            version: clearance.version, clearedAt: clearance.clearedAt
        )
    }

    /// The marks `owed` makes again over unread words it put back, alone,
    /// as the writer's clears have left them so far: the same pieces under
    /// the same ids as a pass of a keep files, from the restore itself.
    nonisolated static func remarks(of owed: OwedRestore) -> LampWritingReview {
        var made = LampWritingReview(writingID: "").restoringWording(
            owed.restore.plan, from: owed.restore.base, to: owed.held,
            only: owed.pendingMarks.union(owed.keptLetGo ?? [])
        )
        made.retired = []
        made.restorations = []
        let read = owed.remarksRead ?? []
        made.marks.removeAll { read.contains($0.id) }
        made.clearances = (owed.remarkClearances ?? []).filter { part in
            made.marks.contains { $0.id == part.markID }
        }
        return made
    }

    /// What a clear of `range` in `text` reads of those marks: the ids read
    /// whole, and the parts cleared of the rest, anchored in `owed.held`.
    /// Nil where it reads none of them.
    nonisolated static func remarksRead(
        by range: NSRange, in text: String, of owed: OwedRestore
    ) -> (whole: Set<UUID>, parts: [LampWritingReview.Clearance])? {
        let before = remarks(of: owed)
        // No unread words put back: nothing to read, and no alignment.
        guard !before.marks.isEmpty else { return nil }
        let after = before.clearing(range, in: text, carryingFrom: [owed.held])
        let whole = Set(after.retired.map(\.id))
        let parts = after.carryingToText(owed.held, from: [text]).clearances
        // A carry that only drops a mark it cannot place is not a read.
        guard !whole.isEmpty || parts.count != before.clearances.count else { return nil }
        return (whole, parts)
    }

    /// A restore the surface made that no save has carried to storage
    /// yet, and that is therefore not written down.
    struct OwedRestore: Identifiable, Codable {
        var id = UUID()
        let restore: PageRestore
        let held: String
        /// Set once a save holding this restore has landed and only the
        /// marks file is left: nothing else would come back for it, since
        /// the writing is clean and no further save is owed.
        var bodyCommitted = false

        /// The passages still to be written down. The plan is kept
        /// whole however many of them are left, because where each one
        /// ended up depends on every edit before it: a plan with the
        /// others taken out gives the wrong places.
        var pending: Set<UUID>?

        var pendingMarks: Set<UUID> { pending ?? Set(restore.plan.marks) }


        /// The document beside the writing this restore was made in, or
        /// nil for its own prose. Kept inside the record rather than in
        /// the key it is filed under, so the file on disk keeps the shape
        /// it has: a writing's obligations are one bucket, and each knows
        /// its own document.
        var document: String?

        /// Passages a keep of the writer's edits let go, found undone, after
        /// a pass may already have filed their marks again in the copy: a
        /// restore cleared since retires those marks there too. Nil for none,
        /// as every obligation filed before this was kept has.
        var keptLetGo: Set<UUID>?

        /// The marks this restore makes again over unread words it put back
        /// that a clear of some passages read whole while it was owed, and
        /// the parts cleared of the others (`WritingReviewObligations.read`).
        var remarksRead: Set<UUID>?
        var remarkClearances: [LampWritingReview.Clearance]?

        /// Whether that clear was Mark All as Reviewed, which reads every
        /// mark there is, the one a restore makes again among them. Nil for
        /// none, as every obligation filed before this was kept has.
        var clearedAll: Bool?

        /// Whether the writer cleared while this was owed.
        ///
        /// Putting back wording they had not yet read marks it, since they
        /// have taken back words they never reviewed. But the record is
        /// only written once a save proves the text, and a writer who
        /// cleared in between cleared a passage that carried no mark at
        /// the time — so a mark appearing after that is one they have
        /// already answered.
        var cleared = false

        func pending(_ marks: Set<UUID>) -> OwedRestore {
            var copy = self
            copy.pending = marks
            return copy
        }
    }

    typealias PageRestore = LampWritingReviewSession.PageRestore

    func holds(_ text: String) { engine.holds(text) }

    /// The note for what is drawn, as the session stands: nothing once marks
    /// are off, though a draw asked for before (a rejection the page sends
    /// late) still lands; unread until the file has been read.
    private func noteForAgent(_ shown: LampWritingReviewSession.Shown) -> String? {
        switch shown.status {
        case .off: return nil
        case .unread: return WritingChatTurns.unreadReviewNote
        case .read:
            return WritingChatTurns.reviewNote(
                ranges: shown.ranges, in: shown.text, restorations: shown.restorations
            )
        }
    }

    private func publish(_ shown: LampWritingReviewSession.Shown) {
        let (ranges, count, restorable) = (shown.ranges, shown.count, shown.restorable)
        let note = noteForAgent(shown)
        if self.ranges != ranges { self.ranges = ranges }
        // Nothing marked at all: there is nothing that could not be
        // shown. Anything else waits for the page to say it drew them.
        if isUnshown, count == 0 {
            isUnshown = false
            isPartlyShown = false
            isUnplaceable = false
        }
        if self.count != count { self.count = count }
        if hasMarks != (count > 0) { hasMarks = count > 0 }
        if shownKey != shown.place { shownKey = shown.place }
        if self.restorable != restorable { self.restorable = restorable }
        if agentNote != note { agentNote = note }
        if let delivery = shown.delivery {
            markedMarkdown = delivery.markedMarkdown
            markedChanges = delivery.changes
            markedKey = shown.place
            onMarksChanged?(delivery.markedMarkdown, delivery.changes)
        }
    }
}

/// Makes the marks a reconciler pass asked for, in the order it asked.
///
/// Synchronous and on the main actor by design. `WritingReviewWork` carries
/// each save's marks into that save's body in order, so a carry of pre-draft
/// text that runs after a turn's marks were made takes those marks back to
/// the pre-draft text and retires them. The caller therefore makes these in
/// the same uninterrupted stretch that makes the editor's content the draft:
/// then every save reserved before them saved pre-draft text and runs first,
/// and every save reserved after them saved post-draft text. Put an `await`
/// between the two and that ordering is gone.
///
/// See `DevotionalAgentDraftReconciler.ReviewChange`, which is why a pass
/// names its marks rather than making them.
@MainActor
struct WritingReviewChanges {
    let writingID: String
    /// The document the pass's changes were made in, or nil for the
    /// writing's own prose.
    var document: String?
    let store: LampWritingReviewStore?

    private var key: WritingReviewKey {
        WritingReviewKey(writingID: writingID, document: document)
    }

    func make(_ changes: [DevotionalAgentDraftReconciler.ReviewChange]) {
        for change in changes {
            switch change {
            case .assistantWrote(let from, let to, let turnID):
                update { $0.markingAssistantChange(from: from, to: to, turnID: turnID) }
                WritingReviewTexts.shared.remember(to, for: key)
            case .turnsUndone(let turns, let from, let to):
                update { $0.undoingTurns(turns, from: from, to: to) }
            }
        }
    }

    // A reservation ahead of us can stall. Keep the same spillable pair
    // as history until our place in line, even for a long chain of edits.
    func mark(_ bodies: WorkspaceBodies, turn: UUID?) {
        guard let store else { return }
        WritingReviewWork.shared.run { [writingID, document] in
            guard let pair = try? bodies.read(), let after = pair.after else { return }
            let from = String(decoding: pair.before ?? Data(), as: UTF8.self)
            let to = String(decoding: after, as: UTF8.self)
            _ = try? store.update(writingID: writingID, document: document) {
                $0.markingAssistantChange(from: from, to: to, turnID: turn)
            }
        }
    }

    private func update(
        _ change: @escaping @Sendable (LampWritingReview) -> LampWritingReview
    ) {
        guard let store else { return }
        let writingID = writingID
        let document = document
        // In line with the saves' carries, off the main actor
        // (`WritingReviewWork`).
        WritingReviewWork.shared.run {
            _ = try? store.update(writingID: writingID, document: document, change)
        }
    }
}
