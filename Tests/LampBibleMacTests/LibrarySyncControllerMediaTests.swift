import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Whole passes over a module that carries its own pictures in a
/// `module_media` table: a `.lamp` in a library or on the server never holds
/// the table, so whichever way such a module comes in, what is published is
/// the module without it and its pictures as members of their own.
///
/// In the pass suite, which is serialized, because the sync request and the
/// registries a pass touches are global.
extension LibrarySyncControllerPassTests {
    private static let pictures = [("one.png", ModuleMediaFixture.one), ("two.png", ModuleMediaFixture.two)]

    private func fixtures(of harness: SyncHarness) -> URL {
        harness.root.appendingPathComponent("fixtures", isDirectory: true)
    }

    /// The module of `kind`, `R` or `B`, naming `one.png` and `two.png`, and
    /// where its module and pictures are published.
    private func module(
        _ kind: LampModuleKind, in harness: SyncHarness
    ) throws -> (plain: URL, modulePath: String, picturePath: (String) -> String) {
        switch kind {
        case .book:
            return (
                try ModuleMediaFixture.book(id: "B", pictures: ["one.png", "two.png"], in: fixtures(of: harness)),
                try LampSyncFolderLayout.modulePath(kind: .books, moduleID: "B"),
                { "BookMedia/B/\($0)" }
            )
        default:
            return (
                try CommentaryFixture.lamp(id: "R", pictures: ["one.png", "two.png"], in: fixtures(of: harness)),
                "Commentaries/R.lamp",
                { "CommentaryMedia/R/\($0)" }
            )
        }
    }

    private func fetches(of path: String, on server: FakeWebDAVServer) -> Int {
        server.requests.filter { $0.path == path && ($0.method == .get || $0.method == .streamedGet) }.count
    }

    /// A commentary carrying its pictures, added by hand: the install the
    /// Add to Library pane makes (`LibraryModel.install` calls
    /// `installReporting`, called here directly, so the pane itself is not
    /// run). One pass publishes the module without the table and both
    /// pictures, and the next writes nothing.
    @Test(.enabled(if: ModuleMediaFixture.reportsRoomForAnInstall, "the volume reports no room for an install"))
    func ahandImportedCommentaryPublishesItsModuleStrippedAndItsPictures() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let (plain, modulePath, picturePath) = try module(.commentary, in: harness)
        let shared = try ModuleMediaFixture.carrying(plain, files: Self.pictures, in: fixtures(of: harness))

        let installation = try await harness.library.installReporting(from: shared)
        #expect(installation.media.files.map(\.outcome) == [.placed, .placed])

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let published = try #require(harness.server.data(at: modulePath), "\(harness.server.paths)")
        #expect(try !ModuleMediaFixture.tables(inModule: published).contains("module_media"))
        let stored = try #require(try ModuleMediaFixture.storedModule(in: harness.root))
        #expect(published == (try Data(contentsOf: stored)), "what went up is the module stored here")
        #expect(harness.server.data(at: picturePath("one.png")) == ModuleMediaFixture.one, "\(harness.server.paths)")
        #expect(harness.server.data(at: picturePath("two.png")) == ModuleMediaFixture.two)

        let written = harness.server.writes.count
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == written, "\(harness.server.writes.dropFirst(written))")
    }

    /// A module carrying its pictures, dropped on the server by hand. The
    /// first pass installs it: its pictures placed here, the module stored
    /// without them. The second publishes it stripped, over the heavy copy,
    /// with its pictures as members. The third writes and fetches nothing:
    /// two passes converge, and nothing loops (plan D7).
    @Test(
        .enabled(if: ModuleMediaFixture.reportsRoomForAnInstall, "the volume reports no room for an install"),
        arguments: [LampModuleKind.commentary, .book]
    )
    func amoduleOnTheServerCarryingPicturesEndsStrippedThereWithItsPicturesAsMembers(
        kind: LampModuleKind
    ) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let (plain, modulePath, picturePath) = try module(kind, in: harness)
        let heavy = try Data(contentsOf: ModuleMediaFixture.carrying(plain, files: Self.pictures, in: fixtures(of: harness)))
        #expect(await harness.controller.sync(library: harness.library), "a library already syncing")
        harness.server.put(heavy, at: modulePath)

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let stored = try #require(try ModuleMediaFixture.storedModule(in: harness.root), "not installed")
        #expect(try !ModuleMediaFixture.tables(inModule: Data(contentsOf: stored)).contains("module_media"))
        let folder = kind == .book ? "Media/Books/B" : "Media/Commentaries/R"
        #expect(try Data(contentsOf: harness.root.appendingPathComponent("\(folder)/one.png")) == ModuleMediaFixture.one)
        #expect(try Data(contentsOf: harness.root.appendingPathComponent("\(folder)/two.png")) == ModuleMediaFixture.two)

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let published = try #require(harness.server.data(at: modulePath))
        #expect(try !ModuleMediaFixture.tables(inModule: published).contains("module_media"), "the heavy copy is still there")
        #expect(published == (try Data(contentsOf: stored)))
        #expect(harness.server.data(at: picturePath("one.png")) == ModuleMediaFixture.one, "\(harness.server.paths)")
        #expect(harness.server.data(at: picturePath("two.png")) == ModuleMediaFixture.two)

        let written = harness.server.writes.count
        let fetched = fetches(of: modulePath, on: harness.server)
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == written, "\(harness.server.writes.dropFirst(written))")
        #expect(fetches(of: modulePath, on: harness.server) == fetched, "the module was fetched again")
    }

    /// A module with no table, dropped on the server by hand, is as it was:
    /// stored here as the server's bytes, never sent back, and fetched once.
    @Test(arguments: [LampModuleKind.commentary, .book])
    func amoduleOnTheServerCarryingNoPicturesIsStoredAsItArrivedAndNotSentBack(
        kind: LampModuleKind
    ) async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let (plain, modulePath, picturePath) = try module(kind, in: harness)
        let bytes = try Data(contentsOf: plain)
        #expect(await harness.controller.sync(library: harness.library), "a library already syncing")
        harness.server.put(bytes, at: modulePath)
        let writesOfTheModule = { harness.server.writes.filter { $0.path == modulePath }.count }
        let before = writesOfTheModule()

        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.controller.errorMessage == nil, "\(harness.controller.errorMessage ?? "")")
        let stored = try #require(try ModuleMediaFixture.storedModule(in: harness.root), "not installed")
        #expect(try Data(contentsOf: stored) == bytes, "the stored module is the server's bytes")

        let written = harness.server.writes.count
        #expect(await harness.controller.sync(library: harness.library))
        #expect(harness.server.writes.count == written, "\(harness.server.writes.dropFirst(written))")
        #expect(writesOfTheModule() == before)
        #expect(fetches(of: modulePath, on: harness.server) == 1)
        #expect(harness.server.data(at: picturePath("one.png")) == nil)
    }
}
