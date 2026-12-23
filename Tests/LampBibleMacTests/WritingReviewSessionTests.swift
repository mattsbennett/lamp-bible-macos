import Foundation
import LampCore
import Observation
import Testing
@testable import LampBibleMac

/// The writing editor's review marks, followed and cleared.
@MainActor
struct WritingReviewSessionTests {
    private func library() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("review-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor
    private final class Clock {
        private(set) var registered: [Duration] = []
        private var checked = 0
        var onPoll: (@MainActor () async throws -> Void)?

        // Stop at the poll and let settles run to completion. Check the
        // registration after the operation returns, even if it never slept.
        func sleep(_ duration: Duration) async throws {
            registered.append(duration)
            if duration == .seconds(1), let onPoll { return try await onPoll() }
            guard duration == .milliseconds(300) else { throw CancellationError() }
        }

        func expectWait(_ duration: Duration, sourceLocation: SourceLocation) {
            #expect(Array(registered.dropFirst(checked)) == [duration], sourceLocation: sourceLocation)
            checked = registered.count
        }
    }

    @MainActor
    private final class Fixture {
        let session: WritingReviewSession
        let clock = Clock()
        let obligations: WritingReviewObligations
        let root: URL

        init(_ root: URL, work: LampWritingReviewWork? = nil) {
            self.root = root
            obligations = WritingReviewObligations(fileURL: root.appendingPathComponent("owed.json"))
            session = WritingReviewSession(
                work: work ?? LampWritingReviewWork(), texts: LampWritingReviewTexts(),
                obligations: { [obligations] in obligations }, sleep: clock.sleep
            )
        }

        func start(
            _ text: String, id: String = "w", document: String? = nil,
            betweenPolls steps: [@MainActor () async throws -> Void] = [],
            sourceLocation: SourceLocation = #_sourceLocation
        ) async {
            var remaining = steps[...]
            clock.onPoll = { [clock, session] in
                guard let step = remaining.popFirst() else { throw CancellationError() }
                clock.expectWait(.seconds(1), sourceLocation: sourceLocation)
                await session.engine.drawn()
                do { try await step() } catch {
                    Issue.record(error, sourceLocation: sourceLocation)
                    throw error
                }
            }
            defer { clock.onPoll = nil }
            await session.follow(writingID: id, document: document, text: text, libraryRootURL: root, isShown: true)
            #expect(remaining.isEmpty, sourceLocation: sourceLocation)
            clock.expectWait(.seconds(1), sourceLocation: sourceLocation)
            await session.engine.drawn()
        }

        func finish() async {
            await obligations.clearsMade(for: "w")
            await session.engine.drawn()
        }

        func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
            await session.engine.settled()
            clock.expectWait(.milliseconds(300), sourceLocation: sourceLocation)
        }
    }

    /// Marking one passage of several as read changes the count and not
    /// whether anything is left to read, which is all the editor's toolbar
    /// asks: a view that asks only that is not drawn until the last goes.
    @Test func whetherAnythingIsLeftChangesOnlyWithTheLast() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampWritingReviewStore(rootURL: root)
        let new = "One deux three.\n\nFour cinq six."
        try store.save(LampWritingReview(writingID: "w").markingAssistantChange(
            from: "One two three.\n\nFour five six.", to: new
        ))
        let fixture = Fixture(root)
        let session = fixture.session
        await fixture.start(new)
        #expect(session.count == 2)
        #expect(session.hasMarks)
        final class Told { var times = 0 }
        let told = Told()
        func watch() {
            withObservationTracking { _ = session.hasMarks } onChange: { told.times += 1 }
        }
        watch()
        session.clear(range: (new as NSString).range(of: "deux"))
        await fixture.finish()
        #expect(session.count == 1)
        #expect(told.times == 0, "marking one of two as read was news to a view asking whether any are left")
        #expect(session.hasMarks)
        session.clear(range: (new as NSString).range(of: "cinq"))
        await fixture.finish()
        #expect(session.count == 0)
        #expect(!session.hasMarks)
        #expect(told.times == 1)
    }

    /// A writer's edits kept as a copy, because a newer version came in,
    /// take their restores with them: written into the copy's marks by the
    /// same write that files them, worked out afresh by every pass of the
    /// keep, so a pass filing the copy again (typing went on, the copy was
    /// made anew, a failed pass was tried again) records each restore once,
    /// against its own text. Fable's design, after six rounds in which a
    /// restore moved to the copy was lost or left owed.
    @Test func aKeptCopyRecordsItsRestoresOnceEveryPass() throws {
        let old = "The quick brown fox jumps.\n\nAnd the slow dog sleeps."
        let new = "The fast red fox jumps.\n\nAnd the sleepy dog rests."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        // The first marked passage, in the first paragraph; the second
        // paragraph's marks are left alone.
        let first = try #require(review.located(in: new).first?.id)
        guard case .plan(let plan) = review.restoring(marks: [first], in: new) else {
            Issue.record("the first passage can be put back")
            return
        }
        let held = plan.applied(to: new)
        let owed = WritingReviewSession.OwedRestore(
            restore: WritingReviewSession.PageRestore(base: new, restored: held, plan: plan), held: held
        )
        func pass(_ record: LampWritingReview, saved: String, as copy: String = "copy")
            -> (record: LampWritingReview?, waiting: [WritingReviewSession.OwedRestore], dormant: [UUID: Set<UUID>]) {
            WritingReviewSession.keptCopyRecord(
                of: record, as: copy, saved: saved, current: saved, text: saved, proseTexts: [new], known: [new],
                relinked: { $0 }, restores: [owed]
            )
        }
        func restored(_ record: LampWritingReview?) -> Int {
            record?.restorations.filter { $0.markID == first }.count ?? 0
        }

        // A pass, and a later one after more typing: each records it once,
        // and keeps the other passage marked.
        let once = pass(review, saved: held)
        let typed = held + "\n\nMore."
        let again = pass(review, saved: typed)
        #expect(restored(once.record) == 1 && restored(again.record) == 1)
        #expect(once.waiting.isEmpty && again.waiting.isEmpty)
        #expect(once.record?.writingID == "copy")
        let still = once.record?.highlightedRanges(in: held).map { (held as NSString).substring(with: $0) } ?? []
        #expect(still.contains { $0.contains("sleepy") } && !still.contains { $0.contains("fast") })

        // Made anew under another id: that copy records it too.
        #expect(restored(pass(review, saved: held, as: "another").record) == 1)

        // Already written down for the writing itself: not recorded twice,
        // which would mark the words it put back a second time.
        let recordedHere = review.restoringWording(plan, from: new, to: held, only: [first], carryingFrom: [new])
        let carriedOn = pass(recordedHere, saved: held).record
        #expect(restored(carriedOn) == 1)
        #expect(carriedOn?.marks.count == once.record?.marks.count)

        // Undone before the copy was saved: the copy's text does not hold
        // it, so nothing is recorded and nothing waits.
        let undone = pass(review, saved: new)
        #expect(restored(undone.record) == 0 && undone.waiting.isEmpty)
        // And it is said to be undone, so the keep lets it go for its
        // remaining passes: words pasted back later are not a redo.
        let undoneAsKept = WritingReviewSession.keptCopyRecord(
            of: review, as: "copy", saved: new, current: new, text: new, proseTexts: [new], known: [new],
            relinked: { $0 }, restores: [owed]
        )
        #expect(undoneAsKept.dormant[owed.id] == [first])
        // Undone in what the pass saved, but redone by the time the save was
        // done: it waits for a save that holds it, as the writing's does,
        // and is not let go.
        let redone = WritingReviewSession.keptCopyRecord(
            of: review, as: "copy", saved: new, current: held, text: new, proseTexts: [new], known: [new],
            relinked: { $0 }, restores: [owed]
        )
        #expect(redone.dormant.isEmpty)
        #expect(redone.waiting.contains { $0.id == owed.id && $0.pendingMarks.contains(first) })
    }

    /// From Codex's review of the kept copy's record: words a restore puts
    /// back that the writer had not read are marked again, and every pass
    /// gives that mark the same id, so a copy synced between passes and
    /// cleared elsewhere does not come back unread. And a restore the
    /// writing recorded for itself since it was asked still reaches a copy
    /// left with no marks at all.
    @Test func aKeptCopyMarksRestoredUnreadWordsAlikeEveryPass() throws {
        let first = "The cat sat."
        let second = "The dog sat."
        let third = "The bird sat."
        // The assistant's two turns: the second replaced words the writer
        // had not read yet, so putting them back marks them again.
        let review = LampWritingReview(writingID: "w")
            .markingAssistantChange(from: first, to: second)
            .markingAssistantChange(from: second, to: third)
        let latest = try #require(review.located(in: third).first { located in
            located.ranges.contains { (third as NSString).substring(with: $0).contains("bird") }
        }?.id)
        guard case .plan(let plan) = review.restoring(marks: [latest], in: third) else {
            Issue.record("the second turn's passage can be put back")
            return
        }
        let held = plan.applied(to: third)
        #expect(held == second)
        let owed = WritingReviewSession.OwedRestore(
            restore: WritingReviewSession.PageRestore(base: third, restored: held, plan: plan), held: held
        )
        func pass(_ record: LampWritingReview, saved: String) -> LampWritingReview? {
            WritingReviewSession.keptCopyRecord(
                of: record, as: "copy", saved: saved, current: saved, text: saved, proseTexts: [third], known: [third],
                relinked: { $0 }, restores: [owed]
            ).record
        }
        let once = try #require(pass(review, saved: held))
        let again = try #require(pass(review, saved: held + " More."))
        let marked = once.highlightedRanges(in: held).map { (held as NSString).substring(with: $0) }
        #expect(marked.contains { $0.contains("dog") })
        #expect(Set(once.marks.map(\.id)) == Set(again.marks.map(\.id)))

        let filed = Set(once.marks.map(\.id)).subtracting(review.marks.map(\.id))
        #expect(!filed.isEmpty)
        func next(_ record: LampWritingReview, filed earlier: LampWritingReview?, saved: String,
                  restores: [WritingReviewSession.OwedRestore]) -> LampWritingReview? {
            WritingReviewSession.keptCopyRecord(
                of: record, filed: earlier, as: "copy", saved: saved, current: saved, text: saved,
                proseTexts: [third], known: [third, held], relinked: { $0 }, restores: restores
            ).record
        }
        func retires(_ r: LampWritingReview?) -> Bool { filed.isSubset(of: Set(r?.retired.map(\.id) ?? [])) }
        func marks(_ r: LampWritingReview?) -> Bool { r?.marks.contains { filed.contains($0.id) } == true }

        // Marked All as Reviewed while the keep ran, after a pass filed the
        // mark: the next pass retires it, as Mark All retires every mark in
        // the writing, so a copy synced with the earlier pass lets it go.
        var readAll = owed
        readAll.cleared = true
        readAll.clearedAll = true
        let afterClear = next(review, filed: once, saved: held, restores: [readAll])
        #expect(retires(afterClear) && !marks(afterClear))

        // A clear of some other passage leaves it: the writing's own save had
        // recorded the restore by then, and that clear does not touch it.
        var readOne = owed
        readOne.cleared = true
        let afterOther = next(review, filed: once, saved: held, restores: [readOne])
        #expect(!retires(afterOther) && marks(afterOther))

        // A selection over the restored words marked as reviewed: worked out
        // at the clear, from the restore itself, it reads the mark the
        // restore makes again, and a pass after one filed it retires it, as
        // the writing's own record, holding that mark, would clear it.
        let dog = (held as NSString).range(of: "dog")
        let reading = try #require(WritingReviewSession.remarksRead(by: dog, in: held, of: owed))
        #expect(reading.whole == filed)
        var readThere = owed
        readThere.cleared = true
        readThere.remarksRead = reading.whole
        readThere.remarkClearances = reading.parts
        let afterSelection = next(review, filed: once, saved: held, restores: [readThere])
        #expect(retires(afterSelection) && !marks(afterSelection))
        // Read in a later text, typed into elsewhere, it is the same mark.
        let typedOn = held + " And more."
        #expect(WritingReviewSession.remarksRead(by: dog, in: typedOn, of: owed)?.whole == filed)
        // A selection elsewhere reads none of it, and the mark stays.
        let elsewhere = (typedOn as NSString).range(of: "more")
        #expect(WritingReviewSession.remarksRead(by: elsewhere, in: typedOn, of: owed) == nil)
        // An earlier restore of the same words, cleared and then undone, so
        // a save left it nothing owed but its reading: a later restore of
        // them makes a mark of the same id, which that reading has no claim
        // on, and it stays unread.
        var earlier = owed.pending([])
        earlier.cleared = true
        earlier.remarksRead = reading.whole
        let alongside = next(review, filed: once, saved: held, restores: [earlier, owed])
        #expect(!retires(alongside) && marks(alongside))
        // Nothing a clear read is retired where no pass filed it.
        #expect(!retires(next(review, filed: nil, saved: third, restores: [readThere])))
        // And a mark the writing gains after the clear, over the words it
        // covered, is the writing's to decide: the clear's result names only
        // the restore's own marks, so the pass leaves it.
        let gained = once.markingAssistantChange(from: held, to: "The dog stood.")
        let gainedIDs = Set(gained.marks.map(\.id)).subtracting(once.marks.map(\.id))
        let afterGain = next(gained, filed: once, saved: "The dog stood.", restores: [readThere])
        #expect(!gainedIDs.isEmpty && gainedIDs.isDisjoint(with: Set(afterGain?.retired.map(\.id) ?? [])))

        // Another device's recording reached the writing first, its mark
        // standing there: Mark All retires it all the same.
        let recordedElsewhere = review.restoringWording(plan, from: third, to: held, carryingFrom: [third])
        #expect(!Set(recordedElsewhere.marks.map(\.id)).isDisjoint(with: filed))
        let overThat = next(recordedElsewhere, filed: nil, saved: held, restores: [readAll])
        #expect(retires(overThat) && !marks(overThat))

        // Where nothing else is left to file, every mark read and this
        // restore not proved by the copy's text: the retirement is still
        // filed, not dropped with an empty record.
        let onlyTheClear = next(review.clearingAll(), filed: once, saved: third, restores: [readAll])
        #expect(retires(onlyTheClear))

        // Nothing retires a mark no pass filed: cleared and then undone
        // before any pass, the restore is only let go, as the writing's save
        // lets it go, and a later restore of the same words is marked.
        let neverFiled = next(review, filed: nil, saved: third, restores: [readAll])
        #expect(!retires(neverFiled))
        var hollow = readAll.pending([])
        hollow.clearedAll = true
        let later = next(review, filed: nil, saved: held, restores: [hollow, owed])
        #expect(!retires(later) && marks(later))
        // But one the keep let go after a pass filed its mark goes on
        // retiring it, under Mark All.
        var letGoHere = hollow
        letGoHere.keptLetGo = Set(plan.marks)
        #expect(retires(next(review, filed: once, saved: third, restores: [letGoHere])))

        // And restorations older than core keeps are not carried back in.
        var old = review
        old.restorations = [LampWritingReview.Restoration(
            markID: UUID(), turnID: nil, restored: "x", discarded: "y",
            restoredAt: Date().addingTimeInterval(-LampWritingReview.restorationWindow - 60)
        )]
        let pruned = next(old, filed: once, saved: held, restores: [owed])
        #expect(pruned?.restorations.allSatisfy { Date().timeIntervalSince($0.restoredAt) < LampWritingReview.restorationWindow } == true)

        // And with no restore owed at all, the writer having read every mark
        // while the keep ran: the record of that reading is filed.
        let everyMarkRead = review.clearingAll()
        #expect(everyMarkRead.marks.isEmpty && everyMarkRead.restorations.isEmpty && !everyMarkRead.retired.isEmpty)
        let readCopy = WritingReviewSession.keptCopyRecord(
            of: everyMarkRead, as: "copy", saved: third, current: third, text: third, proseTexts: [third], known: [third],
            relinked: { $0 }, restores: []
        ).record
        #expect(readCopy != nil)
        #expect(Set(everyMarkRead.retired.map(\.id)).isSubset(of: Set(readCopy?.retired.map(\.id) ?? [])))

        // Only the restored passage was marked, and the writing recorded
        // the restore itself in between: the copy still gets the record.
        let only = LampWritingReview(writingID: "w").markingAssistantChange(from: "One two.", to: "One alpha two.")
        let alpha = try #require(only.located(in: "One alpha two.").first?.id)
        guard case .plan(let deletion) = only.restoring(marks: [alpha], in: "One alpha two.") else {
            Issue.record("the insertion can be taken back out")
            return
        }
        let putBack = deletion.applied(to: "One alpha two.")
        let recorded = only.restoringWording(deletion, from: "One alpha two.", to: putBack, carryingFrom: ["One alpha two."])
        let owedDeletion = WritingReviewSession.OwedRestore(
            restore: WritingReviewSession.PageRestore(base: "One alpha two.", restored: putBack, plan: deletion), held: putBack
        )
        let copy = WritingReviewSession.keptCopyRecord(
            of: recorded, as: "copy", saved: putBack, current: putBack, text: putBack, proseTexts: ["One alpha two."],
            known: ["One alpha two."], relinked: { $0 }, restores: [owedDeletion]
        ).record
        #expect(copy?.restorations.contains { $0.markID == alpha } == true)
    }

    /// Each pass of a keep adds to the record the last one filed, as each
    /// save of the writing adds to its record: a restore one pass recorded
    /// stays recorded, and its mark retired, after the writer undoes it and
    /// a later pass saves the undone words, as two saves of the writing
    /// would leave it. And no pass drops what an earlier one filed: the
    /// earlier record joined into the later changes nothing.
    @Test func aKeptCopyAddsToWhatEarlierPassesFiled() throws {
        let first = "The cat sat."
        let second = "The dog sat."
        let third = "The bird sat."
        let review = LampWritingReview(writingID: "w")
            .markingAssistantChange(from: first, to: second)
            .markingAssistantChange(from: second, to: third)
        let latest = try #require(review.located(in: third).first { located in
            located.ranges.contains { (third as NSString).substring(with: $0).contains("bird") }
        }?.id)
        guard case .plan(let plan) = review.restoring(marks: [latest], in: third) else {
            Issue.record("the second turn's passage can be put back")
            return
        }
        let held = plan.applied(to: third)
        let owed = WritingReviewSession.OwedRestore(
            restore: WritingReviewSession.PageRestore(base: third, restored: held, plan: plan), held: held
        )
        func pass(filed: LampWritingReview?, saved: String) -> LampWritingReview? {
            WritingReviewSession.keptCopyRecord(
                of: review, filed: filed, as: "copy", saved: saved, current: saved, text: saved,
                proseTexts: [third], known: [third] + (filed == nil ? [] : [held]),
                relinked: { $0 }, restores: [owed]
            ).record
        }
        let once = try #require(pass(filed: nil, saved: held))
        #expect(once.restorations.contains { $0.markID == latest })

        // Undone, and the next pass saves the undone words.
        let undone = try #require(pass(filed: once, saved: third))
        #expect(undone.restorations.contains { $0.markID == latest })
        #expect(undone.retired.contains { $0.id == latest })
        #expect(!undone.marks.contains { $0.id == latest })
        // Nothing the first pass filed is dropped by the second: joining the
        // first's record into it adds no mark, retirement, restoration or
        // clearance it does not hold. (Which of two retirements' times a join
        // keeps is no part of that.)
        func holds(_ r: LampWritingReview) -> [String] {
            [
                r.marks.map { "\($0.id) v\($0.version)" }.sorted().joined(separator: ","),
                r.retired.map(\.id.uuidString).sorted().joined(separator: ","),
                r.restorations.map(\.markID.uuidString).sorted().joined(separator: ","),
                r.clearances.map(\.id.uuidString).sorted().joined(separator: ","),
            ]
        }
        #expect(holds(undone.merged(with: once)) == holds(undone))

        // And a pass that types on adds to the first likewise.
        let typed = try #require(pass(filed: once, saved: held + " More."))
        #expect(holds(typed.merged(with: once)) == holds(typed))
    }

    /// From Codex's review: a clear of part of a restore's words, worked out
    /// in the writing's own text, is rewritten into the copy's picture links
    /// before it is filed there, words, context and place, so it lands where
    /// the copy's own marks do.
    @Test func aPartClearanceIsRelinkedForTheCopy() {
        let held = "![p](lamp-media://W/p) dog dog"
        let second = (held as NSString).range(of: "dog", options: .backwards)
        let piece = LampWritingReview.Piece(
            text: "dog", before: "![p](lamp-media://W/p) dog ", after: "",
            hint: second.location, anchoredIn: LampWritingReview.digest(of: held)
        )
        let clearance = LampWritingReview.Clearance(markID: UUID(), pieces: [piece], clearedAt: Date())
        let relink: (String) -> String = { $0.replacingOccurrences(of: "lamp-media://W/", with: "lamp-media://copy-id/") }
        let moved = WritingReviewSession.relinked(clearance, from: held, by: relink)
        let target = relink(held)
        let p = moved.pieces[0]
        #expect(p.text == "dog" && p.before == "![p](lamp-media://copy-id/p) dog ")
        #expect(p.hint == (target as NSString).range(of: "dog", options: .backwards).location)
        #expect(p.anchoredIn == LampWritingReview.digest(of: target))
        #expect(moved.id == clearance.id && moved.markID == clearance.markID)
    }

    /// What `.lamp/editor.md` tells a Terminal agent: the passages still
    /// marked, that nothing is once the writer clears them, and that
    /// nothing is when no mark was ever made.
    @Test func theAgentIsToldWhatIsMarkedAsItIsDrawn() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let new = "One deux three.\n\nFour five six."
        try LampWritingReviewStore(rootURL: root).save(LampWritingReview(writingID: "w").markingAssistantChange(
            from: "One two three.\n\nFour five six.", to: new
        ))
        let fixture = Fixture(root)
        let session = fixture.session
        await fixture.start(new)
        #expect(session.agentNote?.contains("- \"deux\"") == true)
        session.clearAll()
        await fixture.finish()
        #expect(session.agentNote?.contains("Everything in the writing has been read and cleared") == true)

        let empty = Fixture(root)
        let unmarked = empty.session
        await empty.start("Mine.", id: "never-marked")
        #expect(unmarked.agentNote?.contains("Everything in the writing has been read and cleared") == true)
    }

    /// A marks file that cannot be read leaves the agent told marks are on
    /// but unread, never nothing (which it is told means off) nor that
    /// everything has been read.
    @Test func marksThatCannotBeReadAreSaidToBeUnread() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        try LampWritingReviewStore(rootURL: root).save(
            LampWritingReview(writingID: "w").markingAssistantChange(from: "a b", to: "a c")
        )
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath } ?? []
        #expect(files.count == 1)
        for file in files { try Data("not a review".utf8).write(to: file) }
        let fixture = Fixture(root)
        let session = fixture.session
        await fixture.start("a c", betweenPolls: [{
            #expect(session.agentNote != nil)
        }])
        #expect(session.agentNote == WritingChatTurns.unreadReviewNote)
        // A draw before any read, as a rejection from the page asks for,
        // still says unread rather than that nothing is marked.
        session.marksRejected()
        await fixture.settle()
        #expect(session.agentNote == WritingChatTurns.unreadReviewNote)
    }

    /// Read once, then unreadable: the agent is told the marks are unread,
    /// not the last note read, until a read succeeds again.
    @Test func marksThatBecomeUnreadableAreSaidToBeUnread() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        try LampWritingReviewStore(rootURL: root).save(
            LampWritingReview(writingID: "w").markingAssistantChange(from: "a b", to: "a c")
        )
        let fixture = Fixture(root)
        let session = fixture.session
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath } ?? []
        let saved = try files.map { ($0, try Data(contentsOf: $0)) }
        await fixture.start("a c", betweenPolls: [
            {
                #expect(session.agentNote?.contains("- \"c\"") == true)
                for file in files { try Data("not a review".utf8).write(to: file) }
            },
            {
                #expect(session.agentNote == WritingChatTurns.unreadReviewNote)
                session.marksRejected()
                await fixture.settle()
                #expect(session.agentNote == WritingChatTurns.unreadReviewNote, "a draw meanwhile still says unread")
                for (file, data) in saved { try data.write(to: file) }
            }
        ])
        #expect(session.agentNote?.contains("- \"c\"") == true)
    }

    @Test func turnedOffNothingIsShown() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        try LampWritingReviewStore(rootURL: root).save(
            LampWritingReview(writingID: "w").markingAssistantChange(from: "a b", to: "a c")
        )
        let fixture = Fixture(root)
        let session = fixture.session
        var sent: [String?] = []
        session.onMarksChanged = { marked, _ in sent.append(marked) }
        await session.follow(writingID: "w", text: "a c", libraryRootURL: root, isShown: false)
        #expect(session.count == 0)
        #expect(sent == [nil])
        #expect(session.agentNote == nil, "the agent is told nothing of marks that are off")
        // A rejection the page sends after marks went off draws again, and
        // still says nothing.
        session.marksRejected()
        await fixture.settle()
        #expect(session.agentNote == nil)
    }

    /// An undo and its redo can each take the marks off the page with the
    /// text the same: each is answered with the marks. A refusal of one
    /// text is answered once, and only it warns.
    @Test func eachStaleReportIsAnsweredWhereARefusalIsAnsweredOnce() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "One deux three."
        try LampWritingReviewStore(rootURL: root).save(
            LampWritingReview(writingID: "w").markingAssistantChange(from: "One two three.", to: text)
        )
        let fixture = Fixture(root)
        let session = fixture.session
        var sent = 0
        session.onMarksChanged = { _, _ in sent += 1 }
        await fixture.start(text)
        #expect(session.count == 1 && sent > 0)

        let before = sent
        session.marksStale()
        await fixture.settle()
        #expect(sent == before + 1)
        session.marksStale()
        await fixture.settle()
        #expect(sent == before + 2)
        #expect(!session.isUnshown, "an undo is not a refusal")

        session.marksRejected()
        await fixture.settle()
        #expect(sent == before + 3)
        session.marksRejected()
        await session.engine.settled()
        #expect(fixture.clock.registered == [.seconds(1)] + Array(repeating: .milliseconds(300), count: 3))
        #expect(sent == before + 3, "the same text refused again is not sent again")
        #expect(session.isUnshown)
    }

    @Test func aClearReadsOnlyRestoresOwedAtThePress() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let work = LampWritingReviewWork()
        let fixture = Fixture(root, work: work)
        let key = WritingReviewKey(writingID: "w", document: "notes.md")
        let held = "The dog sat."
        let base = "The bird sat."
        let review = LampWritingReview(writingID: "w", document: key.document)
            .markingAssistantChange(from: "The cat sat.", to: held)
            .markingAssistantChange(from: held, to: base)
        let plan = try #require(review.restorePlan(for: (base as NSString).range(of: "bird"), in: base))
        let restore = WritingReviewSession.PageRestore(base: base, restored: held, plan: plan)
        func owe() {
            var owed = WritingReviewSession.OwedRestore(restore: restore, held: held)
            owed.document = key.document
            fixture.obligations.owe(owed, for: "w")
        }
        await fixture.start(held, document: key.document)
        let reservation = work.reserve()
        defer { reservation.giveUp() }
        owe()
        fixture.session.clear(range: (held as NSString).range(of: "dog"))
        #expect(fixture.obligations.owing(for: key).map(\.cleared) == [true])
        owe()
        fixture.session.clearAll()
        owe()
        let counts = fixture.obligations.clears(for: "w")
        #expect(counts.asked == 2 && counts.made == 0)
        reservation.giveUp()
        await fixture.finish()
        let disk = WritingReviewObligations(fileURL: root.appendingPathComponent("owed.json"))
        let owed = disk.owing(for: key)
        #expect(owed.map(\.cleared) == [true, true, false])
        #expect(owed.map { $0.clearedAll == true } == [true, true, false])
        #expect(owed.map { !($0.remarksRead ?? []).isEmpty } == [true, false, false])
    }

    // The byte key is Data("w".utf8). Keep the old field names literal.
    private static let json = """
        ["dw==", [{"id":"00000000-0000-0000-0000-000000000001",
        "held":"dog","bodyCommitted":true,"cleared":false,
        "restore":{"base":"cat","restored":"dog","plan":{"edits":[{
        "markID":"00000000-0000-0000-0000-000000000002","location":0,"length":3,
        "replacement":"dog","discarded":"cat","unread":false}]}}}]]
        """

    /// A test's library has none, and must find nothing of the owner's.
    @Test func whatThisMacKeepsOfAWritingIsInTheLibrarysOwnSupportFolder() throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let temporary = TemporaryDefaults("lamp.support.")
        defer { temporary.remove() }
        func model(_ support: URL?) -> LibraryModel {
            LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults, agentApplicationSupportURL: support)
        }
        let key = WritingReviewKey(writingID: "w")
        for support in [nil, root.appendingPathComponent("Support", isDirectory: true)] {
            let made = model(support)
            #expect(WritingChatTurns.reconciler(writingID: "w", workspace: root, libraryModel: made).applicationSupportURL == support)
            #expect(made.reviewObligations.owing(for: key).isEmpty)
            guard let support else { continue }
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let file = support.appendingPathComponent("owed-restores.json")
            try Data(Self.json.utf8).write(to: file)
            let kept = model(support).reviewObligations
            let owed = try #require(kept.owing(for: key).first)
            kept.settled(owed.id, for: "w")
            #expect(WritingReviewObligations(fileURL: file).owing(for: key).isEmpty)
        }
    }

    @Test func anObligationWrittenBeforeTheMoveStillDecodes() throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("owed.json")
        try Data(Self.json.utf8).write(to: file)
        let obligations = WritingReviewObligations(fileURL: file)
        let owed = try #require(obligations.owing(for: WritingReviewKey(writingID: "w")).first)
        #expect(owed.restore.base == "cat")
        #expect(owed.restore.restored == "dog")
        #expect(owed.restore.plan.applied(to: owed.restore.base) == owed.held)
        #expect(owed.bodyCommitted)
    }

    @Test func aPageAskingBeforeFollowGetsAnEmptyAnswer() throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = Fixture(root).session
        var replies = 0
        session.onMarksChanged = { [weak session] marked, changes in
            replies += 1
            #expect(marked == nil && changes.isEmpty && session?.markedKey == nil)
        }
        session.clear(markedMarkdown: "Elsewhere")
        #expect(replies == 1)
    }

    @Test func lateAnswersForAnotherDocumentLeaveThePageAlone() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = Fixture(root)
        let session = fixture.session
        let store = LampWritingReviewStore(rootURL: root)
        let text = "The dog sat."
        let other = WritingReviewKey(writingID: "w", document: "outline.md")
        let current = WritingReviewKey(writingID: "w", document: "notes.md")
        for key in [other, current] {
            try store.save(LampWritingReview(writingID: "w", document: key.document)
                .markingAssistantChange(from: "The cat sat.", to: text))
        }
        await fixture.start(text, document: other.document)
        let marked = try #require(session.markedMarkdown)
        let sentFor = try #require(session.markedKey)
        #expect(sentFor == other)
        session.onMarksChanged = { [weak session] _, _ in #expect(session?.markedKey == current) }
        await fixture.start(text, document: current.document)
        session.marksRejected(askedIn: sentFor)
        session.marksPartlyDrawn(askedIn: sentFor, drawn: 1)
        #expect(!session.isUnshown && !session.isPartlyShown)
        session.marksPartlyDrawn(askedIn: current, drawn: 1)
        session.marksDrawn(askedIn: sentFor)
        #expect(session.isUnshown && session.isPartlyShown)
        session.marksStale(askedIn: sentFor)
        session.clear(markedMarkdown: marked, pageText: text, askedIn: sentFor)
        await fixture.finish()
        await session.engine.settled()
        #expect(fixture.clock.registered == [.seconds(1), .seconds(1)])
        #expect(fixture.obligations.clears(for: "w").asked == 0)
        #expect(session.count == 1)
        #expect(session.markedKey == current)
    }

    @Test func partialWarningsAndThePagePayloadSurviveTyping() async throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = Fixture(root)
        let session = fixture.session
        let text = "One deux three.\n\nFour cinq six."
        try LampWritingReviewStore(rootURL: root).save(LampWritingReview(writingID: "w")
            .markingAssistantChange(from: "One two three.\n\nFour five six.", to: text))
        await fixture.start(text)
        let marked = try #require(session.markedMarkdown)
        let changes = session.markedChanges
        session.marksPartlyDrawn(drawn: 1)
        session.textChanged(text + " More.")
        await fixture.settle()
        #expect(session.isUnshown && session.isPartlyShown)
        #expect(session.markedMarkdown == marked && session.markedChanges == changes)
        session.marksDrawn()
        #expect(!session.isUnshown && !session.isPartlyShown)
        session.marksPartlyDrawn(drawn: 0)
        session.textChanged(text)
        await fixture.settle()
        #expect(session.isUnshown && !session.isPartlyShown)
        session.clearAll()
        await fixture.finish()
        #expect(!session.isUnshown && !session.isPartlyShown)
    }

    // MARK: - Owed records, retried

    /// The way out retries owed records twice, once at once and once the
    /// page's text is in. The second must not write a record the first is
    /// still writing: the same restore twice in a full history pushes an
    /// unrelated one out. A write that fails is tried again by the next.
    @Test func aRestoreWhoseRecordIsBeingWrittenIsNotWrittenAgain() throws {
        let obligations = WritingReviewObligations(
            fileURL: try library().appendingPathComponent("owed-restores.json")
        )
        let old = "The quick brown fox jumps."
        let new = "The fast red fox jumps."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        let mark = try #require(review.located(in: new).first?.id)
        guard case .plan(let plan) = review.restoring(marks: [mark], in: new) else {
            Issue.record("the passage can be put back")
            return
        }
        let held = plan.applied(to: new)
        var owed = WritingReviewSession.OwedRestore(
            restore: WritingReviewSession.PageRestore(base: new, restored: held, plan: plan), held: held
        )
        owed.bodyCommitted = true
        obligations.owe(owed, for: "w")
        let key = WritingReviewKey(writingID: "w")
        var writes: [(Bool) -> Void] = []
        func retry() { obligations.retryCommitted(for: key) { _, done in writes.append(done) } }

        retry()
        retry()
        #expect(writes.count == 1, "the first write has not answered")

        writes[0](false)
        retry()
        #expect(writes.count == 2, "the first write failed, so the restore is still owed")

        writes[1](true)
        #expect(obligations.owing(for: key).isEmpty, "written, so settled")
        retry()
        #expect(writes.count == 2)
    }

    /// Two saves close together each take the same owed restore, and the
    /// later one's settle waits for the earlier's. By then the earlier may
    /// have written it down, whole or in part: the later records only what
    /// is still owed, and nothing of one settled. A write already being made
    /// is not made again.
    @Test func aSettleRecordsOnlyWhatIsStillOwedOnceTheEarlierOneLands() throws {
        let obligations = WritingReviewObligations(
            fileURL: try library().appendingPathComponent("owed-restores.json")
        )
        let old = "The quick brown fox jumps."
        let new = "The fast red fox jumps."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        let mark = try #require(review.located(in: new).first?.id)
        guard case .plan(let plan) = review.restoring(marks: [mark], in: new) else {
            Issue.record("the passage can be put back")
            return
        }
        let held = plan.applied(to: new)
        let restore = WritingReviewSession.PageRestore(base: new, restored: held, plan: plan)
        let key = WritingReviewKey(writingID: "w")
        let left = UUID()

        // Written down in part by the earlier settle.
        let partly = WritingReviewSession.OwedRestore(restore: restore, held: held)
            .pending([mark, left])
        obligations.owe(partly, for: "w")
        let takenPartly = try #require(obligations.owing(for: key).first { $0.id == partly.id })
        let earlier = try #require(obligations.takeForWriting(takenPartly, for: key))
        #expect(
            obligations.takeForWriting(takenPartly, for: key) == nil,
            "its record is being written"
        )
        obligations.stillOwed(earlier.pending([left]), for: "w")
        obligations.wrote(earlier.id)
        let later = try #require(obligations.takeForWriting(takenPartly, for: key))
        #expect(later.pendingMarks == [left], "only the passage the earlier settle left owed")
        obligations.wrote(later.id)

        // Written down whole by the earlier settle.
        let whole = WritingReviewSession.OwedRestore(restore: restore, held: held)
        obligations.owe(whole, for: "w")
        let takenWhole = try #require(obligations.owing(for: key).first { $0.id == whole.id })
        _ = try #require(obligations.takeForWriting(takenWhole, for: key))
        obligations.settled(whole.id, for: "w")
        obligations.wrote(whole.id)
        #expect(obligations.takeForWriting(takenWhole, for: key) == nil, "settled, so nothing is left to record")
    }
}
