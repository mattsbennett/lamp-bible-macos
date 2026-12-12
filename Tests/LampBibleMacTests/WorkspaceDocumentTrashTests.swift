import Foundation
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

@MainActor
struct WorkspaceDocumentTrashTests {
    @Test(arguments: ["saved", "external", "download", "empty"])
    func trashConsumesThePreimageOnlyOnce(_ mode: String) async throws {
        let f = try ObservationFixture(mode == "empty" ? "" : "A")
        defer { f.remove() }
        if mode == "download" { try await f.install("B") }
        if mode == "external" { try f.write("B") }
        let document = f.editor.all[0]
        let held = try #require(f.observer.prepareTrash(document, turn: f.turn))
        if mode == "download" || mode == "external" {
            let history = try await f.history()
            #expect(history.map(\.kind) == [mode == "download" ? .incomingChange : .agentEdit])
        }
        f.editor.set([])
        let change = try await WorkspaceTextFileStore.moveToTrash(f.file, in: f.root, expecting: held) {
            try FileManager.default.removeItem(at: $0)
        }
        await f.observer.trashed(document, publication: change, turn: f.turn)
        #expect(f.observer.outstanding.isEmpty)
        try f.poll(turn: UUID())
        let history = try await f.history()
        switch mode {
        case "empty":
            #expect(history.isEmpty)
        case "saved":
            #expect(history.map(\.kind) == [.userEdit])
            #expect(history.last?.beforeMarkdown == "A")
        default:
            #expect(history.map(\.kind) == [mode == "download" ? .incomingChange : .agentEdit, .userEdit])
            #expect(history.first?.beforeMarkdown == "A")
            #expect(history.first?.turnID == (mode == "download" ? nil : f.turn))
            #expect(history.last?.beforeMarkdown == "B")
        }
        #expect(history.last?.turnID == nil)
        _ = try await f.marks()
    }
}

extension WorkspaceDocumentTrashTests {
    @Test func trashAfterExitUsesTheReturnedRemoval() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let document = f.editor.all[0]
        let held = try #require(f.observer.prepareTrash(document, turn: f.turn))
        f.editor.set([])
        let done = AsyncStream<Void>.makeStream()
        f.editor.exit.leave(
            queue: WorkspaceRecoveryQueue(writes: LampPendingWrites()) { _ in Issue.record("Failed recovery") },
            documents: f.editor, files: .init(workspace: f.root, writingID: "w", localRoot: f.root),
            save: { _ in }, saveReported: {}, whenPageTextIsIn: { $0() }, saveProse: {},
            finished: { done.continuation.finish() }
        )
        for await _ in done.stream {}
        let change = try await WorkspaceTextFileStore.moveToTrash(f.file, in: f.root, expecting: held) {
            try FileManager.default.removeItem(at: $0)
        }
        await f.observer.trashed(document, publication: change, turn: f.turn)
        let history = try await f.history()
        #expect(history.map(\.kind) == [.userEdit])
        #expect(history.first?.beforeMarkdown == "A" && history.first?.turnID == nil)
    }

    @Test func trashRefusesANullPreimageAndObstructsUndo() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try f.write("A\0B")
        #expect(f.observer.prepareTrash(f.editor.all[0], turn: f.turn) == nil)
        #expect(try Data(contentsOf: f.file) == Data("A\0B".utf8))
        try f.write("A")
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(f.observer.outstanding.isEmpty)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        #expect(try await f.history().isEmpty)
    }
}
