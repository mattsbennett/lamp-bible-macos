import Foundation
import Observation
@testable import LampBibleMacSupport
import LampCore
import Testing
@testable import LampBibleMac

/// Deciding who the draft belongs to.
///
/// This is where this feature has gone wrong most often, and every fault
/// was found by reading rather than by running: the deciding lived in
/// methods on a SwiftUI view struct. These drive it against a real
/// workspace and read the files afterwards.
@MainActor
struct DevotionalAgentDraftReconcilerTests {
    private func workspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconciler-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// No note is left anywhere, which is the rule this workspace's own
    /// agent has always followed. `support` is where a restore's receipt
    /// goes — a folder of this test's own, so one test cannot finish
    /// another's restore.
    private func reconciler(
        _ workspace: URL, support: URL? = nil
    ) -> DevotionalAgentDraftReconciler {
        DevotionalAgentDraftReconciler(
            workspace: workspace, writingID: "writing-1", applicationSupportURL: support
        )
    }

    private func writeDraft(_ text: String, to workspace: URL) async throws {
        try await DevotionalAgentWorkspaceStore.writeDraftContent(text, to: workspace)
    }

    private func draft(in workspace: URL) async throws -> String {
        try await DevotionalAgentWorkspaceStore.readDraft(from: workspace)
    }

    private func history(in workspace: URL) throws -> [DevotionalAgentRevision] {
        try DevotionalAgentRevisionStore.revisions(in: workspace)
    }

    // MARK: - The ordinary passes

    @Test func anAgentsWriteIsTakenUpAndRecorded() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")

        try await writeDraft("The agent's", to: workspace)
        let turn = UUID()
        let outcome = try await reconciler(workspace).reconcile(writing: "Mine", turnID: turn).outcome

        #expect(outcome == .take("The agent's"))
        let recorded = try history(in: workspace)
        #expect(recorded.first?.beforeMarkdown == "Mine")
        #expect(recorded.first?.afterMarkdown == "The agent's")
        #expect(recorded.first?.turnID == turn, "the turn that asked for it")
    }

    @Test func nothingHappensWhenNothingMoved() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")

        #expect(try await reconciler(workspace).reconcile(writing: "Mine").outcome == .unchanged)
        #expect(try history(in: workspace).isEmpty)
    }

    /// A run outlives the pane that started it. Close the pane, carry on
    /// writing, and the agent's copy — based on the text as it was —
    /// arrives to a workspace with nobody reconciling the two.
    @Test func whenBothSidesMovedTheWritersWordsStay() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Base", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Base")

        // The pane closes. The person writes on; the run writes its own.
        try await writeDraft("The agent's, from the base", to: workspace)
        let outcome = try await reconciler(workspace).prepare(writing: "Mine, written since").outcome

        guard case .keep = outcome else {
            Issue.record("expected the writing to be kept, got \(outcome)")
            return
        }
        #expect(try await draft(in: workspace) == "Mine, written since", "the workspace is put back to what Lamp holds")
        #expect(
            try history(in: workspace).contains { $0.afterMarkdown == "The agent's, from the base" },
            "and theirs is in the history to read"
        )
    }

    /// The same, but the writing has not moved: then the draft is the
    /// newer text and is taken.
    @Test func whenOnlyTheDraftMovedItIsTaken() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Base", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Base")
        try await writeDraft("The agent's", to: workspace)

        #expect(try await reconciler(workspace).prepare(writing: "Base").outcome == .take("The agent's"))
    }

    /// Two windows on one writing. The marker is the workspace's, not each
    /// pane's — a pane holding its own read the person's typing in the
    /// other window as an agent edit, under whatever turn was running, and
    /// undoing that turn took their words away.
    @Test func typingInOneWindowIsNotTheAgentsWorkInAnother() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let one = reconciler(workspace), two = reconciler(workspace)
        try await writeDraft("Base", to: workspace)
        try await one.synchronize(writing: "Base")
        try await two.synchronize(writing: "Base")

        // The person types in the first window.
        try await one.synchronize(writing: "Base, and a new sentence")

        // The second window polls, with a turn running — and holding the
        // text as it was before the first window's keystroke. That is the
        // real shape of it: the pane that did not receive the typing is
        // the one that misreads it, and it is behind by exactly that
        // sentence.
        let turn = UUID()
        let outcome = try await two.reconcile(writing: "Base", turnID: turn).outcome
        // Taken up, since this window is behind — but recorded by nobody,
        // which is the point: it is the person's typing, not a turn's.
        #expect(outcome == .adopt("Base, and a new sentence"))
        #expect(
            try history(in: workspace).isEmpty,
            "the typing is the person's, and belongs to no agent turn"
        )

        // And when the agent really does write, that *is* recorded, so the
        // check above is not passing because nothing is ever recorded.
        try await writeDraft("The agent's", to: workspace)
        #expect(try await two.reconcile(writing: "Base", turnID: turn).outcome == .take("The agent's"))
        #expect(try history(in: workspace).contains { $0.turnID == turn })
    }

    // MARK: - Putting a version back

    @Test func anUndoPutsTheDraftBackToBeforeTheTurn() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        let turn = UUID()
        let editor = WritingWorkspaceDocuments()
        try editor.turnBoundary(in: workspace, starting: turn)
        try await writeDraft("The agent's", to: workspace)
        _ = try await reconciler(workspace).reconcile(writing: "Mine", turnID: turn).outcome

        try editor.turnBoundary(in: workspace, ending: turn)
        let outcome = try await reconciler(workspace).undo(turns: [turn], writing: "The agent's").outcome
        #expect(outcome == .restored("Mine"))
        #expect(try await draft(in: workspace) == "Mine")
        #expect(
            try history(in: workspace).contains { $0.kind == .restoration && $0.beforeMarkdown == "The agent's" },
            "the restore is itself recorded, so it can be undone"
        )
    }

    /// Undoing a turn takes everything after it, so what it puts back has
    /// to account for all of them — and refuse where it cannot.
    @Test func aTurnThatChangedAnotherDocumentIsRefused() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        let first = UUID(), second = UUID()
        let editor = WritingWorkspaceDocuments()
        try editor.turnBoundary(in: workspace, starting: first)
        try await writeDraft("The agent's", to: workspace)
        _ = try await reconciler(workspace).reconcile(writing: "Mine", turnID: first).outcome
        _ = try DevotionalAgentRevisionStore.record(
            kind: .agentEdit, turnID: second, documentPath: "notes.md",
            before: "", after: "A note", in: workspace
        )

        try editor.turnBoundary(in: workspace, ending: first, starting: second)
        try editor.turnBoundary(in: workspace, ending: second)
        let outcome = try await reconciler(workspace).undo(
            turns: [first, second], writing: "The agent's"
        ).outcome
        guard case .refused(let reason) = outcome else {
            Issue.record("expected a refusal, got \(outcome)")
            return
        }
        #expect(reason.contains("notes.md"))
        #expect(try await draft(in: workspace) == "The agent's", "nothing was changed at all")
    }

    /// A version written to the file since this pane last looked is taken
    /// up before it is written over, so it is in the history rather than
    /// nowhere.
    @Test func aRestoreRecordsTheVersionItActuallyReplaces() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")

        // A run that outlived the pane writes, and nobody has polled.
        try await writeDraft("Written while nobody watched", to: workspace)

        let restored = try await reconciler(workspace).restore("An older version", writing: "Mine").outcome
        #expect(restored == "An older version")
        #expect(try await draft(in: workspace) == "An older version")
        // The restoration's own `before` is the text that was in the file,
        // not the caller's copy. Asserting only that the unseen version is
        // somewhere in the history passes either way: the pass this makes
        // first records it too.
        let restoration = try #require(
            try history(in: workspace).first { $0.kind == .restoration }
        )
        #expect(
            restoration.beforeMarkdown == "Written while nobody watched",
            "a restore records the version it actually replaced"
        )
    }

    /// Restoring the same version twice, with typing in between, used to
    /// read as a repeat and record nothing while overwriting the typing.
    @Test func restoringTwiceKeepsWhatWasWrittenBetween() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        try await writeDraft("The agent's", to: workspace)
        _ = try await reconciler(workspace).reconcile(writing: "Mine", turnID: UUID()).outcome

        _ = try await reconciler(workspace).restore("Mine", writing: "The agent's").outcome
        try await reconciler(workspace).synchronize(writing: "Mine, with a new paragraph")
        _ = try await reconciler(workspace).restore("Mine", writing: "Mine, with a new paragraph").outcome

        #expect(
            try history(in: workspace).contains { $0.beforeMarkdown == "Mine, with a new paragraph" },
            "the paragraph written between the two restores is recoverable"
        )
    }

    /// A second window has to take up what the first accounted for. It
    /// records nothing — that is the first window's to record — but it
    /// cannot go on holding the older text, or its own next save writes
    /// that back over the newer one.
    @Test func theOtherWindowTakesUpWhatThisOneAccountedFor() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let one = reconciler(workspace), two = reconciler(workspace)
        try await writeDraft("Base", to: workspace)
        try await one.synchronize(writing: "Base")

        try await one.synchronize(writing: "Base, and a new sentence")
        let outcome = try await two.reconcile(writing: "Base").outcome
        #expect(outcome == .adopt("Base, and a new sentence"))
        #expect(try history(in: workspace).isEmpty, "and records nothing of its own")
    }

    /// A run outlives its pane, so reopening is when its work is found —
    /// and that work belongs to the turn that asked for it.
    @Test func workFoundOnReopeningKeepsItsTurn() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Base", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Base")

        // The pane closes mid-run; the run writes; the pane reopens.
        try await writeDraft("What the run wrote", to: workspace)
        let turn = UUID()
        let outcome = try await reconciler(workspace).prepare(writing: "Base", turnID: turn).outcome

        #expect(outcome == .take("What the run wrote"))
        #expect(
            try history(in: workspace).contains { $0.turnID == turn },
            "found late is not found unowned"
        )
    }

    /// A restore writes the history, then the draft, then the writing. A
    /// crash in the last step used to look exactly like the writer having
    /// edited while the pane was closed — so the undone work was put back,
    /// with its turn already gone from the conversation.
    @Test func anInterruptedRestoreIsFinishedRatherThanReversed() async throws {
        let support = try workspace()
        let workspace = try workspace()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        try await writeDraft("The agent's", to: workspace)
        try await reconciler(workspace, support: support).synchronize(writing: "The agent's")
        _ = try await reconciler(workspace, support: support).restore("Mine", writing: "The agent's").outcome
        // The draft and the mark are "Mine"; Lamp never got it.
        #expect(try await draft(in: workspace) == "Mine")

        let outcome = try await reconciler(workspace, support: support).prepare(writing: "The agent's").outcome
        #expect(outcome == .take("Mine"), "the receipt says the restore was still outstanding")
        #expect(try await draft(in: workspace) == "Mine")
    }

    /// The editor holds a draft as the agent spelled it, and the library as
    /// its blocks give it back. Cut short, an undo is found over the second.
    @Test func anInterruptedUndoIsFinishedOverTheLibrarysSpelling() async throws {
        let support = try workspace()
        let workspace = try workspace()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        let turn = UUID()
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace, support: support).synchronize(writing: "Mine")
        let editor = WritingWorkspaceDocuments()
        try editor.turnBoundary(in: workspace, starting: turn)
        try await writeDraft("The agent's\n", to: workspace)
        _ = try await reconciler(workspace, support: support).reconcile(writing: "Mine", turnID: turn)
        try editor.turnBoundary(in: workspace, ending: turn)
        #expect(try await reconciler(workspace, support: support).undo(
            turns: [turn], writing: "The agent's\n", stored: "The agent's"
        ).outcome == .restored("Mine"))
        #expect(try await reconciler(workspace, support: support).prepare(writing: "The agent's").outcome == .take("Mine"))
    }

    /// A receipt from a Lamp that did not say what it replaced.
    @Test func anOlderReceiptIsNotHonoured() async throws {
        let support = try workspace()
        let workspace = try workspace()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        try await writeDraft("The agent's", to: workspace)
        try await reconciler(workspace, support: support).synchronize(writing: "The agent's")
        _ = try await reconciler(workspace, support: support).restore("Mine", writing: "The agent's").outcome
        let file = LampWritingWrite.Restore.url(applicationSupportURL: support, writingID: "writing-1")
        var receipt = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(receipt.removeValue(forKey: "replaced") != nil)
        try JSONSerialization.data(withJSONObject: receipt).write(to: file)
        #expect(LampWritingWrite.Restore.outstanding(applicationSupportURL: support, writingID: "writing-1") != nil)
        #expect(try await reconciler(workspace, support: support).prepare(writing: "The agent's").outcome == .unchanged)
        #expect(try await draft(in: workspace) == "The agent's")
    }

    /// A restore whose pane closed before its next pass: it reached the
    /// writing, its receipt is still there, and the writer edited after it.
    @Test func anEditAfterARestoreIsNotAnInterruptedRestore() async throws {
        let support = try workspace()
        let workspace = try workspace()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        try await writeDraft("The agent's", to: workspace)
        try await reconciler(workspace, support: support).synchronize(writing: "The agent's")
        _ = try await reconciler(workspace, support: support).restore("Mine", writing: "The agent's").outcome

        let edited = "Mine, edited on the phone"
        #expect(try await reconciler(workspace, support: support).prepare(writing: edited).outcome == .unchanged)
        #expect(try await draft(in: workspace) == edited)
        #expect(
            LampWritingWrite.Restore.outstanding(applicationSupportURL: support, writingID: "writing-1") == nil,
            "its receipt is spent"
        )
    }

    /// The same shape, from a restore that **finished**: the person
    /// undoes, then deliberately types the old version back while the
    /// pane is closed. Read as an interrupted restore, their typing was
    /// thrown away.
    @Test func typingTheOldVersionBackIsNotAnInterruptedRestore() async throws {
        let support = try workspace()
        let workspace = try workspace()
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: support)
        }
        try await writeDraft("The agent's", to: workspace)
        try await reconciler(workspace, support: support).synchronize(writing: "The agent's")
        _ = try await reconciler(workspace, support: support).restore("Mine", writing: "The agent's").outcome
        // The restore reached the writing: the next pass sees Lamp
        // holding it, and the receipt is torn up.
        #expect(try await reconciler(workspace, support: support).reconcile(writing: "Mine").outcome == .unchanged)

        // Now they type the agent's version back in, with the pane closed.
        let outcome = try await reconciler(workspace, support: support).prepare(writing: "The agent's").outcome
        #expect(outcome == .unchanged, "their text is the newer side and stays")
        #expect(try await draft(in: workspace) == "The agent's")
    }

    /// Two windows, both typing. The second overwrites what the first put
    /// in the workspace before the first had saved it — so the first
    /// window's sentence is filed before it goes.
    @Test func theOtherWindowsUnsavedTextIsFiledBeforeItIsReplaced() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("A", to: workspace)
        try await reconciler(workspace).synchronize(writing: "A", lastKnownMarker: nil)

        // Window one types, and has not autosaved yet.
        try await reconciler(workspace).synchronize(writing: "A and B", lastKnownMarker: "A")
        // Window two types, still believing the two agreed at "A".
        try await reconciler(workspace).synchronize(writing: "A and C", lastKnownMarker: "A")

        #expect(try await draft(in: workspace) == "A and C")
        #expect(
            try history(in: workspace).contains { $0.afterMarkdown == "A and B" },
            "the first window's sentence is recoverable"
        )
    }

    /// The marker is read from the workspace every time, so a reconciler
    /// built fresh — as the view's is, on every pass — knows where things
    /// stand without being told.
    // MARK: - Marking what the assistant changed

    private func marking(_ workspace: URL) -> DevotionalAgentDraftReconciler {
        DevotionalAgentDraftReconciler(
            workspace: workspace, writingID: "writing-1", applicationSupportURL: nil
        )
    }

    /// Makes the marks a pass asked for, as the editor and the phone's host
    /// both do: a pass names them, its caller makes them.
    @MainActor
    private func make(
        _ changes: [DevotionalAgentDraftReconciler.ReviewChange], in store: LampWritingReviewStore
    ) {
        WritingReviewChanges(writingID: "writing-1", store: store).make(changes)
    }

    private func marked(_ store: LampWritingReviewStore, in text: String) throws -> [String] {
        try store.review(writingID: "writing-1").highlightedRanges(in: text).map { (text as NSString).substring(with: $0) }
    }

    @Test func aDraftTakenInIsMarkedUnderItsTurnAndUndoingTheTurnTakesTheMark() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampWritingReviewStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        try await writeDraft("One two three.", to: workspace)
        _ = try await marking(workspace).synchronize(writing: "One two three.")

        let turn = UUID()
        let editor = WritingWorkspaceDocuments()
        try editor.turnBoundary(in: workspace, starting: turn)
        try await writeDraft("One deux three.", to: workspace)
        let taking = try await marking(workspace).reconcile(writing: "One two three.", turnID: turn)
        #expect(taking.outcome == .take("One deux three."))
        await make(taking.reviewChanges, in: store)
        await WritingReviewWork.shared.drained()
        #expect(try marked(store, in: "One deux three.") == ["deux"])
        #expect(try store.review(writingID: "writing-1").marks.first?.turnID == turn)

        try editor.turnBoundary(in: workspace, ending: turn)
        let undoing = try await marking(workspace).undo(turns: [turn], writing: "One deux three.")
        await make(undoing.reviewChanges, in: store)
        await WritingReviewWork.shared.drained()
        #expect(try store.review(writingID: "writing-1").isEmpty)
    }

    @Test func aDraftOnlyFiledInTheHistoryIsNotMarked() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampWritingReviewStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        try await writeDraft("Base", to: workspace)
        _ = try await marking(workspace).synchronize(writing: "Base")
        try await writeDraft("The agent's, from the base", to: workspace)
        let keeping = try await marking(workspace).prepare(writing: "Mine, written since")
        guard case .keep = keeping.outcome else {
            Issue.record("expected the writing to be kept")
            return
        }
        // Whatever it asked for is made, so "nothing is marked" is a fact
        // about the pass rather than about the caller skipping it.
        await make(keeping.reviewChanges, in: store)
        await WritingReviewWork.shared.drained()
        #expect(try store.review(writingID: "writing-1").isEmpty)
    }

    /// Adopting another window's text must move this one's mark with it.
    ///
    /// The pass writes nothing on that branch, but it read the marker under
    /// the owner, so it reports it. Left without it, the adopting window kept
    /// its old mark and its next keystroke filed the text it had just taken
    /// in as a fresh edit of its own.
    @Test func adoptingAnotherWindowsTextDoesNotFileItAgain() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let a = reconciler(workspace), b = reconciler(workspace)
        try await writeDraft("Base", to: workspace)
        _ = try await a.synchronize(writing: "Base")
        var marker = try await b.synchronize(writing: "Base").markerLeft

        // The first window types; the second has not seen it yet.
        _ = try await a.synchronize(writing: "Base, and more")
        let adopting = try await b.reconcile(writing: "Base")
        #expect(adopting.outcome == .adopt("Base, and more"))
        marker = adopting.markerLeft
        #expect(marker == "Base, and more", "the adopting pass reports the mark it read")

        // The second window, now holding that text, types on.
        let before = try history(in: workspace).count
        _ = try await b.synchronize(writing: "Base, and more, and mine", lastKnownMarker: marker)
        #expect(
            try history(in: workspace).count == before,
            "the adopted text must not be filed again as this window's own edit"
        )
    }

    /// Left by a workspace whose pane closed before its first pass. The
    /// writer has written since, and the draft is only an older copy.
    @Test func aDraftWithNoMarkIsFiledAndNotTaken() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("As it was", to: workspace)
        guard case .keep = try await reconciler(workspace).prepare(writing: "Mine, written since").outcome else {
            Issue.record("the older draft was taken")
            return
        }
        #expect(try await draft(in: workspace) == "Mine, written since")
        #expect(await reconciler(workspace).marker() == "Mine, written since")
        #expect(try await history(in: workspace).contains { $0.afterMarkdown == "As it was" })
    }

    // MARK: - A turn no window is watching

    @Test func unwatchedAnAgentsWriteIsTaken() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        try await writeDraft("The agent's", to: workspace)
        #expect(try await reconciler(workspace).reconcileUnwatched(writing: "Mine").pass.outcome == .take("The agent's"))
    }

    @Test func unwatchedAnEditSyncedInUnderAnUntouchedDraftIsNotUndone() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Before", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Before")
        // Edited on the phone and synced here; the draft has not moved.
        #expect(try await reconciler(workspace).reconcileUnwatched(writing: "Edited on the phone").pass.outcome == .unchanged)
        #expect(try await draft(in: workspace) == "Before", "left for the next turn to level")
        // And the next turn's prepare levels it.
        _ = try await reconciler(workspace).prepare(writing: "Edited on the phone").outcome
        #expect(try await draft(in: workspace) == "Edited on the phone")
    }

    @Test func unwatchedBothMovingKeepsTheWritersWords() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Base", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Base")
        try await writeDraft("The agent's, from the base", to: workspace)
        guard case .keep = try await reconciler(workspace).reconcileUnwatched(writing: "Mine, synced in since").pass.outcome else {
            Issue.record("expected the writing to be kept")
            return
        }
        #expect(try history(in: workspace).contains { $0.afterMarkdown == "The agent's, from the base" })
    }

    @Test func theWorkspaceRemembersWhereThingsStand() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        #expect(await reconciler(workspace).marker() == "Mine")
    }

    // MARK: - Typing the page had not reported

    /// The pane drops a take once reading the page shows the writer typed
    /// (`WritingWorkspaceWork.settle`), and counts on what follows to keep
    /// their text and leave the draft in the history. This is what follows:
    /// a poll still holding the older text, then the typing's synchronise.
    @Test func aTakeDroppedForUnreportedTypingKeepsTheTypingAndFilesTheDraft() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        try await writeDraft("The agent's", to: workspace)

        let taking = try await reconciler(workspace).reconcile(writing: "Mine", lastKnownMarker: "Mine")
        #expect(taking.outcome == .take("The agent's"))
        // Dropped: the pane keeps only the marker the pass left.
        let marker = taking.markerLeft

        // A poll before SwiftUI has told the box of the typing does not
        // take the draft a second time.
        let stale = try await reconciler(workspace).reconcile(writing: "Mine", lastKnownMarker: marker)
        #expect(stale.outcome == .unchanged)

        _ = try await reconciler(workspace).synchronize(writing: "Mine, typed", lastKnownMarker: marker)
        #expect(try await draft(in: workspace) == "Mine, typed", "the writer's text stays")
        #expect(
            try history(in: workspace).contains { $0.afterMarkdown == "The agent's" },
            "and the draft is in the history"
        )
    }

    /// Another window's typing, adopted here but dropped because the writer
    /// here typed too. The pane keeps its marker from before the adopt
    /// (`WritingWorkspaceWork.markerKept`), so its synchronise files the
    /// other window's text before writing over it. Moved to that text, the
    /// synchronise counted it as seen, and it was in no history when the
    /// other window then adopted the replacement.
    @Test func anAdoptDroppedForTypingFilesTheOtherWindowsTextAsItIsReplaced() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let other = reconciler(workspace), this = reconciler(workspace)
        try await writeDraft("Base", to: workspace)
        _ = try await other.synchronize(writing: "Base")
        _ = try await this.synchronize(writing: "Base")
        _ = try await other.synchronize(writing: "Base, the other window's", lastKnownMarker: "Base")

        let adopting = try await this.reconcile(writing: "Base", lastKnownMarker: "Base")
        #expect(adopting.outcome == .adopt("Base, the other window's"))
        let kept = WritingWorkspaceWork.markerKept(from: adopting, stillHolds: false) ?? "Base"

        _ = try await this.synchronize(writing: "Base, mine", lastKnownMarker: kept)
        #expect(try await draft(in: workspace) == "Base, mine")
        #expect(
            try history(in: workspace).contains {
                $0.kind == .userEdit && $0.afterMarkdown == "Base, the other window's"
            },
            "the other window's typing is in the history"
        )
    }

    /// An undo begins by synchronising what the page had not reported
    /// (`takeInPageText`), so the restore records the typing as what it
    /// replaced. Undone against the older copy, the typing was in no file
    /// and no history.
    @Test func typingSynchronisedBeforeAnUndoIsFiledAsWhatItReplaced() async throws {
        let workspace = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        try await writeDraft("Mine", to: workspace)
        try await reconciler(workspace).synchronize(writing: "Mine")
        let turn = UUID()
        let editor = WritingWorkspaceDocuments()
        try editor.turnBoundary(in: workspace, starting: turn)
        try await writeDraft("The agent's", to: workspace)
        let marker = try await reconciler(workspace).reconcile(writing: "Mine", turnID: turn).markerLeft

        _ = try await reconciler(workspace).synchronize(writing: "The agent's, typed", lastKnownMarker: marker)
        try editor.turnBoundary(in: workspace, ending: turn)
        let outcome = try await reconciler(workspace).undo(turns: [turn], writing: "The agent's, typed").outcome

        #expect(outcome == .restored("Mine"))
        #expect(
            try history(in: workspace).contains {
                $0.kind == .restoration && $0.beforeMarkdown == "The agent's, typed"
            },
            "the typing is in the history, as what the undo replaced"
        )
    }
}

extension DevotionalAgentDraftReconcilerTests {
    private func changedDraft(_ f: ObservationFixture) async throws {
        try await writeDraft("Mine", to: f.root)
        try await reconciler(f.root).synchronize(writing: "Mine")
        try await writeDraft("The agent's", to: f.root)
        _ = try await reconciler(f.root).reconcile(writing: "Mine", turnID: f.turn)
    }

    @Test(arguments: [false, true])
    func undoRefusesATurnWithoutAnOpeningListing(_ failedDuringTurn: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let editor = WritingWorkspaceDocuments()
        let failure = WorkspaceRead(
            available: true, companions: .failure(CocoaError(.fileReadUnknown)), reopened: [], omitted: [:], unreadable: []
        )
        #expect(throws: CocoaError.self) {
            try editor.turnBoundary(in: f.root, starting: f.turn, read: failure)
        }
        try await changedDraft(f)
        try f.write("Changed during the turn")
        if failedDuringTurn {
            #expect(throws: CocoaError.self) {
                try editor.account(failure, in: f.root, initialized: false, turn: f.turn)
            }
        }
        let opening = try editor.account(f.read(), in: f.root, initialized: false, turn: failedDuringTurn ? nil : f.turn)
        editor.set(opening.documents)
        _ = try editor.account(f.read(), in: f.root, initialized: true, turn: nil)
        try editor.turnBoundary(in: f.root, ending: f.turn)
        let result = try await reconciler(f.root).undo(turns: [f.turn], writing: "The agent's")
        guard case .refused = result.outcome else { Issue.record("Undo left the companion edit behind"); return }
        #expect(try await draft(in: f.root) == "The agent's")
    }

    @Test(arguments: ["assistant", "next", "download"])
    func finishingWhileThePageIsHeldThenSavingBeforeItsAnswer(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try await changedDraft(f)
        if mode == "download" { try await f.install("B") }
        else { try f.write("B") }
        var answer: (() -> Void)?
        var finishing: WritingWorkspaceDocuments.Look?
        try f.observer.boundary(ending: f.turn, starting: nil) {
            finishing = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in true })
        }
        let first = try #require(finishing)
        f.editor.set(first.documents)
        #expect(first.needsPage && first.adopted.isEmpty)
        #expect(f.editor.all[0].persistedText == "A")
        let next = UUID()
        if first.needsPage {
            f.editor.waitForPage({ answer = $0 }) {
                do { try f.poll(turn: nil) } catch { Issue.record(error) }
            }
        }
        if mode == "next" {
            try f.write("C")
            let later = try f.editor.look(f.read(), in: f.root, turn: next, pageMayHoldTyping: { _ in true })
            f.editor.set(later.documents)
            #expect(later.needsPage && f.editor.waitingForPage)
        }
        f.editor.takeFromSurface("My late typing", in: "outline.md")
        #expect(f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: nil) == nil)
        #expect(f.editor.all[0].externalText == (mode == "next" ? "C" : "B"))
        let history = try await f.history()
        #expect(history.map(\.turnID) == (mode == "next" ? [f.turn, next] : [mode == "download" ? nil : f.turn]))
        let outcome = try await reconciler(f.root).undo(turns: [f.turn], writing: "The agent's").outcome
        if mode == "download" {
            #expect(outcome == .restored("Mine"))
        } else {
            guard case .refused(let reason) = outcome else {
                Issue.record("Undo missed the finishing companion"); return
            }
            #expect(reason.contains("outline.md"))
            #expect(try await draft(in: f.root) == "The agent's")
        }
        try f.write("Even later")
        let resume = try #require(answer)
        resume()
        let last = try await f.history().last
        #expect(last?.turnID == nil && last?.afterMarkdown == "Even later")
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func undoWaitsForAReservedBatchAndRefusesOnFailure(_ fail: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try await changedDraft(f)
        let writer = f.observer.history
        let gate = CompanionWriteGate(), reached = CompanionWriteGate()
        var waited = false
        writer.beforeWrite = {
            await gate.wait()
            if fail { throw CocoaError(.fileWriteNoPermission) }
        }
        writer.waiting = { waited = true; reached.open() }
        defer { writer.beforeWrite = nil; writer.waiting = nil }
        try f.write("B")
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        let undo = Task {
            defer { reached.open() }
            return try await reconciler(f.root).undo(turns: [f.turn], writing: "The agent's").outcome
        }
        await reached.wait()
        #expect(waited)
        #expect(try await draft(in: f.root) == "The agent's")
        gate.open()
        guard case .refused(let reason) = try await undo.value else {
            Issue.record("Undo acted on an incomplete companion history"); return
        }
        #expect(reason.contains(fail ? "history" : "outline.md"))
        #expect(try await draft(in: f.root) == "The agent's")
        await writer.wait()
        _ = try await f.marks()
    }

    @Test(arguments: ["invalid", "nul", "directory", "new"])
    func unreadableCompanionsCannotAuthorizeAPartialUndo(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try await changedDraft(f)
        f.editor.takeFromSurface("Unstored", in: "outline.md")
        let url = mode == "new" ? f.root.appendingPathComponent("added.md") : f.file
        if mode == "directory" {
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } else { try Data(mode == "nul" ? [0] : [255]).write(to: url) }
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        #expect(look.documents.count == 1)
        let held = try #require(look.documents.first)
        #expect(!held.wasRemovedExternally && held.unreadable == (mode != "new"))
        #expect(held.text == "Unstored" && held.persistedText == "A")
        #expect(try await f.history().isEmpty)
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        let outcome = try await reconciler(f.root).undo(turns: [f.turn], writing: "The agent's").outcome
        guard case .refused(let reason) = outcome else {
            Issue.record("Undo ignored an unreadable companion"); return
        }
        #expect(reason.contains("read"))
        #expect(try await draft(in: f.root) == "The agent's")
    }
}

@MainActor
private final class CompanionWriteGate {
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if !released { await withCheckedContinuation { waiting.append($0) } }
    }
    func open() {
        released = true
        let held = waiting
        waiting.removeAll()
        for continuation in held { continuation.resume() }
    }
}

extension DevotionalAgentDraftReconcilerTests {
    @Test(arguments: ["display", "answer", "exit"])
    func aPendingBatchPrecedesEveryHistoryConsumer(_ consumer: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let gate = CompanionWriteGate(), reached = CompanionWriteGate(), finished = CompanionWriteGate()
        var waited = false, done = false
        writer.waiting = { waited = true; reached.open() }
        writer.beforeWrite = { await gate.wait() }
        defer { writer.beforeWrite = nil; writer.waiting = nil }
        try f.write("Outside")
        try f.poll(turn: f.turn)
        func complete() {
            done = true
            reached.open()
            finished.open()
        }
        switch consumer {
        case "display":
            Task {
                do {
                    let revisions = try await f.history()
                    #expect(revisions.map(\.afterMarkdown) == ["Outside"])
                } catch { Issue.record(error) }
                complete()
            }
        case "answer":
            var document = f.editor.all[0]
            document.externalText = "Outside"
            f.editor.set([document])
            f.editor.answerConflict(
                document.id, .useFile, afterPageText: { $0() }, afterReadBack: { $0() },
                refresh: { Issue.record("Unexpected refresh"); complete() },
                useFile: { _ in complete() }, keepMine: { _, _ in Issue.record("Unexpected answer"); complete(); return nil }
            )
        default:
            f.editor.exit.leave(
                queue: WorkspaceRecoveryQueue(writes: LampPendingWrites()) { _ in Issue.record("Failed recovery") },
                documents: f.editor, files: .init(workspace: f.root, writingID: "w", localRoot: f.root),
                save: { _ in }, saveReported: {}, whenPageTextIsIn: { $0() }, saveProse: {}, finished: { complete() }
            )
        }
        await reached.wait()
        #expect(waited && !done)
        gate.open()
        await finished.wait()
        await writer.wait()
        _ = try await f.marks()
    }
}

extension DevotionalAgentDraftReconcilerTests {
    @Test func theNextObservationWaitsForTheWholeReservedChain() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let started = CompanionWriteGate(), second = CompanionWriteGate(), release = CompanionWriteGate()
        var calls = 0
        writer.beforeWrite = {
            calls += 1
            if calls == 1 {
                started.open()
                await release.wait()
            } else { second.open() }
        }
        defer { writer.beforeWrite = nil; writer.waiting = nil }
        try await f.install("B")
        try f.write("C")
        try f.poll(turn: f.turn)
        await started.wait()
        writer.waiting = { second.open() }
        try f.write("D")
        try f.poll(turn: UUID())
        await second.wait()
        #expect(calls == 1)
        release.open()
        #expect(try await f.history().map(\.afterMarkdown) == ["B", "C", "D"])
        _ = try await f.marks()
    }
}

extension DevotionalAgentDraftReconcilerTests {
    @Test func undoReadsTheLiveWritingAfterTheHistoryWait() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try await changedDraft(f)
        let writer = f.observer.history
        let reached = CompanionWriteGate(), release = CompanionWriteGate()
        writer.waiting = { reached.open() }
        defer { writer.waiting = nil }
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        writer.reserve { await release.wait() }
        var page = "The agent's"
        let undo = Task {
            try await reconciler(f.root).undo(turns: [f.turn], writing: page) {
                let text = page
                _ = try await reconciler(f.root).synchronize(writing: text)
                return text
            }
        }
        await reached.wait()
        page = "Typed during the wait"
        release.open()
        #expect(try await undo.value.outcome == .restored("Mine"))
        #expect(try history(in: f.root).first?.beforeMarkdown == page)
    }

    @Test(arguments: [
        "unreadable", "repaired", "verified", "history", "listing", "baseline", "removed", "observer",
        "missing", "unfinished", "added", "lostPublication", "spill", "transient", "corrupt",
        "reset", "untagged", "outstanding", "recordWrite"
    ])
    func undoAfterRelaunchRequiresACompleteTurn(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let editor = WritingWorkspaceDocuments()
        let failure = WorkspaceRead(
            available: true, companions: .failure(CocoaError(.fileReadUnknown)), reopened: [], omitted: [:], unreadable: []
        )
        if mode == "removed" { try Data([255]).write(to: f.file) }
        if mode == "baseline" {
            #expect(throws: CocoaError.self) { try editor.turnBoundary(in: f.root, starting: f.turn, read: failure) }
        } else if mode != "missing" {
            try editor.turnBoundary(in: f.root, starting: f.turn)
        }
        try await changedDraft(f)
        let observer = editor.observe(in: f.root)
        switch mode {
        case "history":
            writer.beforeWrite = { throw CocoaError(.fileWriteNoPermission) }
            try await f.install("B")
            _ = try editor.account(f.read(), in: f.root, initialized: true, turn: f.turn)
            await writer.wait()
            writer.beforeWrite = nil
            await writer.wait()
            #expect(try await f.history().map(\.afterMarkdown) == ["B"])
        case "listing":
            #expect(throws: CocoaError.self) {
                try editor.account(failure, in: f.root, initialized: true, turn: f.turn)
            }
        case "unreadable", "repaired":
            try Data([255]).write(to: f.file)
            if mode == "repaired" {
                _ = try editor.account(f.read(), in: f.root, initialized: true, turn: f.turn)
                try f.write("A")
            }
        case "transient":
            var read = f.read()
            read.hadReadFailure = true
            _ = try editor.account(read, in: f.root, initialized: true, turn: f.turn)
        case "removed":
            try FileManager.default.removeItem(at: f.file)
        case "added":
            try Data("New".utf8).write(to: f.root.appendingPathComponent("new.md"))
        case "reset", "untagged":
            try f.write("Changed")
            _ = try editor.account(f.read(), in: f.root, initialized: mode != "reset", turn: mode == "reset" ? f.turn : nil)
        case "recordWrite":
            try Data().write(to: f.root.appendingPathComponent(".lamp/verified-turns"))
        case "outstanding":
            let earlier = f.read()
            try await f.install("B")
            try editor.turnBoundary(in: f.root, ending: f.turn, read: earlier)
        case "lostPublication":
            try await f.install("B")
            observer.publications.accepted(at: f.file, through: .max)
        case "spill":
            try await f.install("B")
            let pair = try #require(observer.publications.changes(at: f.file, after: 0, through: .max).first?.bodies)
            try pair.spill()
            let url = try #require(pair.spillURL)
            let bytes = try Data(contentsOf: url)
            try Data().write(to: url)
            _ = try editor.account(f.read(), in: f.root, initialized: true, turn: f.turn)
            try bytes.write(to: url)
        default: break
        }
        if !["unfinished", "missing", "outstanding"].contains(mode) {
            let finishing = mode == "observer" ? WritingWorkspaceDocuments() : editor
            try finishing.turnBoundary(in: f.root, ending: f.turn)
        }
        await writer.wait()
        if mode == "corrupt" {
            let file = f.root.appendingPathComponent(".lamp/verified-turns/\(f.turn.uuidString)")
            try Data(UUID().uuidString.utf8).write(to: file)
        }
        #expect((await writer.refusal(for: [f.turn]) == nil) == (mode == "verified"))
        #expect(await writer.refusal(for: [f.turn, UUID()]) != nil)
        // Copy the workspace as it stood on exit to start with a fresh
        // writer and no editor positions or failures in memory.
        let reopened = f.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: f.root, to: reopened)
        defer { try? FileManager.default.removeItem(at: reopened) }
        let fresh = WorkspaceHistoryWriter.writer(in: reopened)
        #expect(fresh !== writer)
        #expect(await fresh.refusal(for: [UUID()]) != nil)
        let outcome = try await reconciler(reopened).undo(turns: [f.turn], writing: "The agent's").outcome
        if mode == "verified" {
            #expect(outcome == .restored("Mine"))
        } else {
            guard case .refused = outcome else { Issue.record("Partial undo after relaunch"); return }
            #expect(try await draft(in: reopened) == "The agent's")
        }
    }

    @Test func aReopenedEditorCannotVerifyTheDepartingEditorsBaseline() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try Data([255]).write(to: f.file)
        try f.poll(turn: f.turn)
        try f.write("B")
        let reopened = WritingWorkspaceDocuments()
        let opening = try reopened.account(f.read(), in: f.root, initialized: false, turn: nil)
        reopened.set(opening.documents)
        #expect(reopened.all.first?.text == "B")
        let later = UUID()
        try reopened.turnBoundary(in: f.root, ending: f.turn, starting: later)
        try Data([255]).write(to: f.file)
        _ = try reopened.account(f.read(), in: f.root, initialized: true, turn: later)
        try f.write("B")
        _ = try reopened.account(f.read(), in: f.root, initialized: true, turn: nil)
        try reopened.turnBoundary(in: f.root, ending: later)
        #expect(await f.observer.history.refusal(for: [later]) != nil)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
    }

    @Test func eachTurnThatSawTheUnreadableRouteIsObstructed() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try Data([0]).write(to: f.file)
        let later = UUID()
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try f.editor.turnBoundary(in: f.root, ending: f.turn, starting: later)
        try f.editor.turnBoundary(in: f.root, ending: later)
        for turn in [f.turn, later] {
            #expect(await f.observer.history.refusal(for: [turn]) != nil)
        }
        try f.write("Changed")
        try f.poll(turn: nil)
        for turn in [f.turn, later] {
            #expect(await f.observer.history.refusal(for: [turn]) != nil)
        }
    }

    @Test func conflictSnapshotsWithNullCanBeExported() {
        let answer = DevotionalAgentRevision(kind: .conflictAnswer, beforeMarkdown: "a\0b", afterMarkdown: "c\0d")
        let before = DevotionalAgentRevisionHistoryView.versionActions(for: answer, snapshot: .before)
        let after = DevotionalAgentRevisionHistoryView.versionActions(for: answer, snapshot: .after)
        #expect(before.restore == nil && before.recovery?.afterMarkdown == "a\0b")
        #expect(after.restore == nil && after.recovery?.afterMarkdown == "c\0d")
    }

    @Test(arguments: [DevotionalAgentRevisionKind.conflictAnswer, .incomingChange])
    func protectedSnapshotsBeginningWithALiteralSignatureCanBeCopied(_ kind: DevotionalAgentRevisionKind) throws {
        let answer = DevotionalAgentRevision(
            kind: kind, beforeMarkdown: "\u{FEFF}Mine", afterMarkdown: "\u{FEFF}File"
        )
        for side in [DevotionalAgentRevisionHistoryView.Snapshot.before, .after] {
            let actions = DevotionalAgentRevisionHistoryView.versionActions(for: answer, snapshot: side)
            guard let copy = actions.recovery else { Issue.record("Missing copy for \(side)"); continue }
            var issues = [String]()
            let expected = side == .before ? answer.beforeMarkdown : answer.afterMarkdown
            WorkspaceRecoverySheet.copyText(copy, issues: &issues) { $0.utf8.elementsEqual(expected.utf8) }
            #expect(issues.isEmpty)
        }
    }

    @Test func exitDrainsCleanCompanionDownloadsBeforeRelease() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("B")
        try await f.install("C")
        try #require(f.editor.dirty.isEmpty)
        let writer = f.observer.history
        let reached = CompanionWriteGate(), release = CompanionWriteGate(), finished = CompanionWriteGate()
        var released = false
        writer.beforeWrite = { reached.open(); await release.wait() }
        defer { writer.beforeWrite = nil }
        f.editor.exit.leave(
            queue: WorkspaceRecoveryQueue(writes: LampPendingWrites()) { _ in Issue.record("Unexpected recovery") },
            documents: f.editor, files: .init(workspace: f.root, writingID: "w", localRoot: nil),
            save: { _ in Issue.record("A clean companion should not be saved") },
            saveReported: {}, whenPageTextIsIn: { $0() }, saveProse: {},
            finished: { released = true; reached.open(); finished.open() }
        )
        await reached.wait()
        #expect(!released)
        #expect(f.editor.observations === f.observer)
        do { try await f.install("D") }
        catch { Issue.record(error) }
        release.open()
        await finished.wait()
        #expect(f.editor.observations == nil)
        #expect(f.observer.outstanding.isEmpty)
        let records = try await f.history()
        #expect(records.map(\.kind) == [.incomingChange, .incomingChange, .incomingChange])
        #expect(records.map(\.beforeMarkdown) == ["A", "B", "C"])
        #expect(records.map(\.afterMarkdown) == ["B", "C", "D"])
    }

    @Test(arguments: ["use", "keep", "remove", "failure", "late", "backup", "staged", "invalid", "writeFailure"])
    func conflictAnswersProtectTheLastTyping(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let id = "outline.md"
        f.editor.takeFromSurface("Mine", in: id)
        if mode == "remove" {
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
        } else {
            try await f.install("B")
        }
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        try #require(f.editor.all.first?.hasExternalConflict == true)
        let writer = f.observer.history
        await writer.wait()
        let reached = CompanionWriteGate(), release = CompanionWriteGate(), finished = CompanionWriteGate()
        writer.waiting = { reached.open() }
        writer.reserve { await release.wait() }
        var page = "Mine"
        var reads = 0
        let files = WorkspaceRecoveryFiles(
            workspace: f.root, writingID: "w", localRoot: ["backup", "staged"].contains(mode) ? f.root.appendingPathComponent("copies") : nil
        )
        defer { writer.waiting = nil; writer.beforeWrite = nil }
        withObservationTracking {
            _ = f.editor.operationError
        } onChange: {
            Task { @MainActor in finished.open() }
        }
        f.editor.answerConflict(
            id, ["keep", "invalid", "writeFailure"].contains(mode) ? .keepMine : .useFile, recovery: files,
            afterPageText: { action in
                reads += 1
                f.editor.takeFromSurface(page, in: id)
                action()
                if reads == 2 { finished.open() }
            }, afterReadBack: { $0() },
            refresh: { Issue.record("Unexpected refresh"); finished.open() },
            useFile: { id in f.editor.acceptExternal(id); finished.open() },
            keepMine: { _, intent in
                defer { finished.open() }
                if mode == "writeFailure" {
                    return f.editor.save(f.editor.all[0], in: f.root, closed: false, intent: intent) { _, _, _ in
                        throw CocoaError(.fileWriteNoPermission)
                    }
                }
                return f.editor.save(f.editor.all[0], in: f.root, closed: false, intent: intent)
            }
        )
        await reached.wait()
        #expect(reads == 0)
        page = mode == "invalid" ? "Late\0typing" : "Late typing"
        writer.beforeWrite = {
            if mode == "failure" || mode == "backup" { throw CocoaError(.fileWriteNoPermission) }
            if mode == "late" { page = "Even later" }
        }
        release.open()
        await finished.wait()
        await writer.wait()
        if ["failure", "late", "invalid", "writeFailure"].contains(mode) {
            #expect(f.editor.all.first?.hasExternalConflict == true)
            #expect(f.editor.all.first?.text == page)
            if mode != "late" { #expect(f.editor.operationError != nil) }
            let records = try await f.history()
            if mode == "late" || mode == "writeFailure" {
                #expect(records.map(\.kind) == [.incomingChange, .recoveredTyping])
                #expect(records.last?.afterMarkdown == (mode == "late" ? "Late typing" : "B"))
                #expect(try String(contentsOf: f.file, encoding: .utf8) == "B")
            } else {
                #expect(records.map(\.kind) == [.incomingChange])
            }
            return
        }
        #expect(f.editor.all.first?.hasExternalConflict != true)
        if mode == "backup" {
            let copies = await files.copies(for: id, report: { Issue.record(Comment(rawValue: $0)) })
            #expect(try await copies.first?.load().afterMarkdown == page)
            return
        }
        let records = try await f.history()
        let expected: [DevotionalAgentRevisionKind] = mode == "staged"
            ? [.incomingChange, .conflictAnswer] : [.incomingChange, .recoveredTyping, .conflictAnswer]
        #expect(records.map(\.kind) == expected)
        #expect(records.last?.turnID == nil)
        #expect(records.last?.beforeMarkdown == (mode == "keep" ? "B" : page))
        #expect(records.last?.afterMarkdown == (mode == "keep" ? page : mode == "remove" ? "" : "B"))
    }
}
