import Foundation
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// How the editor records the removal of one of a writing's documents.
struct WorkspaceDocumentTrashTests {
    /// Saved first, a document's removal is the writer's, under no turn, so
    /// an undo of a turn running meanwhile finds nothing of the turn's here.
    @Test func aSavedDocumentRecordsOnlyItsRemovalAsTheWriters() {
        #expect(WorkspaceDocumentDeletion.revisions(persisted: "Saved.", onDisk: "Saved.") == [
            .init(kind: .userEdit, before: "Saved.", after: "", isTheTurns: false),
        ])
    }

    /// The file moved on unseen under a clean document: that change is
    /// recorded as a save records it, and the file goes as it is.
    @Test func aFileThatMovedOnUnseenIsRecordedBeforeItsRemoval() {
        #expect(WorkspaceDocumentDeletion.revisions(persisted: "Saved.", onDisk: "Rewritten.") == [
            .init(kind: .agentEdit, before: "Saved.", after: "Rewritten.", isTheTurns: true),
            .init(kind: .userEdit, before: "Rewritten.", after: "", isTheTurns: false),
        ])
    }

    /// An empty file goes with nothing to record of its removal.
    @Test func anEmptyFileRecordsNoRemoval() {
        #expect(WorkspaceDocumentDeletion.revisions(persisted: "", onDisk: "").isEmpty)
    }
}
