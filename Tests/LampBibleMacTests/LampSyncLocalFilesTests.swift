import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing

/// Gathering what this Mac holds, in the form the plan reads.
struct LampSyncLocalFilesTests {
    private let webDAV = LampSyncFileRecords.webDAVSource(
        URL(string: "https://dav.example.com/sync/")!
    )

    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-local-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func module(
        id: String,
        kind: LampModuleKind,
        at url: URL
    ) -> LampInstalledModuleFile {
        LampInstalledModuleFile(
            module: LampInstalledModule(id: id, kind: kind, name: id),
            fileURL: url
        )
    }

    private func write(_ contents: String, at relativePath: String, in library: URL) throws {
        let url = library.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }

    private func writing(id: String, attachment: String) -> LampDevotional {
        let reference = LampDevotionalMediaReference(
            id: "ref-\(attachment)", type: .image, filename: attachment, mimeType: "image/jpeg"
        )
        return LampDevotional(
            id: id,
            moduleID: "personal-devotionals",
            moduleName: "Writing",
            title: "Morning",
            content: "Light on the water.",
            mediaJSON: String(
                decoding: try! JSONEncoder().encode([reference]), as: UTF8.self
            )
        )
    }

    private func write(
        _ contents: String,
        as filename: String,
        for devotionalID: String,
        in library: URL
    ) throws {
        let directory = library
            .appendingPathComponent("Media/Devotionals/\(devotionalID)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: directory.appendingPathComponent(filename))
    }

    /// The property the phone enforces: it inspects a downloaded module and
    /// refuses one whose identity disagrees with its filename's stem. The
    /// library names its files by a storage key — a hash of the ID — so
    /// publishing on-disk names would fail every import on the phone.
    @Test func aModuleIsPlacedByItsIdentityAndNotByItsFilename() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let onDisk = directory.appendingPathComponent("9f86d081884c7d65.lamp")
        try Data("a translation".utf8).write(to: onDisk)

        let placed = LampSyncLocalFiles.installedModules([
            module(id: "KJVs", kind: .translation, at: onDisk),
            module(id: "wsd_greek", kind: .dictionary, at: onDisk),
            module(id: "a-light-to-the-gentiles", kind: .book, at: onDisk),
        ])

        #expect(placed.unplaceable.isEmpty)
        #expect(placed.candidates.map(\.path) == [
            "Translations/KJVs.lamp",
            "Dictionaries/wsd_greek.lamp",
            "Books/a-light-to-the-gentiles.lamp",
        ])
        #expect(placed.candidates.first?.kind == .module(.translations))
        #expect(placed.candidates.first?.url == onDisk)
    }

    @Test func aModuleWhoseIdentityCannotBeAPathIsReportedRatherThanMisplaced() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let onDisk = directory.appendingPathComponent("stored.lamp")
        try Data("x".utf8).write(to: onDisk)

        let placed = LampSyncLocalFiles.installedModules([
            module(id: "../escape", kind: .translation, at: onDisk),
            module(id: "fine", kind: .translation, at: onDisk),
        ])

        #expect(placed.candidates.map(\.path) == ["Translations/fine.lamp"])
        #expect(placed.unplaceable.map(\.path) == ["translation/../escape"])
    }

    /// An installed writing module called `writing` would be published at
    /// `Writing/writing.lamp`, where every writing is, and hide them. It is
    /// kept here and said so, and an installed one called `notes` too.
    @Test func anInstalledModuleNamedForACollectionIsKeptHere() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let onDisk = directory.appendingPathComponent("stored.lamp")
        try Data("x".utf8).write(to: onDisk)

        let placed = LampSyncLocalFiles.installedModules([
            module(id: "writing", kind: .devotional, at: onDisk),
            module(id: "notes", kind: .notes, at: onDisk),
            module(id: "sermons", kind: .devotional, at: onDisk),
        ])

        #expect(placed.candidates.map(\.path) == ["Writing/sermons.lamp"])
        #expect(placed.unplaceable.map(\.path) == ["Writing/writing.lamp", "Notes/notes.lamp"])
    }

    @Test func aPersonalModuleIsPlacedUnderTheIdentityThePhoneUses() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notes.lamp")

        // The Mac's `personal-notes` is published under the phone's
        // `notes`, so the published stem is the phone's.
        let notes = try LampSyncLocalFiles.personalModuleCandidate(
            remoteModuleID: "notes", kind: .notes, at: url
        )
        #expect(notes.path == "Notes/notes.lamp")

        let highlights = try LampSyncLocalFiles.personalModuleCandidate(
            remoteModuleID: "esvs-highlights", kind: .highlights, at: url
        )
        #expect(highlights.path == "Highlights/esvs-highlights.lamp")
    }

    /// Attachments are immutable at a path and published before the module
    /// that names them.
    @Test func theFilesAWritingEmbedsAreGatheredFromTheLibrary() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("a photograph", as: "sunrise.jpg", for: "writing-1", in: library)

        let found = LampSyncLocalFiles.devotionalMedia(
            for: [writing(id: "writing-1", attachment: "sunrise.jpg")],
            remoteModuleID: LampSyncMacPassLibrary.remoteWritingModuleID,
            inLibraryAt: library
        )

        #expect(found.missing.isEmpty)
        #expect(found.candidates.map(\.path) == ["WritingMedia/writing/writing-1/sunrise.jpg"])
        #expect(found.candidates.first?.kind.isMedia == true, "never merged, written only where absent")
        #expect(try Data(contentsOf: #require(found.candidates.first).url) == Data("a photograph".utf8))
    }

    /// Every writing shares one module file, so withholding over one missing
    /// image would stop them all. And the gap heals by itself: an immutable
    /// path is a predictable one, so if the file comes back a later pass
    /// writes it there and every device's reference resolves.
    @Test func aMissingAttachmentIsReportedWithoutHidingTheOthers() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("kept", as: "kept.jpg", for: "writing-2", in: library)

        let found = LampSyncLocalFiles.devotionalMedia(
            for: [
                writing(id: "writing-1", attachment: "gone.jpg"),
                writing(id: "writing-2", attachment: "kept.jpg"),
            ],
            remoteModuleID: "writing",
            inLibraryAt: library
        )

        #expect(
            found.candidates.map(\.path) == ["WritingMedia/writing/writing-2/kept.jpg"],
            "the bad writing must not hide the good one's attachments"
        )
        #expect(found.missing.map(\.path) == ["WritingMedia/writing/writing-1/gone.jpg"])
    }

    /// A gap the server already covers needs nothing from this device and
    /// resolves everywhere, so saying so would be noise. One in neither place
    /// is a reference nothing will supply, and worth knowing about. Read from
    /// the manifest, never probed.
    @Test func onlyAGapTheServerDoesNotCoverIsWorthReporting() throws {
        let onServer = "WritingMedia/writing/writing-1/elsewhere.jpg"
        let nowhere = "WritingMedia/writing/writing-2/nowhere.jpg"
        var manifest = LampSyncLibraryManifest()
        manifest = try manifest.recordingWrite(onServer, revision: "\"m1\"", replacing: nil, at: 10)

        let missing = [
            LampSyncLocalFiles.Unreadable(path: onServer, reason: "elsewhere"),
            LampSyncLocalFiles.Unreadable(path: nowhere, reason: "nowhere"),
        ]
        let unresolved = LampSyncLocalFiles.unresolved(
            missing, candidates: [], manifest: manifest
        )

        #expect(unresolved.map(\.path) == [nowhere])
    }

    /// Enumerated by running the real exporter into a scratch directory,
    /// because the published shape is not the stored one — a document moves
    /// into `Documents/`, context into `Context/`, and so on. Decks come out
    /// of the same exporter and are skipped here: they are their own kind.
    @Test func workspaceFilesComeOutInTheShapeTheyArePublishedIn() async throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let scratch = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        try write(
            "# Notes toward Sunday",
            at: "AgentWorkspaces/Writing/talk-123/outline.md",
            in: library
        )
        try write(
            "a gathered fact",
            at: "AgentWorkspaces/Writing/talk-123/context/fact.md",
            in: library
        )
        // A deck, which the same exporter also writes.
        let store = LampPresentationDeckStore(rootURL: library)
        try FileManager.default.createDirectory(
            at: store.decksDirectoryURL, withIntermediateDirectories: true
        )
        try Data("a deck".utf8).write(
            to: store.decksDirectoryURL.appendingPathComponent("sunday.lampdeck")
        )

        let found = try await LampSyncLocalFiles.workspaceFiles(
            inLibraryAt: library, stagingIn: scratch
        )

        #expect(found.allSatisfy { $0.kind == .workspaceFile || $0.kind == .writingDocument })
        #expect(found.contains {
            $0.path == "Workspaces/Writing/talk-123/Documents/outline.md" && $0.kind == .writingDocument
        })
        #expect(found.contains { $0.path == "Workspaces/Writing/talk-123/Context/fact.md" })
        #expect(
            !found.contains { $0.path.hasPrefix("Workspaces/Presentations/") },
            "decks and their images are their own kinds, enumerated from the library"
        )
        #expect(
            try Data(contentsOf: #require(
                found.first { $0.path.hasSuffix("Documents/outline.md") }
            ).url) == Data("# Notes toward Sunday".utf8)
        )
    }

    /// A tool's output under a writing's sources is not gathered: the
    /// writer's own files beside it are (`decisions/0023`).
    @Test func atoolsOutputIsNotGatheredButTheFilesBesideItAre() async throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let scratch = library.appendingPathComponent("scratch", isDirectory: true)
        try write("build", at: "AgentWorkspaces/Writing/talk-123/context/deck-build/build.js", in: library)
        try write("{}", at: "AgentWorkspaces/Writing/talk-123/context/deck-build/package.json", in: library)
        try write("lib", at: "AgentWorkspaces/Writing/talk-123/context/deck-build/node_modules/a/index.js", in: library)
        try write("pyc", at: "AgentWorkspaces/Writing/talk-123/context/tool/__pycache__/m.pyc", in: library)

        let found = try await LampSyncLocalFiles.workspaceFiles(inLibraryAt: library, stagingIn: scratch)
        let paths = Set(found.map(\.path))
        #expect(paths.contains("Workspaces/Writing/talk-123/Context/deck-build/build.js"))
        #expect(paths.contains("Workspaces/Writing/talk-123/Context/deck-build/package.json"))
        #expect(!paths.contains { $0.contains("/node_modules/") || $0.contains("/__pycache__/") })
    }

    /// With workspace sync off, the gather offers a writing's documents and
    /// nothing else of its workspace.
    @Test func withWorkspaceSyncOffOnlyDocumentsAreGathered() async throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let scratch = library.appendingPathComponent("scratch", isDirectory: true)
        try write("# Outline", at: "AgentWorkspaces/Writing/talk-123/outline.md", in: library)
        try write("a fact", at: "AgentWorkspaces/Writing/talk-123/context/fact.md", in: library)
        // A skill that cannot be read: off, nothing of the kind is touched,
        // so it cannot stop the documents' pass.
        try write("secret", at: "AgentSkills/locked/SKILL.md", in: library)
        let locked = library.appendingPathComponent("AgentSkills/locked/SKILL.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }

        let found = try await LampSyncLocalFiles.workspaceFiles(
            inLibraryAt: library, stagingIn: scratch, includingWorkspaceFiles: false
        )
        #expect(found.map(\.kind) == [.writingDocument])
        #expect(found.first?.path == "Workspaces/Writing/talk-123/Documents/outline.md")
    }

    /// A library this Mac has synced before keeps syncing its workspaces;
    /// a new one starts without, and the choice, once made, is kept.
    @Test func workspaceSyncDefaultsByWhetherThisMacHasSyncedBefore() throws {
        let suite = "lamp-workspace-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: false))
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true), "decided once")
        defaults.removeObject(forKey: WorkspaceFilesSync.key)
        #expect(WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true))
        defaults.set(false, forKey: WorkspaceFilesSync.key)
        #expect(!WorkspaceFilesSync.resolve(in: defaults, hasCompletedAPass: true), "the reader's choice stands")
    }

    /// A book's pictures are not inside its module: `media_json` holds only
    /// their metadata, so these files are the library's only copy. Gathered
    /// from every root the reader looks in, in its order, so what is
    /// published is what the reader would show.
    @Test func aBooksPicturesAreGatheredFromEveryRootTheReaderLooksIn() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        // `Media/Modules` wins over `Media/Books` for the same relative path,
        // as it does for the reader (`LampBookMediaFiles`).
        try write("preferred", at: "Media/Modules/atonement/plates/one.jpg", in: library)
        try write("shadowed", at: "Media/Books/atonement/plates/one.jpg", in: library)
        try write("only here", at: "Media/Books/atonement/two.jpg", in: library)
        try write("legacy", at: "Modules/atonement/media/three.jpg", in: library)
        try write("another book", at: "Media/Books/ignored/four.jpg", in: library)

        let found = LampSyncLocalFiles.bookMedia(
            forBookModuleIDs: ["atonement"], inLibraryAt: library
        )

        #expect(found.unplaceable.isEmpty)
        #expect(found.candidates.map(\.path) == [
            "BookMedia/atonement/plates/one.jpg",
            "BookMedia/atonement/two.jpg",
            "BookMedia/atonement/three.jpg",
        ])
        #expect(found.candidates.allSatisfy { $0.kind == .bookMedia })
        #expect(
            try Data(contentsOf: #require(found.candidates.first).url) == Data("preferred".utf8),
            "the root the reader checks first is the copy that is published"
        )
        // A book nobody asked about stays where it is.
        #expect(!found.candidates.contains { $0.path.contains("ignored") })
    }

    /// A book `Study` beside a commentary `study`: only `Media/Books/Study`
    /// is the book's for certain, since no other kind of module writes there.
    @Test func aBookSharingItsIDPublishesOnlyFromItsOwnFolder() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("the book's", at: "Media/Books/Study/map.jpg", in: library)
        try write("the commentary's", at: "Media/Modules/study/notes.jpg", in: library)

        let found = LampSyncLocalFiles.bookMedia(
            books: ["Study"], otherModules: ["study"], remotePaths: [], inLibraryAt: library
        )

        #expect(found.candidates.map(\.path) == ["BookMedia/Study/map.jpg"])
    }

    /// A commentary's pictures are gathered from `Media/Commentaries/<module>`
    /// for the commentaries here and any the server already names, each one
    /// plain name; nothing for a commentary neither holds, and a file in a
    /// folder of its own is reported, not published.
    @Test func aCommentarysPicturesAreGatheredFromItsOwnFolder() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("a map", at: "Media/Commentaries/esvsb/map-01.png", in: library)
        try write("nested", at: "Media/Commentaries/esvsb/plates/one.png", in: library)
        try write("on the server", at: "Media/Commentaries/nic-romans/chart.png", in: library)
        try write("removed here", at: "Media/Commentaries/gone/old.png", in: library)
        // A book's of the same ID is not the commentary's.
        try write("the book's", at: "Media/Books/esvsb/cover.png", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["esvsb"],
            commentariesHere: ["esvsb"],
            remotePaths: ["CommentaryMedia/nic-romans/other.png", "BookMedia/gone/old.png"],
            inLibraryAt: library
        )

        #expect(found.candidates.map(\.path) == [
            "CommentaryMedia/esvsb/map-01.png",
            "CommentaryMedia/nic-romans/chart.png",
        ])
        #expect(found.candidates.allSatisfy { $0.kind == .commentaryMedia })
        #expect(found.unplaceable.map(\.path) == ["esvsb/plates/one.png"])
    }

    /// Two commentaries whose IDs this volume gives one folder: whose a file
    /// is cannot be told, so neither publishes from it.
    @Test func commentariesSharingAFolderPublishNothingFromIt() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("whose?", at: "Media/Commentaries/study/map.png", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["study", "Study"], commentariesHere: ["study", "Study"],
            remotePaths: [], inLibraryAt: library
        )

        #expect(found.candidates.isEmpty)
    }

    /// A folder where a picture goes holds the person's files, and
    /// installing the picture would delete it first: refused, so the pass
    /// neither fetches nor records it, and says so (`decisions/0013`).
    @Test func aFolderWhereACommentarysPictureGoesIsRefused() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("mine", at: "Media/Commentaries/R/map.png/notes.txt", in: library)
        try write("a chart", at: "Media/Commentaries/R/chart.png", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: [], commentariesHere: [],
            remotePaths: ["CommentaryMedia/R/map.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/map.png"])
        #expect(found.candidates.map(\.path) == ["CommentaryMedia/R/chart.png"])
    }

    /// A commentary removed leaves its folder. Another of an ID this volume
    /// gives the same folder reads nothing from it: `study`'s pictures are
    /// not `Study`'s to publish, and the server's are refused rather than
    /// fetched to a folder they cannot go in. `study` itself, back again,
    /// still reads its own.
    @Test func aRemovedCommentarysFolderIsNotAnothersOfItsSpelling() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("study's", at: "Media/Commentaries/study/map.png", in: library)

        let other = gatheredCommentaryMedia(
            commentaries: ["Study"], commentariesHere: ["Study"],
            remotePaths: ["CommentaryMedia/Study/map.png"], inLibraryAt: library
        )
        #expect(other.candidates.isEmpty)
        #expect(other.refused.map(\.path) == ["CommentaryMedia/Study/map.png"])

        let back = gatheredCommentaryMedia(
            commentaries: ["study"], commentariesHere: ["study"], remotePaths: [], inLibraryAt: library
        )
        #expect(back.candidates.map(\.path) == ["CommentaryMedia/study/map.png"])
        #expect(back.refused.isEmpty)
    }

    /// Two IDs the server names alone, `X` and `x`, name one folder here:
    /// neither has it, and their pictures are refused rather than fetched.
    @Test func twoCommentariesTheServerNamesInOneFolderHaveNone() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let paths = ["CommentaryMedia/X/a.png", "CommentaryMedia/x/b.png"]
        let placement = CommentaryMediaPlacement(libraryRoot: library, commentariesHere: [], remotePaths: paths)

        #expect(placement.folders(for: "X").read.isEmpty)
        #expect(placement.folders(for: "x").read.isEmpty)
        #expect(placement.destination(forRemotePath: "CommentaryMedia/X/a.png") == nil)
        let found = LampSyncLocalFiles.commentaryMedia(commentaries: [], remotePaths: paths, placement: placement)
        #expect(found.refused.map(\.path) == paths)
    }

    /// An ID that is not one plain name has no folder, since it has no
    /// spelling of its own on disk. Core keeps such an ID out of every
    /// `CommentaryMedia` path (`kind(of:)`), so the server names none of its
    /// pictures, and those here are reported once
    /// (`picturesACommentaryCannotSyncAreSaidOnce`).
    @Test func aCommentaryWhoseIDIsNotAPlainNameHasNoFolder() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let paths = ["CommentaryMedia/caf\u{E9}/a.png", "CommentaryMedia/two words/b.png"]
        let placement = CommentaryMediaPlacement(
            libraryRoot: library, commentariesHere: ["caf\u{E9}", "two words"], remotePaths: paths
        )

        #expect(placement.folders(for: "caf\u{E9}").read.isEmpty)
        #expect(placement.folders(for: "two words").read.isEmpty)
        #expect(!placement.folders(for: "esvsb").read.isEmpty, "a plain one has")
        #expect(paths.allSatisfy { LampSyncFolderLayout.kind(of: $0) == nil }, "core names none of their pictures")
    }

    /// Something of another spelling where a manifest's picture goes: the
    /// volume may take one for the other, so the pass leaves both alone,
    /// the server's unfetched and the one here unpublished (the pass
    /// excludes a refused path under every spelling, `decisions/0013`).
    @Test func aPictureOfAnotherSpellingHereIsRefused() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("mine", at: "Media/Commentaries/R/Map.png", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["R"], commentariesHere: ["R"],
            remotePaths: ["CommentaryMedia/R/map.png", "CommentaryMedia/R/Map.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/map.png"])
    }

    /// A link, or a file, on the way from `Media` to a picture's folder:
    /// nothing could be installed there, so nothing is fetched.
    @Test(arguments: ["Media/Commentaries/R", "Media/Commentaries", "Media"])
    func aLinkOnTheWayToAPictureRefusesIt(linked: String) throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let elsewhere = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createDirectory(
            at: library.appendingPathComponent(linked).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: library.appendingPathComponent(linked), withDestinationURL: elsewhere
        )

        let found = gatheredCommentaryMedia(
            commentaries: ["R"], commentariesHere: ["R"],
            remotePaths: ["CommentaryMedia/R/one.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/one.png"], "\(linked)")
    }

    @Test func aFileWhereAFolderGoesRefusesThePicture() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("not a folder", at: "Media/Commentaries", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["R"], commentariesHere: ["R"],
            remotePaths: ["CommentaryMedia/R/one.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/one.png"])
    }

    /// A folder of the person's that no picture's path names is theirs:
    /// nothing to report on every pass.
    @Test func aStrayFolderIsNotReported() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("mine", at: "Media/Commentaries/R/plates/notes.txt", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["R"], commentariesHere: ["R"],
            remotePaths: ["CommentaryMedia/R/one.png"], inLibraryAt: library
        )

        #expect(found.refused.isEmpty)
    }

    /// A commentary the manifest names, not installed yet, counts: the same
    /// pass may install `study` and fetch `Study`'s pictures into the folder
    /// both name here, so neither has it.
    @Test func aCommentaryArrivingInThePassCountsForItsFolder() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let paths = [
            try LampSyncFolderLayout.modulePath(kind: .commentaries, moduleID: "study"),
            "CommentaryMedia/Study/map.png",
        ]
        let placement = CommentaryMediaPlacement(libraryRoot: library, commentariesHere: [], remotePaths: paths)

        #expect(placement.folders(for: "Study").read.isEmpty)
        #expect(placement.folders(for: "study").read.isEmpty)
        let found = LampSyncLocalFiles.commentaryMedia(commentaries: [], remotePaths: paths, placement: placement)
        #expect(found.refused.map(\.path) == ["CommentaryMedia/Study/map.png"])
    }

    /// A commentary whose pictures this Mac holds but cannot sync, an ID
    /// with a space in it, is said once, not passed over in silence; one
    /// with no pictures here says nothing.
    @Test func picturesACommentaryCannotSyncAreSaidOnce() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("a map", at: "Media/Commentaries/John Study/map.png", in: library)
        try write("a chart", at: "Media/Commentaries/John Study/chart.png", in: library)

        let found = gatheredCommentaryMedia(
            commentaries: ["John Study", "Acts Study"], commentariesHere: ["John Study", "Acts Study"],
            remotePaths: [], inLibraryAt: library
        )

        #expect(found.candidates.isEmpty)
        #expect(found.unplaceable.map(\.path) == ["CommentaryMedia/John Study"])
        #expect(found.unplaceable.first?.reason == LampBookMediaFiles.unsynced(commentaryID: "John Study")?.errorDescription)
    }

    /// One fold, the volume's: `ſtudy.png` is `study.png` on this Mac's
    /// volume, though lowercasing keeps them apart, so the picture is
    /// refused; and a folder `ſtudy` is `study`'s spelling, so `study` has
    /// no folder.
    @Test func theVolumesFoldDecidesWhatIsAnotherSpelling() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        try write("mine", at: "Media/Commentaries/R/\u{17F}tudy.png", in: library)
        try write("theirs", at: "Media/Commentaries/\u{17F}tudy/map.png", in: library)
        #expect(CommentaryMediaPlacement.volumeKey("\u{17F}tudy.png") == CommentaryMediaPlacement.volumeKey("STUDY.png"))
        #expect(CommentaryMediaPlacement.volumeKey("stra\u{DF}e") == CommentaryMediaPlacement.volumeKey("strasse"))

        let found = gatheredCommentaryMedia(
            commentaries: ["R", "study"], commentariesHere: ["R", "study"],
            remotePaths: ["CommentaryMedia/R/study.png", "CommentaryMedia/study/map.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/study.png", "CommentaryMedia/study/map.png"])
    }

    /// A folder's names are folded once a pass, not once for each picture
    /// the manifest names: N members over M files cost about N + M folds,
    /// not N × M.
    @Test func aFoldersNamesAreFoldedOncePerPass() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let count = 300
        for n in 0..<count { try write("p", at: "Media/Commentaries/R/plate-\(n).png", in: library) }
        let paths = (0..<count).map { "CommentaryMedia/R/plate-\($0).png" }
        let placement = CommentaryMediaPlacement(libraryRoot: library, commentariesHere: ["R"], remotePaths: paths)
        let before = placement.folds

        let found = LampSyncLocalFiles.commentaryMedia(commentaries: ["R"], remotePaths: paths, placement: placement)

        #expect(found.refused.isEmpty)
        #expect(found.candidates.count == count)
        #expect(placement.folds - before <= 3 * count, "\(placement.folds - before) folds")
    }

    /// The gather lists `Media/Commentaries` once and each commentary's
    /// folder once, however many pictures the manifest names: a member's
    /// check does not list the folders again.
    @Test func theGatherListsEachFolderOnce() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let folders = 50, each = 6
        var paths: [String] = []
        for f in 0..<folders {
            for p in 0..<each {
                try write("p", at: "Media/Commentaries/c\(f)/plate-\(p).png", in: library)
                paths.append("CommentaryMedia/c\(f)/plate-\(p).png")
            }
        }
        let ids = (0..<folders).map { "c\($0)" }
        let counting = CountingFileManager()
        let placement = CommentaryMediaPlacement(
            libraryRoot: library, commentariesHere: ids, remotePaths: paths, fileManager: counting
        )

        let found = LampSyncLocalFiles.commentaryMedia(
            commentaries: Set(ids), remotePaths: paths, placement: placement, fileManager: counting
        )

        #expect(found.refused.isEmpty)
        #expect(found.candidates.count == folders * each)
        #expect(counting.listings <= 2 * folders + 5, "\(counting.listings) listings for \(paths.count) pictures")
        // And folds each name about once: a folder's spelling is asked once
        // an ID, of the names that fold as it does.
        #expect(placement.folds <= 3 * paths.count + 4 * folders, "\(placement.folds) folds for \(paths.count) pictures")
    }

    /// `Media/Commentaries` there and unreadable is not empty: whose a
    /// folder in it is cannot be told, so the manifest's pictures are
    /// refused, with why, before anything is fetched.
    @Test func anUnreadableCommentariesFolderRefusesThePictures() throws {
        let library = try makeDirectory()
        let commentaries = library.appendingPathComponent("Media/Commentaries", isDirectory: true)
        try FileManager.default.createDirectory(at: commentaries.appendingPathComponent("R"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: commentaries.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commentaries.path)
            try? FileManager.default.removeItem(at: library)
        }

        let found = gatheredCommentaryMedia(
            commentaries: ["R"], commentariesHere: ["R"], remotePaths: ["CommentaryMedia/R/one.png"], inLibraryAt: library
        )

        #expect(found.refused.map(\.path) == ["CommentaryMedia/R/one.png"])
        #expect(found.refused.first?.reason.contains("could not be read") == true)
    }

    @Test func aLibraryWithNoBookPicturesYieldsNothing() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let found = LampSyncLocalFiles.bookMedia(
            forBookModuleIDs: ["atonement"], inLibraryAt: library
        )
        #expect(found.candidates.isEmpty)
        #expect(found.unplaceable.isEmpty)
    }

    /// The deck folder also holds the deletion ledger, which must never be
    /// published as a file: it is merged in the settings bundle, and as a file
    /// it would be won instead — two Macs deleting different decks would
    /// overwrite each other's record and a deleted deck would come back.
    @Test func decksAndTheirImagesArePublishedButTheLedgerIsNot() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let store = LampPresentationDeckStore(rootURL: library)
        try FileManager.default.createDirectory(
            at: store.assetsDirectoryURL, withIntermediateDirectories: true
        )
        for (name, directory) in [
            ("sunday-evening.lampdeck", store.decksDirectoryURL),
            ("deleted-decks.json", store.decksDirectoryURL),
            ("notes.txt", store.decksDirectoryURL),
            ("a1b2c3.jpg", store.assetsDirectoryURL),
        ] {
            try Data(name.utf8).write(to: directory.appendingPathComponent(name))
        }

        let found = LampSyncLocalFiles.decks(inLibraryAt: library)

        #expect(found.unplaceable.isEmpty)
        #expect(found.candidates.map(\.path) == [
            "Workspaces/Presentations/sunday-evening.lampdeck",
            "Workspaces/Presentations/Assets/a1b2c3.jpg",
        ])
        #expect(found.candidates.map(\.kind) == [.deck, .deckAsset])
        // And the layout agrees that the ledger is outside the library.
        #expect(LampSyncFolderLayout.kind(of: "Workspaces/Presentations/deleted-decks.json") == nil)
    }

    /// The per-file pass gathers decks from the library itself, so the
    /// staging the workspace exporter does must not carry them: it used to
    /// copy every deck and every deck image into a scratch directory on
    /// every pass, for `workspaceFiles` to skip.
    @WritingWorkspaceFiles
    @Test func theWorkspaceStagingDoesNotCarryDecks() async throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let scratch = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = LampPresentationDeckStore(rootURL: library)
        try FileManager.default.createDirectory(
            at: store.assetsDirectoryURL, withIntermediateDirectories: true
        )
        try Data("a deck".utf8).write(
            to: store.decksDirectoryURL.appendingPathComponent("sunday.lampdeck")
        )
        try Data("an image".utf8).write(
            to: store.assetsDirectoryURL.appendingPathComponent("a1b2c3.jpg")
        )

        _ = try LampSyncLocalFiles.workspaceFiles(inLibraryAt: library, stagingIn: scratch)

        let staged = FileManager.default.enumerator(at: scratch, includingPropertiesForKeys: nil)
        let paths = (staged?.compactMap { ($0 as? URL)?.lastPathComponent } ?? [])
        #expect(!paths.contains("sunday.lampdeck"))
        #expect(!paths.contains("a1b2c3.jpg"))
    }

    @Test func aLibraryWithNoDecksYieldsNothingRatherThanFailing() throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }
        let found = LampSyncLocalFiles.decks(inLibraryAt: library)
        #expect(found.candidates.isEmpty)
        #expect(found.unplaceable.isEmpty)
    }

    // MARK: - Every kind of content

    /// Which gatherer produces each kind of file, and the proof that it does.
    ///
    /// Exhaustive on purpose, so a kind added to `LampSyncFileKind` or
    /// `LampSyncContentKind` stops this compiling until somebody says what
    /// gathers it. The cost of not saying is the whole of the bug this
    /// session chased: a client that does not claim a path it holds fetches
    /// the file again on every pass, for ever, and never carries out a
    /// deletion made on another device
    /// (`LampSyncUnclaimedInstalls`). A kind with no gatherer here is that,
    /// for every file of that kind at once.
    ///
    /// `LibrarySyncController.gather()` is where these are called, and the
    /// one thing this cannot check is that it still calls them all. What it
    /// does check is that nothing in the layout is without a home.
    @Test func everyKindOfSyncedFileIsGatheredFromSomewhere() async throws {
        let library = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: library) }

        // One module of every kind, each with its file where the library
        // keeps it, and the pictures and attachments of two of them.
        var modules: [LampInstalledModuleFile] = []
        for kind in LampModuleKind.allCases {
            let url = library.appendingPathComponent("Modules/\(kind.rawValue).lamp")
            try write("a \(kind.rawValue)", at: "Modules/\(kind.rawValue).lamp", in: library)
            // Not named for its kind: `notes` is the notes collection's ID,
            // which an installed module never publishes under.
            modules.append(module(id: "installed-\(kind.rawValue)", kind: kind, at: url))
        }
        try write("a picture", at: "Media/Books/atonement/plates/one.jpg", in: library)
        try write("a map", at: "Media/Commentaries/installed-commentary/map.png", in: library)
        try write("an attachment", as: "sunrise.jpg", for: "w1", in: library)

        let store = LampPresentationDeckStore(rootURL: library)
        try FileManager.default.createDirectory(
            at: store.assetsDirectoryURL, withIntermediateDirectories: true
        )
        try Data("a deck".utf8).write(
            to: store.decksDirectoryURL.appendingPathComponent("sunday.lampdeck")
        )
        try Data("an image".utf8).write(
            to: store.assetsDirectoryURL.appendingPathComponent("a1b2c3.jpg")
        )
        try write(
            "Notes on Isaiah.",
            at: "AgentWorkspaces/Writing/advent/context/isaiah.md",
            in: library
        )
        try write("An outline.", at: "AgentWorkspaces/Writing/advent/outline.md", in: library)

        let staging = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let gathered =
            LampSyncLocalFiles.installedModules(modules).candidates
            + LampSyncLocalFiles.devotionalMedia(
                for: [writing(id: "w1", attachment: "sunrise.jpg")],
                remoteModuleID: "writing",
                inLibraryAt: library
            ).candidates
            + LampSyncLocalFiles.bookMedia(
                forBookModuleIDs: ["atonement"], inLibraryAt: library
            ).candidates
            + gatheredCommentaryMedia(
                commentaries: ["installed-commentary"], commentariesHere: ["installed-commentary"],
                remotePaths: [], inLibraryAt: library
            ).candidates
            + LampSyncLocalFiles.decks(inLibraryAt: library).candidates
            + (try await LampSyncLocalFiles.workspaceFiles(inLibraryAt: library, stagingIn: staging))

        let found = Set(gathered.map(\.kind))
        let kinds: [LampSyncFileKind] =
            LampSyncContentKind.allCases.map { .module($0) }
                + [.devotionalMedia, .bookMedia, .commentaryMedia, .deck, .deckAsset, .workspaceFile,
                   .writingDocument]
        for kind in kinds {
            #expect(found.contains(kind), "nothing here gathers \(kind)")
        }
        // And every path produced is one the layout places, which is what
        // keeps a gatherer from inventing a path no other client reads.
        for candidate in gathered {
            #expect(
                LampSyncFolderLayout.kind(of: candidate.path) == candidate.kind,
                "\(candidate.path) is not where a \(candidate.kind) goes"
            )
        }
    }
}

/// The gather's call, with the placement it builds first.
private func gatheredCommentaryMedia(
    commentaries: Set<String>, commentariesHere: [String], remotePaths: [String], inLibraryAt library: URL
) -> (candidates: [LampSyncLocalFiles.Candidate], unplaceable: [LampSyncLocalFiles.Unreadable],
      refused: [LampSyncLocalFiles.Unreadable]) {
    LampSyncLocalFiles.commentaryMedia(
        commentaries: commentaries, remotePaths: remotePaths,
        placement: CommentaryMediaPlacement(
            libraryRoot: library, commentariesHere: commentariesHere, remotePaths: remotePaths
        )
    )
}

/// A file manager that counts the folders it is asked to list.
final class CountingFileManager: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    private var _listings = 0
    var listings: Int { lock.withLock { _listings } }

    override func contentsOfDirectory(atPath path: String) throws -> [String] {
        lock.withLock { _listings += 1 }
        return try super.contentsOfDirectory(atPath: path)
    }

    override func contentsOfDirectory(
        at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        lock.withLock { _listings += 1 }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
