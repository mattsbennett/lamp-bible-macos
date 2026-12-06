import Foundation
import LampCore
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

    private func token(_ count: Int) throws -> DevotionalAgentRevisionStore.HistoryToken {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let folder = workspace.appendingPathComponent(".lamp/revisions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<count {
            try Data("{}".utf8).write(to: folder.appendingPathComponent("\(index).json"))
        }
        return DevotionalAgentRevisionStore.historyToken(in: workspace)
    }

    /// The history's folder is listed away from the main thread, so a
    /// listing can come back after a read it would repeat, or after the pane
    /// installed a history of its own. Taken up then, it set the held state
    /// back to its own, and a read from before a restore passed the check
    /// and put the history from before the restore back.
    @Test func aListingOvertakenByAReadOrARestoreIsDropped() throws {
        let a = try token(1), b = try token(2)
        #expect(a != b)
        let poll = AgentPanePoll()

        let first = poll.historyListing()
        let second = poll.historyListing()
        let read = try #require(poll.historyRead(listedAt: first, found: a), "a moved folder is read")
        poll.historyInstalled(at: b)  // a restore installs its own history
        #expect(poll.historyRead(listedAt: second, found: a) == nil, "a listing from before the restore was taken up")
        #expect(!poll.mayShowHistory(read: read), "a read from before the restore was shown over it")

        // The next pass lists afresh, finds what the restore left, and
        // reads nothing; once the folder moves again, it reads.
        #expect(poll.historyRead(listedAt: poll.historyListing(), found: b) == nil)
        let next = try #require(poll.historyRead(listedAt: poll.historyListing(), found: a))
        #expect(poll.mayShowHistory(read: next))
        let newer = try #require(poll.historyRead(listedAt: poll.historyListing(), found: b))
        #expect(!poll.mayShowHistory(read: next), "an older read was shown after a newer one was asked for")
        #expect(poll.mayShowHistory(read: newer))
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
