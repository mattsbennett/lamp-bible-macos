import Foundation
import LampBibleMacSupport
import LampCore
import Testing
@testable import LampBibleMac

/// What a writing turn is sent with, wherever it is asked from.
@MainActor
struct WritingChatTurnsTests {
    private let focus = WritingEditorFocus(
        documentPath: "draft.md", documentName: "Draft", isVisual: true,
        selectedText: nil, selectedLines: nil
    )

    private func note(_ review: LampWritingReview?, in writing: String, known: [String] = []) -> String? {
        WritingChatTurns.reviewNote(review, marksAreOn: true, in: writing, known: known)
    }

    @Test func withoutMarksAMessageIsSentAsItAlwaysWas() {
        let off = WritingChatTurns.reviewNote(
            LampWritingReview(writingID: "w").markingAssistantChange(from: "a b", to: "a c"),
            marksAreOn: false, in: "a c", known: []
        )
        #expect(off == nil)
        let prompt = WritingChatTurns.prompt(for: "Tighten this.", focus: focus, note: off)
        #expect(prompt == focus.prompt(for: "Tighten this."))
    }

    /// The agent is told no note means marks are off, so a review that
    /// could not be read says so rather than saying nothing.
    @Test func marksThatCouldNotBeReadAreSaidToBeUnread() {
        #expect(note(nil, in: "Text.") == WritingChatTurns.unreadReviewNote)
    }

    /// Typing into a mark before the save that carries it splits the mark's
    /// words: the note carries the stored marks into the draft, as the
    /// editor draws them, rather than looking for the words as they were.
    @Test func aMarkTypedIntoBeforeASaveIsStillSaid() {
        let before = "Start. Alpha beta gamma. End."
        let marked = LampWritingReview(writingID: "w").markingAssistantChange(from: "Start. End.", to: before)
        let typed = "Start. Alpha mine beta gamma. End."
        let said = note(marked, in: typed, known: [before]) ?? ""
        #expect(!said.contains("Everything in the writing has been read and cleared"))
        #expect(said.contains("Alpha"))
    }

    @Test func theAgentIsToldWhatIsStillMarkedAndToLeaveTheRest() {
        let old = "One two three.\n\nFour five six."
        let new = "One deux three.\n\nFour five six."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        let prompt = WritingChatTurns.prompt(for: "Tighten this.", focus: focus, note: note(review, in: new))
        #expect(prompt.hasPrefix(focus.contextText))
        #expect(prompt.contains("- \"deux\""))
        #expect(prompt.contains("Everything else has been read and cleared"))
        #expect(prompt.hasSuffix("The user's message:\nTighten this."))
    }

    /// A change the writer put back leaves no mark — the passage is theirs
    /// again, and read — so nothing but this tells the assistant about it,
    /// and without it the same change comes back every turn.
    @Test func theAgentIsToldWhatTheWriterPutBack() throws {
        let old = "The quick brown fox jumps."
        let new = "The slow red fox jumps."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        let plan = try #require(review.restorePlan(for: NSRange(location: 0, length: (new as NSString).length), in: new))
        let put = review.restoringWording(plan, from: new, to: old)
        #expect(put.marks.isEmpty, "nothing is marked: the passage is the writer's again")
        let note = try #require(note(put, in: old))
        #expect(note.contains("put their own wording back"))
        #expect(note.contains("quick brown"))
        #expect(note.contains("slow red"))
    }

    @Test func whatTheWriterPutBackIsSaidEvenWithNothingMarked() throws {
        var review = LampWritingReview(writingID: "w")
        review.restorations = [
            .init(markID: UUID(), turnID: nil, restored: "mine", discarded: "yours", restoredAt: Date()),
        ]
        let note = try #require(note(review, in: "mine stands here"))
        #expect(note.contains("Everything in the writing has been read and cleared"))
        #expect(note.contains("\"mine\" again, in place of your \"yours\""))
    }

    @Test func wordsTakenBackOutAndWordsPutBackReadDifferently() throws {
        let takenOut = WritingChatTurns.restorationLines([
            .init(markID: UUID(), turnID: nil, restored: "", discarded: "your sentence", restoredAt: Date()),
        ])
        #expect(takenOut?.contains("took out \"your sentence\", which you had put in") == true)
        let putBack = WritingChatTurns.restorationLines([
            .init(markID: UUID(), turnID: nil, restored: "my sentence", discarded: "", restoredAt: Date()),
        ])
        #expect(putBack?.contains("put \"my sentence\" back, which you had taken out") == true)
        #expect(WritingChatTurns.restorationLines([]) == nil)
    }

    @Test func aLongListOfRestorationsIsCut() throws {
        let many: [LampWritingReview.Restoration] = (0..<WritingChatTurns.restorationLimit + 4).map {
            .init(
                markID: UUID(), turnID: nil, restored: "back \($0)", discarded: "gone \($0)",
                restoredAt: Date().addingTimeInterval(-Double($0))
            )
        }
        let lines = try #require(WritingChatTurns.restorationLines(many))
        #expect(lines.contains("and 4 more"))
        // The newest are the ones that matter: they are what the assistant
        // would otherwise do again on this very turn.
        #expect(lines.contains("back 0"))
        #expect(!lines.contains("back \(WritingChatTurns.restorationLimit + 3)"))
    }

    @Test func aReviewWithEverythingClearedSaysSo() {
        let review = LampWritingReview(writingID: "w")
            .markingAssistantChange(from: "a b", to: "a c")
            .clearingAll()
        let note = note(review, in: "a c")
        #expect(note?.contains("Everything in the writing has been read and cleared") == true)
    }

    @Test func aLongListOfMarksIsCut() {
        var old = ""
        var new = ""
        for index in 0..<30 {
            old += "Line \(index) old.\n\n"
            new += "Line \(index) new.\n\n"
        }
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        let note = note(review, in: new) ?? ""
        #expect(note.components(separatedBy: "\n- \"").count - 1 == WritingChatTurns.reviewPassageLimit)
        #expect(note.contains("and 10 more"))
    }

    /// The note `.lamp/editor.md` carries is built from the ranges the
    /// editor draws: a place words were taken out is an empty range, and is
    /// counted rather than quoted.
    @Test func theNoteFromDrawnRangesQuotesPassagesAndCountsRemovals() {
        let writing = "One deux three. Four six."
        let note = WritingChatTurns.reviewNote(
            ranges: [NSRange(location: 4, length: 4), NSRange(location: 20, length: 0)], in: writing
        )
        #expect(note.contains("- \"deux\""))
        #expect(note.contains("- and 1 place where words were taken out"))
        #expect(WritingChatTurns.reviewNote(ranges: [], in: writing)
            .contains("Everything in the writing has been read and cleared"))
    }

    @Test func theNoteFromAReviewIsTheNoteFromItsRanges() {
        let old = "One two three.\n\nFour five six."
        let new = "One deux three.\n\nFour six."
        let review = LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
        #expect(note(review, in: new)
            == WritingChatTurns.reviewNote(ranges: review.highlightedRanges(in: new), in: new))
    }

    /// An offloaded source is named in the inventory, and said to be on the
    /// server rather than left out.
    ///
    /// Left out, an agent reads an inventory of what is on disk and concludes
    /// the source was never added — then works without something the writer
    /// deliberately kept. It is also told it may ask for one and may not
    /// delete one (`decisions/0018`).
    @Test func theInstructionsNameAsourceThatIsOnlyOnTheServer() {
        let both = DevotionalAgentWorkspaceStore.instructions(
            contextFiles: ["notes.md"],
            offloadedSources: ["history.pdf"],
            reviewMarks: false
        )

        #expect(both.contains("`context/notes.md`"))
        #expect(both.contains("`context/history.pdf`"), "the offloaded one is named")
        #expect(both.contains("not downloaded"), "and marked as not being here")
        #expect(both.contains("do not treat it as missing"))
        #expect(both.contains("do not delete a source"))

        let none = DevotionalAgentWorkspaceStore.instructions(
            contextFiles: ["notes.md"], reviewMarks: false
        )
        #expect(!none.contains("not downloaded"), "and nothing is said when there are none")
    }

    /// The agent is told what marks are and that only the writer clears
    /// them, and only while marks are on.
    @Test func theInstructionsSayWhoClearsMarksOnlyWhileTheyAreOn() {
        let on = DevotionalAgentWorkspaceStore.instructions(contextFiles: ["notes.md"], reviewMarks: true)
        let off = DevotionalAgentWorkspaceStore.instructions(contextFiles: ["notes.md"], reviewMarks: false)
        #expect(on.contains("Only the writer clears marks"))
        #expect(on.contains("`.lamp/editor.md`, says which passages are still marked"))
        #expect(on.contains("A message that says nothing of marks means the writer has turned them off"))
        #expect(!off.contains("marks"))
        #expect(off.contains("- `context/notes.md`"))
    }

    /// The deck line is there only while the workspace holds the deck skill:
    /// told of one it was not given, the agent looks for it and finds nothing.
    @Test func theDeckLineFollowsTheDeckSkill() {
        let with = DevotionalAgentWorkspaceStore.instructions(contextFiles: [], reviewMarks: false)
        let without = DevotionalAgentWorkspaceStore.instructions(
            contextFiles: [], reviewMarks: false,
            bundledSkills: WorkspaceSkillStore.bundledSkillNames(
                for: .writing, offEverywhere: ["build-lamp-deck"]
            )
        )
        #expect(with.contains("`build-lamp-deck`"))
        #expect(!without.contains("build-lamp-deck"))
        #expect(!without.contains("presentation.lampdeck"))
        #expect(without.contains("Keep the final text in `draft.md`.\n- Inspect"))
    }

    /// The agent is told the writer sees tab names and no line numbers, and
    /// how to point at a passage instead.
    @Test func theInstructionsSayHowToPointAtAPassage() {
        let text = DevotionalAgentWorkspaceStore.instructions(contextFiles: [], reviewMarks: false)
        #expect(text.contains("\"Main Prose\""))
        #expect(text.contains("Don't tell the writer a line number"))
        #expect(text.contains("(draft.md#L36)"))
    }

    @Test func aWritingIsWatchedForAsLongAsAnyWindowHasIt() {
        let id = "watched-\(UUID().uuidString)"
        #expect(!WritingChatTurns.isWatched(id))
        let first = WritingChatTurns.watch(writingID: id, editor: nil)
        let second = WritingChatTurns.watch(writingID: id, editor: nil)
        first.end()
        first.end()
        #expect(WritingChatTurns.isWatched(id), "the other window still has it, and a second end does nothing")
        second.end()
        #expect(!WritingChatTurns.isWatched(id))
    }

    @Test func theOldestCopyAnyEditorHoldsIsTheOneSaid() {
        let id = "revision-\(UUID().uuidString)"
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_500)
        #expect(WritingChatTurns.watched(id) == nil)
        let first = WritingChatTurns.hold(id, revision: older, digest: "a")
        let second = WritingChatTurns.hold(id, revision: newer, digest: "b")
        #expect(WritingChatTurns.watched(id)?.revision == older)
        #expect(WritingChatTurns.watched(id)?.digest == "a")
        #expect(WritingChatTurns.watchedCopies(id).map(\.digest) == ["a", "b"])
        first.release()
        #expect(WritingChatTurns.watchedRevision(id) == newer)
        second.update(revision: older, digest: "c")
        #expect(WritingChatTurns.watched(id)?.digest == "c")
        second.release()
        #expect(WritingChatTurns.watched(id) == nil)
        #expect(WritingChatTurns.watchedCopies(id).isEmpty)
    }

    @Test func copiesFromTheSameSecondAreEachSaid() {
        let id = "revision-\(UUID().uuidString)"
        let second = Date(timeIntervalSince1970: 1_700_000_000)
        let matching = WritingChatTurns.hold(id, revision: second, digest: "phone")
        let stale = WritingChatTurns.hold(id, revision: second, digest: "older")
        #expect(Set(WritingChatTurns.watchedCopies(id).compactMap(\.digest)) == ["phone", "older"])
        matching.release()
        stale.release()
    }

    // MARK: What is stored, for Share and Export

    private func freshID() -> String { "stored-\(UUID().uuidString)" }

    /// With no editor on the writing, what is stored is all there is.
    @Test func withNoEditorTheWritingIsStored() async {
        #expect(await WritingChatTurns.stored(freshID(), within: .seconds(1)) == .stored)
    }

    /// The editor of that writing is asked, once, whichever window it is in;
    /// an editor of another writing, or of an id that differs only in its
    /// Unicode form, is not.
    @Test func onlyTheWritingsOwnEditorIsAsked() async {
        let composed = "stored-\u{00E9}-\(UUID().uuidString)"
        let decomposed = composed.replacingOccurrences(of: "\u{00E9}", with: "e\u{0301}")
        var asked: [String] = []
        let own = WritingChatTurns.hold(composed, revision: .distantPast, digest: nil) {
            asked.append("own"); return .stored
        }
        let other = WritingChatTurns.hold(freshID(), revision: .distantPast, digest: nil) {
            asked.append("other"); return .unsaved(nil)
        }
        let lookalike = WritingChatTurns.hold(decomposed, revision: .distantPast, digest: nil) {
            asked.append("lookalike"); return .unsaved(nil)
        }
        defer { own.release(); other.release(); lookalike.release() }
        #expect(await WritingChatTurns.stored(composed, within: .seconds(5)) == .stored)
        #expect(asked == ["own"])
    }

    /// An editor that could not save says so, and that is the answer.
    @Test func anEditorsRefusalIsTheAnswer() async {
        let id = freshID()
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) { .unsaved("The disk is full.") }
        defer { hold.release() }
        #expect(await WritingChatTurns.stored(id, within: .seconds(5)) == .unsaved("The disk is full."))
    }

    /// An editor that does not answer in time is still saving, and its
    /// later answer is not taken.
    @Test func anEditorThatDoesNotAnswerIsStillSaving() async {
        let id = freshID()
        let gate = AsyncStream<Void>.makeStream()
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) {
            for await _ in gate.stream {}
            return .stored
        }
        defer { hold.release() }
        #expect(await WritingChatTurns.stored(id, within: .milliseconds(100)) == .stillSaving)
        gate.continuation.finish()
    }

    /// An editor on its way out is waited for until its leaving saves are
    /// done, and is asked nothing more.
    @Test func aLeavingEditorIsWaitedForAndNotAsked() async {
        let id = freshID()
        var asked = 0
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) { asked += 1; return .stored }
        hold.leave()
        // Never given up within it: the deadline, and only it, ends the wait.
        #expect(await WritingChatTurns.stored(id, within: .milliseconds(100)) == .stillSaving)
        let ask = WritingChatTurns.askStored(id)
        hold.release()
        #expect(await ask.answer(within: .seconds(600)) == .stored)
        #expect(asked == 0)
    }

    /// A leaving editor whose last save failed says so as it gives the
    /// hold up, and a Share waiting on it is told.
    @Test func whatALeavingEditorLeftUnstoredIsSaid() async {
        let id = freshID()
        let hold = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        let ask = WritingChatTurns.askStored(id)
        hold.release(leaving: .unsaved("Full."))
        #expect(await ask.answer(within: .seconds(600)) == .unsaved("Full."))
    }

    /// An editor open on the writing while another leaves it: the open one
    /// is asked, and the leaving one still waited for, and heard.
    @Test func anOpenEditorIsAskedAndALeavingOneWaitedFor() async {
        let id = freshID()
        var asked = 0
        let (wasAsked, said) = AsyncStream<Void>.makeStream()
        let leaving = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        let open = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) {
            asked += 1
            said.yield()
            return .stored
        }
        defer { open.release() }
        let answer = Task { await WritingChatTurns.stored(id, within: .seconds(600)) }
        // Ends however the ask goes: asked, or answered without asking.
        Task { _ = await answer.value; said.finish() }
        for await _ in wasAsked { break }
        #expect(asked == 1)
        leaving.release(leaving: .unsaved("Left."))
        #expect(await answer.value == .unsaved("Left."))
    }

    /// An editor that starts leaving while it answers is waited for after
    /// its answer, a refusal of its own included, and what its way out left
    /// unstored is the answer.
    @Test func anEditorLeavingAsItAnswersIsWaitedFor() async {
        let id = freshID()
        var editor: WritingHold?
        var asked = false
        let (answered, said) = AsyncStream<Void>.makeStream()
        editor = WritingChatTurns.hold(id, revision: .distantPast, digest: nil) {
            asked = true
            editor?.leave()
            said.yield()
            return .unsaved("A save it is about to make again.")
        }
        let ask = WritingChatTurns.askStored(id)
        let answer = Task { await ask.answer(within: .seconds(600)) }
        // Ends however the ask goes: answered, or done without asking.
        Task { _ = await answer.value; said.finish() }
        for await _ in answered { break }
        #expect(asked)
        editor?.release(leaving: nil)
        #expect(await answer.value == .stored)
    }

    /// Two writings whose ids differ only in their Unicode form are two
    /// writings: each has an editor of its own.
    @Test func idsThatDifferOnlyInFormAreEditedApart() {
        let composed = "stored-\u{00E9}-\(UUID().uuidString)"
        let decomposed = composed.replacingOccurrences(of: "\u{00E9}", with: "e\u{0301}")
        let first = UUID(), second = UUID()
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: composed, token: first))
        #expect(OpenWritingEditors.claim(PaneVisibility(), writingID: decomposed, token: second))
        #expect(OpenWritingEditors.isOpen(decomposed))
        OpenWritingEditors.unregister(writingID: composed, token: first)
        #expect(!OpenWritingEditors.isOpen(composed))
        #expect(OpenWritingEditors.isOpen(decomposed))
        OpenWritingEditors.unregister(writingID: decomposed, token: second)
    }
}
