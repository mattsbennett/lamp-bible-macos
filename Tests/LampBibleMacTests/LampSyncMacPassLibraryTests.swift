import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing

/// Installing and removing one file at a time, which is what Design B asks of
/// the Mac. The tests here are the refusals rather than the happy paths: a
/// pass nobody is watching must not be able to delete a person's writing, and
/// a file it does not understand must be reported rather than skipped.
struct LampSyncMacPassLibraryTests {
    private func makeLibrary() throws -> (library: LampLibrary, root: URL, workspace: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-pass-library-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return (LampLibrary(rootURL: root), root, workspace)
    }

    private func passLibrary(
        _ library: LampLibrary,
        workspace: URL,
        highlightSetIDsByModule: [String: String] = [:]
    ) -> LampSyncMacPassLibrary {
        LampSyncMacPassLibrary(
            library: library, workspace: workspace,
            highlightSetIDsByModule: highlightSetIDsByModule
        ) { _ in Data() }
    }

    /// The one that matters most. These two files each hold *everything* —
    /// one every note, one every writing — so a tombstone naming one is a
    /// mistake somewhere else, not an instruction, and obeying it would
    /// delete everything the person has written. An item's own deletion
    /// travels in the personal ledger instead.
    @Test(arguments: ["Notes/notes.lamp", "Writing/writing.lamp"])
    func syncRefusesToDeleteACollectionThatHoldsEverything(path: String) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(throws: LampSyncMacPassLibrary.PassError.refusedToDeleteACollection(path)) {
            try await passLibrary(library, workspace: workspace).deleteLocally(path)
        }
    }

    /// A highlight set is *not* one of those: there is one file per set, so
    /// deleting it removes that set and nothing else, which is exactly what
    /// deleting a set on another device means. Refusing it instead left the
    /// Mac re-planning the same deletion on every pass, for ever, because the
    /// record is only forgotten once the delete succeeds.
    @Test func ahighlightSetDeletedElsewhereIsDeletedHere() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let set = try await library.saveHighlightSet(
            LampHighlightSet(name: "Study", translationID: "ESVs")
        )
        #expect(try await library.highlightSets().contains { $0.id == set.id })

        try await passLibrary(
            library, workspace: workspace,
            highlightSetIDsByModule: ["esvs-highlights": set.id]
        ).deleteLocally("Highlights/esvs-highlights.lamp")

        #expect(
            try await library.highlightSets().allSatisfy { $0.id != set.id },
            "the set the tombstone named has to be gone, or the next pass asks again"
        )
    }

    /// And without the mapping it is unsupported rather than refused: the Mac
    /// cannot tell which set the module stands for, so it must not guess.
    @Test func ahighlightModuleWithNoKnownSetIsNotGuessedAt() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(
            throws: LampSyncMacPassLibrary.PassError.unsupported("Highlights/esvs-highlights.lamp")
        ) {
            try await passLibrary(library, workspace: workspace)
                .deleteLocally("Highlights/esvs-highlights.lamp")
        }
    }

    /// A tombstone arriving from another device for a module this Mac holds
    /// must remove *that* module. The engine decides to delete; this decides
    /// what. Getting the path-to-identity step wrong would either remove
    /// nothing or, worse, remove something else.
    ///
    /// The library here is empty, so it answers "not installed" — which is
    /// the proof wanted: the removal got as far as naming `wsd_greek`, rather
    /// than failing on the path.
    @Test func atombstonedModulePathNamesTheModuleToRemove() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            try await passLibrary(library, workspace: workspace)
                .deleteLocally("Dictionaries/wsd_greek.lamp")
            Issue.record("an empty library cannot have removed anything")
        } catch {
            let message = error.localizedDescription
            #expect(
                message.contains("wsd_greek"),
                "it must name the module the path points at, not fail on the path: \(message)"
            )
            #expect(!message.contains("does not yet handle"))
        }
    }

    @Test func aDeckAndItsImageAreInstalledBesideTheOthers() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a deck".utf8).write(to: incoming)
        let pass = passLibrary(library, workspace: workspace)
        let store = LampPresentationDeckStore(rootURL: root)

        try await pass.install("Workspaces/Presentations/sunday.lampdeck", from: incoming)
        try await pass.install("Workspaces/Presentations/Assets/a1b2.jpg", from: incoming)

        #expect(
            try Data(contentsOf: store.decksDirectoryURL.appendingPathComponent("sunday.lampdeck"))
                == Data("a deck".utf8)
        )
        #expect(
            FileManager.default.fileExists(
                atPath: store.assetsDirectoryURL.appendingPathComponent("a1b2.jpg").path
            )
        )
    }

    @Test func installingADeckTwiceReplacesItRatherThanFailing() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = workspace.appendingPathComponent("first")
        let second = workspace.appendingPathComponent("second")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let pass = passLibrary(library, workspace: workspace)

        try await pass.install("Workspaces/Presentations/sunday.lampdeck", from: first)
        try await pass.install("Workspaces/Presentations/sunday.lampdeck", from: second)

        let installed = LampPresentationDeckStore(rootURL: root)
            .decksDirectoryURL.appendingPathComponent("sunday.lampdeck")
        #expect(try Data(contentsOf: installed) == Data("second".utf8))
    }

    @Test func aDeckDeletedElsewhereIsRemovedAndAMissingOneIsNotAnError() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a deck".utf8).write(to: incoming)
        let pass = passLibrary(library, workspace: workspace)
        try await pass.install("Workspaces/Presentations/sunday.lampdeck", from: incoming)

        try await pass.deleteLocally("Workspaces/Presentations/sunday.lampdeck")
        #expect(
            !FileManager.default.fileExists(
                atPath: LampPresentationDeckStore(rootURL: root)
                    .decksDirectoryURL.appendingPathComponent("sunday.lampdeck").path
            )
        )
        // Already gone is the outcome the deletion wanted.
        try await pass.deleteLocally("Workspaces/Presentations/sunday.lampdeck")
    }

    /// Installed under the root the reader checks second, which is the only
    /// one a sync writes — so what arrives is what the reader finds.
    @Test func aBooksPictureIsInstalledWhereTheReaderLooks() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a plate".utf8).write(to: incoming)

        try await passLibrary(library, workspace: workspace)
            .install("BookMedia/atonement/plates/one.jpg", from: incoming)

        let installed = root.appendingPathComponent("Media/Books/atonement/plates/one.jpg")
        #expect(try Data(contentsOf: installed) == Data("a plate".utf8))
        #expect(
            LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "atonement").install
                == root.appendingPathComponent("Media/Books/atonement", isDirectory: true),
            "the install root is the reader's second root"
        )
    }

    /// A commentary's picture goes to `Media/Commentaries/<module>`, the
    /// folder its reader and its gather both use.
    @Test func aCommentarysPictureIsInstalledWhereTheReaderLooks() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a map".utf8).write(to: incoming)

        try await passLibrary(library, workspace: workspace)
            .install("CommentaryMedia/esvsb/map-01.png", from: incoming)

        let folders = LampBookMediaFiles.libraryFolders(
            libraryRootURL: root, moduleID: "esvsb", kind: .commentary, otherModulesOfKind: []
        )
        #expect(try Data(contentsOf: root.appendingPathComponent("Media/Commentaries/esvsb/map-01.png"))
            == Data("a map".utf8))
        #expect(LampBookMediaFiles.url(for: "map-01.png", in: folders) != nil, "the reader finds it")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Media/Books/esvsb").path))
    }

    // MARK: - A commentary's pictures, never over anything

    /// A folder where a picture goes keeps its files: the install is
    /// refused and says where.
    @Test func aCommentarysPictureIsNotInstalledOverAFolder() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = root.appendingPathComponent("Media/Commentaries/R/map.png/notes.txt")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a map".utf8).write(to: incoming)

        await #expect(throws: LampSyncMacPassLibrary.PassError.occupied("CommentaryMedia/R/map.png")) {
            try await passLibrary(library, workspace: workspace).install("CommentaryMedia/R/map.png", from: incoming)
        }
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    }

    /// A picture already where one goes is never replaced: the same bytes
    /// are the install done, and other bytes are left alone and reported,
    /// whether they were there before, are another spelling the volume
    /// takes for this one, or arrived while the download ran.
    @Test func aPictureAlreadyThereIsNeverReplaced() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Media/Commentaries/R", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("theirs".utf8).write(to: incoming)
        let pass = passLibrary(library, workspace: workspace)

        // A different picture there already.
        try Data("mine".utf8).write(to: folder.appendingPathComponent("one.png"))
        await #expect(throws: LampSyncMacPassLibrary.PassError.anotherPictureIsHere("CommentaryMedia/R/one.png")) {
            try await pass.install("CommentaryMedia/R/one.png", from: incoming)
        }
        #expect(try Data(contentsOf: folder.appendingPathComponent("one.png")) == Data("mine".utf8))

        // The same one.
        try Data("theirs".utf8).write(to: folder.appendingPathComponent("two.png"))
        try await pass.install("CommentaryMedia/R/two.png", from: incoming)
        #expect(try Data(contentsOf: folder.appendingPathComponent("two.png")) == Data("theirs".utf8))

        // Another spelling, which a volume that folds case takes for it.
        try Data("mine".utf8).write(to: folder.appendingPathComponent("Map.png"))
        let folds = FileManager.default.fileExists(atPath: folder.appendingPathComponent("map.png").path)
        if folds {
            await #expect(throws: LampSyncMacPassLibrary.PassError.anotherPictureIsHere("CommentaryMedia/R/map.png")) {
                try await pass.install("CommentaryMedia/R/map.png", from: incoming)
            }
        } else {
            try await pass.install("CommentaryMedia/R/map.png", from: incoming)
        }
        #expect(try Data(contentsOf: folder.appendingPathComponent("Map.png")) == Data("mine".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".") },
                "nothing hidden is left behind")
    }

    /// One put there while the download ran survives it.
    @Test func aPictureArrivingMidInstallSurvivesIt() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("theirs".utf8).write(to: incoming)
        let pass = LampSyncMacPassLibrary(
            library: library, workspace: workspace,
            beforePlacingAPicture: { destination in
                try? Data("mine".utf8).write(to: destination)
            }
        ) { _ in Data() }

        await #expect(throws: LampSyncMacPassLibrary.PassError.anotherPictureIsHere("CommentaryMedia/R/one.png")) {
            try await pass.install("CommentaryMedia/R/one.png", from: incoming)
        }
        let folder = root.appendingPathComponent("Media/Commentaries/R", isDirectory: true)
        #expect(try Data(contentsOf: folder.appendingPathComponent("one.png")) == Data("mine".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["one.png"])
    }

    /// A study Bible's pictures install without asking the library anything:
    /// the placement the gather built answers for every one. The library
    /// makes its `Databases` folder the first time it lists its modules, so
    /// a library never asked has none.
    @Test func manyPicturesInstallWithoutListingTheModules() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a plate".utf8).write(to: incoming)
        let databases = root.appendingPathComponent("Databases", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: databases.path))
        let paths = (1...314).map { "CommentaryMedia/esvsb/plate-\($0).png" }
        let placement = LampSyncMacPassLibrary.Placement()
        placement.set(LampCommentaryMediaPlacement(libraryRoot: root, commentariesHere: ["esvsb"], remotePaths: paths))
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, placement: placement) { _ in Data() }

        for path in paths { try await pass.install(path, from: incoming) }

        #expect(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("Media/Commentaries/esvsb").path
        ).count == 314)
        #expect(!FileManager.default.fileExists(atPath: databases.path), "the library listed its modules")
    }

    /// A commentary the pass installs counts at once, however the pass found
    /// it: `r`, taken from the server's listing in the same pass as `R`'s
    /// picture, keeps that picture out of the folder both name here.
    @Test func aCommentaryThePassInstallsCountsBeforeAPictureIsPlaced() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let placement = LampSyncMacPassLibrary.Placement()
        placement.set(LampCommentaryMediaPlacement(
            libraryRoot: root, commentariesHere: ["R"], remotePaths: ["CommentaryMedia/R/one.png"]
        ))
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, placement: placement) { _ in Data() }
        // Not `incoming`: the pass keeps the modules it takes in `Incoming`,
        // which a volume that folds case takes for the same name.
        let incoming = workspace.appendingPathComponent("downloaded-picture")
        try Data("R's map".utf8).write(to: incoming)

        try await pass.install(
            "Commentaries/r.lamp", from: try CommentaryFixture.lamp(id: "r", pictures: ["one.png"], in: workspace)
        )
        await #expect(throws: LampSyncMacPassLibrary.PassError.unsupported("CommentaryMedia/R/one.png")) {
            try await pass.install("CommentaryMedia/R/one.png", from: incoming)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Media/Commentaries/R/one.png").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Media/Commentaries/r/one.png").path))
    }

    /// On a volume without an exclusive rename, as SMB's is, a picture is
    /// put in place by a second name (`link`), and without links by a file
    /// made new (`O_EXCL`): it installs where nothing is, and never over a
    /// picture there already.
    @Test(arguments: [false, true])
    func aPictureInstallsWithoutAnExclusiveRename(withoutLinks: Bool) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let noLink: @Sendable (String, String) -> Int32 = { _, _ in ENOTSUP }
        let link = withoutLinks ? noLink : LampSyncMacPassLibrary.ExclusiveMoves.system.link
        let unsupported = LampSyncMacPassLibrary.ExclusiveMoves(rename: { _, _ in ENOTSUP }, link: link)
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, exclusiveMoves: unsupported) { _ in Data() }
        let picture = workspace.appendingPathComponent("downloaded-picture")
        try Data("theirs".utf8).write(to: picture)
        let folder = root.appendingPathComponent("Media/Commentaries/R", isDirectory: true)

        try await pass.install("CommentaryMedia/R/one.png", from: picture)
        #expect(try Data(contentsOf: folder.appendingPathComponent("one.png")) == Data("theirs".utf8))

        try Data("mine".utf8).write(to: folder.appendingPathComponent("two.png"))
        await #expect(throws: LampSyncMacPassLibrary.PassError.anotherPictureIsHere("CommentaryMedia/R/two.png")) {
            try await pass.install("CommentaryMedia/R/two.png", from: picture)
        }
        #expect(try Data(contentsOf: folder.appendingPathComponent("two.png")) == Data("mine".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["one.png", "two.png"])
    }

    /// With neither an exclusive rename nor links, the staged picture is
    /// renamed in once the place is seen empty; a rename that fails leaves
    /// nothing at the final path, never part of a picture.
    @Test func aPictureThatCannotGoInLeavesNothingAtItsPlace() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let moves = LampSyncMacPassLibrary.ExclusiveMoves(
            rename: { _, _ in ENOTSUP }, link: { _, _ in ENOTSUP }, plainRename: { _, _ in EIO }
        )
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, exclusiveMoves: moves) { _ in Data() }
        let picture = workspace.appendingPathComponent("downloaded-picture")
        try Data("theirs".utf8).write(to: picture)

        await #expect(throws: POSIXError.self) {
            try await pass.install("CommentaryMedia/R/one.png", from: picture)
        }
        let folder = root.appendingPathComponent("Media/Commentaries/R", isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let staging = root.appendingPathComponent(LampSyncMacPassLibrary.stagingFolderName, isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty, "the staged copy goes")
    }

    /// A picture that keeps failing to go in is no work of this Mac's to
    /// publish: sync's staging is not where `LampSyncLocalWork` looks, and
    /// staged beside its place, on another volume, the folder's date is put
    /// back. Otherwise every failure would start another pass.
    @Test(arguments: [false, true])
    func aPictureThatKeepsFailingToGoInIsNoLocalWork(stagedBeside: Bool) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Media/Commentaries/R", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        for url in [folder, folder.deletingLastPathComponent()] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let staging = LampSyncMacPassLibrary.stagingFolderName
        let moves = LampSyncMacPassLibrary.ExclusiveMoves(
            rename: { from, _ in stagedBeside && from.contains("/\(staging)/") ? EXDEV : EIO },
            link: { _, _ in EIO }
        )
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, exclusiveMoves: moves) { _ in Data() }
        let picture = workspace.appendingPathComponent("downloaded-picture")
        try Data("theirs".utf8).write(to: picture)
        let before = LampSyncLocalWork.marks(inLibraryAt: root, includingWorkspaceFiles: true)

        for _ in 0..<3 {
            await #expect(throws: POSIXError.self) {
                try await pass.install("CommentaryMedia/R/one.png", from: picture)
            }
        }

        #expect(LampSyncLocalWork.marks(inLibraryAt: root, includingWorkspaceFiles: true) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    /// A folder swapped mid-pass for another spelling, `R` for a leftover
    /// `r`, is not written into: the folder's spelling is asked again once
    /// `Media/Commentaries` has moved.
    @Test func aFolderSwappedMidPassForAnotherSpellingIsNotWrittenInto() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let commentaries = root.appendingPathComponent("Media/Commentaries", isDirectory: true)
        try FileManager.default.createDirectory(at: commentaries.appendingPathComponent("R"), withIntermediateDirectories: true)
        let placement = LampSyncMacPassLibrary.Placement()
        placement.set(LampCommentaryMediaPlacement(
            libraryRoot: root, commentariesHere: ["R"], remotePaths: ["CommentaryMedia/R/one.png", "CommentaryMedia/R/two.png"]
        ))
        let pass = LampSyncMacPassLibrary(library: library, workspace: workspace, placement: placement) { _ in Data() }
        let picture = workspace.appendingPathComponent("downloaded-picture")
        try Data("R's".utf8).write(to: picture)
        try await pass.install("CommentaryMedia/R/one.png", from: picture)

        try FileManager.default.removeItem(at: commentaries.appendingPathComponent("R"))
        let leftover = commentaries.appendingPathComponent("r", isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try Data("r's".utf8).write(to: leftover.appendingPathComponent("old.png"))

        await #expect(throws: LampSyncMacPassLibrary.PassError.unsupported("CommentaryMedia/R/two.png")) {
            try await pass.install("CommentaryMedia/R/two.png", from: picture)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: leftover.path) == ["old.png"])
    }

    /// A removed commentary's folder is not another's of its spelling: a
    /// picture for `Study` is not put over `study`'s.
    @Test func aPictureIsNotInstalledInARemovedCommentarysFolder() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let left = root.appendingPathComponent("Media/Commentaries/study/map.png")
        try FileManager.default.createDirectory(at: left.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("study's".utf8).write(to: left)
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("Study's".utf8).write(to: incoming)

        await #expect(throws: LampSyncMacPassLibrary.PassError.unsupported("CommentaryMedia/Study/map.png")) {
            try await passLibrary(library, workspace: workspace).install("CommentaryMedia/Study/map.png", from: incoming)
        }
        #expect(try Data(contentsOf: left) == Data("study's".utf8))
    }

    /// A path outside the layout, and one whose kind this does not place, are
    /// both reported. A pass that silently skipped them would publish or hold
    /// a library quietly missing a file.
    @Test(arguments: [
        "Workspaces/Presentations/deleted-decks.json",
        "lamp-bible.lampsync",
        // The copy the old sync left under notes' former ID. Installed, it
        // would arrive as a second notes module holding old notes.
        "Notes/bible-notes.lamp",
    ])
    func aFileThisDoesNotPlaceIsReported(path: String) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("x".utf8).write(to: incoming)

        await #expect(throws: LampSyncMacPassLibrary.PassError.unsupported(path)) {
            try await passLibrary(library, workspace: workspace).install(path, from: incoming)
        }
    }

    /// One of the reader's own attachments, arriving on its own.
    ///
    /// These were refused, on the grounds that the collection that holds
    /// them fetches its own — but that step runs only when the collection
    /// file arrives. A picture that failed to come down once, with nothing
    /// written since, was planned every pass and refused every pass: the
    /// only way out was an edit on the *other* device, which republishes the
    /// collection and sets the fetch going again. Editing it on this Mac was
    /// no help at all — this Mac has no copy to publish.
    @Test(arguments: [
        ("NoteMedia/notes/43011035/tomb.png", "Media/Notes/43011035/tomb.png"),
        ("WritingMedia/writing/writing-1/photo.jpg",
         "Media/Devotionals/writing-1/photo.jpg"),
    ])
    func anAttachmentArrivingOnItsOwnIsPutAway(
        remote: String, local: String
    ) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("the picture".utf8).write(to: incoming)

        try await passLibrary(library, workspace: workspace).install(remote, from: incoming)

        #expect(
            try Data(contentsOf: root.appendingPathComponent(local)) == Data("the picture".utf8),
            "put away where the resolver looks"
        )
    }

    /// A notes module's picture is keyed by the module rather than a verse,
    /// so it goes somewhere a verse can never be named — and never through
    /// the path above.
    @Test func aModulesPictureIsKeptApartFromAVersesS() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let incoming = workspace.appendingPathComponent("incoming")
        try Data("a module's picture".utf8).write(to: incoming)

        try await passLibrary(library, workspace: workspace)
            .install("NoteMedia/43011035/tomb.png", from: incoming)

        #expect(try Data(
            contentsOf: root.appendingPathComponent("Media/Notes/module-43011035/tomb.png")
        ) == Data("a module's picture".utf8))
        #expect(
            !FileManager.default.fileExists(
                atPath: root.appendingPathComponent("Media/Notes/43011035/tomb.png").path
            ),
            "a module named like a verse never lands in that verse's folder"
        )
    }

    /// The library decides what a file is by its extension, and a pass
    /// downloads to a scratch file that has none. Handed one as it is, every
    /// module import fails with "Choose a file with the .lamp extension" —
    /// which is exactly what the first real pass reported. The name the
    /// library sees must carry the remote path's extension.
    @Test(arguments: [
        "Translations/KJVs.lamp",
        "Notes/notes.lamp",
        "Highlights/esvs-highlights.lamp",
        "Writing/writing.lamp",
    ])
    func adownloadIsNamedSoTheLibraryWillAcceptIt(path: String) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        // A scratch file exactly as the pass produces: no extension at all.
        let scratch = workspace.appendingPathComponent("lamp-sync-\(UUID().uuidString)")
        try Data("not a real module".utf8).write(to: scratch)

        // The import fails on the content, as it must — these are not real
        // modules — but never again on the file's name.
        do {
            try await passLibrary(library, workspace: workspace).install(path, from: scratch)
        } catch {
            let message = error.localizedDescription
            #expect(!message.contains(".lamp extension"), "named wrongly: \(message)")
            #expect(!message.contains(".json or .lamp file"), "named wrongly: \(message)")
        }
    }

    @Test func installingAHighlightModuleRemembersWhichSetItIsFor() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let learned = LampSyncMacPassLibrary.Learned()
        let scratch = workspace.appendingPathComponent("lamp-sync-\(UUID().uuidString)")
        try Data("not a real module".utf8).write(to: scratch)

        // Unreadable content, so nothing is learned — and nothing is claimed.
        try? await LampSyncMacPassLibrary(
            library: library, workspace: workspace, learned: learned
        ) { _ in Data() }.install("Highlights/esvs-highlights.lamp", from: scratch)

        #expect(
            learned.highlightModuleIDsBySet.isEmpty,
            "a set's module ID is only ever read from a module that could be read"
        )
    }

    @Test func theCollectionsArePublishedUnderThePhonesIdentities() {
        // The Mac's own are `personal-notes` and `personal-devotionals`; the
        // adapter rewrites them, and these are what the stem must be.
        #expect(LampSyncMacPassLibrary.remoteNotesModuleID == "notes")
        #expect(LampSyncMacPassLibrary.remoteWritingModuleID == "writing")
    }
}

/// The set that says which kinds leave no file of their own has to agree with
/// what `install` actually does, and nothing but this checks it. A kind that
/// is merged but missing here is downloaded and installed on every pass for
/// ever — the `esvs-highlights.lamp` loop — and a kind listed here but kept
/// as a file would have this Mac claim to hold something it does not.
struct MergedCollectionKindsMatchInstallTests {
    @Test func everyMergedKindIsOneInstallFoldsIntoTheLibrary() throws {
        #expect(
            LampSyncMacPassLibrary.mergedIntoTheLibrary == [
                .module(.notes), .module(.devotionals), .module(.highlights),
            ],
            "these are the three `install` passes to importPersonalStudyData"
        )
    }

    /// The kinds kept as files must not be in it. A module, a deck, its
    /// assets and media all land on disk at the path they came from, so this
    /// Mac can always produce them and must never claim otherwise.
    @Test(arguments: [
        LampSyncFileKind.module(.translations),
        .module(.dictionaries),
        .module(.commentaries),
        .module(.books),
        .module(.plans),
        .module(.quizzes),
        .deck,
        .deckAsset,
        .devotionalMedia,
        .bookMedia,
        .commentaryMedia,
        .workspaceFile,
        .writingReview,
        .writingDocument,
    ])
    func akindKeptAsAFileIsNotClaimedAsMerged(kind: LampSyncFileKind) throws {
        #expect(!LampSyncMacPassLibrary.mergedIntoTheLibrary.contains(kind))
    }

}

extension LampSyncMacPassLibraryTests {
    // MARK: - A writing's review marks

    private func reviewFile(_ review: LampWritingReview, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).json")
        try review.encoded().write(to: url)
        return url
    }

    /// A downloaded copy is merged into the one here, so a clear made here
    /// survives it; and what the merge holds that the download lacked goes
    /// back up, which is nothing when this Mac had nothing new.
    @Test func aDownloadedReviewIsMergedAndOnlyNewsGoesBackUp() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let store = LampWritingReviewStore(rootURL: root)
        let text = "Alpha BETA gamma.\n\nDelta EPSILON zeta."
        let marked = LampWritingReview(writingID: "w").markingAssistantChange(
            from: "Alpha beta gamma.\n\nDelta epsilon zeta.", to: text,
            at: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let path = try LampSyncFolderLayout.writingReviewPath(writingID: "w")

        // Nothing here yet: the copy is taken as it is, and nothing goes back.
        let first = try reviewFile(marked, in: workspace)
        #expect(try await pass.reconcile([path: first]).isEmpty)
        #expect(try store.review(writingID: "w").encoded() == marked.encoded())

        // Cleared here, cleared there, differently: both clears hold, and
        // the merge goes back up.
        try store.save(marked.clearing((text as NSString).range(of: "BETA"), in: text,
                                       at: Date(timeIntervalSince1970: 1_700_000_100)))
        let there = try reviewFile(
            marked.clearing((text as NSString).range(of: "EPSILON"), in: text,
                            at: Date(timeIntervalSince1970: 1_700_000_200)),
            in: workspace
        )
        let republished = try await pass.reconcile([path: there])
        let sent = try #require(republished[path])
        #expect(sent != (try store.url(writingID: "w")))
        #expect(try Data(contentsOf: sent) == Data(contentsOf: store.url(writingID: "w")))
        #expect(try store.review(writingID: "w").isEmpty)
        // Both clears are years past the 90 days a retirement is kept, and
        // both are kept and sent: the copy downloaded still showed the
        // mark this Mac cleared, and only that clear can take it away
        // there (core 0041).
        #expect(try store.review(writingID: "w").retired.count == 2)
    }

    // MARK: - A writing's documents

    private func documentFile(_ text: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A document arrives into the writing's workspace, where the editor's
    /// tabs read it; both changed, this Mac's edits are kept beside the
    /// server's copy and nothing goes back up at the path.
    @Test func aDocumentIsTakenInAndBothSidesEditsAreKept() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let folder = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let outline = folder.appendingPathComponent("outline.md")

        _ = try await pass.install(path, from: try documentFile("theirs, first", in: workspace), agreedDigest: nil)
        #expect(try String(contentsOf: outline, encoding: .utf8) == "theirs, first")
        // Unedited since: taken over it.
        let first = LampSyncContentRevision.digest(for: Data("theirs, first".utf8))
        _ = try await pass.install(path, from: try documentFile("theirs, second", in: workspace), agreedDigest: first)
        #expect(try String(contentsOf: outline, encoding: .utf8) == "theirs, second")

        try Data("mine".utf8).write(to: outline)
        #expect(try await pass.reconcile([path: try documentFile("theirs, again", in: workspace)]).isEmpty)
        let documents = try LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))
            .documents(writingID: "w")
        #expect(documents.first { $0.name == "outline.md" }?.text == "theirs, again")
        #expect(documents.contains { $0.isKeptCopy && $0.text == "mine" })
    }

    /// Deleted on another device: removed here, unless edited here since
    /// this Mac last agreed with the server, when it is kept as a copy.
    @Test func aDocumentDeletedElsewhereKeepsAnEditMadeHere() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let outline = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w").appendingPathComponent("outline.md")
        let store = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))

        _ = try await pass.install(path, from: try documentFile("agreed", in: workspace), agreedDigest: nil)
        try await pass.deleteLocally(path, agreedDigest: LampSyncContentRevision.digest(for: Data("agreed".utf8)))
        #expect(try store.documents(writingID: "w").isEmpty)

        _ = try await pass.install(path, from: try documentFile("agreed", in: workspace), agreedDigest: nil)
        try Data("edited here".utf8).write(to: outline)
        try await pass.deleteLocally(path, agreedDigest: LampSyncContentRevision.digest(for: Data("agreed".utf8)))
        let kept = try store.documents(writingID: "w")
        #expect(kept.count == 1 && kept[0].isKeptCopy && kept[0].text == "edited here")
    }

    /// A document deleted here after the pass gathered is not brought back
    /// by that pass's download; and one a pass brings into a workspace with
    /// no ledger yet is one whose removal the next export notices.
    @Test func aDocumentDeletedHereDuringAPassStaysDeleted() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let folder = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let outline = folder.appendingPathComponent("outline.md")

        _ = try await pass.install(path, from: try documentFile("first", in: workspace), agreedDigest: nil)
        try FileManager.default.removeItem(at: outline)
        let second = try documentFile("second", in: workspace)
        await #expect(throws: LampSyncMacPassLibrary.PassError.deletedHereDuringThePass(path)) {
            _ = try await pass.install(
                path, from: second, agreedDigest: LampSyncContentRevision.digest(for: Data("first".utf8))
            )
        }
        #expect(!FileManager.default.fileExists(atPath: outline.path))

        let exports = workspace.appendingPathComponent("exports-\(UUID().uuidString)", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: root, to: exports, writingFolder: .perFile)
        #expect(LampSyncRemovedModules.load(fromLibraryAt: root).removedAt.keys.contains(path))
    }

    @Test func aReviewDeletedElsewhereIsRemovedHere() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LampWritingReviewStore(rootURL: root)
        try store.save(LampWritingReview(writingID: "w").markingAssistantChange(from: "a", to: "b"))
        try await passLibrary(library, workspace: workspace)
            .deleteLocally(try LampSyncFolderLayout.writingReviewPath(writingID: "w"))
        #expect(try store.writingIDs().isEmpty)
    }
}

/// A commentary module, compiled as a publisher's would be, whose one volume
/// names `pictures` in its `media_json`.
enum CommentaryFixture {
    static func lamp(id: String, pictures: [String], in directory: URL) throws -> URL {
        let media = pictures.enumerated().map { index, name in
            ["id": "m\(index)", "type": "image", "filename": name, "mimeType": "image/png"]
        }
        let volume: [String: Any] = [
            "meta": [
                "schemaVersion": "2.3", "id": id, "type": "commentary",
                "seriesAbbrev": id, "seriesFull": "A study of John", "title": "John",
            ],
            "book": "John", "bookNumber": 43,
            "media": media,
            "chapters": [[
                "chapter": 1,
                "sections": [[
                    "id": "prologue", "title": "Prologue", "sv": 43_001_001,
                    "blocks": [
                        ["type": "image", "mediaId": "m0"],
                        ["type": "paragraph", "content": ["text": "In the beginning."]],
                    ] as [[String: Any]],
                ]],
            ]],
        ]
        // Named by its ID, as the compiler requires, in a folder of its own.
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("\(id).lamp")
        _ = try LampModuleCompiler().compile(
            data: try JSONSerialization.data(withJSONObject: volume),
            sourceFilename: "\(id).json",
            destinationURL: destination
        )
        return destination
    }
}
