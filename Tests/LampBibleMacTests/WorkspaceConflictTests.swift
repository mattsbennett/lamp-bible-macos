import Foundation
import Testing
@testable import LampBibleMac

/// A document holding a file's text as a conflict, once its words come to
/// match the file's (`WorkspaceConflictSettling`), and what the editor says
/// about one (`WorkspaceConflictWording`).
struct WorkspaceConflictTests {
    private let disk = "The first paragraph, as the file now holds it."
    private let mine = "The first paragraph, as I was writing it."

    /// Two versions stand: the conflict is kept.
    @Test func aConflictWithTwoVersionsStands() {
        #expect(WorkspaceConflictSettling.of(
            text: mine, externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// The words match, but the page may hold typing it has not reported.
    /// The conflict is what stops a save writing that typing over the file
    /// unasked, so it is not cleared on the words alone.
    @Test func matchingWordsAreNotSettledWhileThePageMayHoldTyping() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: disk, disk: disk, pageMayHoldTyping: true
        ) == .readPageFirst)
    }

    /// Read, the page brought nothing: there is nothing left to choose, and
    /// the conflict goes. Kept, the document is clean, so no save ever
    /// cleared it and the tab stayed marked.
    @Test func matchingWordsSettleOnceThePageIsRead() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .clear)
    }

    /// Read, the page brought typing: two versions again.
    @Test func typingThePageBroughtKeepsTheConflict() {
        #expect(WorkspaceConflictSettling.of(
            text: disk + " A sentence typed just now.", externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// A save found the file changed and held its text as a conflict; the
    /// file then went back to what the document saved. Nothing stands
    /// against the writer's words, which are still unsaved: the conflict
    /// goes, and they save as any edit does. Kept, it could not be answered,
    /// since neither answer acts on a version no longer in the file.
    @Test func aConflictWhoseFileWentBackToTheSavedTextGoes() {
        let saved = "The first paragraph."
        #expect(WorkspaceConflictSettling.of(
            text: mine, externalText: disk, disk: saved, pageMayHoldTyping: true
        ) == .clear)
    }

    /// No conflict, nothing to settle, whatever the words.
    @Test func noConflictIsLeftAlone() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: nil, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// The other version is not always an assistant's, nor made outside
    /// Lamp: a sync pass brings the writer's own edit from another device
    /// the same way. So it is named by where it is.
    @Test func theWordingNamesNeitherAnAssistantNorOutsideLamp() {
        for removed in [false, true] {
            let wording = WorkspaceConflictWording.of(removed: removed)
            for text in [wording.message, wording.status, wording.useFile, wording.keepMine, wording.help] {
                #expect(!text.localizedCaseInsensitiveContains("agent"), "\(text)")
                #expect(!text.localizedCaseInsensitiveContains("assistant"), "\(text)")
                #expect(!text.localizedCaseInsensitiveContains("outside Lamp"), "\(text)")
            }
        }
    }

    /// A removal is answered by closing its tab or writing it back, not by a
    /// "version" there no longer is.
    @Test func aRemovalIsAnsweredByClosingOrKeeping() {
        let removed = WorkspaceConflictWording.of(removed: true)
        #expect(removed.useFile == "Close Tab")
        #expect(removed.keepMine == "Keep It")
        #expect(WorkspaceConflictWording.of(removed: false) != removed)
    }
}

@MainActor
struct WorkspaceConflictAnswerTests {
    @Test func historyNamesTheThreeProtectedChanges() {
        #expect(DevotionalAgentRevisionHistoryView.revisionKindTitle(.incomingChange) == "From another device")
        #expect(DevotionalAgentRevisionHistoryView.revisionKindTitle(.conflictAnswer) == "Your answer to a conflict")
        #expect(DevotionalAgentRevisionHistoryView.revisionKindTitle(.recoveredTyping) == "Recovered typing")
    }

    private final class Gate {
        var resume: (() -> Void)? {
            didSet { waiting?.resume(); waiting = nil }
        }
        private var waiting: CheckedContinuation<Void, Never>?
        func wait() async {
            if resume == nil { await withCheckedContinuation { waiting = $0 } }
        }
    }

    @Test(arguments: [WorkspaceConflictAnswer.keepMine, .useFile])
    func bothWaitsPrecedeTheAnswerAndTheLastTypingCounts(_ answer: WorkspaceConflictAnswer) async throws {
        let fixture = try ObservationFixture()
        defer { fixture.remove() }
        let url = fixture.file
        try "disk".write(to: url, atomically: true, encoding: .utf8)
        let workspace = fixture.editor
        var document = DevotionalWorkspaceEditorDocument(url: url, text: "mine", persistedText: "disk")
        document.externalText = "disk"
        workspace.set([document])
        let binding = workspace.surfaceTextBinding(document.id) { true }
        let page = Gate()
        let readBack = Gate()
        var discarded: [String] = []
        workspace.answerConflict(
            document.id, answer,
            afterPageText: { page.resume = $0 },
            afterReadBack: { readBack.resume = $0 },
            refresh: { Issue.record("The file hasn't changed") },
            useFile: { id in
                discarded.append(binding.wrappedValue)
                workspace.acceptExternal(id)
            },
            keepMine: { id, intent in
                guard let current = workspace.all.first(where: { $0.id == id }) else {
                    Issue.record("The selected document is missing")
                    return nil
                }
                return workspace.save(current, in: url.deletingLastPathComponent(), closed: false, intent: intent)
            }
        )
        await page.wait()
        #expect(page.resume != nil)
        #expect(readBack.resume == nil)
        #expect(workspace.all == [document])
        binding.wrappedValue = "first read"
        page.resume?()
        #expect(readBack.resume != nil)
        #expect(workspace.all.first?.hasExternalConflict == true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "disk")
        binding.wrappedValue = "last typing"
        let firstRead = try #require(readBack.resume)
        page.resume = nil
        readBack.resume = nil
        firstRead()
        await page.wait()
        page.resume?()
        readBack.resume?()
        await fixture.observer.history.wait()
        let kept = answer == .keepMine ? "last typing" : "disk"
        #expect(try String(contentsOf: url, encoding: .utf8) == kept)
        #expect(workspace.all.first?.text == kept)
        #expect(workspace.all.first?.hasExternalConflict == false)
        #expect(discarded == (answer == .useFile ? ["last typing"] : []))
    }

    @Test(arguments: [WorkspaceConflictAnswer.useFile, .keepMine])
    func aNewConflictWhileWaitingNeedsItsOwnAnswer(_ answer: WorkspaceConflictAnswer) async throws {
        // Staging retains the page reader until it either rejects the
        // answer or asks for the page again. Drive every read it requests.
        final class Pages {
            let requests: AsyncStream<() -> Void>.Continuation
            init(_ requests: AsyncStream<() -> Void>.Continuation) { self.requests = requests }
            deinit { requests.finish() }
        }
        let fixture = try ObservationFixture()
        defer { fixture.remove() }
        let url = fixture.file
        let workspace = fixture.editor
        let pages = AsyncStream<() -> Void>.makeStream()
        var document = DevotionalWorkspaceEditorDocument(url: url, text: "mine", persistedText: "shown")
        document.externalText = "shown"
        workspace.set([document])
        workspace.answerConflict(
            document.id, answer,
            afterPageText: { [reader = Pages(pages.continuation)] in reader.requests.yield($0) },
            afterReadBack: { $0() },
            refresh: { Issue.record("The conflict already changed") },
            useFile: { _ in Issue.record("Accepted a different file") },
            keepMine: { _, _ in Issue.record("Overwrote a different file"); return nil }
        )
        var reads = 0
        for await resume in pages.stream {
            reads += 1
            if reads == 1 {
                // Both the document and the file agree on the new conflict.
                try "later".write(to: url, atomically: true, encoding: .utf8)
                document.externalText = "later"
                workspace.set([document])
            }
            resume()
        }
        #expect(reads == 1)
        #expect(workspace.all == [document])
    }
}

extension WorkspaceConflictAnswerTests {
    @Test func arrivalsDuringRecoveryPrecedeAnAnswerEvenWhenTheFileReturns() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("B")
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        let page = Gate()
        var refreshed = false
        f.editor.answerConflict(
            "outline.md", .useFile, afterPageText: { page.resume = $0 }, afterReadBack: { $0() },
            refresh: { refreshed = true }, useFile: f.editor.acceptExternal, keepMine: { _, _ in Issue.record("Kept mine"); return nil }
        )
        await page.wait()
        let first = try #require(page.resume)
        page.resume = nil
        first()
        await page.wait()
        try await f.install("C")
        try await f.install("B")
        page.resume?()
        #expect(refreshed && f.editor.all.first?.hasExternalConflict == true)
        try f.poll(turn: UUID())
        let history = try await f.history()
        #expect(history.filter { $0.kind == .incomingChange }.map(\.afterMarkdown) == ["B", "C", "B"])
        #expect(!history.contains { $0.kind == .conflictAnswer })
    }
}
