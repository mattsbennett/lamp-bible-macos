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
    let server = FakeWebDAVServer()
    /// Made up per run, so no password is ever written in a test.
    nonisolated static let password = UUID().uuidString
    let passwords = FakeSyncPasswords()
    private(set) var controller: LibrarySyncController!

    init(workspaceSync: Bool = true, username: String = SyncHarness.username, password: String? = SyncHarness.password) throws {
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
