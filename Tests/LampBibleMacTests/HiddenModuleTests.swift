import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// The switches in Settings that hide a module and show it again.
@MainActor
struct HiddenModuleTests {
    @Test func aHiddenCommentaryIsShownAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.hidden.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for id in ["Notes on Mark", "Notes on Luke"] {
            _ = try await library.install(from: CommentaryFixture.lamp(
                id: id, pictures: [], in: root.appendingPathComponent(id)
            ))
        }
        let model = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await model.refreshNow()
        let ids = model.modules.map(\.id)
        try #require(ids.count == 2)
        for id in ids { model.setModuleHidden(id, hidden: true) }
        #expect(model.hiddenModuleIDs == Set(ids))

        model.setModuleHidden(ids[0], hidden: false)
        #expect(model.hiddenModuleIDs == [ids[1]])

        // And it stays shown at the next launch.
        let next = LibraryModel(library: library, defaults: temporary.defaults, agentApplicationSupportURL: nil)
        await next.refreshNow()
        #expect(next.hiddenModuleIDs == [ids[1]])
    }
}
