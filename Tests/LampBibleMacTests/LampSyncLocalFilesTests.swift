import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing

struct LampSyncLocalFilesTests {
    /// A library this Mac has synced before keeps syncing its workspaces;
    /// a new one starts without, and the choice, once made, is kept.
    @Test func workspaceSyncDefaultsByWhetherThisMacHasSyncedBefore() throws {
        let suite = "lamp-workspace-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: false))
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true), "decided once")
        defaults.removeObject(forKey: WorkspaceFilesSync.key)
        #expect(WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true))
        defaults.set(false, forKey: WorkspaceFilesSync.key)
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true), "the reader's choice stands")
    }
}
