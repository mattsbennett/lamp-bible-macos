import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing

/// Gathering what this Mac holds in its workspaces, in the form the plan
/// reads. What a library holds is gathered by core, and tested there
/// (`LampCoreTests.LampSyncLocalFilesTests`); `everyKindOfSyncedFileIsGatheredFromSomewhere`
/// checks the two together.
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
        placement: LampCommentaryMediaPlacement(
            libraryRoot: library, commentariesHere: commentariesHere, remotePaths: remotePaths
        )
    )
}
