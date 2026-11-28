import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The folder probe between passes, through the controller's own remote
/// check (`probeStartsAPass`).
extension LibrarySyncControllerPassTests {
    /// A file recorded here that the server no longer holds is marked, never
    /// deleted, so it stays work after every pass. The probe starts one pass
    /// for it — and not another after each upload of this Mac's own, which
    /// moves the listing without being work. Remembering the listing, a
    /// library in that state started a pass, and a refresh of the whole
    /// library, every time the writer paused.
    @Test func workAPassCannotSettleStartsOnePassNotOneAfterEveryUpload() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.defaults.set(true, forKey: "sync.automatic")
        harness.controller.folderProbeSpacing = 0
        harness.controller.remoteCheckQuiet = 0
        _ = try await harness.library.setPersonalVerseNote(reference: 43_003_016, content: "So loved")
        #expect(await harness.controller.sync(library: harness.library))
        let notes = try #require(harness.server.data(at: "Notes/notes.lamp"))
        harness.server.remove("Notes/notes.lamp")

        // Whether two checks started a pass: the first look after a pass
        // takes the bundle's revision as its mark, and only a look after
        // that probes the folders. Told by the bundle read every pass makes
        // and a probe never does, so a pass that started and failed counts.
        func check() async -> Bool {
            let passes = harness.server.requests.filter {
                $0.method == .streamedGet && $0.path == LampSyncSettingsStore.path
            }.count
            _ = await harness.controller.syncRemoteChangesIfAny(library: harness.library)
            _ = await harness.controller.syncRemoteChangesIfAny(library: harness.library)
            return harness.server.requests.filter {
                $0.method == .streamedGet && $0.path == LampSyncSettingsStore.path
            }.count > passes
        }
        #expect(await check(), "the file gone is work the probe acts on")
        #expect(harness.controller.missingFiles["Notes/notes.lamp"] != nil, "marked, not deleted")
        #expect(await !check(), "the same work again starts no pass")

        // This Mac's own upload, into a listed folder: the listing moves, the
        // work does not.
        let listed = harness.server.paths.filter { $0.hasPrefix("Writing/") }.map { harness.server.revision(at: $0) }
        _ = try await harness.library.savePersonalDevotional(LampDevotional(
            id: "advent", moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Advent", content: "A new writing.", isEditable: true
        ))
        #expect(await harness.controller.sync(library: harness.library), "the local work goes up")
        let now = harness.server.paths.filter { $0.hasPrefix("Writing/") }.map { harness.server.revision(at: $0) }
        #expect(now != listed, "the listing moved")
        #expect(await !check(), "an upload of this Mac's is no work")

        // Work changing — the file back on the server — starts a pass again.
        harness.server.put(notes, at: "Notes/notes.lamp")
        #expect(await check(), "new work starts a pass")
        #expect(harness.controller.missingFiles["Notes/notes.lamp"] == nil, "and it settles the mark")
    }
}
