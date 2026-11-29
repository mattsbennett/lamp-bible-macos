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

    /// An undo or a restore begins here, so the text it replaces, and files
    /// in the history, is the writer's latest.
    @Test func anUndoOrARestoreTakesInWhatThePageHadNotReported() async {
        let editor = Editor(text: "Mine", unreported: "Mine, typed")
        let work = work(holding: "Mine")

        await work.takeInPageText(readPage: { await editor.readPage() }, liveWriting: { editor.text })

        #expect(editor.reads == 1)
        #expect(work.editorText == "Mine, typed")
    }
}
