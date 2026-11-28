import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The sweep that puts an idle writing's sources back on the server, after
/// a pass (`decisions/0020`, `0021`): the policy is tested in
/// `WorkspaceSourceOffloadTests`; this is the controller carrying it out.
extension LibrarySyncControllerPassTests {
    /// Sources on the server for an old writing, attached long ago, with the
    /// sweep turned on only now, so the setup's passes did not sweep.
    private func idleWriting(_ names: [String]) async throws -> SyncHarness {
        let harness = try SyncHarness()
        let long = Date(timeIntervalSince1970: 1_600_000_000)
        try await harness.library.savePersonalDevotional(
            LampDevotional(
                id: SyncHarness.writingID, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Advent", content: "x", created: long, lastModified: long, isEditable: true
            ),
            preserveLastModified: true
        )
        for name in names { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        var ledger = await WorkspaceFileLedger.load(in: harness.workspace)
        for name in names { ledger.arrivedAt[WorkspaceFileLedger.contextKey(name)] = 0 }
        try await ledger.save(in: harness.workspace)
        harness.defaults.set(
            WorkspaceSourceOffload.After.oneMonth.rawValue,
            forKey: WorkspaceSourceOffload.After.settingKey
        )
        return harness
    }

    /// A writing left alone past the setting has its sources put back.
    @Test func anIdleWritingsSourcesGoAfterAPass() async throws {
        let harness = try await idleWriting(["history.pdf"])
        defer { harness.tearDown() }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(!harness.isHere("history.pdf"))
        #expect(harness.controller.statusMessage == "1 source put back on the server.")
        #expect(harness.controller.destinationIsLocked)
    }

    /// An editor open on the writing keeps its sources: the sweep is not
    /// something the reader asked for.
    @Test func anOpenEditorKeepsItsSources() async throws {
        let harness = try await idleWriting(["history.pdf"])
        defer { harness.tearDown() }
        let token = UUID()
        OpenWritingEditors.register(PaneVisibility(), writingID: SyncHarness.writingID, token: token)
        defer { OpenWritingEditors.unregister(writingID: SyncHarness.writingID, token: token) }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(harness.isHere("history.pdf"))
        #expect(harness.server.readBacks.isEmpty)
    }

    /// An editor opened while the sweep reads keeps what is left.
    @Test func anEditorOpenedMidSweepKeepsTheRest() async throws {
        let harness = try await idleWriting(["a.pdf", "b.pdf", "c.pdf"])
        defer { harness.tearDown() }
        let token = UUID()
        harness.onReadBack(2) {
            OpenWritingEditors.register(PaneVisibility(), writingID: SyncHarness.writingID, token: token)
        }
        defer { OpenWritingEditors.unregister(writingID: SyncHarness.writingID, token: token) }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
    }

    /// Set to Never part way through a sweep, nothing more goes.
    @Test func settingNeverMidSweepStopsIt() async throws {
        let harness = try await idleWriting(["a.pdf", "b.pdf", "c.pdf"])
        defer { harness.tearDown() }
        let defaults = harness.defaults
        harness.onReadBack(2) {
            defaults.set(WorkspaceSourceOffload.After.never.rawValue, forKey: WorkspaceSourceOffload.After.settingKey)
        }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
    }
}
