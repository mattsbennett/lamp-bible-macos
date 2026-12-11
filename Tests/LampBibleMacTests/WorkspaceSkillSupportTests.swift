import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

struct WorkspaceSkillStoreTests {
    /// Ticking a skill writes only the selection, so the selection is among
    /// what starts a sync.
    @Test func aTickStartsASync() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-skills-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let workspace = LampWritingWorkspace.root(libraryRootURL: library)
            .appendingPathComponent("first", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let before = LampSyncLocalWork.marks(inLibraryAt: library, includingWorkspaceFiles: true)
        try await WorkspaceSkillStore.setBuiltInSkill(
            "sola-scriptura", on: false, in: workspace, libraryRootURL: library
        )
        #expect(LampSyncLocalWork.marks(inLibraryAt: library, includingWorkspaceFiles: true) != before)
    }
}
