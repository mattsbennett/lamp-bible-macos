import Foundation
import LampCore
import LampModuleKit
import os

/// The Mac's side of a Design B pass: installing one file, merging the ones
/// both sides changed, and removing one deleted elsewhere.
///
/// Each install is the same library call the archive pass already made for
/// that kind of file — the difference under B is only that a file arrives on
/// its own rather than inside a library-sized archive.
public struct LampSyncMacPassLibrary: LampSyncPassLibrary {
    /// The kinds `install` merges *into* the library rather than keeping as
    /// a file of their own.
    ///
    /// A member of one of these may leave no file at its path — an empty
    /// highlight set exports to nothing, and an imported notes module is
    /// folded into this Mac's own notes — and a member with no local copy is
    /// downloaded on every pass, for ever. A gather says it holds such a path
    /// instead, through `heldWithoutAFile`.
    ///
    /// Kept beside `install` because it has to agree with it: a kind that
    /// starts being merged, or stops, has to be added or removed here in the
    /// same breath, and nothing else would notice.
    public static let mergedIntoTheLibrary: Set<LampSyncFileKind> = [
        .module(.notes), .module(.devotionals), .module(.highlights),
    ]

    /// The IDs the editable collections are published under, which are
    /// core's: `Notes/notes.lamp` and, since bundle format 4,
    /// `Writing/writing.lamp`. The Mac's own are `personal-notes` and
    /// `personal-devotionals`; its export writes the published ID into the
    /// module (`personalArchive(_:moduleID:)`), and its import merges by item,
    /// whatever ID the module carries.
    public static let remoteNotesModuleID = LampSyncLocalDeletion.notesCollectionID
    public static let remoteWritingModuleID = LampSyncLocalDeletion.writingCollectionID

    public enum PassError: LocalizedError, Equatable {
        case unsupported(String)
        case refusedToDeleteACollection(String)
        case missingRemoteFile(String)
        case deletedHereDuringThePass(String)
        /// Something other than a file is where it goes: a folder, whose
        /// contents installing would delete, or a link.
        case occupied(String)
        /// Another picture is already where it goes, which a picture's path,
        /// fixed at its bytes, never replaces.
        case anotherPictureIsHere(String)

        public var errorDescription: String? {
            switch self {
            case .unsupported(let path):
                "Sync does not yet handle \(path)."
            case .refusedToDeleteACollection(let path):
                "\(path) holds your own writing, so sync will not delete it here."
            case .missingRemoteFile(let path):
                "\(path) is named by the library but is not on the server."
            case .deletedHereDuringThePass(let path):
                "\(path) was deleted on this Mac while sync was running, so it was left deleted."
            case .occupied(let path):
                "\(path) was not installed: a folder or a link is where it goes on this Mac, so it was left alone."
            case .anotherPictureIsHere(let path):
                "\(path) was not installed: a different picture is already where it goes on this Mac, so it was left alone."
            }
        }
    }

    private static let log = Logger(subsystem: "com.neus.Lamp-Bible.macOS", category: "sync")

    /// Says in the log what a module arriving with its own media files
    /// (pictures and recordings) left alone: a file kept because another of
    /// its name was here (owner, D6), one with no place here, and those a
    /// kind of module carries that
    /// this version places none for. The pass goes on either way: the text
    /// is in, and what is here is what the next pass publishes. Counts and
    /// the layout folder are public; the module's path is private, since an
    /// ID can carry words from a title.
    static func logMedia(_ report: LampModuleMediaReport, of path: String) {
        let leftAlone = report.files.filter {
            if case .leftAlone = $0.outcome { return true }
            return false
        }.count
        guard leftAlone > 0 || report.skippedForKind > 0 else { return }
        let folder = path.split(separator: "/").first.map(String.init) ?? ""
        log.warning("""
            A module in \(folder, privacy: .public) arrived with media files inside it: \
            \(leftAlone, privacy: .public) left alone here, \(report.skippedForKind, privacy: .public) \
            skipped for its kind (\(path, privacy: .private))
            """)
    }

    /// Where this pass puts each commentary's pictures, built by the gather
    /// from what it read (`CommentaryMediaPlacement`), so placing a picture
    /// asks the library nothing.
    public final class Placement: @unchecked Sendable {
        private let lock = NSLock()
        private var _placement: CommentaryMediaPlacement?

        public init() {}

        public func set(_ placement: CommentaryMediaPlacement) {
            lock.withLock { _placement = placement }
        }

        /// The gather's, or one made here once from the folders on disk, for
        /// a pass library used without a gather.
        func current(orMake make: () -> CommentaryMediaPlacement) -> CommentaryMediaPlacement {
            lock.withLock {
                if let placement = _placement { return placement }
                let made = make()
                _placement = made
                return made
            }
        }
    }

    /// What the gather read of each editable collection as it exported it,
    /// so `install` can tell whether the reader changed one since.
    ///
    /// The pass plans from the gathered export, and an edit made to the
    /// library afterwards leaves that file as it was, so the pass can't see
    /// it. Recording this Mac's export after the install as agreed would
    /// then record the edit as sent, and nothing would publish it until the
    /// collection changed again. Notes and writings are told by the
    /// library's revision for their kind, highlights by the set's document.
    /// A reference, like `Placement`, since the gather and the installs are
    /// calls on one value.
    final class Gathered: @unchecked Sendable {
        private let lock = NSLock()
        private var revisions: [LampPersonalItemKind: LampLibrary.PersonalRevision] = [:]
        /// Each highlight set's state (`highlightState`), by set ID, whatever
        /// module it is published as; nil until a gather read highlights.
        private var highlights: [String: String]?

        func gathered(_ kind: LampPersonalItemKind, at revision: LampLibrary.PersonalRevision) {
            lock.withLock { revisions[kind] = revision }
        }

        func gatheringHighlights() {
            lock.withLock { highlights = [:] }
        }

        func gathered(highlightSet setID: String, state: String) {
            lock.withLock { highlights?[setID] = state }
        }

        /// Whether nothing changed the collection since the gather, and
        /// nothing between its import and the export after it; if so, what
        /// the export holds is what is agreed from here on in this pass.
        func agrees(
            _ kind: LampPersonalItemKind,
            before: LampLibrary.PersonalRevision, after: LampLibrary.PersonalRevision, trailing: LampLibrary.PersonalRevision
        ) -> Bool {
            lock.withLock {
                guard LampSyncMacPassLibrary.agreed(
                    gathered: revisions[kind], before: before, after: after, trailing: trailing
                ) else { return false }
                revisions[kind] = trailing
                return true
            }
        }

        /// The same for a highlight set, by its state before the import
        /// (nil where the set wasn't here) and after it. A set the gather
        /// didn't read is changed, unless no gather ran.
        func agrees(highlightSet setID: String, before: String?, after: String) -> Bool {
            lock.withLock {
                guard let gathered = highlights else { return true }
                guard gathered[setID] == before else { return false }
                highlights?[setID] = after
                return true
            }
        }
    }

    /// Whether the export taken after an install may be recorded as agreed:
    /// the collection's revision when the import began is the one the gather
    /// read (nil where nothing was gathered, as when the library is used
    /// without a pass), and nothing moved it between the import and the
    /// export.
    static func agreed<Revision: Equatable>(
        gathered: Revision?, before: Revision, after: Revision, trailing: Revision
    ) -> Bool {
        (gathered == nil || gathered == before) && after == trailing
    }

    /// What a highlight set is compared by: everything its module would
    /// carry, apart from the module ID it is published as. The set's own
    /// fields and its themes, which its row doesn't carry, and its document,
    /// or none for a set with no highlights, so a change to an empty set is
    /// a change too.
    static func highlightState(_ set: LampHighlightSet, themes: [LampHighlightTheme], document: Data?) -> String {
        var fields = [set.name, set.description ?? "", set.translationID, "\(set.lastModified.timeIntervalSince1970)"]
        fields += themes.map { [$0.color, "\($0.style.rawValue)", $0.name, $0.description ?? ""].joined(separator: "\u{1}") }
        fields.append(document.map { LampSyncContentRevision.digest(for: $0) } ?? "no highlights")
        return LampSyncContentRevision.digest(for: Data(fields.joined(separator: "\u{0}").utf8))
    }

    /// `highlightState` of a set as core read it around an import.
    static func highlightState(_ synced: LampLibrary.SyncedHighlightSet) -> String {
        highlightState(synced.set, themes: synced.themes, document: synced.document?.jsonData)
    }

    /// The calls that put a picture in place without replacing anything,
    /// each answering 0 or the `errno` it failed with. The system's by
    /// default; a test hands in ones that fail as a volume without them does.
    public struct ExclusiveMoves: Sendable {
        /// Moves a file to where nothing is (`renamex_np` with `RENAME_EXCL`).
        public var rename: @Sendable (_ from: String, _ to: String) -> Int32
        /// Gives a file a second name where nothing is (`link(2)`).
        public var link: @Sendable (_ from: String, _ to: String) -> Int32
        /// Moves a file, over whatever is there (`rename(2)`): asked only
        /// where neither of the others is supported, and only once the place
        /// is seen empty.
        public var plainRename: @Sendable (_ from: String, _ to: String) -> Int32

        public init(
            rename: @escaping @Sendable (String, String) -> Int32,
            link: @escaping @Sendable (String, String) -> Int32,
            plainRename: @escaping @Sendable (String, String) -> Int32 = { Darwin.rename($0, $1) == 0 ? 0 : errno }
        ) {
            self.rename = rename
            self.link = link
            self.plainRename = plainRename
        }

        public static let system = ExclusiveMoves(
            rename: { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno },
            link: { Darwin.link($0, $1) == 0 ? 0 : errno }
        )
    }

    /// What a pass learns from the files it installs, for the caller to keep.
    ///
    /// A reference because installing happens inside the pass, which holds
    /// the records exclusively while it runs.
    public final class Learned: @unchecked Sendable {
        /// Each highlight set's module ID, read from the module that carries
        /// it. Without this a set stays unpublished for ever: a set with no
        /// recorded module ID is skipped rather than given a fresh one, and
        /// the ID only exists in the module already on the server.
        public private(set) var highlightModuleIDsBySet: [String: String] = [:]

        public init() {}

        public func note(setID: String, moduleID: String) {
            highlightModuleIDsBySet[setID] = moduleID
        }
    }

    private let library: LampLibrary
    private let workspace: URL
    private let fileManager: FileManager
    private let learned: Learned
    /// Module ID to highlight set ID, the inverse of what the records keep.
    /// A tombstone names a module path; deleting the set it stands for needs
    /// the set's own ID, and this is the only place that direction is known.
    private let highlightSetIDsByModule: [String: String]
    private let readRemote: (String) async throws -> Data
    /// Set by the gather; see `Placement`.
    public let placement: Placement
    /// Set by the gather; see `Gathered`.
    let gathered = Gathered()
    private let beforePlacingAPicture: ((URL) -> Void)?
    private let exclusiveMoves: ExclusiveMoves

    /// `workspace` is a scratch directory for this pass; `readRemote` fetches
    /// a path's bytes, which only writing attachments need.
    public init(
        library: LampLibrary,
        workspace: URL,
        fileManager: FileManager = .default,
        learned: Learned = Learned(),
        highlightSetIDsByModule: [String: String] = [:],
        placement: Placement = Placement(),
        beforePlacingAPicture: ((URL) -> Void)? = nil,
        exclusiveMoves: ExclusiveMoves = .system,
        readRemote: @escaping (String) async throws -> Data
    ) {
        self.exclusiveMoves = exclusiveMoves
        self.placement = placement
        self.beforePlacingAPicture = beforePlacingAPicture
        self.highlightSetIDsByModule = highlightSetIDsByModule
        self.library = library
        self.workspace = workspace
        self.fileManager = fileManager
        self.learned = learned
        self.readRemote = readRemote
    }

    // MARK: - Installing

    /// Installs a file, and says what this Mac then holds at that path.
    ///
    /// An editable collection is merged into the library, so what this Mac
    /// would publish afterwards is its *own* export of the merged content —
    /// different bytes from the ones that arrived, because the two clients
    /// encode the same values differently. Returning that export's digest is
    /// what stops the two devices trading encodings for ever. Unless the
    /// reader changed the collection while the pass ran (`Gathered`): then
    /// nil, so the change isn't recorded as sent and the next pass publishes
    /// it. Everything else is stored as it arrived, so the bytes received
    /// are the truth about it and nil says so.
    @discardableResult
    public func install(_ path: String, from url: URL) async throws -> String? {
        guard let kind = LampSyncFolderLayout.kind(of: path) else {
            throw PassError.unsupported(path)
        }
        switch kind {
        case .module(.notes):
            let span = try await library.importNotesForSync(from: try named(url, as: path))
            // The reader's own notes, which are always published under the
            // collection's own name. Taking the module ID from the path
            // instead asked a third-party notes module — which arrives in
            // this same folder and is merged into the collection — for the
            // reader's pictures at `NoteMedia/<that module>/<verse>/…`,
            // where nothing has ever been, and the failure stopped its
            // install on every pass.
            try await downloadNoteMedia()
            let exported = try await digestOfOwnExport(
                .notes,
                remoteModuleID: Self.remoteNotesModuleID, filename: "notes.lamp"
            )
            return try await agrees(.note, span) ? exported : nil
        case .module(.highlights):
            let file = try named(url, as: path)
            // Read before importing: the set ID is in the module, and this is
            // the only place the mapping to its module ID can be learned.
            let setID = (try? LampWebDAVPersonalArchiveAdapter.highlightSetID(
                in: try Data(contentsOf: file, options: .mappedIfSafe)
            )) ?? nil
            guard let setID, let moduleID = LampSyncFolderLayout.remoteModuleID(of: path) else {
                _ = try await library.importPersonalStudyData(from: file, forSync: true)
                return nil
            }
            learned.note(setID: setID, moduleID: moduleID)
            let span = try await library.importHighlightSetForSync(from: file, setID: setID, moduleID: moduleID)
            guard let after = span.after, let document = after.document,
                  let exported = try? compileHighlights(document),
                  gathered.agrees(
                      highlightSet: setID, before: span.before.map(Self.highlightState), after: Self.highlightState(after)
                  )
            else { return nil }
            return try? LampSyncContentRevision.digest(forFileAt: exported)
        case .module(.devotionals):
            let span = try await installWritings(from: try named(url, as: path), remotePath: path)
            let exported = try await digestOfOwnExport(
                .writing,
                remoteModuleID: Self.remoteWritingModuleID, filename: "\(Self.remoteWritingModuleID).lamp"
            )
            return try await agrees(.devotional, span) ? exported : nil
        case .module:
            // A commentary's pictures are not fetched here by the names its
            // volumes give: each arrives as a manifest member, as a book's
            // do, so each is fetched once.
            //
            // A module carrying its own pictures in a `module_media`
            // table, put on the server by hand, has them placed by core,
            // never over anything, and is stored without them. Nil still: the digest
            // recorded is the one downloaded, so the next pass sees the
            // stored module differ and publishes it stripped, and the
            // pictures beside it as members of their own (plan D7).
            let installation = try await library.installReporting(from: try named(url, as: path))
            let installed = installation.module
            Self.logMedia(installation.media, of: path)
            // And counts for the folders its pictures, and others', go in,
            // before any picture is placed: the pass installs modules first,
            // and may install one the gather never saw, from the listing.
            if installed.kind == .commentary {
                commentaryMediaPlacement.add(commentary: installed.id)
            }
            return nil
        case .deck:
            try installFile(from: url, to: deckStore.decksDirectoryURL, named: path)
            return nil
        case .deckAsset:
            try installFile(from: url, to: deckStore.assetsDirectoryURL, named: path)
            return nil
        case .bookMedia:
            try installBookMedia(from: url, remotePath: path)
            return nil
        case .commentaryMedia:
            try await installCommentaryMedia(from: url, remotePath: path)
            return nil
        case .writingReview:
            // Merged into the copy here, never put over it: this Mac may
            // hold clears the server's copy has not seen. What differs from
            // the download goes back up, by the plan's comparison on the next
            // pass, or by `reconcile` when both sides changed.
            // Which writing and document these marks are for, core's
            // answer and not this pass's: both apps worked it out for
            // themselves and both got it wrong once.
            let downloaded = try Data(contentsOf: url)
            guard let place = LampWritingDocumentReview.place(
                of: path, record: try? LampWritingReview.decoded(from: downloaded)
            ) else { throw PassError.unsupported(path) }
            try reviewStore.takeIn(
                downloaded: downloaded, writingID: place.writingID, document: place.document
            )
            return nil
        case .writingDocument:
            // Asked without knowing what was last agreed: an edit held here
            // is kept as a copy, which loses nothing.
            try await takeInDocument(path, from: url, agreedDigest: nil)
            return nil
        case .workspaceFile:
            // Staged, not installed: a workspace is a tree with one importer,
            // so what arrives is gathered and taken in by `finishInstalling`.
            try stageWorkspaceFile(from: url, remotePath: path)
            return nil
        case .noteMedia where LampSyncLocalFiles.isNoteModuleMedia(path):
            // A notes module's pictures are not inside its .lamp, so they
            // arrive on their own as a book's do.
            try installNoteModuleMedia(from: url, remotePath: path)
            return nil
        case .noteMedia, .devotionalMedia:
            // One of the reader's own attachments, arriving on its own.
            //
            // Both used to be refused here, on the grounds that the notes
            // and writings collections fetch their own — but those steps run
            // only when the collection file itself arrives. A picture that
            // failed to come down once, with nothing written since, was then
            // planned every pass and refused every pass, for ever: the only
            // way out was somebody editing the writing on the *other*
            // device, which republishes the collection and sets the fetch
            // going again. The path says which owner it belongs to, which is
            // all that is needed to put it away.
            try installPersonalMedia(from: url, remotePath: path, kind: kind)
            return nil
        }
    }

    /// Notes arrive with their attachments, as writings do.
    ///
    /// Every note the library now holds is asked for, not only the ones in
    /// the file that arrived: the download skips what is already on disk, so
    /// asking widely costs a directory check per file and catches a note
    /// whose picture failed to arrive on an earlier pass.
    private func downloadNoteMedia() async throws {
        let owners = try await library.personalNotesWithMedia().map {
            LampSyncDevotionalMedia.Owner(
                id: LampLibrary.noteMediaOwnerID($0.reference), mediaJSON: $0.mediaJSON
            )
        }
        guard !owners.isEmpty else { return }
        try await LampSyncDevotionalMedia.downloadToLibrary(
            scope: .note, owners: owners, from: Self.remoteNotesModuleID, into: library.rootURL
        ) { path in
            try await readRemote(path)
        }
    }

    /// Writings arrive with their attachments: the module names them, and a
    /// writing installed without its images is published again that way.
    /// Returns the writings' revision either side of the import.
    @discardableResult
    private func installWritings(
        from url: URL, remotePath: String
    ) async throws -> (before: LampLibrary.PersonalRevision, after: LampLibrary.PersonalRevision) {
        let incoming = try await library.personalDevotionalCandidates(from: url)
        let span = try await library.importWritingsForSync(from: url)
        let incomingIDs = Set(incoming.map(\.id))
        let retained = try await library.personalDevotionals()
            .filter { incomingIDs.contains($0.id) }
        let moduleID = LampSyncFolderLayout.remoteModuleID(of: remotePath)
            ?? Self.remoteWritingModuleID
        try await LampSyncDevotionalMedia.downloadToLibrary(
            for: retained, from: moduleID, into: library.rootURL
        ) { path in
            try await readRemote(path)
        }
        return span
    }

    /// `Gathered.agrees`, with the revision read after the export.
    private func agrees(
        _ kind: LampPersonalItemKind, _ span: (before: LampLibrary.PersonalRevision, after: LampLibrary.PersonalRevision)
    ) async throws -> Bool {
        let trailing = try await library.personalRevision(of: kind)
        return gathered.agrees(kind, before: span.before, after: span.after, trailing: trailing)
    }

    /// A book's pictures are not inside its module — `media_json` holds only
    /// their metadata — so these files are the library's only copy, and a
    /// library without them shows the book with its pictures missing.
    ///
    /// Installed where core's `LampBookMediaFiles` says this library's
    /// reader finds it: `Media/Books/<module>/`, the only folder a sync
    /// writes.
    /// A notes module's picture, under `Media/Notes/<module>/`, which is
    /// where `LampLibrary.noteMediaURL` looks for it. Keyed by the module
    /// rather than a verse: the module declares its pictures once and its
    /// notes point at them by id.
    /// One of the reader's own attachments, under `Media/<scope>/<owner>/`,
    /// which is where the resolvers look for it: a verse for a note, a
    /// writing for a writing.
    ///
    /// Both kinds carry the owner in the same place —
    /// `<Dir>/<module>/<owner>/<file>` — so one routine serves them, and
    /// anything else of that kind (a module's pictures, keyed differently)
    /// does not reach here.
    private func installPersonalMedia(
        from url: URL, remotePath: String, kind: LampSyncFileKind
    ) throws {
        let scope: LampMediaScope = kind == .noteMedia ? .note : .devotional
        let components = remotePath.split(separator: "/").map(String.init)
        guard components.count == 4,
              let destination = LampPortableDevotionalMedia.folderURL(
                  rootURL: library.rootURL, scope: scope, ownerID: components[2]
              )?.appendingPathComponent(components[3])
        else { throw PassError.unsupported(remotePath) }
        try place(url, at: destination)
    }

    private func installNoteModuleMedia(from url: URL, remotePath: String) throws {
        let components = remotePath.split(separator: "/").map(String.init)
        guard components.count == 3,
              let destination = LampPortableDevotionalMedia.folderURL(
                  rootURL: library.rootURL, scope: .note,
                  ownerID: LampLibrary.noteModuleMediaOwnerID(components[1])
              )?.appendingPathComponent(components[2])
        else { throw PassError.unsupported(remotePath) }
        try place(url, at: destination)
    }

    private func place(_ url: URL, at destination: URL) throws {
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)
    }

    private func installBookMedia(from url: URL, remotePath: String) throws {
        let root = library.rootURL
        guard let destination = LampBookMediaFiles.installURL(forRemotePath: remotePath, folders: {
            LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: $0)
        }) else { throw PassError.unsupported(remotePath) }
        try place(url, at: destination)
    }

    /// A commentary's picture, into `Media/Commentaries/<module>/`, the one
    /// folder core gives a commentary in a library (`libraryFolders`), which
    /// only commentaries write to.
    private func installCommentaryMedia(from url: URL, remotePath: String) async throws {
        guard let destination = commentaryMediaPlacement.destination(forRemotePath: remotePath),
              let moduleID = remotePath.split(separator: "/").dropFirst().first.map(String.init),
              commentaryMediaPlacement.isStillNamedAsItself(moduleID)
        else { throw PassError.unsupported(remotePath) }
        try placeIfAbsent(url, at: destination, remotePath: remotePath)
    }

    /// Puts a picture where nothing is, and never over anything.
    ///
    /// What is already there may be the person's: a picture of another
    /// spelling the volume takes for this one (`Map.png` for `map.png`), one
    /// put there while the download ran, or a folder. So the picture is
    /// staged whole, and moved in only where the place is still empty
    /// (`RENAME_EXCL`); nothing at the destination is ever removed, and the
    /// final path never holds part of a picture. The same bytes already
    /// there are the install done; other bytes, or anything but a file, are
    /// left alone and reported (`decisions/0013`), and the pass records
    /// nothing.
    ///
    /// Staged in sync's own folder at the library's root,
    /// `stagingFolderName`, not beside its place: making and removing a
    /// file in a commentary's folder moves the folder's date, which
    /// `LampSyncLocalWork` reads as work here, so a picture that kept
    /// failing to go in would start a pass for ever. Where that folder is on
    /// another volume than the picture's (`EXDEV`), it is staged beside its
    /// place after all, and the folder's date put back if it does not go in.
    ///
    /// A volume without an exclusive rename, as SMB's is: a second name for
    /// the staged copy, which `link` gives only where nothing is. Without
    /// links either, the place is looked at and, still empty, the staged
    /// copy renamed in. A file put there in the instant between the look and
    /// the rename would be replaced; that is the one window left, on such a
    /// volume alone, and the bytes at the final path are still never partial.
    ///
    /// `beforePlacingAPicture` runs between staging and the move, for a test
    /// to put something in the place mid-install.
    private func placeIfAbsent(_ url: URL, at destination: URL, remotePath: String) throws {
        if try isHeld(url, at: destination, remotePath: remotePath) { return }
        let folder = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = library.rootURL.appendingPathComponent(Self.stagingFolderName, isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var incoming = staging.appendingPathComponent(UUID().uuidString)
        try fileManager.copyItem(at: url, to: incoming)
        var folderDate: Date?
        var placed = false
        defer {
            try? fileManager.removeItem(at: incoming)
            if !placed, let folderDate {
                try? fileManager.setAttributes([.modificationDate: folderDate], ofItemAtPath: folder.path)
            }
        }
        beforePlacingAPicture?(destination)
        var failure = exclusiveMoves.rename(incoming.path, destination.path)
        if failure == EXDEV {
            folderDate = (try? fileManager.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
            let beside = folder.appendingPathComponent("\(Self.stagingFolderName)-\(UUID().uuidString)")
            try fileManager.moveItem(at: incoming, to: beside)
            incoming = beside
            failure = exclusiveMoves.rename(incoming.path, destination.path)
        }
        if Self.isUnsupported(failure) {
            failure = exclusiveMoves.link(incoming.path, destination.path)
        }
        if Self.isUnsupported(failure) {
            if try isHeld(url, at: destination, remotePath: remotePath) {
                placed = true
                return
            }
            failure = exclusiveMoves.plainRename(incoming.path, destination.path)
        }
        if failure == 0 {
            placed = true
            return
        }
        guard failure == EEXIST, try isHeld(url, at: destination, remotePath: remotePath) else {
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        placed = true
    }

    /// Sync's own folder at the library's root, where a picture is staged
    /// before it goes in (`placeIfAbsent`), and the prefix of one staged
    /// beside its place. Hidden, and nothing `LampSyncLocalWork` reads.
    public static let stagingFolderName = ".lamp-sync-staging"

    /// The `errno` a volume answers for a call it does not support.
    private static func isUnsupported(_ failure: Int32) -> Bool {
        failure == ENOTSUP || failure == EINVAL || failure == EPERM || failure == EOPNOTSUPP
    }

    /// Whether what is at `destination` is already this picture: true for
    /// the same bytes, false for nothing there, and a refusal for anything
    /// else.
    private func isHeld(_ url: URL, at destination: URL, remotePath: String) throws -> Bool {
        guard let type = try? fileManager.attributesOfItem(atPath: destination.path)[.type] as? FileAttributeType
        else { return false }
        guard type == .typeRegular else { throw PassError.occupied(remotePath) }
        guard try LampSyncContentRevision.digest(forFileAt: destination)
            == LampSyncContentRevision.digest(forFileAt: url)
        else { throw PassError.anotherPictureIsHere(remotePath) }
        return true
    }

    /// The gather's placement, or one made from the folders on disk where
    /// no gather set one.
    private var commentaryMediaPlacement: CommentaryMediaPlacement {
        placement.current {
            CommentaryMediaPlacement(
                libraryRoot: library.rootURL, commentariesHere: [], remotePaths: [], fileManager: fileManager
            )
        }
    }

    private func installFile(from url: URL, to directory: URL, named path: String) throws {
        guard let filename = path.split(separator: "/").last.map(String.init) else {
            throw PassError.unsupported(path)
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(filename)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)
    }

    /// This Mac's own export of a collection it has just merged into.
    private func digestOfOwnExport(
        _ module: LampPersonalModule,
        remoteModuleID: String,
        filename: String
    ) async throws -> String? {
        let exported = try await exportPersonal(
            module, remoteModuleID: remoteModuleID, filename: filename
        )
        return try? LampSyncContentRevision.digest(forFileAt: exported)
    }

    /// The downloaded body under a name the library will accept.
    ///
    /// A pass downloads to a scratch file with no extension, and the library
    /// decides what a file is by its extension: `importPersonalStudyData`
    /// wants `.json` or `.lamp`, `install` wants `.lamp`. Handed the scratch
    /// file as it is, every module import fails with "Choose a file with the
    /// .lamp extension" — which is what happened on the first real pass. The
    /// remote path already carries the right one.
    private func named(_ url: URL, as remotePath: String) throws -> URL {
        let filename = remotePath.split(separator: "/").last.map(String.init) ?? "module.lamp"
        let destination = workspace
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent("\(UUID().uuidString)-\(filename)")
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)
        return destination
    }

    /// Where a pass gathers the workspace files it has downloaded, in the
    /// shape `importPortableWorkspaces` expects to read.
    private var workspaceStaging: URL {
        workspace.appendingPathComponent("IncomingWorkspaces", isDirectory: true)
    }

    private func stageWorkspaceFile(from url: URL, remotePath: String) throws {
        let destination = workspaceStaging.appendingPathComponent(remotePath)
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)
    }

    /// Takes in whatever workspace files this pass gathered, together.
    ///
    /// One call rather than one per file, because the importer reads a tree:
    /// it resolves each workspace's documents against its context, its
    /// enabled skills and its file ledger, and a document imported without
    /// them would be judged against nothing.
    public func finishInstalling() async throws {
        guard fileManager.fileExists(atPath: workspaceStaging.path) else { return }
        try await LampWorkspaceSync.importPortableWorkspaces(
            from: workspaceStaging, into: library.rootURL, writingFolder: .perFile, fileManager: fileManager
        )
    }

    // MARK: - Merging

    /// Merges everything both sides changed, then re-exports each of those
    /// files from the merged library.
    ///
    /// One call for the group, and the import is by value — `forSync: true` —
    /// so a copy that only differs in how this client spells it is not a
    /// change. What goes back up is the re-export, never the copy digested
    /// before the merge ran: publishing that would push the other side's
    /// changes straight back out of the library.
    public func reconcile(_ downloaded: [String: URL]) async throws -> [String: URL] {
        var republish: [String: URL] = [:]
        // Set IDs are read before importing, while the downloaded file is
        // still the only place they are written down.
        var highlightSets: [String: String] = [:]
        for (path, url) in downloaded where LampSyncFolderLayout.kind(of: path) == .module(.highlights) {
            highlightSets[path] = try LampWebDAVPersonalArchiveAdapter.highlightSetID(
                in: try Data(contentsOf: url, options: .mappedIfSafe)
            )
        }

        for path in downloaded.keys.sorted() {
            guard let url = downloaded[path] else { continue }
            if LampSyncFolderLayout.kind(of: path) == .writingDocument {
                // Both sides changed it: the server's copy under its name,
                // this Mac's edits kept beside it, which the next pass sends.
                // Nothing goes back up at this path, which now holds what
                // was downloaded.
                try await takeInDocument(path, from: url, agreedDigest: nil)
            } else {
                try await install(path, from: url)
            }
        }

        for path in downloaded.keys.sorted() {
            guard let kind = LampSyncFolderLayout.kind(of: path) else { continue }
            switch kind {
            case .module(.notes):
                republish[path] = try await exportPersonal(
                    .notes, remoteModuleID: Self.remoteNotesModuleID,
                    filename: "notes.lamp"
                )
            case .module(.devotionals):
                republish[path] = try await exportPersonal(
                    .writing,
                    remoteModuleID: Self.remoteWritingModuleID, filename: "\(Self.remoteWritingModuleID).lamp"
                )
            case .module(.highlights):
                guard let setID = highlightSets[path],
                      let moduleID = LampSyncFolderLayout.remoteModuleID(of: path),
                      let url = try await exportHighlights(setID: setID, moduleID: moduleID)
                else { continue }
                republish[path] = url
            case .writingReview:
                // `install` merged the two copies here. If this Mac had marks
                // or clears the server's copy lacked, the merge is what goes
                // back up; if not, the server already has it all.
                //
                // Sent from a copy in this pass's workspace, never from the
                // file itself: the pass takes a URL it gathered as leave to
                // reuse the digest it took then, before the merge, and would
                // record the bytes it sent under the old one.
                // By the whole of what the path names. Taking the writing
                // alone sent the prose's record up under a document's
                // path: other devices rightly refuse a record that says
                // it is another's, so that document's marks and clears
                // would stop syncing altogether.
                guard let target = LampSyncFolderLayout.reviewTarget(ofPath: path) else { continue }
                let local = reviewStore.rootURL.appendingPathComponent(
                    try LampSyncFolderLayout.writingReviewPath(
                        writingID: target.writingID, documentKey: target.documentKey
                    )
                )
                if let held = try? Data(contentsOf: local), let arrived = downloaded[path], held != (try Data(contentsOf: arrived)) {
                    let copy = workspace.appendingPathComponent("review-\(UUID().uuidString).json")
                    try held.write(to: copy, options: .atomic)
                    republish[path] = copy
                }
            default:
                // Nothing else is merged: a read-only module is replaced
                // wholesale, and media, a commentary's pictures among them,
                // never changes at a path, so what arrived is what is held.
                continue
            }
        }
        return republish
    }

    /// The three editable collections, exported ready to publish.
    ///
    /// The same export a merge re-runs afterwards, so there is one place that
    /// knows notes and writings go out through the adapter under the phone's
    /// IDs and a highlight set is compiled under the module ID this source
    /// has recorded for it.
    ///
    /// `highlightModuleID` is asked for each set, and a set it has no answer
    /// for is skipped. Minting one here would publish a second module for a
    /// set that already has one, so the caller is expected to have asked the
    /// server first — see `LampSyncHighlightModules.discover`, which reads the
    /// IDs out of the modules that are there, and only then may a set with no
    /// module anywhere be given a fresh one.
    public func editableCollections(
        highlightModuleID: (String) -> String?
    ) async throws -> (candidates: [LampSyncLocalFiles.Candidate], skipped: [String]) {
        var candidates: [LampSyncLocalFiles.Candidate] = []
        // Each revision read before its export, so a change between the two
        // reads as one made since: one needless publish, never a lost one.
        gathered.gathered(.note, at: try await library.personalRevision(of: .note))
        candidates.append(try LampSyncLocalFiles.personalModuleCandidate(
            remoteModuleID: Self.remoteNotesModuleID,
            kind: .notes,
            at: try await exportPersonal(
                .notes,
                remoteModuleID: Self.remoteNotesModuleID, filename: "notes.lamp"
            )
        ))
        gathered.gathered(.devotional, at: try await library.personalRevision(of: .devotional))
        candidates.append(try LampSyncLocalFiles.personalModuleCandidate(
            remoteModuleID: Self.remoteWritingModuleID,
            kind: .devotionals,
            at: try await exportPersonal(
                .writing,
                remoteModuleID: Self.remoteWritingModuleID, filename: "\(Self.remoteWritingModuleID).lamp"
            )
        ))

        var skipped: [String] = []
        gathered.gatheringHighlights()
        for set in try await library.highlightSets() {
            guard let moduleID = highlightModuleID(set.id) else {
                skipped.append(set.name.isEmpty ? set.id : set.name)
                continue
            }
            let document = try await highlightsDocument(setID: set.id, moduleID: moduleID)
            gathered.gathered(highlightSet: set.id, state: Self.highlightState(
                set, themes: (try? await library.highlightThemes(setID: set.id)) ?? [], document: document?.jsonData
            ))
            guard let document else { continue }
            let url = try compileHighlights(document)
            candidates.append(try LampSyncLocalFiles.personalModuleCandidate(
                remoteModuleID: moduleID, kind: .highlights, at: url
            ))
        }
        return (candidates, skipped)
    }

    /// One editable collection, as the file it is published as.
    ///
    /// Core writes it whole — the travelling name written in from the
    /// start, and for writings the content and media made ready to travel
    /// on the way out. Both used to be done afterwards, by decompressing
    /// the exported file, rewriting it and compressing it again; that step
    /// was this app's own, so no second writer could ever have matched its
    /// bytes. Now the phone produces the same file from the same records.
    private func exportPersonal(
        _ module: LampPersonalModule,
        remoteModuleID: String,
        filename: String
    ) async throws -> URL {
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        let destination = workspace.appendingPathComponent(filename)
        try await library.personalArchive(module, moduleID: remoteModuleID)
            .write(to: destination, options: .atomic)
        return destination
    }

    /// One highlight set, compiled under the module ID it is published as.
    /// Highlights do not go through the adapter: the Mac compiles them
    /// directly, with the set ID travelling in the module's own metadata.
    private func exportHighlights(setID: String, moduleID: String) async throws -> URL? {
        try await highlightsDocument(setID: setID, moduleID: moduleID).map(compileHighlights)
    }

    /// One highlight set as the document its module is compiled from, or
    /// nil where the set isn't here or has no highlights.
    private func highlightsDocument(setID: String, moduleID: String) async throws -> LampPortableStudyDocument? {
        guard let set = try await library.highlightSets().first(where: { $0.id.utf8.elementsEqual(setID.utf8) }) else {
            return nil
        }
        return try await LampSyncPersonalExport.highlightsIfPresent({
            try await library.personalHighlightsDocument(
                translationID: set.translationID,
                moduleID: moduleID,
                name: set.name,
                setID: set.id
            )
        })
    }

    /// The module a highlight set's document compiles to, in this pass's
    /// workspace.
    private func compileHighlights(_ document: LampPortableStudyDocument) throws -> URL {
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        let destination = workspace.appendingPathComponent(document.suggestedModuleFilename)
        _ = try LampModuleCompiler().compile(
            data: document.jsonData,
            sourceFilename: document.suggestedJSONFilename,
            destinationURL: destination
        )
        return destination
    }

    // MARK: - Deleting

    /// Removes a file deleted on another device.
    ///
    /// The editable collections are refused outright. A tombstone on
    /// `Notes/notes.lamp` would otherwise mean "delete every note this person
    /// has written", from a pass nobody is watching — and those collections
    /// exist in every library, so a tombstone naming one is a mistake
    /// somewhere else rather than an instruction. Items are deleted through
    /// their own ledger, which is a different thing from the file.
    public func deleteLocally(_ path: String) async throws {
        // What a path means for deletion is core's rule, so the send side and
        // the receive side cannot drift: a removal this Mac records is one
        // every client will carry out, and vice versa.
        switch LampSyncLocalDeletion.target(of: path) {
        case .collection:
            throw PassError.refusedToDeleteACollection(path)
        case .unsupported:
            throw PassError.unsupported(path)
        case .deck(let filename):
            try removeFile(named: filename, from: deckStore.decksDirectoryURL)
        case .deckAsset(let filename):
            try removeFile(named: filename, from: deckStore.assetsDirectoryURL)
        case .writingReview(let writingID, let documentKey):
            // By the key, which is what the file here is named: a
            // document's record whose name was too long to keep has a
            // digest for a name, and no name to look it up by.
            try reviewStore.remove(writingID: writingID, documentKey: documentKey)
        case .writingDocument:
            // Asked without knowing what was last agreed: kept as a copy if
            // it is there at all, which loses nothing.
            try await deleteLocally(path, agreedDigest: nil)
        case .contextFile(let folder, let relativePath):
            // Through the store, so the shared object goes when nothing
            // links to it any more: a source removed without pruning leaves
            // its bytes in the content-addressed store for ever, which is
            // most of what this deletion exists to reclaim.
            //
            // A source this Mac does not have is nothing to do: it may have
            // been offloaded, or never fetched here. The offload note goes
            // either way, or the gather would go on withholding a member
            // that no longer exists.
            let workspace = LampWritingWorkspace.root(
                libraryRootURL: library.rootURL, fileManager: fileManager
            ).appendingPathComponent(folder, isDirectory: true)
            try await WorkspaceContextFileStore.removeDeletedSource(
                relativePath: relativePath,
                in: workspace,
                libraryRootURL: library.rootURL,
                fileManager: fileManager
            )
        case .skillFile:
            // Asked without knowing what was last agreed: kept if it is there
            // at all, which loses nothing.
            try await deleteLocally(path, agreedDigest: nil)
        case .module(let moduleID):
            // A highlight module is an installed module on the phone and a
            // *set* here, so the one allowed deletion that needs translating
            // is this one. Without the mapping the Mac cannot tell which set
            // the module stands for and must not guess.
            if LampSyncFolderLayout.kind(of: path) == .module(.highlights) {
                guard let setID = highlightSetIDsByModule[moduleID] else {
                    throw PassError.unsupported(path)
                }
                try await library.deleteHighlightSet(id: setID)
            } else {
                try await library.remove(moduleID: moduleID)
            }
        }
    }


    /// The writing a workspace folder belongs to.
    ///
    /// A folder's name is its writing's id made safe and shortened with
    /// a digest of the id after it, so it cannot be read back: the
    /// writings are asked, and the one whose id makes this name is it.
    private func writingID(ofWorkspaceFolder folder: String) async -> String? {
        LampWritingWorkspaceLayout.writingID(
            ofFolder: folder,
            among: (try? await library.personalDevotionals().map(\.id)) ?? []
        )
    }

    /// A deletion made on another device, told what this Mac last agreed
    /// with the server on: a document edited here since is kept as a copy
    /// rather than removed (`LampWritingDocumentStore.remove`).
    public func deleteLocally(_ path: String, agreedDigest: String?) async throws {
        if case .skillFile(let name, let relativePath) = LampSyncLocalDeletion.target(of: path) {
            // On the workspace files' owner, as the reader's own removal is,
            // and against the live file: one edited here since it was last
            // agreed is kept. A skill no longer whole leaves the writings
            // that used it.
            try await WorkspaceSkillStore.removeDeletedSkillFile(
                name: name, relativePath: relativePath,
                in: library.rootURL, agreedDigest: agreedDigest, fileManager: fileManager
            )
            noteSynced(path)
            return
        }
        guard case .writingDocument = LampSyncLocalDeletion.target(of: path) else {
            return try await deleteLocally(path)
        }
        // The same where a deletion from elsewhere keeps this Mac's
        // edits: the copy holds the writer's own body, and the poll must
        // not read it as a document the assistant wrote.
        let keeping = (try? LampWritingWorkspaceLayout.document(ofPath: path))
            .flatMap { named -> (folder: String, name: String, text: String)? in
                let url = documentStore.rootURL
                    .appendingPathComponent(named.folder, isDirectory: true)
                    .appendingPathComponent(named.name)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return (named.folder, named.name, text)
            }
        let copyName = try documentStore.remove(
            path: path, agreedDigest: agreedDigest, localDevice: Self.deviceName
        )
        if let copyName, let keeping,
           let copyPath = try? LampWritingWorkspaceLayout.documentPath(
               folder: keeping.folder, name: copyName
           ) {
            WorkspaceDocumentsTakenIn.shared.tookIn(Data(keeping.text.utf8), at: copyPath)
        }
        noteSynced(path)
    }

    /// A file taken from the server, told what this Mac last agreed with
    /// the server on there: a document edited here since is kept as a copy
    /// beside the server's (`LampWritingDocumentMerge`).
    public func install(_ path: String, from url: URL, agreedDigest: String?) async throws -> String? {
        guard LampSyncFolderLayout.kind(of: path) == .writingDocument else {
            return try await install(path, from: url)
        }
        try await takeInDocument(path, from: url, agreedDigest: agreedDigest)
        return nil
    }

    /// One of a writing's documents, taken in by core's rule, and noted in
    /// the workspace's ledger as synced, so that removing it here later is
    /// seen as this Mac's own deletion.
    private func takeInDocument(_ path: String, from url: URL, agreedDigest: String?) async throws {
        // Here at the last sync and gone now: deleted on this Mac since the
        // pass gathered, which the next pass records. Taken in, it would come
        // back, and the ledger would forget it was ever deleted. Thrown, not
        // passed over: the pass would record the server's revision as taken,
        // and the deletion would then be dated after a write it never saw.
        if let document = LampWritingWorkspaceLayout.document(ofPath: path) {
            let workspace = documentStore.rootURL.appendingPathComponent(document.folder, isDirectory: true)
            let key = WorkspaceFileLedger.documentKey(document.name)
            if !fileManager.fileExists(atPath: workspace.appendingPathComponent(document.name).path),
               WorkspaceFileLedger.load(in: workspace).synced.map({ synced in
                   synced.keys.contains { WorkspaceFileLedger.normalized($0) == key }
               }) == true {
                throw PassError.deletedHereDuringThePass(path)
            }
        }
        let body = try Data(contentsOf: url)
        // What stands here now, before the intake replaces it: if both
        // sides changed this document, that body is the one kept as a
        // copy, and the record's marks are made of its words.
        let named = LampWritingWorkspaceLayout.document(ofPath: path)
        // Said before the body lands, not after. The editor's poll sees
        // only that a file changed, and between a write and its
        // provenance being recorded it would read a pass's work as the
        // assistant's — marking the writer's own words from another
        // device. Said for a body never written, the next poll simply
        // finds nothing to compare it with.
        WorkspaceDocumentsTakenIn.shared.tookIn(body, at: path)
        let held = named
            .map { documentStore.rootURL
                .appendingPathComponent($0.folder, isDirectory: true)
                .appendingPathComponent($0.name)
            }
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let decision = try documentStore.takeIn(
            downloaded: body, path: path, agreedDigest: agreedDigest, localDevice: Self.deviceName
        )
        // This device's body went to a copy and the other device's now
        // stands at the name. The record stays here, but it was made of
        // the words that left: carried onto the body that arrived, a
        // mark whose words are not in it is retired rather than left to
        // match some later wording, and one kept only by the same words
        // standing elsewhere loses its wording, so nothing offers to put
        // back a sentence out of a body nobody here is reading.
        //
        // What is left is still not provably the arriving body's — the
        // same sentence can be written by the assistant here and by the
        // writer there — and no record of two merged copies can say
        // which came from which. This takes away what is certainly
        // wrong, not everything that might be.
        // A copy this pass made holds the body that was already here,
        // which is the writer's. The poll finds it as a document that
        // appeared from nothing and would mark the whole of it as the
        // assistant's — words they wrote, and words they had already
        // read and cleared.
        if case .takeKeepingHeldAs(let copyName) = decision, let document = named,
           let was = held,
           let copyPath = try? LampWritingWorkspaceLayout.documentPath(
               folder: document.folder, name: copyName
           ) {
            WorkspaceDocumentsTakenIn.shared.tookIn(Data(was.utf8), at: copyPath)
        }
        if case .takeKeepingHeldAs = decision, let document = named, let was = held,
           let writingID = await writingID(ofWorkspaceFolder: document.folder) {
            _ = try? LampWritingDocumentReview.carry(
                String(decoding: body, as: UTF8.self), ofDocument: document.name,
                writingID: writingID, from: [was], in: reviewStore
            )
        }
        // The marks are not moved to a body kept as a copy, though they
        // were made of its words.
        //
        // By the time this runs they are no longer this device's alone. A
        // pass takes every download in first and reconciles what both
        // sides changed after, and a review record only the other device
        // changed is a download — so it has already been merged into the
        // record here. Nothing in a merged record says which marks came
        // from which body, and the two bodies are alike by definition, so
        // dividing them would be a guess. Moving the lot would put the
        // other device's marks on this one's copy and leave the body that
        // arrived unmarked everywhere.
        //
        // So the record stays at the document's name, with the body that
        // now stands there. The copy carries none, which loses the marks
        // on a body the writer is about to merge by hand — a smaller
        // wrong than marks that say the wrong person wrote the words.
        noteSynced(path)
    }

    /// Notes a document as the workspace now has it, present or not, as the
    /// last sync's: what a pass put here or took away is not a change this
    /// Mac made. Best effort: a ledger that cannot be written leaves the next
    /// comparison to find it.
    private func noteSynced(_ path: String) {
        guard let document = LampWritingWorkspaceLayout.document(ofPath: path) else { return }
        let workspace = documentStore.rootURL.appendingPathComponent(document.folder, isDirectory: true)
        let file = workspace.appendingPathComponent(document.name)
        var ledger = WorkspaceFileLedger.load(in: workspace)
        // A workspace a pass has just made has no baseline yet, and with
        // none a document removed before the next export would never be
        // seen to go: the first comparison only records what is there.
        if ledger.synced == nil, let files = try? LampWorkspaceSync.workspaceFiles(in: workspace, fileManager: fileManager) {
            ledger.noteChanges(present: files.mapValues(\.modified))
        }
        ledger.noteSynced(
            WorkspaceFileLedger.documentKey(document.name),
            modified: LampFileModification.date(of: file).map(WorkspaceFileLedger.milliseconds)
        )
        try? ledger.save(in: workspace)
    }

    /// What this Mac's edits are kept under when another device changed or
    /// deleted the same document.
    static var deviceName: String { Host.current().localizedName ?? "Mac" }

    private var documentStore: LampWritingDocumentStore {
        LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: library.rootURL, fileManager: fileManager))
    }

    private func removeFile(named filename: String, from directory: URL) throws {
        let url = directory.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    private var deckStore: LampPresentationDeckStore {
        LampPresentationDeckStore(rootURL: library.rootURL)
    }

    private var reviewStore: LampWritingReviewStore {
        LampWritingReviewStore(rootURL: library.rootURL)
    }
}
