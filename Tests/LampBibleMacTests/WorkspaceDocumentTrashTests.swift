import Foundation
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// A writer moving one of a writing's documents to the Trash: what the store
/// will move (`WorkspaceTextFileStore.moveToTrash`), and what the document's
/// history is given (`WorkspaceDocumentDeletion`).
struct WorkspaceDocumentTrashTests {
    private func workspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A trasher that records what it was given and moves nothing to the
    /// real Trash.
    private final class Trasher {
        var trashed: [URL] = []
        func trash(_ url: URL) throws {
            trashed.append(url)
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func aDocumentOfTheWritingsOwnIsMoved() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        try "An outline.".write(to: file, atomically: true, encoding: .utf8)
        let trasher = Trasher()
        try WorkspaceTextFileStore.moveToTrash(file, in: root, trash: trasher.trash)
        #expect(trasher.trashed == [file])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// Never the draft, a file Lamp writes for the assistant, a file below
    /// the top (a context file is removed by its own act), a file outside
    /// the workspace, or a link.
    @Test func whatIsNotTheWritersOwnDocumentIsRefused() throws {
        let root = try workspace()
        let outside = try workspace()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let context = root.appendingPathComponent("context", isDirectory: true)
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        let elsewhere = outside.appendingPathComponent("elsewhere.md")
        var refused = [
            root.appendingPathComponent("draft.md"),
            root.appendingPathComponent("AGENTS.md"),
            root.appendingPathComponent("CLAUDE.md"),
            context.appendingPathComponent("source.md"),
            elsewhere,
        ]
        for file in refused {
            try "Text.".write(to: file, atomically: true, encoding: .utf8)
        }
        let link = root.appendingPathComponent("linked.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        refused.append(link)

        let trasher = Trasher()
        for file in refused {
            #expect(throws: (any Error).self, "\(file.lastPathComponent)") {
                try WorkspaceTextFileStore.moveToTrash(file, in: root, trash: trasher.trash)
            }
        }
        #expect(trasher.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    /// The writer's unsaved words go into the history before the removal,
    /// both as theirs and under no turn, so an undo of a turn running
    /// meanwhile finds nothing of the turn's in this document.
    @Test func unsavedWordsAreFiledAsTheWritersBeforeTheRemoval() {
        let steps = WorkspaceDocumentDeletion.revisions(
            persisted: "Saved.", onDisk: "Saved.", text: "Saved. Typed since."
        )
        #expect(steps == [
            .init(kind: .userEdit, before: "Saved.", after: "Saved. Typed since.", isTheTurns: false),
            .init(kind: .userEdit, before: "Saved. Typed since.", after: "", isTheTurns: false),
        ])
    }

    /// Nothing unsaved: only the removal, the writer's.
    @Test func aCleanDocumentRecordsOnlyItsRemoval() {
        #expect(WorkspaceDocumentDeletion.revisions(
            persisted: "Saved.", onDisk: "Saved.", text: "Saved."
        ) == [.init(kind: .userEdit, before: "Saved.", after: "", isTheTurns: false)])
    }

    /// The file had moved on unseen: that change is recorded as a save
    /// records it, whoever's it was, before the writer's own steps.
    @Test func aChangeTheEditorNeverSawIsRecordedFirst() {
        let steps = WorkspaceDocumentDeletion.revisions(
            persisted: "Saved.", onDisk: "Rewritten.", text: "Saved."
        )
        #expect(steps.first == .init(kind: .agentEdit, before: "Saved.", after: "Rewritten.", isTheTurns: true))
        #expect(steps.last == .init(kind: .userEdit, before: "Saved.", after: "", isTheTurns: false))
        #expect(steps.count == 3)
    }
}
