import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The one-time Move from the archive layout, driven through the controller.
/// Kept to what a reader meets: offered, done, refused, and the pass after.
extension LibrarySyncControllerPassTests {
    /// A Mac's archive: entries the phone never writes, with the phone's
    /// settings in it as the phone publishes them.
    static func macArchive(adding extra: [String: Data] = [:]) throws -> LampSyncArchive {
        var archive = try LampSyncSettingsArchive.replacingData(Data("phone settings".utf8), in: nil)
        let entries: [String: Data] = [
            "settings.plist": try PropertyListSerialization.data(
                fromPropertyList: ["reader.fontSize": 19], format: .xml, options: 0
            ),
            "Modules/9f86d081884c7d65.lamp": Data("module".utf8),
            "Study/Notes/john.json": Data("{}".utf8),
        ].merging(extra) { _, new in new }
        for (path, data) in entries.sorted(by: { $0.key < $1.key }) {
            archive = try archive.replacingEntry(at: path, with: data)
        }
        return archive
    }

    private func harnessOnAnArchive(_ archive: LampSyncArchive) throws -> SyncHarness {
        let harness = try SyncHarness()
        harness.server.put(try archive.compressedData(), at: LampSyncSettingsStore.path)
        return harness
    }

    /// A library still in the archive layout is offered the Move and not
    /// synced. Asked again, only the layout check reads the archive: whose
    /// library it is was decided once.
    @Test func anArchiveIsOfferedTheMoveAndNotSynced() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }

        #expect(await !harness.controller.sync(library: harness.library))

        #expect(harness.controller.moveOffer == .migrate)
        #expect(harness.controller.errorMessage?.contains("older layout") == true)
        #expect(harness.server.writes.isEmpty)
        func reads(_ method: FakeWebDAVServer.Request.Method) -> Int {
            harness.server.requests.filter { $0.method == method && $0.path == LampSyncSettingsStore.path }.count
        }
        let whole = reads(.streamedGet), starts = reads(.prefixGet)
        #expect(starts > 0, "judged from its start")
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(reads(.streamedGet) == whole + 1, "the layout check alone")
        #expect(reads(.prefixGet) == starts, "not judged again")
        #expect(harness.server.writes.isEmpty)
    }

    /// The archive is kept on the server, byte for byte, before the first
    /// bundle takes its place, and the pass after the Move runs on that
    /// bundle through the controller's one way of making a store.
    @Test func movingKeepsTheOldLibraryBesideTheBundle() async throws {
        let archive = try Self.macArchive().compressedData()
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.server.put(archive, at: LampSyncSettingsStore.path)
        _ = await harness.controller.sync(library: harness.library)
        let before = harness.server.connections.count

        #expect(await harness.controller.move(library: harness.library))

        #expect(harness.controller.moveOffer == nil)
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let kept = harness.server.paths.filter { $0.hasPrefix("lamp-bible-before-move-") }
        #expect(kept.count == 1)
        #expect(kept.first.flatMap(harness.server.data(at:)) == archive, "the archive, byte for byte")
        let puts = harness.server.writes.map(\.path)
        let keptAt = try #require(puts.firstIndex { $0.hasPrefix("lamp-bible-before-move-") })
        let bundleAt = try #require(puts.firstIndex(of: LampSyncSettingsStore.path))
        #expect(keptAt < bundleAt, "kept before it is replaced")
        let store = harness.server.store(at: URL(string: SyncHarness.endpoint)!, credentials: nil)
        let layout = try await LampSyncLibraryLayout.of(store)
        guard case .perFile = layout else { Issue.record("still \(layout)"); return }
        let made = harness.server.connections.dropFirst(before).dropLast()
        #expect(made.count == 1)
        #expect(made.first?.username == SyncHarness.username && made.first?.password == SyncHarness.password)
        #expect(harness.defaults.object(forKey: "sync.lastCompleted") != nil)
        #expect(await harness.controller.sync(library: harness.library), "and syncs as moved")
    }

    /// The old library could not be kept: nothing is replaced.
    @Test func aMoveStopsIfTheOldLibraryCannotBeKept() async throws {
        let archive = try Self.macArchive().compressedData()
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.server.put(archive, at: LampSyncSettingsStore.path)
        _ = await harness.controller.sync(library: harness.library)
        harness.server.onRequest { request in
            if request.method == .put, request.path.hasPrefix("lamp-bible-before-move-") {
                throw URLError(.networkConnectionLost)
            }
        }

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.server.data(at: LampSyncSettingsStore.path) == archive, "still the archive")
        #expect(!harness.server.writes.contains { $0.path == LampSyncSettingsStore.path })
    }

    /// A server that refuses the write and holds nothing there — one that
    /// refuses every conditional write — stops the Move, and is not told
    /// to move a file that isn't there.
    @Test func aMoveStopsIfTheServerRefusesToKeepTheOldLibrary() async throws {
        let archive = try Self.macArchive().compressedData()
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.server.put(archive, at: LampSyncSettingsStore.path)
        _ = await harness.controller.sync(library: harness.library)
        harness.server.onRequest { request in
            if request.method == .put, request.path.hasPrefix("lamp-bible-before-move-") {
                throw LampSyncError.remoteChanged
            }
        }

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.server.data(at: LampSyncSettingsStore.path) == archive, "still the archive")
        #expect(harness.controller.errorMessage?.contains("wouldn't keep a copy") == true,
                "\(harness.controller.errorMessage ?? "")")
    }

    /// Interrupted after keeping it and pressed again, the Move keeps one
    /// copy and finishes.
    @Test func aMoveRunAgainKeepsOneCopy() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        let count = Counter()
        harness.server.onRequest { request in
            if request.method == .put, request.path == LampSyncSettingsStore.path, count.next() == 1 {
                throw URLError(.networkConnectionLost)
            }
        }

        #expect(await !harness.controller.move(library: harness.library))
        let kept = try #require(harness.server.paths.first { $0.hasPrefix("lamp-bible-before-move-") })
        let bytes = harness.server.data(at: kept), revision = harness.server.revision(at: kept)
        #expect(await harness.controller.move(library: harness.library),
                "\(harness.controller.errorMessage ?? "")")

        #expect(harness.server.paths.filter { $0.hasPrefix("lamp-bible-before-move-") } == [kept])
        #expect(harness.server.data(at: kept) == bytes && harness.server.revision(at: kept) == revision,
                "the first copy, not written again")
    }

    /// Something else at the kept path — a copy cut short by an earlier
    /// attempt, say — is refused where absent, and is not taken for the
    /// archive: the Move stops before replacing it.
    @Test func aMoveStopsIfWhatIsKeptIsNotTheArchive() async throws {
        let archive = try Self.macArchive().compressedData()
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        harness.server.put(archive, at: LampSyncSettingsStore.path)
        let kept = LibrarySyncController.keptArchivePath(digest: LampSyncContentRevision.digest(for: archive))
        harness.server.put(archive.prefix(archive.count / 2), at: kept)
        _ = await harness.controller.sync(library: harness.library)

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.server.data(at: LampSyncSettingsStore.path) == archive, "still the archive")
        #expect(harness.controller.errorMessage?.contains(kept) == true, "names the file in the way")
        #expect(harness.controller.errorMessage?.contains("couldn't confirm a copy") == true,
                "\(harness.controller.errorMessage ?? "")")
        #expect(harness.controller.moveOffer == .migrate, "still on offer")
    }

    /// Another device wrote the archive after the offer was judged: it is
    /// not the library the reader was offered, so the Move does not start.
    @Test func anArchiveWrittenSinceStopsTheMove() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        harness.server.put(
            try Self.macArchive(adding: ["Study/Notes/romans.json": Data("{}".utf8)]).compressedData(),
            at: LampSyncSettingsStore.path
        )

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.controller.errorMessage?.contains("changed after the last sync") == true,
                "\(harness.controller.errorMessage ?? "")")
        #expect(harness.server.writes.isEmpty)
        #expect(harness.controller.moveOffer == .migrate)

        // What the refusal says to do works: sync, then move.
        #expect(await !harness.controller.sync(library: harness.library))
        #expect(await harness.controller.move(library: harness.library),
                "\(harness.controller.errorMessage ?? "")")
    }

    /// Another device's library in the place of the one judged is judged
    /// again at the next pass, not left on the old offer.
    @Test func aDifferentLibraryIsOfferedAfresh() async throws {
        let harness = try harnessOnAnArchive(try Self.phoneArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        #expect(harness.controller.moveOffer == .join)
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)

        _ = await harness.controller.sync(library: harness.library)

        #expect(harness.controller.moveOffer == .migrate)
    }

    /// Sync locked to an account its sources went to is not moved as
    /// another: refused before anything is asked of the server.
    @Test func aMoveIsRefusedUnderALockForAnotherAccount() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        harness.defaults.set(
            try JSONEncoder().encode(OffloadLock(source: SyncHarness.source, account: "user:other")),
            forKey: "sync.offloadLock"
        )
        let requests = harness.server.requests.count

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.server.requests.count == requests)
        #expect(harness.controller.errorMessage?.contains("different account") == true,
                "\(harness.controller.errorMessage ?? "")")
    }

    /// An entry the Move has no place for is named before anything is
    /// written.
    @Test func anEntryTheMoveCannotPlaceIsNamedFirst() async throws {
        let harness = try harnessOnAnArchive(
            try Self.macArchive(adding: ["Backups/old.zip": Data("zip".utf8)])
        )
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)

        #expect(await !harness.controller.move(library: harness.library))

        // The controller's own sentence, listing what it found before
        // anything was asked of the server: core's migration also refuses
        // such an archive, but only once it is under way.
        #expect(harness.controller.errorMessage?.hasPrefix("Sync cannot place these") == true)
        #expect(harness.controller.errorMessage?.contains("Backups/old.zip") == true,
                "\(harness.controller.errorMessage ?? "")")
        #expect(harness.server.writes.isEmpty)
    }

    /// Pressed while a pass is running, the Move does not start.
    @Test func aMoveDoesNotStartUnderAPass() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        let controller = harness.controller!
        let library = harness.library
        let refused = Counter()
        let count = Counter()
        harness.server.onRequest { _ in
            guard count.next() == 1 else { return }
            if await !controller.move(library: library) { _ = refused.next() }
        }

        _ = await harness.controller.sync(library: harness.library)

        #expect(refused.next() == 2)
        #expect(harness.server.writes.isEmpty)
        #expect(harness.controller.moveOffer == .migrate)
    }

    /// A Move runs its own pass, not `sync`, so the offloads after a pass
    /// do not follow it: one waiting gets a pass of its own once the Move is
    /// done.
    @Test func aMoveWithAnOffloadWaitingRunsOnePassAfter() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        try await harness.attach("history.pdf", "Daniell, 1870")
        _ = await harness.controller.sync(library: harness.library)
        try await harness.request("history.pdf")

        #expect(await harness.controller.move(library: harness.library))
        let passes = harness.server.passes
        #expect(await settle(harness) { harness.server.passes > passes })

        #expect(harness.server.passes == passes + 1)
    }

    /// With nothing waiting, none follows.
    @Test func aMoveWithNothingWaitingRunsNoPassAfter() async throws {
        let harness = try harnessOnAnArchive(try Self.macArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)

        #expect(await harness.controller.move(library: harness.library))
        let passes = harness.server.passes
        // The twin above shows a follow-up arrives well inside this.
        #expect(await !settle(harness) { harness.server.passes > passes })
    }

    /// What a phone leaves on WebDAV before it moves: a settings-only
    /// archive at the bundle path.
    static func phoneArchive() throws -> LampSyncArchive {
        try LampSyncSettingsArchive.replacingData(Data("phone settings".utf8), in: nil)
    }

    /// A library only the phone kept is offered Join, and joining claims it:
    /// the first bundle carries the phone's settings, and the pass after it
    /// runs on that bundle.
    @Test func joiningClaimsThePhonesLibraryThenSyncs() async throws {
        let harness = try harnessOnAnArchive(try Self.phoneArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        #expect(harness.controller.moveOffer == .join)

        #expect(await harness.controller.move(library: harness.library))

        #expect(harness.controller.moveOffer == nil)
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let store = harness.server.store(at: URL(string: SyncHarness.endpoint)!, credentials: nil)
        let snapshot = try #require(try await LampSyncSettingsStore.read(from: store))
        #expect(snapshot.bundle.userSettings == Data("phone settings".utf8), "the phone's settings kept")
        #expect(harness.defaults.object(forKey: "sync.lastCompleted") != nil)
        #expect(await harness.controller.sync(library: harness.library), "and syncs as joined")
    }

    /// A Mac's archive written there since the offer is not the phone's to
    /// claim: Join refuses and writes nothing.
    @Test func joiningRefusesALibraryAMacKeptSince() async throws {
        let harness = try harnessOnAnArchive(try Self.phoneArchive())
        defer { harness.tearDown() }
        _ = await harness.controller.sync(library: harness.library)
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.controller.errorMessage != nil)
        #expect(harness.server.writes.isEmpty)
    }

    /// A keychain that will not answer is not an empty password: with no
    /// username, that would make the Move's requests anonymous — another
    /// account, and on some servers another library.
    @Test func aMoveStopsWhenThePasswordCannotBeRead() async throws {
        let harness = try SyncHarness(username: "")
        defer { harness.tearDown() }
        harness.server.put(try Self.macArchive().compressedData(), at: LampSyncSettingsStore.path)
        _ = await harness.controller.sync(library: harness.library)
        #expect(harness.controller.moveOffer == .migrate)
        let connections = harness.server.connections.count
        harness.passwords.unreadable = true

        #expect(await !harness.controller.move(library: harness.library))

        #expect(harness.server.connections.count == connections, "no store was made")
        #expect(harness.server.writes.isEmpty)
        #expect(harness.controller.errorMessage != nil)
        #expect(harness.controller.moveOffer == .migrate)
    }

    /// A sync folder the phone kept, holding its notes as the phone writes
    /// them: judged by core's folder rules, it is offered Join, and joining
    /// claims it. Judged as if its tree were an archive, the notes read as
    /// the Mac's and it was offered a Move that core refuses.
    @Test func aPhonesSyncFolderIsOfferedJoin() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        // A real notes module, as the phone's own sync would leave it: the
        // one another library's pass publishes.
        let phone = try SyncHarness()
        defer { phone.tearDown() }
        _ = try await phone.library.setPersonalVerseNote(reference: 43_003_016, content: "So loved")
        #expect(await phone.controller.sync(library: phone.library))
        let notes = try #require(phone.server.data(at: "Notes/notes.lamp"))

        let folder = harness.root.appendingPathComponent("iCloud Lamp", isDirectory: true)
        for (path, bytes) in ["UserData/user-settings.db": Data("settings".utf8), "Notes/notes.lamp": notes] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try bytes.write(to: file)
        }
        harness.defaults.set(
            try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
            forKey: "sync.folderBookmark"
        )
        harness.defaults.set(LibrarySyncController.Provider.folder.rawValue, forKey: "sync.provider")

        #expect(await !harness.controller.sync(library: harness.library))
        #expect(harness.controller.moveOffer == .join, "\(harness.controller.errorMessage ?? "")")

        #expect(await harness.controller.move(library: harness.library),
                "\(harness.controller.errorMessage ?? "")")
        let store = LampSyncDirectoryStore(root: folder)
        #expect(try await LampSyncSettingsStore.read(from: store) != nil, "the bundle claims it")
        #expect(try await harness.library.verseNotes(reference: 43_003_016).map(\.content) == ["So loved"],
                "and the pass after it brought the phone's note in")
    }

    /// Waits for `condition` and for no pass to be running, or two seconds.
    private func settle(_ harness: SyncHarness, until condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if condition(), !harness.controller.isPassRunning { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
