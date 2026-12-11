import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The assistant pane's poll runs every 400 ms with the pane open, typing or
/// not, and each pass cost the main thread 12–17 ms: it decoded the deck's
/// status twice, read the Terminal's launch record and listed the history
/// there, and its own bookkeeping, held as the pane's state, drew the pane,
/// the chat and every message row in view at each pass. Each of those now
/// happens away from the main thread or not at all, and these hold that
/// what the poll is there to notice is still noticed.
@MainActor
struct AgentPanePollTests {
    private func makeWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-pane-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func deck(_ text: String = "Body") -> LampPresentationDeck {
        var deck = LampPresentationDeck.starter(title: "Psalm 23")
        deck.slides = (1...3).map { index in
            LampPresentationSlide(
                id: "slide-\(index)",
                layout: .titleAndBody,
                blocks: [.init(kind: .title, text: "Heading \(index)"), .init(kind: .body, text: "\(text) \(index)")]
            )
        }
        return deck
    }

    private func writeArtifact(_ data: Data, in workspace: URL) throws {
        try data.write(
            to: workspace.appendingPathComponent(DevotionalAgentWorkspaceStore.presentationFilename),
            options: .atomic
        )
    }

    // MARK: - The pane's bookkeeping draws nothing

    /// What the poll and the synchronise keep between passes is held in
    /// references nobody observes, so keeping it draws nothing. As the
    /// pane's own state, the flag an import holds was set and cleared at
    /// every pass, and each drew the pane and its chat again.
    @Test func thePollsBookkeepingIsNotDrawn() throws {
        for holder in [AgentPanePoll() as Any, WritingWorkspaceWork() as Any] {
            #expect(!(holder is any Observable))
            #expect(!(holder is any ObservableObject))
        }
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/Library/DevotionalAgentWorkspaceView.swift"),
            encoding: .utf8
        )
        // The marker moves at every synchronise, one at each pause in the
        // typing, and drew the pane and its chat as the writer paused.
        for name in ["isImportingPresentation", "studioEditCheck", "loadedRevisionsToken", "lastSyncedDraft"] {
            #expect(
                !source.contains("@State private var \(name)"),
                "\(name) is the pane's state again, and each pass that sets it draws the pane"
            )
        }
    }

    /// The history the poll reads is held apart from the pane's state and
    /// read only by the views that show it. An autosave records a revision
    /// at every pause in the typing, and as the pane's state each one drew
    /// the pane and its chat to change the count on one button.
    @Test func theHistoryDrawsOnlyWhatShowsIt() throws {
        let history: Any = WorkspaceHistory()
        #expect(history is any Observable)
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/Library/DevotionalAgentWorkspaceView.swift"),
            encoding: .utf8
        )
        #expect(!source.contains("@State private var revisions"), "the history is the pane's state again")
        #expect(source.contains("OwnObservationScope {\n                    Button(\"Revisions ("), "the history's button reads it in the pane's own scope")
    }

    // MARK: - The history

    private func revisionFolder(in workspace: URL) throws -> URL {
        let folder = workspace.appendingPathComponent(".lamp/revisions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The history is read again whenever its folder moves, and a read is
    /// shown only where the folder stood still while it ran. A read the
    /// folder moved under, by a sync, a compaction or a restore the pane
    /// read itself, is dropped, and the next pass reads again.
    @Test func aHistoryReadIsShownOnlyWhereItsFolderStoodStill() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        var gate = HistoryGate()
        let none = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        #expect(none == nil)
        #expect(gate.wantsRead(none), "the first pass reads")
        gate.beginRead()
        #expect(!gate.wantsRead(none), "a second read while one runs")
        let shown1 = gate.endRead(from: none, to: none, read: true)
        #expect(shown1)
        #expect(!gate.wantsRead(none))

        let folder = try revisionFolder(in: workspace)
        let made = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        #expect(gate.wantsRead(made), "the folder made was not seen")
        gate.beginRead()
        try Data("{}".utf8).write(to: folder.appendingPathComponent("1-a.json"), options: .atomic)
        let moved = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        let shown2 = gate.endRead(from: made, to: moved, read: true)
        #expect(!shown2, "a read the folder moved under was shown")
        #expect(gate.wantsRead(moved), "the next pass did not read again")
        gate.beginRead()
        let shown3 = gate.endRead(from: moved, to: moved, read: true)
        #expect(shown3)
        #expect(!gate.wantsRead(moved))

        // A restore the pane reads itself, while a poll's read runs.
        gate.beginRead()
        try Data("{}".utf8).write(to: folder.appendingPathComponent("2-b.json"), options: .atomic)
        let restored = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        gate.readHere(from: restored, to: restored)
        let shown4 = gate.endRead(from: moved, to: restored, read: true)
        #expect(!shown4, "the poll's older read was shown over the restore")
        #expect(!gate.wantsRead(restored))
    }

    /// A read that failed is tried again at the next pass, though the
    /// folder hasn't moved: it can fail with the folder standing still.
    @Test func aFailedHistoryReadIsTriedAgain() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        _ = try revisionFolder(in: workspace)
        let folder = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        var gate = HistoryGate()
        gate.beginRead()
        let failed = gate.endRead(from: folder, to: folder, read: false)
        #expect(!failed)
        #expect(gate.wantsRead(folder), "a failed read was taken for the history shown")
    }

    /// The history the poll reads is held decoded against the folder's
    /// identity as well as the count and the newest date. A revision sync
    /// replaces keeps its own date, so where that is older than the newest
    /// the count and the date stay put, and the decoded copy held from
    /// before was served again.
    @Test func aRevisionReplacedUnderAnOlderDateIsReadAgain() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let older = Date(timeIntervalSince1970: 1_800_000_000)
        try DevotionalAgentRevisionStore.record(kind: .agentEdit, before: "One", after: "Two", in: workspace, createdAt: older)
        try DevotionalAgentRevisionStore.record(
            kind: .userEdit, before: "Two", after: "Three", in: workspace, createdAt: older.addingTimeInterval(86_400 * 3)
        )
        let first = try DevotionalAgentRevisionStore.revisions(in: workspace)
        #expect(first.map(\.afterMarkdown).sorted() == ["Three", "Two"])

        // Sync's merge: the older file replaced whole, by a rename, its own
        // date put back.
        let folder = try revisionFolder(in: workspace)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
        let file = folder.appendingPathComponent(try #require(names.first))
        let dated = try #require(LampFileModification.date(of: file))
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["afterMarkdown"] as? String == "Two")
        json["afterMarkdown"] = "Two, as another Mac has it"
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: dated], ofItemAtPath: file.path)

        let again = try DevotionalAgentRevisionStore.revisions(in: workspace)
        #expect(again.map(\.afterMarkdown).sorted() == ["Three", "Two, as another Mac has it"], "the decoded history from before the merge was served")
    }

    /// Every writer of the folder adds, replaces or removes a whole file.
    /// Each moves the folder's identity, a file replaced by one of the same
    /// size dated back to the same moment included.
    @Test func everyWayTheHistoryChangesMovesItsFolder() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let folder = try revisionFolder(in: workspace)
        let file = folder.appendingPathComponent("1-a.json")
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        try Data(#"{"a":1}"#.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: instant], ofItemAtPath: file.path)
        var gate = HistoryGate()
        var seen = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
        gate.beginRead()
        let shown5 = gate.endRead(from: seen, to: seen, read: true)
        #expect(shown5)

        for (change, act) in [
            ("a file added", { try Data("{}".utf8).write(to: folder.appendingPathComponent("2-b.json"), options: .atomic) }),
            ("a file replaced at the same size, dated back", {
                try Data(#"{"a":2}"#.utf8).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: instant], ofItemAtPath: file.path)
            }),
            ("a file removed", { try FileManager.default.removeItem(at: folder.appendingPathComponent("2-b.json")) }),
        ] as [(String, () throws -> Void)] {
            try act()
            let now = DevotionalAgentRevisionStore.historyFolderIdentity(in: workspace)
            #expect(gate.wantsRead(now), "\(change) was not seen")
            gate.beginRead()
            let shown6 = gate.endRead(from: now, to: now, read: true)
            #expect(shown6)
            seen = now
        }
        #expect(!gate.wantsRead(seen))
    }

    // MARK: - The agent's deck

    /// A look that finds the deck as it was last taken takes nothing and says
    /// so in the workspace; any change to its bytes is taken, one of the
    /// same size written in the same moment included, since the bytes are
    /// what is compared.
    @Test func aDeckIsTakenWheneverItsBytesDifferFromTheLastTaken() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))

        let absent = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: nil)
        #expect(absent.changed == nil)
        #expect(LampPresentationImportStatusStore.read(in: workspace)?.outcome == .absent)

        let first = Data("deck one".utf8)
        try writeArtifact(first, in: workspace)
        #expect(try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: nil).changed == first)
        try await DevotionalAgentWorkspaceStore.markPresentationImported(first, in: workspace)

        let unchanged = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: nil)
        #expect(unchanged.changed == nil)
        #expect(LampPresentationImportStatusStore.read(in: workspace)?.outcome == .unchanged)

        let sameSize = Data("deck two".utf8)
        #expect(sameSize.count == first.count)
        try writeArtifact(sameSize, in: workspace)
        #expect(
            try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: nil).changed == sameSize,
            "a deck of the same size written straight after was not taken"
        )
    }

    /// What Slide Studio changed is worked out on the files' owner, handed
    /// from each look to the next while the library's copy stands, and
    /// worked out again once that copy is saved.
    @Test func studioEditsAreWorkedOutAgainOnceTheLibrarysCopyMoves() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let written = deck()
        let artifact = try LampPresentationDeckStore.encodedUnvalidated(written)
        try writeArtifact(artifact, in: workspace)
        try await DevotionalAgentWorkspaceStore.markPresentationImported(artifact, in: workspace)
        LampPresentationStudioEdits.recordWritten(written, in: workspace)
        LampPresentationImportStatusStore.write(
            LampPresentationImportStatus(outcome: .imported, message: "Imported.", deckID: written.id),
            in: workspace
        )
        var edited = written
        edited.slides[0].blocks[0].text = "Edited in Slide Studio"
        try store.save(edited)

        let first = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: nil)
        let check = try #require(first.studioEditCheck)
        #expect(check.edits?.changedSlideIDs == ["slide-1"])
        #expect(LampPresentationImportStatusStore.read(in: workspace)?.studioEdits?.changedSlideIDs == ["slide-1"])

        // Handed back with the library's copy as it was: the answer it
        // carries stands, and is not worked out again.
        let carried = StudioEditCheck(
            deckID: check.deckID, stamp: check.stamp, edits: .init(changedSlideIDs: ["carried"])
        )
        let second = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: carried)
        #expect(second.studioEditCheck?.edits?.changedSlideIDs == ["carried"])

        edited.slides[1].blocks[0].text = String(repeating: "Edited again. ", count: 20)
        try store.save(edited)
        let third = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: workspace, store: store, studioEdits: carried)
        #expect(
            third.studioEditCheck?.edits?.changedSlideIDs == ["slide-1", "slide-2"],
            "a save in Slide Studio was not seen"
        )
    }

    /// A failure is not written over a deck taken in since: with the writing
    /// open in two windows, one can take a corrected deck while the other's
    /// failure waits for the files.
    @Test func aFailureIsNotWrittenOverADeckTakenSince() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let corrected = Data("corrected deck".utf8)
        try writeArtifact(corrected, in: workspace)
        try await DevotionalAgentWorkspaceStore.markPresentationImported(corrected, in: workspace)
        LampPresentationImportStatusStore.write(
            LampPresentationImportStatus(outcome: .imported, message: "Imported."), in: workspace
        )
        _ = await DevotionalAgentWorkspaceStore.notePresentationFailed(
            LampPresentationImportStatus(issues: [], outcome: .failed, message: "Deck not imported: no."),
            in: workspace, store: store, studioEdits: nil
        )
        #expect(LampPresentationImportStatusStore.read(in: workspace)?.outcome == .imported)

        try writeArtifact(Data("a broken deck".utf8), in: workspace)
        _ = await DevotionalAgentWorkspaceStore.notePresentationFailed(
            LampPresentationImportStatus(issues: [], outcome: .failed, message: "Deck not imported: no."),
            in: workspace, store: store, studioEdits: nil
        )
        #expect(LampPresentationImportStatusStore.read(in: workspace)?.outcome == .failed, "a failure went unrecorded")
    }

    /// A deck that would not import is recorded with what Slide Studio
    /// changed, worked out on the files' owner as a look's is.
    @Test func aFailedImportIsRecordedWithTheStudioEdits() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = LampPresentationDeckStore(rootURL: workspace.appendingPathComponent("library", isDirectory: true))
        let written = deck()
        LampPresentationStudioEdits.recordWritten(written, in: workspace)
        LampPresentationImportStatusStore.write(
            LampPresentationImportStatus(outcome: .imported, message: "Imported.", deckID: written.id),
            in: workspace
        )
        var edited = written
        edited.slides[2].blocks[1].text = "Edited in Slide Studio"
        try store.save(edited)

        let check = await DevotionalAgentWorkspaceStore.notePresentationFailed(
            LampPresentationImportStatus(issues: [], outcome: .failed, message: "Deck not imported: no."),
            in: workspace, store: store, studioEdits: nil
        )
        #expect(check?.edits?.changedSlideIDs == ["slide-3"])
        let status = try #require(LampPresentationImportStatusStore.read(in: workspace))
        #expect(status.outcome == .failed)
        #expect(status.studioEdits?.changedSlideIDs == ["slide-3"])
    }
}
