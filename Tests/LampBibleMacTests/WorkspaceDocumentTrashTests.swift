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

    /// A trasher that records what it was given, and what the file held as
    /// it went, and moves nothing to the real Trash.
    private final class Trasher: @unchecked Sendable {
        var trashed: [URL] = []
        var contents: [String] = []
        func trash(_ url: URL) throws {
            trashed.append(url)
            contents.append((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func aDocumentOfTheWritingsOwnIsMoved() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        try "An outline.".write(to: file, atomically: true, encoding: .utf8)
        let trasher = Trasher()
        try await WorkspaceTextFileStore.moveToTrash(file, in: root, trash: { try trasher.trash($0) })
        #expect(trasher.trashed == [file])
        #expect(trasher.contents == ["An outline."])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// The file changed after the editor read it: nothing is written or
    /// moved, for the editor to look again.
    @Test func aFileThatChangedSinceItWasReadIsLeftAlone() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        try "Rewritten meanwhile.".write(to: file, atomically: true, encoding: .utf8)
        let trasher = Trasher()
        await #expect(throws: WorkspaceTextFileStore.TrashRefusal.fileChanged("outline.md")) {
            try await WorkspaceTextFileStore.moveToTrash(
                file, in: root, expecting: "As read.", trash: { try trasher.trash($0) }
            )
        }
        #expect(trasher.trashed.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Rewritten meanwhile.")
    }

    /// Never the draft, a file Lamp writes for the assistant, a file below
    /// the top (a context file is removed by its own act), a file outside
    /// the workspace, or a link.
    @Test func whatIsNotTheWritersOwnDocumentIsRefused() async throws {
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
            await #expect(throws: (any Error).self, "\(file.lastPathComponent)") {
                try await WorkspaceTextFileStore.moveToTrash(file, in: root, trash: { try trasher.trash($0) })
            }
        }
        #expect(trasher.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    /// A file with a byte-order mark reads as the editor read it, so it is
    /// not taken to have changed; one that no longer reads as text is.
    @Test func theFileIsComparedAsTheEditorReadsIt() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let marked = root.appendingPathComponent("marked.md")
        try (Data([0xEF, 0xBB, 0xBF]) + Data("With a mark.".utf8)).write(to: marked)
        let read = try String(contentsOf: marked, encoding: .utf8)
        let trasher = Trasher()
        try await WorkspaceTextFileStore.moveToTrash(marked, in: root, expecting: read, trash: { try trasher.trash($0) })
        #expect(trasher.trashed == [marked])

        let binary = root.appendingPathComponent("binary.md")
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: binary)
        await #expect(throws: WorkspaceTextFileStore.TrashRefusal.fileChanged("binary.md")) {
            try await WorkspaceTextFileStore.moveToTrash(binary, in: root, expecting: "As read.", trash: { try trasher.trash($0) })
        }
        #expect(FileManager.default.fileExists(atPath: binary.path))
    }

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
