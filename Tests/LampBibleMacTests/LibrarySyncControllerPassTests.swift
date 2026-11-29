import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A controller, a library and a fake server, set up as a reader's Mac on
/// WebDAV with workspace sync on: the whole of a pass, its offloads and the
/// Move, with no network and no keychain.
@MainActor
final class SyncHarness {
    nonisolated static let endpoint = "https://lamp.invalid/dav/"
    nonisolated static let username = "reader"
    nonisolated static let writingID = "advent"

    let suite = "lamp-pass-\(UUID().uuidString)"
    let defaults: UserDefaults
    let root: URL
    let library: LampLibrary
    let server: FakeWebDAVServer
    /// Made up per run, so no password is ever written in a test.
    nonisolated static let password = UUID().uuidString
    let passwords = FakeSyncPasswords()
    private(set) var controller: LibrarySyncController!

    /// `server`: another harness's, for a second Mac on the same library.
    init(
        workspaceSync: Bool = true, username: String = SyncHarness.username,
        password: String? = SyncHarness.password, server: FakeWebDAVServer = FakeWebDAVServer()
    ) throws {
        self.server = server
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(LibrarySyncController.Provider.webDAV.rawValue, forKey: "sync.provider")
        defaults.set(Self.endpoint, forKey: "sync.webdav.endpoint")
        defaults.set(username, forKey: "sync.webdav.username")
        passwords.password = password
        // Set, not resolved: for a library with no pass yet the controller
        // would resolve it off.
        defaults.set(workspaceSync, forKey: WorkspaceFilesSync.key)
        // Resolved once: the offload's keys are by standardized path, and the
        // temporary folder is reached through a link.
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("lamp-pass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = LampLibrary(rootURL: root)
        // An offload needs the volume's file identities, and the sweep must
        // stay out of a test that has not asked for it.
        try #require(LampSyncIdentityTrust.trustsIdentity(ofVolumeAt: root))
        try #require(WorkspaceSourceOffload.After.chosen(in: defaults) == .never)
        _ = LampSyncRequest.takePending()
        let server = server
        controller = LibrarySyncController(
            defaults: defaults,
            passwords: passwords.seam,
            makeWebDAVStore: { server.store(at: $0, credentials: $1) }
        )
    }

    /// Runs `change` on the main actor as the `n`th source read-back starts,
    /// before the server answers it.
    func onReadBack(_ n: Int, _ change: @escaping @MainActor @Sendable () async -> Void) {
        let count = Counter()
        server.onRequest { request in
            guard request.isAReadBack, count.next() == n else { return }
            await change()
        }
    }

    /// Runs `change` on the main actor as the pass gathers: part way through
    /// the bundle pass, after the pass's store was made and its settings
    /// read. (The layout check reads the bundle before the pass begins.)
    func duringThePass(_ change: @escaping @MainActor @Sendable () async -> Void) {
        let count = Counter()
        server.onRequest { request in
            guard request.method == .list, request.path == "Notes", count.next() == 1 else { return }
            await change()
        }
    }

    /// The source this Mac's records name, for a lock written by hand.
    static var source: String {
        LampSyncFileRecords.webDAVSource(URL(string: endpoint)!)
    }

    func tearDown() {
        server.onRequest(nil)
        _ = LampSyncRequest.takePending()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    var workspace: URL { workspace(Self.writingID) }

    func workspace(_ writingID: String) -> URL {
        // Named as the app names it: the sweep finds a writing's workspace
        // by that name.
        root.appendingPathComponent(
            "AgentWorkspaces/Writing/\(LampWritingWorkspaceLayout.directoryName(for: writingID))",
            isDirectory: true
        )
    }

    /// Adds a source to a writing's workspace, as the pane's Add does.
    @discardableResult
    func attach(
        _ name: String, _ bytes: String, to writingID: String = SyncHarness.writingID, tags: [String] = []
    ) async throws -> URL {
        let original = root.appendingPathComponent("originals-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(
            at: original.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(bytes.utf8).write(to: original)
        if !tags.isEmpty { try (original as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }
        let workspace = workspace(writingID)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let root = root
        let added = try await WorkspaceContextFileStore.addContextItem(
            from: original, to: workspace, libraryRootURL: root
        )
        return try #require(added)
    }

    /// A source this Mac holds that the server holds too, and has listed:
    /// one pass uploads it, the next lists it.
    @discardableResult
    func sourceOnTheServer(_ name: String, _ bytes: String, in writingID: String = SyncHarness.writingID) async throws -> URL {
        let file = try await attach(name, bytes, to: writingID)
        #expect(await controller.sync(library: library), "the pass that uploads it")
        #expect(await controller.sync(library: library), "the pass that lists it")
        return file
    }

    func request(_ name: String, in writingID: String = SyncHarness.writingID) async throws {
        try await WorkspaceContextFileStore.queueOffload(relativePath: name, in: workspace(writingID))
    }

    func contextFile(_ name: String, in writingID: String = SyncHarness.writingID) -> URL {
        workspace(writingID).appendingPathComponent("context/\(name)")
    }

    func isHere(_ name: String, in writingID: String = SyncHarness.writingID) -> Bool {
        FileManager.default.fileExists(atPath: contextFile(name, in: writingID).path)
    }

    func leaving(in writingID: String = SyncHarness.writingID) async -> [String] {
        await LampWorkspaceSync.leavingSourceNames(in: workspace(writingID)).sorted()
    }

    /// The path a source of `writingID` is published at.
    func serverPath(of name: String) -> String? {
        server.paths.first { $0.lowercased().hasSuffix("/context/\(name.lowercased())") }
    }

    /// The refusal said in a writing's pane.
    func refusal(in writingID: String = SyncHarness.writingID) -> String? {
        // By suffix: the library lists its workspaces by a path that may or
        // may not go through the temporary folder's link.
        let folder = LampWritingWorkspaceLayout.directoryName(for: writingID)
        return controller.offloadRefusals.first { $0.key.hasSuffix("/AgentWorkspaces/Writing/\(folder)") }?.value
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Suite(.serialized)
@MainActor
struct LibrarySyncControllerPassTests {
    // MARK: The harness itself

    /// A whole pass runs against the fake, and the next finds nothing to
    /// write: what every other test here stands on.
    @Test func anEmptyLibrarySyncsAndASecondPassWritesNothing() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        #expect(!harness.server.paths.isEmpty, "the bundle went up")
        let connection = try #require(harness.server.connections.first)
        #expect(connection.url.absoluteString == SyncHarness.endpoint)
        #expect(connection.username == SyncHarness.username && connection.password == SyncHarness.password)

        let written = harness.server.writes.count
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == written, "\(harness.server.writes.dropFirst(written))")
    }

    /// A requested source goes back to the server and Download brings the
    /// same bytes home.
    @Test func aSourceGoesAndComesBackTheSameBytes() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let file = try await harness.sourceOnTheServer("history.pdf", "Daniell, 1870")
        #expect(harness.serverPath(of: "history.pdf") != nil, "\(harness.server.paths) file \(file.path)")

        try await harness.request("history.pdf")
        #expect(await harness.controller.sync(library: harness.library))
        #expect(!harness.isHere("history.pdf"), "\(harness.refusal() ?? "no refusal")")
        #expect(harness.controller.destinationIsLocked)
        #expect(harness.server.readBacks.count == 1, "\(harness.server.requests.suffix(12))")

        await harness.controller.downloadEverySourceOnTheServer(library: harness.library)
        #expect(try Data(contentsOf: file) == Data("Daniell, 1870".utf8))
        #expect(!harness.controller.destinationIsLocked)
    }

    // MARK: A commentary's pictures

    /// Two Macs on one library, the first holding commentary `R`, whose
    /// volume names `one.png`, without the picture yet.
    private func twoMacsWithACommentary() async throws -> (first: SyncHarness, second: SyncHarness) {
        let first = try SyncHarness()
        let second = try SyncHarness(server: first.server)
        let module = try CommentaryFixture.lamp(
            id: "R", pictures: ["one.png"], in: first.root.appendingPathComponent("fixtures", isDirectory: true)
        )
        try await first.library.install(from: module)
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "Commentaries/R.lamp") != nil, "\(first.server.paths)")
        return (first, second)
    }

    private func picture(_ name: String, of harness: SyncHarness) -> URL {
        harness.root.appendingPathComponent("Media/Commentaries/R/\(name)")
    }

    private func moduleFetches(_ server: FakeWebDAVServer) -> Int {
        server.requests.filter { $0.path == "Commentaries/R.lamp" && ($0.method == .get || $0.method == .streamedGet) }.count
    }

    /// A commentary whose picture the server does not hold yet is installed
    /// all the same, and not fetched and imported again on the next pass;
    /// the picture arrives as a member once the Mac holding it publishes it.
    @Test func aCommentaryArrivesBeforeItsPictureAndThePictureFollows() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }

        #expect(await second.controller.sync(library: second.library))
        #expect(second.controller.errorMessage == nil, "\(second.controller.errorMessage ?? "")")
        #expect(try await second.library.installedModules().contains { $0.kind == .commentary && $0.id == "R" })
        let fetched = moduleFetches(second.server)
        #expect(fetched == 1)
        #expect(await second.controller.sync(library: second.library))
        #expect(moduleFetches(second.server) == fetched, "the commentary was fetched again: its install was not recorded")

        // Put there by hand, on the Mac that has it: the first copy.
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8), "\(first.server.paths)")

        #expect(await second.controller.sync(library: second.library))
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(moduleFetches(second.server) == fetched)
    }

    /// A folder where the picture goes keeps its files: the pass neither
    /// fetches nor installs the picture there, and says where.
    @Test func aFolderWhereAPictureGoesKeepsItsFiles() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") != nil)
        let mine = picture("one.png", of: second).appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)

        _ = await second.controller.sync(library: second.library)

        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
        #expect(
            !second.server.requests.contains { $0.path == "CommentaryMedia/R/one.png" && ($0.method == .get || $0.method == .streamedGet) },
            "fetched over a folder: \(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })"
        )
    }

    private func pictureFetches(_ server: FakeWebDAVServer, _ path: String = "CommentaryMedia/R/one.png") -> Int {
        server.requests.filter { $0.path == path && ($0.method == .get || $0.method == .streamedGet) }.count
    }

    /// The first Mac publishes `one.png`.
    private func publishThePicture(from first: SyncHarness) async throws {
        try FileManager.default.createDirectory(
            at: picture("one.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a map".utf8).write(to: picture("one.png", of: first))
        #expect(await first.controller.sync(library: first.library))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8))
    }

    /// A link on the way to the picture's folder: the pass fetches nothing
    /// it could not install, and says so.
    @Test(arguments: ["Media/Commentaries/R", "Media/Commentaries"])
    func aLinkOnTheWayToAPictureFetchesNothing(linked: String) async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        let elsewhere = second.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let link = second.root.appendingPathComponent(linked)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let before = pictureFetches(second.server)

        _ = await second.controller.sync(library: second.library)

        #expect(pictureFetches(second.server) == before, "\(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })")
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    /// A picture of another spelling here, `One.png` beside the server's
    /// `one.png`: neither is fetched nor sent, and both stay as they are.
    @Test func aPictureOfAnotherSpellingHereIsLeftAloneBothWays() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        let mine = picture("One.png", of: second)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)
        let before = pictureFetches(second.server)

        _ = await second.controller.sync(library: second.library)

        #expect(pictureFetches(second.server) == before, "\(second.server.requests.filter { $0.path.hasPrefix("CommentaryMedia") })")
        #expect(second.server.data(at: "CommentaryMedia/R/One.png") == nil, "the one here was sent")
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(first.server.data(at: "CommentaryMedia/R/one.png") == Data("a map".utf8))
        #expect(second.controller.statusMessage?.contains("CommentaryMedia/R/one.png") == true, "\(second.controller.statusMessage ?? "")")
    }

    /// A commentary's pictures come as manifest members, as a book's do:
    /// a first sync fetches each exactly once, and none by the names the
    /// commentary's volumes give.
    @Test func aFirstSyncFetchesEachPictureOnce() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try FileManager.default.createDirectory(
            at: picture("two.png", of: first).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("a chart".utf8).write(to: picture("two.png", of: first))
        try await publishThePicture(from: first)
        #expect(first.server.data(at: "CommentaryMedia/R/two.png") == Data("a chart".utf8))

        #expect(await second.controller.sync(library: second.library))

        #expect(pictureFetches(second.server, "CommentaryMedia/R/one.png") == 1)
        #expect(pictureFetches(second.server, "CommentaryMedia/R/two.png") == 1)
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(try Data(contentsOf: picture("two.png", of: second)) == Data("a chart".utf8))
    }

    /// With the commentary installed and a new picture its only change, a
    /// picture whose fetch failed is tried again by itself: a later remote
    /// check, with nothing pressed and nothing else changed, brings it. And
    /// tried a bounded number of times, never for ever.
    @Test func aFailedPictureIsTriedAgainWithoutBeingAsked() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        #expect(await second.controller.sync(library: second.library), "the commentary arrives")
        second.defaults.set(true, forKey: "sync.automatic")
        second.controller.remoteCheckQuiet = 0
        second.controller.pictureRetrySpacing = 0
        // The first check after a pass only takes the bundle's revision.
        #expect(await second.controller.syncRemoteChangesIfAny(library: second.library) == false)
        try await publishThePicture(from: first)
        struct Unreachable: Error {}
        let failing = Counter()
        second.server.onRequest { request in
            if request.path == "CommentaryMedia/R/one.png", request.method == .streamedGet || request.method == .get,
               failing.next() <= 1 {
                throw Unreachable()
            }
        }

        // The bundle moved: a pass, whose fetch of the picture fails.
        #expect(await second.controller.syncRemoteChangesIfAny(library: second.library))
        #expect(!FileManager.default.fileExists(atPath: picture("one.png", of: second).path))

        // Nothing else has changed, and nobody pressed Sync.
        #expect(await second.controller.syncRemoteChangesIfAny(library: second.library), "no pass tried it again")
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(await second.controller.syncRemoteChangesIfAny(library: second.library) == false, "nothing left to try")
    }

    /// A picture that keeps failing is tried a bounded number of times.
    @Test func aPictureThatKeepsFailingIsTriedABoundedNumberOfTimes() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        #expect(await second.controller.sync(library: second.library))
        second.defaults.set(true, forKey: "sync.automatic")
        second.controller.remoteCheckQuiet = 0
        second.controller.pictureRetrySpacing = 0
        // The first check after a pass only takes the bundle's revision.
        #expect(await second.controller.syncRemoteChangesIfAny(library: second.library) == false)
        try await publishThePicture(from: first)
        struct Unreachable: Error {}
        second.server.onRequest { request in
            if request.path == "CommentaryMedia/R/one.png", request.method == .streamedGet || request.method == .get {
                throw Unreachable()
            }
        }
        let before = pictureFetches(second.server)

        for _ in 0..<(LibrarySyncController.pictureRetryLimit + 5) {
            _ = await second.controller.syncRemoteChangesIfAny(library: second.library)
        }

        // The fetch in the pass the bundle started, then one for each retry,
        // then no more.
        #expect(pictureFetches(second.server) - before == 1 + LibrarySyncController.pictureRetryLimit)
    }

    /// A picture whose fetch fails is the pass's failure for that picture
    /// alone: the commentary is installed and recorded, and the next pass
    /// brings the picture without fetching the commentary again.
    @Test func aPictureWhoseFetchFailsArrivesOnTheNextPass() async throws {
        let (first, second) = try await twoMacsWithACommentary()
        defer { first.tearDown(); second.tearDown() }
        try await publishThePicture(from: first)
        struct Unreachable: Error {}
        second.server.onRequest { request in
            if request.path == "CommentaryMedia/R/one.png", request.method == .get || request.method == .streamedGet {
                throw Unreachable()
            }
        }

        _ = await second.controller.sync(library: second.library)
        #expect(!FileManager.default.fileExists(atPath: picture("one.png", of: second).path))
        #expect(try await second.library.installedModules().contains { $0.kind == .commentary && $0.id == "R" })
        #expect(moduleFetches(second.server) == 1)

        second.server.onRequest(nil)
        #expect(await second.controller.sync(library: second.library))
        #expect(try Data(contentsOf: picture("one.png", of: second)) == Data("a map".utf8))
        #expect(moduleFetches(second.server) == 1, "the commentary was fetched again")
    }
}

/// No test reaches the owner's stored WebDAV password: the controller goes
/// to the keychain only through `SyncPasswords.keychain`, which only the app
/// passes.
struct SyncKeychainGuardTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every keychain call in the controller is inside the seam, or the one
    /// static check of whether a password is stored.
    @Test func theControllerReachesTheKeychainOnlyThroughTheSeam() throws {
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Sources/LampBibleMac/App/LibrarySyncController.swift"),
            encoding: .utf8
        )
        let start = try #require(source.range(of: "    static let keychain = SyncPasswords("))
        let end = try #require(source.range(of: "\n    )\n", range: start.upperBound..<source.endIndex))
        let seam = source[start.lowerBound..<end.upperBound]
        let check = try #require(source.range(of: "nonisolated static func webDAVPasswordIsStored()"))
        let checkEnd = try #require(source.range(of: "\n    }\n", range: check.upperBound..<source.endIndex))
        let outside = source.replacingCharacters(in: check.lowerBound..<checkEnd.upperBound, with: "")
            .replacingOccurrences(of: seam, with: "")
        let calls = outside.components(separatedBy: "SyncSecretStore" + ".").count - 1
        #expect(calls == 0, "a keychain call outside `SyncPasswords.keychain`")
        #expect(seam.contains("SyncSecretStore" + ".readPassword()"))
    }

    /// No other test file names the keychain seam, the static check or the
    /// keychain store.
    @Test func noTestNamesTheKeychain() throws {
        let tests = repositoryRoot.appendingPathComponent("Tests", isDirectory: true)
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            // This file, which has to name them to look for them.
            .filter { $0.standardizedFileURL.path != URL(fileURLWithPath: #filePath).standardizedFileURL.path } ?? []
        #expect(!files.isEmpty)
        let forbidden = ["." + "keychain", "webDAVPasswordIs" + "Stored", "SyncSecret" + "Store"]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in forbidden {
                #expect(!text.contains(name), "\(file.lastPathComponent) names \(name)")
            }
        }
    }
}
