import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

@Suite(.withoutOthersChats)
@MainActor
struct LibrarySyncControllerLockTests {
    private final class Settings: UserDefaults {
        private var values: [String: Any] = [
            WorkspaceFilesSync.key: true, "sync.webdav.endpoint": SyncHarness.endpoint,
        ]
        override func object(forKey key: String) -> Any? { values[key] }
        override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
        override func string(forKey key: String) -> String? { values[key] as? String }
        override func data(forKey key: String) -> Data? { values[key] as? Data }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
        override func removeObject(forKey key: String) { values[key] = nil }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let settings = Settings()

    @Test func aMarkedOffloadLocksTheRememberedServerWhileSyncIsOff() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root)
        let controller = LibrarySyncController(defaults: settings, passwords: FakeSyncPasswords().seam)
        let workspace = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        var ledger = LampWorkspaceFileLedger()
        ledger.noteOffloaded("Context/\u{301}maps/book.pdf")
        try await ledger.save(in: workspace)
        try #require(controller.provider == .off && !controller.destinationIsLocked)

        await controller.refreshSourcesOnlyOnTheServer(library: library)
        #expect(controller.destinationIsLocked)
        controller.forgetSyncDetails()
        #expect(controller.endpoint == SyncHarness.endpoint)
        controller.endpoint = "https://lamp.invalid/elsewhere/"
        #expect(controller.endpoint == SyncHarness.endpoint)
        #expect(controller.provider == .off)
        controller.provider = .webDAV
        #expect(controller.provider == .webDAV)
    }

    @Test func onlyPlannableSourceRemovalsHoldTheLock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root)
        settings.set(SyncHarness.source, forKey: "sync.offloadsHeldBy")
        let controller = LibrarySyncController(defaults: settings, passwords: FakeSyncPasswords().seam)
        let folder = "Workspaces/Writing/w/Context/\u{301}maps/"
        let book = folder + "book.pdf"
        try LampSyncRemovedModules.update(inLibraryAt: root) {
            $0.record(folder + ".DS_Store", at: 1)
            $0.record(book, at: 1)
        }
        await controller.refreshSourcesOnlyOnTheServer(library: library)
        #expect(controller.destinationIsLocked)
        try LampSyncRemovedModules.update(inLibraryAt: root) { $0.forget([book]) }
        await controller.refreshSourcesOnlyOnTheServer(library: library)
        #expect(!controller.destinationIsLocked)
    }

    @Test func aRemovalQueueThatCannotBeReadHoldsTheLock() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = LampSyncRemovedModules.url(inLibraryAt: root)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        settings.set(SyncHarness.source, forKey: "sync.offloadsHeldBy")
        let controller = LibrarySyncController(defaults: settings, passwords: FakeSyncPasswords().seam)
        await controller.refreshSourcesOnlyOnTheServer(library: LampLibrary(rootURL: root))
        #expect(controller.destinationIsLocked)
        #expect(controller.destinationLockNotice?.contains("list of removals") == true)
        try FileManager.default.removeItem(at: queue)
        await controller.refreshSourcesOnlyOnTheServer(library: LampLibrary(rootURL: root))
        #expect(!controller.destinationIsLocked)
    }
}

/// The offloads after a pass, driven through the controller: the read-back
/// that proves each one, and what stops a run part way (`decisions/0022`,
/// `0024`).
extension LibrarySyncControllerPassTests {
    // MARK: The proof

    /// The read-back goes through a store made as the pass's was: the same
    /// address and credentials.
    @Test func aSourceGoesThroughAConnectionMadeAsThePassWas() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let before = harness.server.connections.count

        #expect(await harness.controller.sync(library: harness.library))

        #expect(!harness.isHere("history.pdf"))
        #expect(harness.controller.statusMessage == "1 source put back on the server.")
        #expect(await harness.leaving().isEmpty)
        let made = harness.server.connections.dropFirst(before)
        #expect(made.count == 2, "the pass's and the offloads'")
        #expect(Set(made).count == 1, "both alike: \(made)")
        #expect(harness.server.readBacks == [try #require(harness.serverPath(of: "history.pdf"))])
    }

    enum ServerCopy: String, CaseIterable, Sendable {
        case otherBytes, gone, unreadable
    }

    /// The server's copy is not these bytes — another device wrote it, it
    /// went, or it could not be read — so the source stays and the request
    /// waits for a pass whose read matches.
    @Test(arguments: ServerCopy.allCases)
    func aSourceStaysWhenTheServersCopyIsNot(_ copy: ServerCopy) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let path = try #require(harness.serverPath(of: "history.pdf"))
        let server = harness.server
        server.onRequest { request in
            guard request.isAReadBack else { return }
            switch copy {
            case .otherBytes: server.put(Data("Daniell, 1871".utf8), at: path)
            case .gone: server.remove(path)
            case .unreadable: throw URLError(.timedOut)
            }
        }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(harness.server.readBacks.count == 1)
        #expect(harness.isHere("history.pdf"))
        #expect(await harness.leaving() == ["history.pdf"], "still asked for")
        #expect(harness.refusal()?.contains("didn't match") == true, "\(harness.refusal() ?? "none")")
        #expect(!harness.controller.destinationIsLocked, "nothing is only on the server")
    }

    /// Requested before any pass listed it: the pass that uploads it took
    /// its listing before the upload, so it waits, and says so.
    @Test func aSourceNotYetListedWaitsAndSaysSo() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")

        #expect(await harness.controller.sync(library: harness.library))

        #expect(harness.isHere("history.pdf"))
        #expect(harness.refusal()?.contains("hasn't listed it yet") == true, "\(harness.refusal() ?? "none")")
        #expect(harness.server.passes == 1)
        #expect(harness.server.readBacks.isEmpty)
    }

    /// The Offload button's own sync is allowed one more pass for that
    /// listing, and the source goes in it.
    @Test func syncForOffloadAllowsOneMorePassThenTheSourceGoes() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")

        await harness.controller.syncForOffload(library: harness.library, workspace: harness.workspace)

        #expect(!harness.isHere("history.pdf"), "\(harness.refusal() ?? "none")")
        #expect(harness.server.passes == 2)
        #expect(harness.refusal() == nil)
    }

    // MARK: What stops a run

    enum Change: String, CaseIterable, Sendable {
        case username, endpoint, workspaceSync, provider, passwordUnreadable
    }

    /// Changed under a run, behind the setters' backs, each stops what is
    /// left: the read in flight is not acted on and nothing after it is
    /// read.
    @Test(arguments: Change.allCases)
    func whatChangesUnderARunStopsTheRest(_ change: Change) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let defaults = harness.defaults
        let passwords = harness.passwords
        harness.onReadBack(2) {
            switch change {
            case .username: defaults.set("other", forKey: "sync.webdav.username")
            case .endpoint: defaults.set("https://lamp.invalid/elsewhere/", forKey: "sync.webdav.endpoint")
            case .workspaceSync: defaults.set(false, forKey: WorkspaceFilesSync.key)
            case .provider: defaults.set(LibrarySyncController.Provider.off.rawValue, forKey: "sync.provider")
            case .passwordUnreadable: passwords.unreadable = true
            }
        }

        _ = await harness.controller.sync(library: harness.library)

        let here = ["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }
        #expect(here.count == 2, "one went before the change: \(here)")
        #expect(harness.server.readBacks.count == 2, "none read after it")
        let second = try #require(harness.server.readBacks.last)
        #expect(here.contains { second.hasSuffix("/\($0)") }, "the one read as it changed stays")
    }

    /// With no username, a password is what makes the requests signed in:
    /// cleared under a run, the next request would be anonymous — another
    /// account.
    @Test func anAnonymousFlipUnderARunStopsTheRest() async throws {
        let harness = try SyncHarness(username: "")
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let passwords = harness.passwords
        harness.onReadBack(2) { passwords.password = nil }

        _ = await harness.controller.sync(library: harness.library)

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
    }

    /// A new password for the same username is the same account: the run
    /// goes on.
    @Test func aNewPasswordForTheSameAccountDoesNotStopARun() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let passwords = harness.passwords
        harness.onReadBack(2) { passwords.password = UUID().uuidString }

        _ = await harness.controller.sync(library: harness.library)

        #expect(["a.pdf", "b.pdf", "c.pdf"].allSatisfy { !harness.isHere($0) })
    }

    /// An agent turn begun on the writing part way through — from the
    /// phone, say — is using its sources: the rest stay.
    @Test func aBusyChatHoldsTheRest() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let workspace = harness.workspace
        harness.onReadBack(2) { KeptAgentChats.beginTurn(in: workspace) }
        defer { KeptAgentChats.endTurn(in: workspace) }

        _ = await harness.controller.sync(library: harness.library)

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(await harness.leaving().count == 2, "still asked for")
    }

    /// The reader pressed Offload in the open editor: an open editor does
    /// not hold a request, as it holds the sweep.
    @Test func aRequestedSourceGoesWithItsEditorOpen() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let token = UUID()
        OpenWritingEditors.register(PaneVisibility(), writingID: SyncHarness.writingID, token: token)
        defer { OpenWritingEditors.unregister(writingID: SyncHarness.writingID, token: token) }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(!harness.isHere("history.pdf"))
    }

    /// A pass asked for while the offloads run waits for them, and runs
    /// once they are done.
    @Test func aPassAskedForDuringTheReadBacksWaits() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let passes = harness.server.passes
        let controller = harness.controller!
        let library = harness.library
        let server = harness.server
        let answered = Counter()
        let connections = Counter()
        harness.onReadBack(1) {
            let before = server.connections.count
            if await !controller.sync(library: library) { _ = answered.next() }
            if server.connections.count == before { _ = connections.next() }
        }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(answered.next() == 2, "the asked-for pass answered false")
        #expect(connections.next() == 2, "and reached nothing then")
        #expect(!harness.isHere("history.pdf"))
        #expect(harness.server.passes == passes + 2, "it ran after the offloads")
    }

    /// A pass at the locked server as another account is refused before it
    /// makes a store, and no offload runs.
    @Test func aRefusedPassReachesNothing() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        harness.defaults.set(
            try JSONEncoder().encode(OffloadLock(source: SyncHarness.source, account: "user:other")),
            forKey: "sync.offloadLock"
        )
        let controller = LibrarySyncController(
            defaults: harness.defaults, passwords: harness.passwords.seam,
            makeWebDAVStore: { [server = harness.server] in server.store(at: $0, credentials: $1) }
        )

        #expect(await !controller.sync(library: harness.library))

        #expect(controller.errorMessage != nil)
        #expect(harness.server.connections.isEmpty)
        #expect(harness.server.requests.isEmpty)
        #expect(harness.isHere("history.pdf"))
        #expect(await harness.leaving() == ["history.pdf"])
    }

    /// A pass that failed leaves no look — not the one before it, and not
    /// its own from a gather that came before the failure — so nothing
    /// after it acts on one.
    @Test(arguments: [true, false])
    func aPassThatFailsLeavesNoLook(afterTheGather: Bool) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        #expect(harness.controller.offloadObservation() != nil, "the last pass's look")
        // Something new, so the pass writes the bundle after its gather. A
        // failed upload of a file is said and the pass goes on; a bundle
        // that cannot be written fails it.
        try await harness.attach("letters.pdf", "Newman, 1891")
        let failed = Counter()
        harness.server.onRequest { request in
            guard request.path == "lamp-bible.lampsync" else { return }
            if !afterTheGather || request.method == .put {
                _ = failed.next()
                throw URLError(.networkConnectionLost)
            }
        }

        let before = harness.server.requests.count
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(failed.next() == 2, "the failure injected was the one that stopped it")
        if afterTheGather {
            #expect(harness.server.requests.dropFirst(before).contains { $0.method == .list && $0.path == "Notes" },
                    "this pass gathered before it failed")
        }

        #expect(harness.controller.offloadObservation() == nil)
        #expect(harness.server.readBacks.isEmpty)
        #expect(harness.isHere("history.pdf"))
    }

    /// Sync pointed at another account while the pass ran: the pass's look
    /// is not this account's, so no offload connection is even made.
    @Test func settingsChangedDuringThePassMeanNoOffloads() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let before = harness.server.connections.count
        let defaults = harness.defaults
        harness.duringThePass { defaults.set("other", forKey: "sync.webdav.username") }

        _ = await harness.controller.sync(library: harness.library)

        #expect(harness.server.connections.count == before + 1, "the pass's alone")
        #expect(harness.server.readBacks.isEmpty)
        #expect(harness.isHere("history.pdf"))
    }

    /// Workspace sync turned off while the pass ran: the waiting request is
    /// withdrawn and said, not carried out.
    @Test func workspaceSyncTurnedOffDuringThePassWithdraws() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let controller = harness.controller!
        harness.duringThePass { controller.syncsWorkspaceFiles = false }

        _ = await harness.controller.sync(library: harness.library)

        #expect(!harness.controller.syncsWorkspaceFiles)
        #expect(harness.server.readBacks.isEmpty)
        #expect(harness.isHere("history.pdf"))
        #expect(await harness.leaving().isEmpty, "withdrawn")
        #expect(harness.refusal()?.contains("workspace sync") == true, "\(harness.refusal() ?? "none")")
    }

    /// Turned on while a pass that began with it off ran: that pass gathered
    /// no sources, so it carries out nothing — and withdraws nothing, since
    /// the request is now one a later pass can carry out.
    @Test func workspaceSyncTurnedOnDuringThePassWaits() async throws {
        let harness = try SyncHarness(workspaceSync: false)
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        let controller = harness.controller!
        harness.duringThePass { controller.syncsWorkspaceFiles = true }

        _ = await harness.controller.sync(library: harness.library)

        #expect(harness.server.readBacks.isEmpty)
        #expect(harness.isHere("history.pdf"))
        #expect(await harness.leaving() == ["history.pdf"])
        #expect(harness.controller.offloadRefusals.isEmpty)
    }

    /// Each writing's pane is told its own reason, and the next press of
    /// Offload clears it.
    @Test func eachWorkspaceIsToldItsOwnReason() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let tagged = try await harness.attach("tagged.pdf", "tagged", to: "lent", tags: ["Reading"])
        #expect((try tagged.resourceValues(forKeys: [.tagNamesKey])).tagNames == ["Reading"])
        try await harness.attach("history.pdf", "Daniell, 1870")
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        try await harness.request("tagged.pdf", in: "lent")
        try await harness.request("history.pdf")

        _ = await harness.controller.sync(library: harness.library)

        #expect(harness.refusal(in: "lent")?.contains("can't go back to the server") == true,
                "\(harness.refusal(in: "lent") ?? "none")")
        #expect(await harness.leaving(in: "lent").isEmpty, "a lasting refusal drops the request")
        #expect(harness.isHere("tagged.pdf", in: "lent"))
        #expect(harness.refusal() == nil)
        #expect(!harness.isHere("history.pdf"))

        await harness.controller.syncForOffload(library: harness.library, workspace: harness.workspace("lent"))
        #expect(harness.refusal(in: "lent") == nil)
    }

    // MARK: The lock

    @Test(arguments: ["\u{301}history.pdf", "notes/\u{301}maps/book.pdf", "\u{102B}history.pdf"])
    func downloadRecoversAMarkedLegacySource(_ path: String) async throws {
        let sender = try SyncHarness()
        defer { sender.tearDown() }
        let receiver = try SyncHarness(server: sender.server)
        defer { receiver.tearDown() }
        let file = sender.contextFile(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("Only copy".utf8)
        try bytes.write(to: file)
        try #require(await sender.controller.sync(library: sender.library))
        let member = "Workspaces/Writing/\(sender.workspace.lastPathComponent)/Context/" + path
        #expect(sender.server.data(at: member) == bytes)

        let workspace = receiver.workspace
        let ledger = workspace.appendingPathComponent(".lamp/sync-files.json")
        try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = #"{"formatVersion":1,"acts":{"Context/\#(path)":"offloaded"}}"#
        try Data(legacy.utf8).write(to: ledger)
        let controller = try #require(receiver.controller)
        await controller.refreshSourcesOnlyOnTheServer(library: receiver.library)
        #expect(controller.sourcesOnlyOnTheServer == [member])
        #expect(controller.destinationIsLocked)
        #expect(await WorkspaceSourceOffload.rows(inWorkspaceAt: workspace).first?.state == .onTheServer)
        try #require(await controller.sync(library: receiver.library))
        #expect(!receiver.isHere(path))
        #expect(controller.destinationIsLocked)

        try await WorkspaceContextFileStore.fetchSource(relativePath: path, in: workspace)
        await controller.refreshSourcesOnlyOnTheServer(library: receiver.library)
        #expect(controller.destinationIsLocked)
        #expect(await WorkspaceSourceOffload.rows(inWorkspaceAt: workspace).first?.state == .comingBack)
        try #require(await controller.sync(library: receiver.library))
        #expect(try Data(contentsOf: receiver.contextFile(path)) == bytes)
        #expect(LampWorkspaceFileLedger.load(in: workspace).contextActs().isEmpty)
        #expect(!controller.destinationIsLocked)
    }

    @Test(arguments: ["history.pdf", "Context/a\\b.pdf"])
    func anUnrepresentableActAloneEstablishesTheLock(_ key: String) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try #require(!controller.destinationIsLocked)
        var ledger = LampWorkspaceFileLedger()
        ledger.noteWanted(key)
        try await ledger.save(in: harness.workspace)

        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        #expect(controller.sourcesOnlyOnTheServer.isEmpty)
        #expect(controller.serverSourceInventory?.unrepresentableCount == 1)
        #expect(controller.destinationIsLocked)
        let relaunched = LibrarySyncController(defaults: harness.defaults, passwords: harness.passwords.seam)
        #expect(relaunched.destinationIsLocked)
        relaunched.endpoint = "https://lamp.invalid/elsewhere/"
        #expect(relaunched.endpoint == SyncHarness.endpoint)
    }

    @Test(.enabled(if: geteuid() != 0, "root is not refused by permission bits"))
    func settingsSeparatesBlockedFilesFromDownloadAll() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        let file = harness.contextFile("blocked.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        var ledger = LampWorkspaceFileLedger()
        ledger.noteOffloaded("Context/blocked.pdf")
        try await ledger.save(in: harness.workspace)

        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        #expect(controller.destinationIsLocked)
        #expect(controller.sourcesOnlyOnTheServer.isEmpty)
        let notice = try #require(controller.destinationLockNotice)
        #expect(notice.contains("Blocked") && notice.contains("blocked.pdf"))
        #expect(notice.contains("Lamp can't read this file; restore access or move it aside"))
        controller.endpoint = "https://lamp.invalid/elsewhere/"
        #expect(controller.errorMessage == notice)

        ledger.noteOffloaded("Context/away.pdf")
        try await ledger.save(in: harness.workspace)
        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        let member = "Workspaces/Writing/\(harness.workspace.lastPathComponent)/Context/away.pdf"
        #expect(controller.sourcesOnlyOnTheServer == [member])
        #expect(controller.destinationLockNotice == notice)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        #expect(controller.destinationLockNotice == nil)
        #expect(controller.sourcesOnlyOnTheServer == [member])
    }

    @Test func aFailedReadAloneDoesNotEstablishALock() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try await LampWorkspaceFileLedger().save(in: harness.workspace)
        try Data("damaged".utf8).write(to: harness.workspace.appendingPathComponent(".lamp/sync-files.json"))

        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        let inventory = try #require(controller.serverSourceInventory)
        #expect(inventory.hasReadFailure)
        #expect(!inventory.hasOutstandingActs)
        #expect(!controller.destinationIsLocked)
    }

    @Test func aKnownOffloadEstablishesTheLockEvenWithAMalformedKey() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try #require(!controller.destinationIsLocked)
        var ledger = LampWorkspaceFileLedger()
        ledger.noteOffloaded("Context/history.pdf")
        ledger.noteWanted("history.pdf")
        try await ledger.save(in: harness.workspace)

        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        let member = "Workspaces/Writing/\(harness.workspace.lastPathComponent)/Context/history.pdf"
        #expect(controller.sourcesOnlyOnTheServer == [member])
        #expect(controller.serverSourceInventory?.isComplete == false)
        #expect(controller.destinationIsLocked)
        controller.endpoint = "https://lamp.invalid/elsewhere/"
        #expect(controller.endpoint == SyncHarness.endpoint)
        let notice = "Lamp can't identify a source in a writing's offload record, so the sync destination stays locked."
        #expect(controller.errorMessage == notice)

        let file = harness.contextFile("history.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("returned".utf8).write(to: file)
        let relaunched = LibrarySyncController(defaults: harness.defaults, passwords: harness.passwords.seam)
        for current in [controller, relaunched] {
            await current.refreshSourcesOnlyOnTheServer(library: harness.library)
            #expect(current.sourcesOnlyOnTheServer.isEmpty)
            #expect(current.serverSourceInventory?.isComplete == false)
            #expect(current.destinationIsLocked)
            #expect(current.destinationLockNotice == notice)
            current.endpoint = "https://lamp.invalid/elsewhere/"
            #expect(current.endpoint == SyncHarness.endpoint)
            #expect(current.errorMessage == notice)
        }

        ledger.forgetAct("history.pdf")
        try await ledger.save(in: harness.workspace)
        await relaunched.refreshSourcesOnlyOnTheServer(library: harness.library)
        #expect(relaunched.serverSourceInventory?.isConfirmedEmpty == true)
        #expect(!relaunched.destinationIsLocked)
        #expect(relaunched.destinationLockNotice == nil)
    }

    /// A look finds nothing only on the server, and a pass offloads a source
    /// before the look has ended. The lock is that offload's, whether or not
    /// there was one before.
    @Test(arguments: [false, true])
    func anOffloadDuringALookKeepsItsLock(wasLocked: Bool) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        if wasLocked {
            let lock = OffloadLock(source: SyncHarness.source, account: "user:\(SyncHarness.username)")
            harness.defaults.set(try JSONEncoder().encode(lock), forKey: "sync.offloadLock")
        }
        let looks = Counter()
        await LibrarySyncController.$afterReadingRemovals.withValue({
            guard looks.next() == 1 else { return }
            #expect(controller.serverSourceInventory?.isConfirmedEmpty == true)
            #expect(await controller.sync(library: harness.library))
            #expect(!harness.isHere("history.pdf") && !controller.isOffloading)
        }) {
            await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        }
        #expect(looks.next() == 3, "the pass took a look of its own")
        #expect(controller.destinationIsLocked && controller.sourcesOnlyOnTheServer.count == 1)
        controller.endpoint = "https://lamp.invalid/elsewhere/"
        #expect(controller.endpoint == SyncHarness.endpoint)

        // And a later look releases it once the source is back.
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: harness.workspace)
        try #require(await controller.sync(library: harness.library))
        #expect(harness.isHere("history.pdf") && !controller.destinationIsLocked)
    }

    enum Waiting: CaseIterable, Sendable {
        /// Handed over by an older store that synced there.
        case named
        /// Removed here, and the file records say that server had it.
        case removed
        /// For this address, by a name with no account where there have been
        /// two: it can act for neither.
        case neverActs
    }

    /// Synced with another server before this one, which never heard that a
    /// source was removed. It is not asked about here.
    @Test(arguments: Waiting.allCases)
    func aRemovalWaitingForAnotherServerDoesNotHoldTheLock(waiting: Waiting) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        try await harness.request("history.pdf")
        try #require(await controller.sync(library: harness.library))
        try #require(!harness.isHere("history.pdf") && controller.destinationIsLocked)
        let left = "Workspaces/Writing/\(harness.workspace.lastPathComponent)/Context/left.pdf"
        let other = "https://lamp.invalid/elsewhere/"
        let elsewhere = LampSyncFileRecords.webDAVSource(try #require(URL(string: other)))
        let root = harness.library.rootURL
        switch waiting {
        case .named:
            try LampSyncRemovedModules.update(inLibraryAt: root) { $0.record(left, at: 1, for: elsewhere) }
        case .removed:
            var records = LampSyncFileRecords.load(fromLibraryAt: root)
            records.recordInstall(left, in: elsewhere, revision: "1", digest: "a")
            try records.save(toLibraryAt: root)
            try LampSyncRemovedModules.update(inLibraryAt: root) { $0.record(left, at: 1) }
        case .neverActs:
            let here = LampSyncFileRecords.webDAVSource(try #require(URL(string: SyncHarness.endpoint)))
            try await harness.library.mergePersonalDeletionLedger(.init(), lastSyncedAt: here, account: "user:another")
            try LampSyncRemovedModules.update(inLibraryAt: root) { $0.record(left, at: 1, for: here) }
        }

        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: harness.workspace)
        try #require(await controller.sync(library: harness.library))
        try #require(harness.isHere("history.pdf"))
        #expect(LampSyncRemovedModules.load(fromLibraryAt: harness.library.rootURL).removedAt == [left: 1])
        #expect(!controller.destinationIsLocked && controller.destinationLockNotice == nil)
        controller.endpoint = other
        #expect(controller.endpoint == other)
    }

    enum ServerInventory: String, CaseIterable, Sendable {
        case offloaded, wanted, markedWorkspace, malformedKey, unreadableLedger, ordinarySource, empty
    }

    @Test(arguments: ServerInventory.allCases)
    func onlyAConfirmedEmptyInventoryAllowsChangingServers(_ inventory: ServerInventory) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let controller = try #require(harness.controller)
        let lock = OffloadLock(source: SyncHarness.source, account: "user:\(SyncHarness.username)")
        harness.defaults.set(try JSONEncoder().encode(lock), forKey: "sync.offloadLock")
        try #require(controller.destinationIsLocked)

        let workspace = inventory == .markedWorkspace ? harness.workspace("\u{301}talk") : harness.workspace
        var ledger = LampWorkspaceFileLedger()
        switch inventory {
        case .offloaded: ledger.noteOffloaded("Context/notes/\u{301}maps/book.pdf")
        case .wanted: ledger.noteWanted("Context/\u{102B}history.pdf")
        case .malformedKey: ledger.noteWanted("history.pdf")
        case .markedWorkspace, .unreadableLedger, .ordinarySource: ledger.noteOffloaded("Context/history.pdf")
        case .empty: break
        }
        try await ledger.save(in: workspace)
        if inventory == .unreadableLedger {
            try Data("damaged".utf8).write(to: workspace.appendingPathComponent(".lamp/sync-files.json"))
        }

        await controller.refreshSourcesOnlyOnTheServer(library: harness.library)
        let other = "https://lamp.invalid/elsewhere/"
        controller.endpoint = other
        if inventory == .empty {
            #expect(!controller.destinationIsLocked)
            #expect(controller.endpoint == other)
        } else {
            #expect(controller.destinationIsLocked)
            #expect(controller.endpoint == SyncHarness.endpoint)
            #expect(controller.errorMessage != nil)
        }
    }

    enum Setter: String, CaseIterable, Sendable {
        case username, endpoint, workspaceSync, forget
    }

    /// While sources are going, where sync points is locked: every way of
    /// pointing it elsewhere is refused and said, and the run goes on.
    /// (Turning sync off points it nowhere, and is allowed: see below.)
    @Test(arguments: Setter.allCases)
    func theLockHoldsTheSettingsWhileSourcesGo(_ setter: Setter) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let controller = harness.controller!
        let said = Counter()
        harness.onReadBack(2) {
            switch setter {
            case .username: controller.username = "other"
            case .endpoint: controller.endpoint = "https://lamp.invalid/elsewhere/"
            case .workspaceSync: controller.syncsWorkspaceFiles = false
            case .forget: controller.forgetSyncDetails()
            }
            if controller.errorMessage != nil { _ = said.next() }
        }

        _ = await harness.controller.sync(library: harness.library)

        #expect(controller.username == SyncHarness.username)
        #expect(controller.endpoint == SyncHarness.endpoint)
        #expect(controller.provider == .webDAV)
        #expect(controller.syncsWorkspaceFiles)
        #expect(said.next() == 2, "the refusal was said")
        #expect(["a.pdf", "b.pdf", "c.pdf"].allSatisfy { !harness.isHere($0) })
        #expect(harness.passwords.writes.isEmpty, "the password kept")
    }

    /// Turning sync off is not refused by the lock — it points sync at no
    /// server — and what is left of the run stops.
    @Test func turningSyncOffWhileSourcesGoStopsTheRest() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try await harness.request(name) }
        let controller = harness.controller!
        harness.onReadBack(2) { controller.provider = .off }

        _ = await harness.controller.sync(library: harness.library)

        #expect(controller.provider == .off)
        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
        #expect(controller.destinationIsLocked, "one is only on the server")
    }
}
