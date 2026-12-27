import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Sync pointed at another server while a pass runs. What was going to the
/// server just left stops, and nothing it found is said of the next one.
extension LibrarySyncControllerPassTests {
    /// Each control that points sync elsewhere.
    enum NewServer: CaseIterable {
        case address, account, anonymous, folder, off, forgotten
    }

    private func point(_ harness: SyncHarness, at new: NewServer) throws {
        let controller = harness.controller!
        switch new {
        case .address: controller.endpoint = "https://elsewhere.invalid/dav/"
        case .account: controller.username = "other"
        case .anonymous:
            #expect(controller.username.isEmpty, "the password alone changes the account")
            #expect(controller.updateWebDAVPassword(""))
        case .folder:
            let folder = harness.root.appendingPathComponent("Sync folder", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            harness.defaults.set(
                try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
                forKey: "sync.folderBookmark"
            )
            controller.provider = .folder
        case .off: controller.provider = .off
        case .forgotten: controller.forgetSyncDetails()
        }
    }

    private func username(for new: NewServer) -> String { new == .anonymous ? "" : SyncHarness.username }

    /// A pass that has synced once, with two sources now to send.
    private func harnessWithWorkToSend(username: String = SyncHarness.username) async throws -> SyncHarness {
        let harness = try SyncHarness(username: username)
        try #require(await harness.controller.sync(library: harness.library))
        for name in ["a.pdf", "b.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        return harness
    }

    @Test(arguments: NewServer.allCases)
    func aPassSendsNothingMoreToTheServerJustLeft(_ new: NewServer) async throws {
        let harness = try await harnessWithWorkToSend(username: username(for: new))
        defer { harness.tearDown() }
        var sentBefore = -1
        harness.duringThePass {
            try? point(harness, at: new)
            sentBefore = harness.server.writes.count
        }

        #expect(await !harness.controller.sync(library: harness.library))

        try #require(sentBefore >= 0)
        #expect(harness.server.writes.dropFirst(sentBefore).map(\.path) == [])
        // Stopped, not failed: there is nothing for the reader to mend.
        #expect(harness.controller.errorMessage == nil)
        #expect(harness.controller.statusMessage == nil || new == .anonymous)
        #expect(harness.controller.reachedLibrary)
        #expect(!harness.controller.isPassRunning)
    }

    /// Settings can write a value it already has.
    @Test func theSameServerChosenAgainStopsNothing() async throws {
        let harness = try await harnessWithWorkToSend()
        defer { harness.tearDown() }
        let controller = harness.controller!
        harness.duringThePass {
            controller.provider = .webDAV
            controller.endpoint = SyncHarness.endpoint
            controller.username = SyncHarness.username
        }
        #expect(await controller.sync(library: harness.library))
        #expect(harness.serverPath(of: "a.pdf") != nil && harness.serverPath(of: "b.pdf") != nil)
    }

    /// Changed while a file is on its way: that one may land, and no other.
    @Test func anUploadUnderWayIsTheLast() async throws {
        let harness = try await harnessWithWorkToSend()
        defer { harness.tearDown() }
        let before = harness.server.writes.count
        harness.server.onRequest { request in
            guard request.method == .put else { return }
            await MainActor.run { harness.controller.endpoint = "https://elsewhere.invalid/dav/" }
        }
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == before + 1)

        // Pointed back, the next pass sends what this one didn't.
        harness.server.onRequest(nil)
        harness.controller.endpoint = SyncHarness.endpoint
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.serverPath(of: "a.pdf") != nil && harness.serverPath(of: "b.pdf") != nil)
    }

    /// A pass can have committed by the time it's stopped. It finished, at the
    /// server just left, and what it found there isn't said of the next one.
    @Test func aPassThatFinishedSaysNothingOfTheNextServer() async throws {
        let harness = try await harnessWithWorkToSend()
        defer { harness.tearDown() }
        let controller = harness.controller!
        try await harness.library.setPersonalVerseNote(reference: 43_003_016, content: "So loved")
        try #require(await controller.sync(library: harness.library))
        // One the server's manifest names and it has lost.
        harness.server.remove("Notes/notes.lamp")
        try #require(await controller.sync(library: harness.library))
        try #require(controller.missingFiles["Notes/notes.lamp"] != nil)
        try await harness.attach("c.pdf", "bytes of c.pdf")

        // The last thing a pass does is count the writings' folders in its log.
        let counted = Counter()
        controller.passLog = { _, message, _ in
            guard message.hasPrefix("Writing workspaces owned"), counted.next() == 1 else { return }
            MainActor.assumeIsolated { controller.endpoint = "https://elsewhere.invalid/dav/" }
        }
        #expect(await controller.sync(library: harness.library))
        try #require(counted.next() == 2)
        #expect(controller.missingFiles.isEmpty)
        #expect(controller.statusMessage == nil)
        #expect(controller.offloadObservation() == nil)
    }

    /// The control answers at once, though the server being left never does.
    @Test func aServerThatNeverAnswersHoldsUpNoControl() async throws {
        let harness = try await harnessWithWorkToSend()
        defer { harness.tearDown() }
        let controller = harness.controller!
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        harness.server.onRequest { request in
            guard request.method == .put else { return }
            ask.yield()
            // Until it's cancelled, as a request is.
            try await Task.sleep(for: .seconds(86_400))
        }
        let pass = Task { await controller.sync(library: harness.library) }
        for await _ in asked { break }
        controller.provider = .off
        #expect(controller.provider == .off)
        #expect(await !pass.value)
        #expect(!controller.isPassRunning)
    }

    /// What a pass said of the server just left, with nothing running: what it
    /// did there, or why it couldn't.
    @Test(arguments: NewServer.allCases, [false, true])
    func theNextServerStartsWithNothingSaid(_ new: NewServer, afterAFailure: Bool) async throws {
        let harness = try await harnessWithWorkToSend(username: username(for: new))
        defer { harness.tearDown() }
        let controller = harness.controller!
        if afterAFailure { harness.server.onRequest { _ in throw URLError(.cannotConnectToHost) } }
        #expect(await controller.sync(library: harness.library) == !afterAFailure)
        try #require(afterAFailure ? controller.errorMessage != nil : controller.statusMessage != nil)
        #expect(controller.reachedLibrary == !afterAFailure)

        try point(harness, at: new)
        #expect(controller.errorMessage == nil)
        #expect(controller.statusMessage == nil || new == .anonymous && controller.statusMessage == "WebDAV password saved.")
        #expect(controller.reachedLibrary)
    }

    /// Its answer comes once sync points at another, which it says nothing of.
    @Test func aLateProbeSaysNothingOfTheNextServer() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        harness.defaults.set(true, forKey: "sync.automatic")
        controller.folderProbeSpacing = 0
        controller.remoteCheckQuiet = 0
        try #require(await controller.sync(library: harness.library))
        // The first look after a pass only notes the bundle's revision.
        _ = await controller.syncRemoteChangesIfAny(library: harness.library)
        let count = Counter()
        harness.server.onRequest { request in
            guard request.method == .list else { return }
            if count.next() == 1 {
                await MainActor.run { controller.endpoint = "https://elsewhere.invalid/dav/" }
            }
            throw URLError(.cannotConnectToHost)
        }
        _ = await controller.syncRemoteChangesIfAny(library: harness.library)
        try #require(count.next() > 1)
        #expect(controller.reachedLibrary)
        #expect(controller.errorMessage == nil)
    }

    /// The Move sends the old library to be kept, then the new one.
    @Test func aMoveStopsWhereSyncIsPointedElsewhere() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        _ = await controller.sync(library: harness.library)
        try #require(controller.moveOffer == .migrate)
        let old = harness.server.data(at: LampSyncSettingsStore.path)
        harness.server.onRequest { request in
            guard request.method == .put else { return }
            await MainActor.run { controller.endpoint = "https://elsewhere.invalid/dav/" }
        }
        #expect(await !controller.move(library: harness.library))
        await controller.passAfterMove?.value
        #expect(harness.server.writes.count == 1, "the old library's copy alone")
        #expect(harness.server.data(at: LampSyncSettingsStore.path) == old)
        #expect(controller.errorMessage == nil)
        #expect(controller.statusMessage == nil)
    }
}
