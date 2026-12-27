import Foundation
import LampBibleMacSupport
import LampCore
@testable import LampModuleKit
import os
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

    /// A server that never answers, until the test's time is up: a pass that
    /// waits for it fails the test and doesn't hold up the rest.
    private final class Silence: Sendable {
        private let isOver = OSAllocatedUnfairLock(initialState: false)

        /// Until it's cancelled, as a request is.
        func hold() async throws {
            while !isOver.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
        }

        func outlasted<T: Sendable>(by task: Task<T, Never>) async -> T {
            await withTaskCancellationHandler { await task.value } onCancel: { isOver.withLock { $0 = true } }
        }
    }

    /// The control answers at once, though the server being left never does.
    @Test(.timeLimit(.minutes(1))) func aServerThatNeverAnswersHoldsUpNoControl() async throws {
        let harness = try await harnessWithWorkToSend()
        defer { harness.tearDown() }
        let controller = harness.controller!
        let silence = Silence()
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        harness.server.onRequest { request in
            guard request.method == .put else { return }
            ask.yield()
            try await silence.hold()
        }
        let pass = Task { await controller.sync(library: harness.library) }
        for await _ in asked { break }
        controller.provider = .off
        #expect(controller.provider == .off)
        #expect(await !silence.outlasted(by: pass))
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

    /// The locked server's account is taken back, and what is said of the
    /// address refused beside it stays.
    @Test func anAddressRefusedIsSaidThoughItsAccountIsTaken() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        try await harness.sourceOnTheServer("a.pdf", "bytes of a")
        try await harness.request("a.pdf")
        _ = await controller.sync(library: harness.library)
        try #require(controller.destinationIsLocked)
        harness.defaults.set("other", forKey: "sync.webdav.username")

        controller.typedEndpoint = "https://elsewhere.invalid/dav/"
        controller.typedUsername = SyncHarness.username
        controller.useTypedDetails()

        #expect(controller.endpoint == SyncHarness.endpoint)
        #expect(controller.username == SyncHarness.username)
        #expect(controller.errorMessage != nil)
    }

    // MARK: Before the pass

    enum Work: CaseIterable {
        /// A pass at a library in the last format, which reading its layout
        /// moves to this one.
        case layout
        /// A pass at one from before that, whose keeper is looked up.
        case offer
        case move, join

        /// Whether the last request, the bundle that moves the library, is let
        /// finish once begun.
        var finishesItsBundle: Bool { self == .move || self == .join }
    }

    /// The server's library. An archive's bytes, which name the copy the Move
    /// keeps, are different each time it's written.
    private func library(for work: Work) throws -> Data {
        switch work {
        case .layout:
            try LampSyncSettingsBundle(userSettings: Data("phone settings".utf8)).encoded(version: LampSyncSettingsBundle.formatThree)
        case .offer, .move: try Self.macArchive().compressedData()
        case .join: try Self.phoneArchive().compressedData()
        }
    }

    private func prepared(_ work: Work, holding old: Data) async throws -> SyncHarness {
        let harness = try SyncHarness()
        harness.server.put(old, at: LampSyncSettingsStore.path)
        harness.server.put(
            Data("png".utf8), at: LampSyncFolderLayout.FormatThree.writingMediaDirectory + "/personal-devotionals/w/a.png"
        )
        if work.finishesItsBundle {
            _ = await harness.controller.sync(library: harness.library)
            try #require(harness.controller.moveOffer == (work == .move ? .migrate : .join))
        }
        return harness
    }

    private func start(_ work: Work, _ harness: SyncHarness) async -> Bool {
        guard work.finishesItsBundle else { return await harness.controller.sync(library: harness.library) }
        let moved = await harness.controller.move(library: harness.library)
        await harness.controller.passAfterMove?.value
        return moved
    }

    /// The requests `work` makes before the pass itself, in order.
    private func requests(of work: Work, holding old: Data) async throws -> [FakeWebDAVServer.Request] {
        let harness = try await prepared(work, holding: old)
        defer { harness.tearDown() }
        let before = harness.server.requests.count
        _ = await start(work, harness)
        let all = Array(harness.server.requests.dropFirst(before))
        let bundle = FakeWebDAVServer.Request(method: .put, path: LampSyncSettingsStore.path)
        guard work != .offer else { return all }
        return Array(all[...(try #require(all.firstIndex(of: bundle)))])
    }

    /// Pointed elsewhere at each request in turn: it's the last, whatever it
    /// was, and the server's bundle is as it was, unless that was on its way.
    @Test(arguments: Work.allCases)
    func nothingMoreIsAskedOfTheServerJustLeft(_ work: Work) async throws {
        let old = try library(for: work)
        let requests = try await requests(of: work, holding: old)
        #expect(requests.count > 3, "\(requests)")
        for (index, last) in requests.enumerated() {
            let harness = try await prepared(work, holding: old)
            defer { harness.tearDown() }
            let controller = harness.controller!
            let before = harness.server.requests.count
            let count = Counter()
            harness.server.onRequest { _ in
                guard count.next() == index + 1 else { return }
                await MainActor.run { controller.endpoint = "https://elsewhere.invalid/dav/" }
            }
            #expect(await !start(work, harness))

            #expect(Array(harness.server.requests.dropFirst(before)) == Array(requests[...index]))
            let isMoved = harness.server.data(at: LampSyncSettingsStore.path) != old
            #expect(isMoved == (work.finishesItsBundle && index == requests.count - 1), "\(last)")
            #expect(controller.errorMessage == nil)
            #expect(controller.statusMessage == nil)
            #expect(controller.moveOffer == nil)
            #expect(!controller.isPassRunning)
        }
    }

    /// Points sync elsewhere as soon as the pass or move next waits.
    private final class Leaving: @unchecked Sendable {
        @MainActor var controller: LibrarySyncController?
        func next() {
            Task { @MainActor in
                controller?.provider = .off
                controller = nil
            }
        }
    }

    /// Pointed elsewhere as the folder is looked for: none is made there.
    @Test func noFolderIsMadeWhereSyncJustLeft() async throws {
        let leaving = Leaving()
        let harness = try SyncHarness(makeFolderStore: {
            try? FileManager.default.removeItem(at: $0)
            leaving.next()
            return LampSyncDirectoryStore(root: $0)
        })
        defer { harness.tearDown() }
        try point(harness, at: .folder)
        leaving.controller = harness.controller
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(leaving.controller == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("Sync folder").path))
        #expect(harness.controller.statusMessage == nil)
        #expect(harness.controller.errorMessage == nil)
    }

    /// Nor does a move say what it was about to do there.
    @Test func aMoveCalledOffAsItsFolderIsFoundSaysNothing() async throws {
        let leaving = Leaving()
        let harness = try SyncHarness(makeFolderStore: {
            leaving.next()
            return LampSyncDirectoryStore(root: $0)
        })
        defer { harness.tearDown() }
        try point(harness, at: .folder)
        // As a phone's earlier sync left it.
        let folder = harness.root.appendingPathComponent("Sync folder", isDirectory: true)
        for path in ["Notes/notes.lamp", "UserData/user-settings.db"] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("theirs".utf8).write(to: file)
        }
        #expect(await !harness.controller.sync(library: harness.library))
        try #require(harness.controller.moveOffer == .join)

        leaving.controller = harness.controller
        #expect(await !start(.join, harness))
        #expect(leaving.controller == nil)
        #expect(harness.controller.statusMessage == nil)
        #expect(harness.controller.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(LampSyncSettingsStore.path).path))
    }

    /// Nor on a server, where there is no folder to look for.
    @Test(arguments: [Work.move, .join])
    func aMoveCalledOffAtItsStartSaysNothing(_ work: Work) async throws {
        let harness = try await prepared(work, holding: library(for: work))
        defer { harness.tearDown() }
        let leaving = Leaving(), before = harness.server.requests.count
        leaving.controller = harness.controller
        harness.server.onStore { leaving.next() }
        #expect(await !start(work, harness))
        #expect(leaving.controller == nil)
        #expect(harness.controller.statusMessage == nil)
        #expect(harness.controller.errorMessage == nil)
        #expect(harness.server.requests.count == before)
    }

    /// The gate is let go though the server being left never answers, whatever
    /// it was asked, so the next one can be synced with. Only the bundle that
    /// moves a library is waited for.
    @Test(.timeLimit(.minutes(1)), arguments: Work.allCases)
    func aServerThatNeverAnswersIsLetGo(_ work: Work) async throws {
        let old = try library(for: work)
        let requests = try await requests(of: work, holding: old)
        for index in requests.indices.dropLast(work.finishesItsBundle ? 1 : 0) where !Task.isCancelled {
            let harness = try await prepared(work, holding: old)
            defer { harness.tearDown() }
            let silence = Silence(), count = Counter()
            let (asked, ask) = AsyncStream.makeStream(of: Void.self)
            harness.server.onRequest { _ in
                guard count.next() == index + 1 else { return }
                ask.yield()
                try await silence.hold()
            }
            let running = Task { await start(work, harness) }
            for await _ in asked { break }
            harness.controller.provider = .off
            #expect(await !silence.outlasted(by: running))
            #expect(!harness.controller.isPassRunning)
        }
    }

    /// As it reads a source back before letting this Mac's copy go. Sync can
    /// only be turned off then: where it points is locked.
    @Test(.timeLimit(.minutes(1)))
    func aServerThatNeverAnswersAnOffloadIsLetGo() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        try await harness.sourceOnTheServer("a.pdf", "bytes of a")
        try await harness.request("a.pdf")
        let silence = Silence()
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        harness.server.onRequest { request in
            guard request.isAReadBack else { return }
            ask.yield()
            try await silence.hold()
        }
        let pass = Task { await controller.sync(library: harness.library) }
        for await _ in asked { break }
        controller.provider = .off
        _ = await silence.outlasted(by: pass)
        #expect(!controller.isPassRunning)
        #expect(harness.isHere("a.pdf"))
        #expect(harness.refusal() == nil, "nothing was refused")
        #expect(controller.statusMessage == nil)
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

    // MARK: The sync folder

    /// Gone for good, its folder isn't made in its place. Made again by hand
    /// where it was, and chosen again, it's sent the library.
    @Test func aFolderMadeAgainByHandIsSentTheLibrary() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = harness.controller!
        let folder = harness.root.appendingPathComponent("Sync folder", isDirectory: true)
        try point(harness, at: .folder)
        try await harness.library.setPersonalVerseNote(reference: 43_003_016, content: "So loved")
        try #require(await controller.sync(library: harness.library), "\(controller.errorMessage ?? "")")
        let notes = folder.appendingPathComponent("Notes/notes.lamp")
        try #require(FileManager.default.fileExists(atPath: notes.path))

        try FileManager.default.removeItem(at: folder)
        #expect(await !controller.sync(library: harness.library))
        #expect(controller.errorMessage != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try point(harness, at: .folder)
        #expect(await controller.sync(library: harness.library), "\(controller.errorMessage ?? "")")
        #expect(FileManager.default.fileExists(atPath: notes.path))
        #expect(try await harness.library.verseNotes(reference: 43_003_016).map(\.content) == ["So loved"])
    }
}
