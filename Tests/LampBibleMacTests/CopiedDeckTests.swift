import Foundation
@testable import LampBibleMac
@testable import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import Testing

/// A rescued writing's decks are copied under IDs of their own.
@Suite(.serialized) @MainActor
struct CopiedDeckTests {
    @Test func aRescuedWritingsPaneDoesNotImportItsDeckAgain() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = UUID().uuidString
        try await LampLibrary.$fixedMilliseconds.withValue(20_500) {
            _ = try await h.library.createEditableModule(kind: .devotional, name: "Talks", id: "talks", renamedAt: 1_000)
            _ = try await h.library.savePersonalDevotional(
                LampDevotional(id: id, moduleID: "talks", moduleName: "Talks", title: "Dawn", content: "Before"))
        }
        let store = LampPresentationDeckStore(rootURL: h.root)
        let original = LampPresentationDeck.starter(title: "Agent deck", source: .init(kind: .writing, id: id))
        let workspace = h.workspace(id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try store.encoded(original).write(to: workspace.appendingPathComponent("presentation.lampdeck"))
        /// What the writing's pane does as it opens.
        func open(_ writing: String) async throws -> Bool {
            let folder = h.workspace(writing)
            let look = try await DevotionalAgentWorkspaceStore.lookAtPresentation(in: folder, store: store, studioEdits: nil)
            guard let bytes = look.changed else { return false }
            _ = try await LampWorkspaceDeckImport.run(
                artifact: bytes, writingID: writing, workspace: folder, manuscript: "", store: store,
                charts: { LampPresentationChartReport(deck: $0, issues: [], changed: false) })
            try await DevotionalAgentWorkspaceStore.markPresentationImported(bytes, in: folder)
            return true
        }
        try #require(try await open(id))
        try #require(try await !open(id))
        try h.noteShared("Writing/talks.lamp")
        let manifest = try LampSyncLibraryManifest().removing("Writing/talks.lamp", at: 30_000, revision: nil)
        h.server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncFolderLayout.bundlePath)
        for _ in 0..<3 { try #require(await h.controller.sync(library: h.library)) }
        let new = try #require(try await h.library.personalDevotionals().first?.id)
        try #require(new != id)
        let file = h.workspace(new).appendingPathComponent("presentation.lampdeck")
        try #require(FileManager.default.fileExists(atPath: file.path))
        #expect(try await !open(new))
        let copy = LampWorkspaceCopies.copiedDeckID(original.id, to: new)
        #expect(Set(try store.decks().map(\.id)) == [original.id, copy])
        // The agent's next version replaces the copy alone.
        var next = try LampPresentationDeckStore.decode(Data(contentsOf: file))
        next.title = "Agent deck, revised"
        try store.encoded(next).write(to: file)
        #expect(try await open(new))
        #expect(try store.deck(id: copy)?.title == "Agent deck, revised")
        #expect(try store.deck(id: original.id)?.title == "Agent deck")
    }
}
