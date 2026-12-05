import Foundation
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// The writing editor's poll reads its workspace away from the main thread,
/// then looks at what it read on the main thread. A read can be overtaken
/// while it is away: the editor writes a file, a file goes to the Trash,
/// another look takes in what the disk held, or a file is opened by hand.
/// Looked at after any of those, a read could put a save back, record the
/// assistant's change twice, or call an open file deleted, so it is read
/// again instead.
@MainActor
struct WorkspacePollReadTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sources", isDirectory: true), withIntermediateDirectories: true
        )
        try "The prose.".write(to: root.appendingPathComponent("draft.md"), atomically: true, encoding: .utf8)
        try "An outline.".write(to: root.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8)
        try "A source.".write(
            to: root.appendingPathComponent("sources/notes.md"), atomically: true, encoding: .utf8
        )
        return root
    }

    /// A read holds what the editor's own look would read on the main
    /// thread: the companions, the draft left out, and each file opened by
    /// hand that the listing does not reach.
    @Test func aReadHoldsTheCompanionsAndTheFilesOpenedByHand() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let read = WorkspaceRead.of(root, handOpened: [
            ("sources/notes.md", root.appendingPathComponent("sources/notes.md")),
            ("outline.md", root.appendingPathComponent("outline.md")),
        ])
        #expect(read.available)
        #expect(try read.companions.get().map { $0.url.lastPathComponent } == ["outline.md"])
        #expect(read.reopened.map(\.contents) == ["A source."], "an open file the listing reaches is not read twice")
        #expect(read.askedAbout == ["sources/notes.md", "outline.md"])
    }

    @Test func aMissingWorkspaceReadsAsNotThere() {
        let read = WorkspaceRead.of(
            FileManager.default.temporaryDirectory.appendingPathComponent("lamp-poll-none-\(UUID().uuidString)"),
            handOpened: []
        )
        #expect(!read.available)
        #expect((try? read.companions.get()) == [])
    }

    @Test func aReadIsLookedAtOnlyIfNothingOvertookIt() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let looks = WorkspaceLooks()
        let began = looks.changes
        let read = WorkspaceRead.of(root, handOpened: [
            ("sources/notes.md", root.appendingPathComponent("sources/notes.md")),
        ])
        #expect(looks.mayLookAt(read, begunAt: began, handOpenedNow: ["sources/notes.md"]))
        #expect(looks.mayLookAt(read, begunAt: began, handOpenedNow: []), "a file closed since is no matter")
        #expect(
            !looks.mayLookAt(read, begunAt: began, handOpenedNow: ["sources/notes.md", "sources/more.md"]),
            "a file opened by hand since the read began would be taken for deleted"
        )
        looks.changes += 1
        #expect(
            !looks.mayLookAt(read, begunAt: began, handOpenedNow: ["sources/notes.md"]),
            "a write, a trashing or a look since the read began"
        )
    }

    /// Every change a read could miss is counted where it is made. Read
    /// rather than driven, because each is inside the editor's view.
    @Test func everyWriteTheEditorMakesThereIsCounted() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/DevotionalEditorView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        for write in ["WorkspaceTextFileStore.writeOpened(", "WorkspaceTextFileStore.createMarkdownDocument("] {
            let parts = source.components(separatedBy: write)
            #expect(parts.count == 2, "\(write) is made \(parts.count - 1) times")
            let after = parts.dropFirst().first.map { String($0.prefix(300)) } ?? ""
            #expect(after.contains("workspaceLooks.changes += 1"), "\(write) is not counted")
        }
        let trash = try #require(source.range(of: "WorkspaceTextFileStore.moveToTrash(document.url"))
        let before = source[source.index(trash.lowerBound, offsetBy: -600)..<trash.lowerBound]
        #expect(before.contains("looks.changes += 1"), "a file going to the Trash is not counted")
        let look = try #require(source.range(of: "private func lookAtWorkspace("))
        #expect(source[look.upperBound...].prefix(400).contains("workspaceLooks.changes += 1"), "a look is not counted")
        let monitor = try #require(source.range(of: "private func monitorWorkspaceDocuments()"))
        #expect(source[monitor.upperBound...].prefix(400).contains("pollWorkspace()"))
    }
}
