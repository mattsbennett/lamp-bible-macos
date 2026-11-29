import Foundation
import Testing
@testable import LampBibleMac

/// The agent pane reads the editor's page before it replaces the writing.
///
/// The page reports typing only after a 300 ms pause, and the pane's copy
/// of the writing (`WritingWorkspaceWork.editorText`) catches up only a
/// SwiftUI update after the editor's. A draft taken against that copy put
/// itself over the writer's last burst. These drive the decision with a
/// stand-in page: the editor's real page and its read are
/// `TipTapPageTextTests`'s, and the wiring in the pane is checked by
/// reading.
@MainActor
struct WritingWorkspaceWorkPageTextTests {
    /// The editor's text, and a burst its page holds and has not reported.
    /// Read, the page hands the burst to the editor, as `flush` does.
    @MainActor
    private final class Editor {
        var text: String
        var unreported: String?
        private(set) var reads = 0

        init(text: String, unreported: String? = nil) {
            self.text = text
            self.unreported = unreported
        }

        func readPage() async {
            reads += 1
            await Task.yield()
            if let unreported { text = unreported }
            unreported = nil
        }
    }

    private func work(holding text: String) -> WritingWorkspaceWork {
        let work = WritingWorkspaceWork()
        work.editorText = text
        return work
    }

    /// What `settle` handed its apply, or nil if it never called it.
    private func settled(
        _ outcome: DevotionalAgentDraftReconciler.Outcome,
        reconciledWith writing: String,
        in work: WritingWorkspaceWork, editor: Editor
    ) async -> Bool? {
        var answer: Bool?
        await work.settle(
            outcome, reconciledWith: writing,
            readPage: { await editor.readPage() }, liveWriting: { editor.text }
        ) { answer = $0 }
        return answer
    }

    @Test func aTakeOverTypingThePageHadNotReportedIsDropped() async {
        let editor = Editor(text: "Mine", unreported: "Mine, typed")
        let work = work(holding: "Mine")

        let applies = await settled(.take("The agent's"), reconciledWith: "Mine", in: work, editor: editor)

        #expect(editor.reads == 1, "the page is read before the take")
        #expect(applies == false, "the burst the read brought in is not replaced")
        #expect(editor.text == "Mine, typed")
    }

    @Test func anAdoptOverTypingThePageHadNotReportedIsDropped() async {
        let editor = Editor(text: "Mine", unreported: "Mine, typed")
        let work = work(holding: "Mine")

        let applies = await settled(.adopt("Another window's"), reconciledWith: "Mine", in: work, editor: editor)

        #expect(editor.reads == 1)
        #expect(applies == false)
    }

    /// The read finds nothing new: the take goes ahead, so the read is not
    /// what makes every take fail.
    @Test func aTakeWithNothingUnreportedIsApplied() async {
        let editor = Editor(text: "Mine")
        let work = work(holding: "Mine")

        let applies = await settled(.take("The agent's"), reconciledWith: "Mine", in: work, editor: editor)

        #expect(editor.reads == 1)
        #expect(applies == true)
    }

    /// Typing the editor holds already, and the box has not heard of yet,
    /// drops a take whether or not the page has anything left to give.
    @Test func typingTheBoxHasNotHeardOfDropsATake() async {
        let editor = Editor(text: "Mine, typed")
        let work = work(holding: "Mine")

        let applies = await settled(.take("The agent's"), reconciledWith: "Mine", in: work, editor: editor)

        #expect(applies == false)
    }

    /// The poll runs several times a second; only a pass that would
    /// replace the writing waits on the page.
    @Test func aPassThatReplacesNothingDoesNotReadThePage() async {
        for outcome: DevotionalAgentDraftReconciler.Outcome in [.unchanged, .keep(note: "Kept")] {
            let editor = Editor(text: "Mine", unreported: "Mine, typed")
            let work = work(holding: "Mine")

            let applies = await settled(outcome, reconciledWith: "Mine", in: work, editor: editor)

            #expect(editor.reads == 0, "\(outcome)")
            #expect(applies == true, "\(outcome)")
        }
    }

    // MARK: - An undo or a restore

    private struct WriteFailed: Error {}

    /// An undo or a restore begins here, so the text it replaces, and files
    /// in the history, is the writer's latest.
    @Test func anUndoOrARestoreTakesInWhatThePageHadNotReported() async throws {
        let editor = Editor(text: "Mine", unreported: "Mine, typed")
        let work = work(holding: "Mine")
        var synchronised: [String] = []

        try await work.takeInPageText(
            readPage: { await editor.readPage() }, liveWriting: { editor.text },
            synchronize: { synchronised.append($0) }
        )

        #expect(editor.reads >= 1, "the page is read before the text is taken")
        #expect(work.editorText == "Mine, typed")
        #expect(synchronised == ["Mine, typed"], "and it reaches the workspace")
    }

    /// Typed on while the synchronise ran: synchronised again, so the job
    /// replaces text that is in the draft, not text that is nowhere.
    @Test func typingDuringTheSynchroniseIsSynchronisedToo() async throws {
        let editor = Editor(text: "Mine")
        let work = work(holding: "Mine")
        var synchronised: [String] = []

        try await work.takeInPageText(
            readPage: { await editor.readPage() }, liveWriting: { editor.text },
            synchronize: { text in
                synchronised.append(text)
                if synchronised.count == 1 { editor.text = "Mine, typed on" }
            }
        )

        #expect(synchronised == ["Mine", "Mine, typed on"])
        #expect(work.editorText == "Mine, typed on")
    }

    /// A word typed on the page while the synchronise runs, which the page
    /// has not reported yet, is taken in too: the editor's text alone would
    /// still match what was synchronised.
    @Test func typingThePageHasNotReportedDuringTheSynchroniseIsTakenIn() async throws {
        let editor = Editor(text: "Mine")
        let work = work(holding: "Mine")
        var synchronised: [String] = []

        try await work.takeInPageText(
            readPage: { await editor.readPage() }, liveWriting: { editor.text },
            synchronize: { text in
                synchronised.append(text)
                if synchronised.count == 1 { editor.unreported = "Mine, typed on" }
            }
        )

        #expect(synchronised == ["Mine", "Mine, typed on"])
        #expect(work.editorText == "Mine, typed on")
    }

    /// Typing that never settles stops the job rather than letting it
    /// replace what was typed last.
    @Test func typingThatKeepsMovingStopsTheJob() async {
        let editor = Editor(text: "Mine")
        let work = work(holding: "Mine")
        var tries = 0

        await #expect(throws: WritingWorkspaceWork.WritingKeptMoving.self) {
            try await work.takeInPageText(
                readPage: { await editor.readPage() }, liveWriting: { editor.text },
                synchronize: { _ in
                    tries += 1
                    editor.text += "."
                }
            )
        }
        #expect(tries == WritingWorkspaceWork.takeInTries, "bounded")
    }

    /// A synchronise that fails stops the job, so a read-only workspace
    /// cannot have the writer's typing replaced with no record of it.
    @Test func aSynchroniseThatFailsStopsTheJob() async {
        let editor = Editor(text: "Mine", unreported: "Mine, typed")
        let work = work(holding: "Mine")

        await #expect(throws: WriteFailed.self) {
            try await work.takeInPageText(
                readPage: { await editor.readPage() }, liveWriting: { editor.text },
                synchronize: { _ in throw WriteFailed() }
            )
        }
    }

    // MARK: - The marker a dropped pass leaves

    private typealias Pass = DevotionalAgentDraftReconciler.Pass<DevotionalAgentDraftReconciler.Outcome>

    /// An adopt dropped leaves the pane's marker where it was, so the next
    /// synchronise files the other window's text it would write over.
    @Test func anAdoptDroppedKeepsTheMarkerFromBeforeIt() {
        let adopt = Pass(outcome: .adopt("Theirs"), markerLeft: "Theirs")
        #expect(WritingWorkspaceWork.markerKept(from: adopt, stillHolds: false) == nil)
        #expect(WritingWorkspaceWork.markerKept(from: adopt, stillHolds: true) == "Theirs", "taken, it is this pane's")
    }

    /// A take dropped did write its marker and its history, so the pane
    /// keeps that marker, as does any other pass.
    @Test func aTakeDroppedKeepsTheMarkerItWrote() {
        let take = Pass(outcome: .take("The agent's"), markerLeft: "The agent's")
        #expect(WritingWorkspaceWork.markerKept(from: take, stillHolds: false) == "The agent's")
        let unchanged = Pass(outcome: .unchanged, markerLeft: "Mine")
        #expect(WritingWorkspaceWork.markerKept(from: unchanged, stillHolds: false) == "Mine")
    }
}
