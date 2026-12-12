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
        f.editor.set([])
        let change = try await WorkspaceTextFileStore.moveToTrash(f.file, in: f.root) {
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
