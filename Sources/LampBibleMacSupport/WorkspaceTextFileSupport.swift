import CryptoKit
import Foundation
import LampCore
import LampModuleKit

/// The one owner of a writing workspace's tree, core's
/// (`LampWritingWorkspaceFiles`), under the name this app's code calls it.
public typealias WritingWorkspaceFiles = LampWritingWorkspaceFiles

public typealias WorkspaceTextFileSnapshot = LampWorkspaceTextFileSnapshot
public typealias WorkspaceTextFileStore = LampWorkspaceTextFileStore

/// The name a writing's file is shown by. Core's, because the phone names
/// the documents a writing chat links to as the Mac's tabs do.
public typealias WorkspaceDocumentTitle = LampWorkspaceDocumentTitle

/// Stores workspace context as content-addressed, read-only files. Every unique
/// byte sequence is kept once per Lamp library; workspace paths are hard links
/// to that shared object so filenames and directory layout remain user-facing.
public enum WorkspaceContextFileStore {
    private static let agentWorkspacesDirectory = "AgentWorkspaces"
    private static let contextDirectoryName = "context"
    private static let objectDirectoryName = ".ContextObjects"

    /// Adds a file or directory to a workspace's context. An identical top-level
    /// file already in that workspace is reused instead of adding another alias.
    ///
    /// A folder is copied as far as it can be: entries that cannot become
    /// context — symbolic links, aliases to elsewhere, sockets, devices, and
    /// anything unreadable — are reported through `reportingSkipped` by their
    /// path relative to the folder rather than failing the whole add.
    @discardableResult
    @WritingWorkspaceFiles
    public static func addContextItem(
        from sourceURL: URL,
        to workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default,
        reportingSkipped: (String) -> Void = { _ in }
    ) throws -> URL? {
        let contextDirectory = try validatedContextDirectory(
            in: workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        let source = sourceURL.standardizedFileURL
        guard !isContained(source, in: contextDirectory) else { return nil }
        // Names a source still holds though it is not here: let go to the
        // server, or on its way back. The disk shows them free, and a new
        // attachment given one of them would be published over the server's
        // copy on the next pass — overwriting a source with something else,
        // and nobody asked. The top-level name is what is taken, so a new
        // folder cannot land among offloaded files either.
        //
        // Compared without case: on the case-insensitive volume a library
        // usually lives on, `history.pdf` and an offloaded `History.pdf` are
        // one path. Over-reserving on a case-sensitive volume costs a " 2".
        // From a ledger that read: one that would not cannot say which names
        // are taken, and guessing none could put a new file over an
        // offloaded source's only copy.
        guard let ledger = WorkspaceFileLedger.loadIfReadable(in: workspaceURL) else {
            throw WorkspaceFileLedger.UnreadableLedger()
        }
        let reserved = Set(
            ledger.contextActs()
                .filter { $0.value != .leaving }.keys.compactMap {
                    LampPath.components($0).first?.precomposedStringWithCanonicalMapping.lowercased()
                }
        )

        let values = try source.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard values.isSymbolicLink != true else { throw unsafeContextItemError() }

        if values.isRegularFile == true {
            let digest = try contentDigest(of: source)
            if let existing = try topLevelFile(
                withDigest: digest,
                in: contextDirectory,
                fileManager: fileManager
            ) {
                try materialize(
                    existing,
                    withDigest: digest,
                    at: existing,
                    libraryRootURL: libraryRootURL,
                    fileManager: fileManager
                )
                return existing
            }
            let destination = availableDestination(
                named: source.lastPathComponent,
                in: contextDirectory,
                reserving: reserved,
                fileManager: fileManager
            )
            try materialize(
                source,
                withDigest: digest,
                at: destination,
                libraryRootURL: libraryRootURL,
                fileManager: fileManager
            )
            return destination
        }

        guard values.isDirectory == true else { throw unsafeContextItemError() }
        let destination = availableDestination(
            named: source.lastPathComponent,
            in: contextDirectory,
            reserving: reserved,
            fileManager: fileManager
        )
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            try addDirectoryContents(
                from: source,
                to: destination,
                relativePath: "",
                libraryRootURL: libraryRootURL,
                fileManager: fileManager,
                reportingSkipped: reportingSkipped
            )
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
        return destination
    }

    /// Removes a direct child of a workspace's context and prunes shared objects
    /// after their final workspace link disappears.
    @WritingWorkspaceFiles
    public static func removeContextItem(
        at itemURL: URL,
        from workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let contextDirectory = try validatedContextDirectory(
            in: workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        let item = itemURL.standardizedFileURL
        guard let relative = LampPath.relativePath(of: item, under: contextDirectory),
              !relative.unicodeScalars.contains("/"),
              fileManager.fileExists(atPath: item.path) else { return }
        // Resolved, not just string-compared. A nested directory that is a
        // symbolic link out of the workspace can satisfy a prefix check while
        // naming a file somewhere else entirely, and this removes what it
        // names (`decisions/0010`: a pass deals only in ordinary files).
        guard LampPath.relativePath(
            of: item.resolvingSymlinksInPath(), under: contextDirectory.resolvingSymlinksInPath()
        ) != nil else { return }

        // Every source about to go, by its published key, taken *before* the
        // removal while the files are still there to enumerate.
        let keys = publishedKeys(under: item, below: contextDirectory, fileManager: fileManager)
        // Whether it is a folder, asked of the disk before it goes. Asked
        // after, only a cached answer on the URL could say.
        var status = stat()
        let isFolder = lstat(item.path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFDIR
        // And the ledger, read before anything is touched: one that will not
        // read cannot name the offloaded sources under a folder, and a save
        // over it would be refused only after the files were gone and their
        // removals queued.
        guard var ledger = WorkspaceFileLedger.loadIfReadable(in: workspaceURL) else {
            throw WorkspaceFileLedger.UnreadableLedger()
        }
        // A folder holding a source with no copy here is not removed: that
        // would delete the only copy, on the server, which is the one thing
        // this feature never does on a click (`decisions/0022`). Download it
        // first. At the folder's own path too — a folder that has taken an
        // offloaded file's place hides it.
        for (path, act) in ledger.contextActs() where act != .leaving {
            guard path == relative || (isFolder && LampPath.components(path).first == relative) else { continue }
            guard LampWorkspaceSources.isReadableSource(path, in: workspaceURL, fileManager: fileManager)
            else { throw OffloadError.waitsForDownload(relative) }
        }

        let digests = try regularFileDigests(including: item, fileManager: fileManager)
        try fileManager.removeItem(at: item)
        try pruneObjects(
            withDigests: digests,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )

        // **This is the act that means "delete it everywhere".** A source
        // that merely goes missing is not a deletion — the ledger used to
        // infer one from absence, which cannot tell the reader's removal from
        // a file this Mac offloaded or an agent tidying the workspace it runs
        // in (`lamp-bible-core/Documentation/decisions/0018`). So the removal
        // writes it down, and nothing else does.
        //
        // One entry per *file*, not one for the folder: the import checks
        // each source against its own key, so a folder's key alone would
        // leave every file inside it on the other Mac. Every one of them was
        // here — a folder holding anything that was not is refused above.
        let folder = workspaceURL.lastPathComponent
        let members = Set(keys).compactMap { key in
            contextMember(forKey: key, folder: folder).map { (key, $0) }
        }
        guard !members.isEmpty else { return }

        // Queued for the *server* first: until a source became a deletable
        // kind its removal travelled only inside the workspace tree, so every
        // device dropped its copy and the store kept the bytes for ever
        // (`lamp-bible-core/Documentation/decisions/0019`). And first, before
        // the acts are cleared below: the other way round, a crash between the
        // two would leave an offloaded child gone from the list with nothing
        // telling the server, and the lock on where sync points free to lift.
        let now = Date()
        try LampSyncRemovedModules.update(inLibraryAt: libraryRootURL, fileManager: fileManager) { removed in
            for (key, member) in members {
                removed.record(member, at: ledger.recordDeletion(of: key, now: now))
            }
        }
        try ledger.save(in: workspaceURL)
    }

    static func contextMember(forKey key: String, folder: String) -> String? {
        guard let relative = WorkspaceFileLedger.contextPath(forKey: key) else { return nil }
        return try? LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: relative)
    }

    /// The published keys of every regular file at or under `item`.
    ///
    /// Relative to the context directory, which is what a member path and a
    /// ledger key are built from. A link is left out, as the digest walk
    /// leaves one out and for the reason `decisions/0010` gives.
    private static func publishedKeys(
        under item: URL, below contextDirectory: URL, fileManager: FileManager
    ) -> [String] {
        func key(_ url: URL) -> String? {
            guard let relative = LampPath.relativePath(of: url, under: contextDirectory) else { return nil }
            // A tool's output was never published (`decisions/0023`); its
            // removal is not news for the server.
            guard !LampWritingWorkspaceLayout.isToolOutput(relativePath: relative)
            else { return nil }
            return WorkspaceFileLedger.contextKey(relative)
        }
        let values = try? item.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        if values?.isSymbolicLink == true { return [] }
        if values?.isRegularFile == true { return key(item).map { [$0] } ?? [] }
        // A tool's folder itself, or one inside what is removed, is not
        // walked at all: a `node_modules` is thousands of files, and none of
        // them was published.
        guard values?.isDirectory == true,
              !LampWritingWorkspaceLayout.toolFolders.contains(item.lastPathComponent),
              let enumerator = fileManager.enumerator(
                at: item, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
              )
        else { return [] }
        var keys: [String] = []
        for case let file as URL in enumerator {
            guard let child = try? file.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
            ]) else { continue }
            if child.isDirectory == true, child.isSymbolicLink != true,
               LampWritingWorkspaceLayout.toolFolders.contains(file.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            guard child.isRegularFile == true, child.isSymbolicLink != true,
                  let k = key(file)
            else { continue }
            keys.append(k)
        }
        return keys
    }

    /// Drops a source's local copy, keeping the server's.
    ///
    /// The space back is the whole of it: a reader's sources are most of what
    /// a library holds, and on the measured one the six largest PDFs
    /// compressed **1.07×** — a PDF is already deflated, so archiving by
    /// compression reclaims about 7% where this reclaims all of it
    /// (`lamp-bible-core/Documentation/decisions/0018`).
    ///
    /// One source through `offloadSources`, its refusal as an error.
    @WritingWorkspaceFiles
    public static func offloadSource(
        relativePath: String,
        in workspaceURL: URL,
        libraryRootURL: URL,
        observation: ServerObservation,
        server: OffloadServer,
        fileManager: FileManager = .default,
        while shouldContinue: (@Sendable () async -> Bool)? = nil
    ) async throws {
        let result = try await offloadSources(
            [relativePath], in: workspaceURL, libraryRootURL: libraryRootURL,
            observation: observation, server: server, fileManager: fileManager,
            while: shouldContinue
        )
        guard result.offloaded.isEmpty else { return }
        switch result.skipped[relativePath] {
        case .changedSinceUpload: throw OffloadError.changedSinceUpload(relativePath)
        case .untrustedVolume: throw OffloadError.untrustedVolume(relativePath)
        case .wouldLoseWhatNoStoreKeeps: throw OffloadError.wouldLoseWhatNoStoreKeeps(relativePath)
        case .nowHeld: throw OffloadError.notOnTheServer(relativePath)
        case .notOnTheServer, .later: throw OffloadError.notOnTheServer(relativePath)
        case .serverCopyDiffers: throw OffloadError.serverCopyDiffers(relativePath)
        case .couldNotReadTheServer: throw OffloadError.couldNotReadTheServer(relativePath)
        default: throw OffloadError.notAsource(relativePath)
        }
    }

    /// Asks for a source to go back to the server after the next sync.
    ///
    /// Nothing is deleted here. Every offload happens in one place — right
    /// after a sync pass finishes, with that pass's fresh look at the server
    /// and nothing else running — because a button that deleted at any moment
    /// could overlap a pass, a change of server, or a refresh of the lock on
    /// one, and three review rounds kept finding those overlaps one at a time
    /// (owner's decision, `decisions/0021`).
    @WritingWorkspaceFiles
    public static func queueOffload(relativePath: String, in workspaceURL: URL) throws {
        var ledger = WorkspaceFileLedger.load(in: workspaceURL)
        guard LampWorkspaceSources.isReadableSource(relativePath, in: workspaceURL)
        else { throw OffloadError.notAsource(relativePath) }
        // Bound to the file it is about, or not made: a request with no file
        // to bind would go to whatever is put at the path next.
        let file = workspaceURL.appendingPathComponent("context", isDirectory: true)
            .appendingPathComponent(relativePath)
        guard let identity = try? LampFileIdentity(regularFileAt: file)
        else { throw OffloadError.notAsource(relativePath) }
        ledger.noteLeaving(
            WorkspaceFileLedger.contextKey(relativePath),
            file: WorkspaceFileLedger.place(of: identity)
        )
        try ledger.save(in: workspaceURL)
    }

    /// Withdraws a request to offload, before the sync that would carry it out.
    @WritingWorkspaceFiles
    public static func cancelOffload(relativePath: String, in workspaceURL: URL) throws {
        var ledger = WorkspaceFileLedger.load(in: workspaceURL)
        let key = WorkspaceFileLedger.contextKey(relativePath)
        guard ledger.acts[key] == .leaving else { return }
        ledger.forgetAct(key)
        try ledger.save(in: workspaceURL)
    }

    /// Takes a source the server no longer names off the list: the reader's
    /// own act, the only way such a row goes. Nothing on the server or here
    /// is touched; only this Mac's note that it had let the source go.
    @WritingWorkspaceFiles
    public static func forgetSourceNoLongerOnTheServer(
        relativePath: String, in workspaceURL: URL
    ) throws {
        guard var ledger = WorkspaceFileLedger.loadIfReadable(in: workspaceURL) else {
            throw WorkspaceFileLedger.UnreadableLedger()
        }
        let key = WorkspaceFileLedger.normalized(WorkspaceFileLedger.contextKey(relativePath))
        guard ledger.unaccounted.contains(key) else { return }
        ledger.forgetAct(key)
        try ledger.save(in: workspaceURL)
    }

    /// Asks for an offloaded source back.
    ///
    /// Recorded as what the reader did, and that is all: the gather stops
    /// withholding it, so the next pass fetches it, and the pane draws it as
    /// on its way until it arrives. The ask outlives the attempt — a pass
    /// that cannot reach the server leaves something to press again.
    @WritingWorkspaceFiles
    public static func fetchSource(
        relativePath: String,
        in workspaceURL: URL
    ) throws {
        // Not where something stands in its way: it could not land.
        guard !LampWorkspaceSync.destinationIsObstructed(relativePath, inContextOf: workspaceURL) else {
            throw OffloadError.destinationObstructed(relativePath)
        }
        var ledger = WorkspaceFileLedger.load(in: workspaceURL)
        ledger.noteWanted(WorkspaceFileLedger.contextKey(relativePath))
        try ledger.save(in: workspaceURL)
    }

    /// Why one source was left where it was.
    public enum Skipped: String, Sendable {
        /// Not a member on the server, or never uploaded or downloaded by
        /// this Mac: nothing worth reading back yet.
        case notOnTheServer
        /// The server's copy, read just now, is not these bytes — or there is
        /// none. Download would not give these back.
        case serverCopyDiffers
        /// The server's copy could not be read. Nothing is known, so nothing
        /// goes.
        case couldNotReadTheServer
        /// This run has read as much from the server as it may; the rest
        /// wait for the next.
        case later
        /// Another member's path differs from this one only in case. Fetched
        /// back, the two land on one name wherever names fold, and the pass
        /// refuses such a pair — so neither could come back.
        case nameCollides
        /// The bytes here are not the bytes that were uploaded, or they
        /// changed between being checked and being deleted. The next pass
        /// takes the new ones up, and the sweep after that may offload them.
        case changedSinceUpload
        /// Not a plain file under this workspace's context directory.
        case notAsource
        /// The file would not go. Nothing is left recorded, so it is offered
        /// again.
        case couldNotRemove
        /// Somebody opened the writing while the batch was working.
        case nowHeld
        /// The reader withdrew the request while the batch was working.
        case withdrawn
        /// The library is on a volume whose file identities cannot be trusted
        /// to notice a change, so nothing there is offloaded.
        case untrustedVolume
        /// The file carries a resource fork or Finder tags, which no store
        /// keeps.
        case wouldLoseWhatNoStoreKeeps

        /// Whether trying again after another sync could change the answer.
        /// A request to offload a source that will never qualify is dropped,
        /// and said, rather than retried for ever.
        public var isLasting: Bool {
            switch self {
            case .notAsource, .untrustedVolume, .wouldLoseWhatNoStoreKeeps, .nameCollides: true
            case .notOnTheServer, .serverCopyDiffers, .couldNotReadTheServer, .later,
                 .changedSinceUpload, .couldNotRemove, .nowHeld, .withdrawn: false
            }
        }
    }

    /// Puts sources back on the server.
    ///
    /// The one function every offload goes through — the pane's button and
    /// the unattended sweep alike — so neither can be laxer than the other.
    ///
    /// **Checked, then acted on, one file at a time.** Every source is
    /// verified first:
    ///
    /// - a member of the server's manifest as the last pass left it, and
    ///   uploaded or downloaded by this Mac with these bytes — cheap, and only
    ///   to avoid reading back what cannot qualify;
    /// - read through one open, which gives the identity and the digest of
    ///   the same bytes (`VerifiedSource`).
    ///
    /// Then, per file, **the server's copy is read and hashed**, through the
    /// store the sync uses now, and the file goes only if it is these bytes
    /// (`decisions/0022`). That read is the proof; nothing remembered stands
    /// in for it. After it, the only suspension is asking whether the writing
    /// has been opened, and it comes **before** anything is noted. From noting
    /// the offload to unlinking the file nothing suspends, so no other work
    /// on this actor — a pass gathering this workspace — can see between
    /// them. The unlink takes only a `VerifiedSource`, and checks the path
    /// still holds those bytes immediately before it goes.
    @WritingWorkspaceFiles
    public static func offloadSources(
        _ relativePaths: [String],
        in workspaceURL: URL,
        libraryRootURL: URL,
        observation: ServerObservation,
        server: OffloadServer,
        onlyWhileRequested: Bool = false,
        readBudget: Int64 = readBackPerRun,
        fileManager: FileManager = .default,
        while shouldContinue: (@Sendable () async -> Bool)? = nil
    ) async throws -> (offloaded: [String], skipped: [String: Skipped], read: Int64) {
        // The server read from is the one the look was at, reached the same
        // way: otherwise the members say nothing about it.
        guard server.source == observation.source, server.account == observation.account else {
            return ([], Dictionary(relativePaths.map { ($0, Skipped.couldNotReadTheServer) },
                                   uniquingKeysWith: { first, _ in first }), 0)
        }
        guard !relativePaths.isEmpty else { return ([], [:], 0) }
        let contextDirectory = try validatedContextDirectory(
            in: workspaceURL, libraryRootURL: libraryRootURL, fileManager: fileManager
        )
        let folder = workspaceURL.lastPathComponent
        let records = LampSyncFileRecords.load(
            fromLibraryAt: libraryRootURL, fileManager: fileManager
        )

        var ready: [VerifiedSource] = []
        var skipped: [String: Skipped] = [:]
        // Members whose paths fold to the same name.
        let folded = Dictionary(grouping: observation.members) {
            $0.precomposedStringWithCanonicalMapping.lowercased()
        }
        // Asked of the volume once, before any file is read. Off APFS nothing
        // would be offloaded anyway, and on a library kept on exFAT or a share
        // an hourly sweep would otherwise reread every eligible PDF just to
        // refuse it. The per-file answer, from the open descriptor, is still
        // what decides — this only saves reading what it would refuse.
        guard LampSyncIdentityTrust.trustsIdentity(ofVolumeAt: contextDirectory) else {
            for relativePath in relativePaths { skipped[relativePath] = .untrustedVolume }
            return ([], skipped, 0)
        }
        for relativePath in relativePaths {
            guard let path = try? LampWritingWorkspaceLayout.contextPath(
                folder: folder, relativePath: relativePath
            ) else { skipped[relativePath] = .notAsource; continue }
            guard (folded[path.precomposedStringWithCanonicalMapping.lowercased()]?.count ?? 0) <= 1 else {
                skipped[relativePath] = .nameCollides
                continue
            }
            // A member the listing showed with a revision: what Download
            // needs to plan the fetch back (`ServerObservation.listed`).
            guard observation.members.contains(path),
                  observation.listed.contains(path),
                  records.record(path, in: observation.source)?.uploadedDigest != nil
            else {
                skipped[relativePath] = .notOnTheServer
                continue
            }
            guard let verified = VerifiedSource.verify(
                relativePath: relativePath, inContext: contextDirectory
            ) else { skipped[relativePath] = .notAsource; continue }
            // Neither the digest nor any store carries a resource fork or the
            // reader's Finder tags, so the copy on the server is not all of
            // the file and no download could put them back. An attribute that
            // could not even be read counts the same.
            guard !verified.read.hasResourceFork, !verified.read.hasAttributesNoStoreKeeps else {
                skipped[relativePath] = .wouldLoseWhatNoStoreKeeps
                continue
            }
            // The last check before the unlink is of the identity alone, and
            // `decisions/0007` trusts an identity only on APFS: on exFAT, or a
            // share that mirrors the write time into the change time, a file
            // rewritten at the same size with its date put back would pass it.
            guard verified.read.identityIsTrusted else {
                skipped[relativePath] = .untrustedVolume
                continue
            }
            guard !records.changedSinceUpload(
                path, in: observation.source, digest: verified.digest
            ) else { skipped[relativePath] = .changedSinceUpload; continue }
            ready.append(verified)
        }

        var offloaded: [String] = []
        var read: Int64 = 0
        for verified in ready {
            if let shouldContinue, await !shouldContinue() {
                skipped[verified.relativePath] = .nowHeld
                continue
            }
            // The proof: the server's copy, read now, through the store the
            // sync uses, is these bytes. Bounded — the first sweep on a
            // library could otherwise read back all of it at once — and the
            // bound checked before the read, not after. One file larger than
            // the whole allowance may go only as a run's first read, or it
            // never would.
            let size = verified.read.identity.size
            guard read + size <= readBudget || (read == 0 && readBudget >= readBackPerRun) else {
                skipped[verified.relativePath] = .later
                continue
            }
            guard let path = try? LampWritingWorkspaceLayout.contextPath(
                folder: folder, relativePath: verified.relativePath
            ) else { skipped[verified.relativePath] = .notAsource; continue }
            // Charged only for a read that completed: one the server refused
            // every time would otherwise take the whole allowance, run after
            // run, from everything behind it.
            switch await serverCopy(
                of: path, from: server, matches: verified.digest, fileManager: fileManager
            ) {
            case .matches: read += size
            case .differs:
                read += size
                skipped[verified.relativePath] = .serverCopyDiffers
                continue
            case .unreadable:
                skipped[verified.relativePath] = .couldNotReadTheServer
                continue
            }
            // The read suspended: whether the writing was opened, or sync
            // moved, meanwhile is asked again before anything is noted.
            if let shouldContinue, await !shouldContinue() {
                skipped[verified.relativePath] = .nowHeld
                continue
            }
            // Nothing suspends from here to the end of this iteration.
            let key = WorkspaceFileLedger.contextKey(verified.relativePath)
            var ledger = WorkspaceFileLedger.load(in: workspaceURL)
            // Still asked for, read with nothing suspending between this and
            // the note: Keep Here pressed after the batch began, while it was
            // reading the file, must still keep it.
            if onlyWhileRequested, ledger.acts[key] != .leaving {
                skipped[verified.relativePath] = .withdrawn
                continue
            }
            // And still about this file: the request goes with the file it
            // was made about, not with its name.
            let place = WorkspaceFileLedger.place(of: verified.read.identity)
            if onlyWhileRequested, let chosen = ledger.leavingFile[key], chosen != place {
                ledger.forgetAct(key)
                try ledger.save(in: workspaceURL)
                skipped[verified.relativePath] = .withdrawn
                continue
            }
            // The server read suspended. A local copy that no longer answers
            // an outstanding act must not replace it with a fresh offload.
            guard LampWorkspaceSources.isReadableSource(
                verified.relativePath, in: workspaceURL, fileManager: fileManager
            ) else { skipped[verified.relativePath] = .notAsource; continue }
            let baseline = ledger.noteOffloaded(key)
            // What left, so a copy coming back can be told from another one.
            ledger.offloadedDigest[key] = verified.digest
            // Its quarantine goes into the same save as the note, before the
            // file does: the mark is the one thing a download cannot bring
            // back by itself.
            if let mark = quarantineMark(of: verified.file) {
                ledger.quarantine[key] = mark
            }
            try ledger.save(in: workspaceURL)
            do {
                try unlink(verified, libraryRootURL: libraryRootURL, fileManager: fileManager)
                offloaded.append(verified.relativePath)
            } catch {
                // Judged by whether the file is still here, not by the error:
                // the unlink comes before pruning the shared object, so a
                // pruning failure throws over a source that has gone — and
                // forgetting the act then would leave an absent member
                // unwithheld, which the plan reads as a download.
                if LampWorkspaceSources.isReadableSource(
                    verified.relativePath, in: workspaceURL, fileManager: fileManager
                ) {
                    ledger.forgetAct(key, restoring: baseline)
                    // A request the reader made survives a failed unlink,
                    // put back here, before anything else can run, rather
                    // than by the caller afterwards — when Keep Here may
                    // since have been pressed and would be undone.
                    if onlyWhileRequested { ledger.noteLeaving(key, file: place) }
                    try? ledger.save(in: workspaceURL)
                    skipped[verified.relativePath] =
                        error is UnlinkRefusal ? .changedSinceUpload : .couldNotRemove
                } else {
                    offloaded.append(verified.relativePath)
                }
            }
        }
        return (offloaded, skipped, read)
    }

    /// How much one run of offloads reads back from the server, shared by
    /// everything it offloads.
    public static let readBackPerRun: Int64 = 1 << 30

    private enum ServerCopy { case matches, differs, unreadable }

    /// Reads the server's copy of `path` into a scratch file and compares its
    /// digest. Not on this actor's time: nothing here touches a workspace.
    private nonisolated static func serverCopy(
        of path: String, from server: OffloadServer, matches digest: String,
        fileManager: FileManager
    ) async -> ServerCopy {
        let scratch = fileManager.temporaryDirectory
            .appendingPathComponent("lamp-offload-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: scratch) }
        do {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            let copy = scratch.appendingPathComponent("copy")
            guard try await server.fetch(path, copy) else { return .differs }
            return try LampSyncContentRevision.digest(forFileAt: copy) == digest ? .matches : .differs
        } catch {
            return .unreadable
        }
    }

    /// A file's quarantine marker, or nil where it has none.
    private static func quarantineMark(of file: URL) -> String? {
        let size = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(file.path, "com.apple.quarantine", &value, size, 0, XATTR_NOFOLLOW) == size
        else { return nil }
        return String(decoding: value, as: UTF8.self)
    }

    private struct UnlinkRefusal: Error {}

    /// Unlinks a verified source, then prunes the shared object if nothing
    /// else links to it.
    ///
    /// Takes only a `VerifiedSource`. The ordinary removal hashes a path and
    /// then deletes whatever is at it, which put a second read — of a source
    /// that may be 90 MB — after the check that said deleting was safe.
    /// Here the path is asked, without following a link, whether it is still
    /// the file that was read — the whole identity, change time included —
    /// and is unlinked straight after; `unlink(2)` will not remove a folder,
    /// whatever has been put there.
    ///
    /// The change time is what notices a file rewritten at the same size
    /// with its date put back (`decisions/0007`), and nothing else does.
    /// It also moves when a hard-linked twin of the source is unlinked, so
    /// a workspace holding the same file twice offloads one copy now and
    /// the other on the next sweep, read afresh. That costs a pass; ignoring
    /// the change time cost the guard `0007` exists for.
    ///
    /// What is left is the gap between that question and the unlink: no I/O,
    /// microseconds, and only another process of the same user in the
    /// workspace can use it — the bound `decisions/0010` already accepts.
    /// macOS cannot unlink by descriptor, so it is accepted rather than
    /// closed (`decisions/0021`).
    @WritingWorkspaceFiles
    static func unlink(
        _ verified: VerifiedSource,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        try unlinkVerifiedFile(verified)
        try pruneObjects(
            withDigests: [verified.digest], libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    private static func unlinkVerifiedFile(_ verified: VerifiedSource) throws {
        guard verified.isStillInside,
              let now = try? LampFileIdentity(regularFileAt: verified.file),
              now == verified.read.identity
        else { throw UnlinkRefusal() }
        let result = verified.file.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.unlink($0) } ?? -1
        }
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    public enum OffloadError: LocalizedError, Equatable {
        case notOnTheServer(String)
        case notAsource(String)
        case changedSinceUpload(String)
        case untrustedVolume(String)
        case waitsForDownload(String)
        case destinationObstructed(String)
        case serverCopyDiffers(String)
        case couldNotReadTheServer(String)
        case wouldLoseWhatNoStoreKeeps(String)

        public var errorDescription: String? {
            switch self {
            case .notOnTheServer(let name):
                "“\(name)” has not finished syncing yet, so keeping it here is the only copy."
            case .notAsource(let name):
                "“\(name)” is not a file this writing holds as a source."
            case .changedSinceUpload(let name):
                "“\(name)” has changed since it was synced, so it goes up on the next sync first."
            case .wouldLoseWhatNoStoreKeeps(let name):
                "“\(name)” has Finder tags or a resource fork, which the server can't keep, so Lamp keeps it here."
            case .destinationObstructed(let name):
                "Something is where “\(name)” would come back. Move it aside, then download the source."
            case .waitsForDownload(let name):
                "“\(name)” holds sources that are only on the server. Download them first, then remove it."
            case .serverCopyDiffers(let name):
                "The server's copy of “\(name)” is not the one on this Mac, so Lamp keeps it here."
            case .couldNotReadTheServer(let name):
                "Lamp couldn't read the server's copy of “\(name)” to check it, so it stays on this Mac."
            case .untrustedVolume(let name):
                "“\(name)” is on a disk that can't reliably tell whether a file has changed, so Lamp keeps it here rather than risk deleting edits the server doesn't have."
            }
        }
    }

    /// A source may change while the engine waits for the workspace owner.
    /// Even identical bytes can be a new attachment after a local removal.
    @WritingWorkspaceFiles
    public static func removeDeletedSource(
        relativePath: String, expecting digest: String?, attachment: LampSyncSourceAttachment?,
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let key = WorkspaceFileLedger.contextKey(relativePath)
        guard let context = try? validatedContextDirectory(
            in: workspaceURL, libraryRootURL: libraryRootURL, fileManager: fileManager
        ) else { throw LampSyncBundlePass.ChangedDuringPass() }
        let file = context.appendingPathComponent(relativePath)
        try beforeContextRemoval?(file)
        // An unreadable ledger stays untouched. A readable ledger can
        // disprove the gather even when the bytes still match.
        let ledger = WorkspaceFileLedger.loadIfReadable(in: workspaceURL)
        let inventoried = ledger.map { $0.synced?[key] != nil } ?? true
        let current = ledger.map {
            LampSyncSourceAttachment(presentSince: $0.presentSince[key], arrivedAt: $0.arrivedAt[key])
        } ?? attachment
        var removed: String?
        try LampWritingDocumentStore.consolidate(at: file) {
            let live = Result<VerifiedSource?, Error> {
                guard try LampWritingDocumentStore.openedFileIsPresent(at: file, in: workspaceURL) else { return nil }
                guard let verified = VerifiedSource.verify(relativePath: relativePath, inContext: context)
                else { throw LampSyncBundlePass.ChangedDuringPass() }
                return verified
            }
            switch LampWorkspaceSources.sourceRemoval(
                expected: digest, gathered: attachment, current: current,
                inventoried: inventoried, live: live.map { $0?.digest }
            ) {
            case .absent: return
            case .changed: throw LampSyncBundlePass.ChangedDuringPass()
            case .remove:
                guard let verified = try live.get() else { throw LampSyncBundlePass.ChangedDuringPass() }
                // A failed lookup or publication read cannot settle the
                // removal. Preserve an error from the unlink itself.
                var unlinking = false
                do {
                    let publication = try LampWritingDocumentStore.removeDownloaded(at: file, unlinkSource: { bytes in
                        if !verified.read.identityIsTrusted || afterSourceRehash != nil {
                            guard LampSyncContentRevision.digest(for: bytes) == verified.digest
                            else { throw UnlinkRefusal() }
                            try afterSourceRehash?(file)
                        }
                        unlinking = true
                        try unlinkVerifiedFile(verified)
                    }, ifDeleted: { _ in true })
                    if publication != nil {
                        removed = verified.digest
                    } else if try LampWritingDocumentStore.openedFileIsPresent(at: file, in: workspaceURL) {
                        throw LampSyncBundlePass.ChangedDuringPass()
                    }
                } catch is UnlinkRefusal {
                    throw LampSyncBundlePass.ChangedDuringPass()
                } catch where !unlinking {
                    throw LampSyncBundlePass.ChangedDuringPass()
                }
            }
        }
        if var ledger {
            ledger.forgetAct(key)
            ledger.noteSynced(key, modified: nil)
            try ledger.save(in: workspaceURL)
        }
        if let removed {
            try pruneObjects(withDigests: [removed], libraryRootURL: libraryRootURL, fileManager: fileManager)
        }
    }

    @TaskLocal static var afterSourceRehash: (@WritingWorkspaceFiles @Sendable (URL) throws -> Void)?
    @TaskLocal static var beforeContextRemoval: (@WritingWorkspaceFiles @Sendable (URL) throws -> Void)?

    @WritingWorkspaceFiles
    static func removeSyncedContextFile(
        at fileURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default,
        ifDeleted: (Int64) -> Bool = { _ in true }
    ) throws {
        try beforeContextRemoval?(fileURL)
        guard let removed = try LampWritingDocumentStore.removeDownloaded(
            at: fileURL, fileManager: fileManager, ifDeleted: ifDeleted
        )?.before.data else { return }
        try pruneObjects(
            withDigests: [LampSyncContentRevision.digest(for: removed)],
            libraryRootURL: libraryRootURL, fileManager: fileManager
        )
    }

    /// Replaces standalone context files (for example, files restored from sync)
    /// with links to the library-wide content-addressed object store.
    @WritingWorkspaceFiles
    public static func consolidate(
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let contextDirectory = try validatedContextDirectory(
            in: workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        guard fileManager.fileExists(atPath: contextDirectory.path),
              let enumerator = fileManager.enumerator(
                at: contextDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
                options: []
              ) else { return }

        let acts = WorkspaceFileLedger.load(in: workspaceURL).contextActs()
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true ||
                (values.isDirectory == true && LampWritingWorkspaceLayout.toolFolders.contains(file.lastPathComponent)) {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            // Leave a blocked copy for the writer to recover in Context.
            if !acts.isEmpty, let path = LampPath.relativePath(of: file, under: contextDirectory),
               let act = acts[path], act != .leaving, !fileManager.isReadableFile(atPath: file.path) {
                continue
            }
            try LampWritingDocumentStore.consolidate(at: file) {
                try materialize(
                    file, withDigest: contentDigest(of: file), at: file,
                    libraryRootURL: libraryRootURL, fileManager: fileManager
                )
            }
        }
    }

    private static func validatedContextDirectory(
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let devotionalRoot = LampWritingWorkspace.root(
            libraryRootURL: libraryRootURL.standardizedFileURL, fileManager: fileManager
        ).standardizedFileURL
        let workspace = workspaceURL.standardizedFileURL
        guard workspace.deletingLastPathComponent() == devotionalRoot,
              !workspace.lastPathComponent.isEmpty,
              workspace.lastPathComponent != ".",
              workspace.lastPathComponent != ".." else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Context can only be stored in a Lamp writing workspace.",
            ])
        }

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: workspace.path, isDirectory: &isDirectory) {
            let values = try workspace.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard isDirectory.boolValue, values.isSymbolicLink != true else {
                throw unsafeContextItemError()
            }
        } else {
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        }

        let context = workspace.appendingPathComponent(contextDirectoryName, isDirectory: true)
        if fileManager.fileExists(atPath: context.path, isDirectory: &isDirectory) {
            let values = try context.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard isDirectory.boolValue, values.isSymbolicLink != true else {
                throw unsafeContextItemError()
            }
        } else {
            try fileManager.createDirectory(at: context, withIntermediateDirectories: false)
        }
        return context.standardizedFileURL
    }

    /// Copies one level of a chosen folder. A folder picked from Finder routinely
    /// holds entries that must not become context — symbolic links, aliases,
    /// cloud placeholders, unreadable files — and dropping the whole folder over
    /// one of them is worse than adding the rest and saying what was left out.
    private static func addDirectoryContents(
        from source: URL,
        to destination: URL,
        relativePath: String,
        libraryRootURL: URL,
        fileManager: FileManager,
        reportingSkipped: (String) -> Void
    ) throws {
        let children = try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            ],
            options: []
        )
        for child in children {
            let childPath = relativePath.isEmpty
                ? child.lastPathComponent
                : relativePath + "/" + child.lastPathComponent
            guard let values = try? child.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            ]), values.isSymbolicLink != true else {
                reportingSkipped(childPath)
                continue
            }
            let childDestination = destination.appendingPathComponent(child.lastPathComponent)
            do {
                if values.isDirectory == true {
                    try fileManager.createDirectory(
                        at: childDestination,
                        withIntermediateDirectories: false
                    )
                    try addDirectoryContents(
                        from: child,
                        to: childDestination,
                        relativePath: childPath,
                        libraryRootURL: libraryRootURL,
                        fileManager: fileManager,
                        reportingSkipped: reportingSkipped
                    )
                } else if values.isRegularFile == true {
                    try materialize(
                        child,
                        withDigest: contentDigest(of: child),
                        at: childDestination,
                        libraryRootURL: libraryRootURL,
                        fileManager: fileManager
                    )
                } else {
                    reportingSkipped(childPath)
                }
            } catch {
                // An unreadable or unsupported entry loses only itself.
                try? fileManager.removeItem(at: childDestination)
                reportingSkipped(childPath)
            }
        }
    }

    private static func materialize(
        _ source: URL,
        withDigest digest: String,
        at destination: URL,
        libraryRootURL: URL,
        fileManager: FileManager
    ) throws {
        let object = try ensureObject(
            for: source,
            digest: digest,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        if source.standardizedFileURL == destination.standardizedFileURL,
           try isSameFile(source, object, fileManager: fileManager) {
            return
        }

        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".lamp-context-\(UUID().uuidString)")
        do {
            try fileManager.linkItem(at: object, to: temporary)
            if source.standardizedFileURL == destination.standardizedFileURL {
                // Consolidation never exposes an absent file, even on failure.
                guard rename(temporary.path, destination.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                return
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            if source.standardizedFileURL != destination.standardizedFileURL,
               !fileManager.fileExists(atPath: destination.path) {
                // A different filesystem may not support hard links. Keep the
                // context usable, even though this individual path cannot share storage.
                try fileManager.copyItem(at: object, to: destination)
                try makeReadOnly(destination, fileManager: fileManager)
            } else if source.standardizedFileURL == destination.standardizedFileURL {
                // Consolidation is best-effort when a filesystem cannot hard-link.
                return
            } else {
                throw error
            }
        }
    }

    private static func ensureObject(
        for source: URL,
        digest: String,
        libraryRootURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let directory = objectDirectory(in: libraryRootURL)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let object = directory.appendingPathComponent(digest)
        if fileManager.fileExists(atPath: object.path) {
            guard try contentDigest(of: object) == digest else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [
                    NSLocalizedDescriptionKey: "A shared context object failed its integrity check.",
                ])
            }
            try makeReadOnly(object, fileManager: fileManager)
            return object
        }

        let temporary = directory.appendingPathComponent(".\(digest)-\(UUID().uuidString)")
        do {
            try fileManager.copyItem(at: source, to: temporary)
            guard try contentDigest(of: temporary) == digest else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try makeReadOnly(temporary, fileManager: fileManager)
            do {
                try fileManager.moveItem(at: temporary, to: object)
            } catch where fileManager.fileExists(atPath: object.path) {
                try? fileManager.removeItem(at: temporary)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return object
    }

    private static func topLevelFile(
        withDigest digest: String,
        in contextDirectory: URL,
        fileManager: FileManager
    ) throws -> URL? {
        for candidate in try fileManager.contentsOfDirectory(
            at: contextDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) {
            let values = try candidate.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ])
            if values.isRegularFile == true,
               values.isSymbolicLink != true,
               try contentDigest(of: candidate) == digest {
                return candidate
            }
        }
        return nil
    }

    private static func regularFileDigests(
        including item: URL,
        fileManager: FileManager
    ) throws -> Set<String> {
        let values = try item.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard values.isSymbolicLink != true else { return [] }
        if values.isRegularFile == true { return [try contentDigest(of: item)] }
        guard values.isDirectory == true,
              let enumerator = fileManager.enumerator(
                at: item,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              ) else { return [] }
        var digests: Set<String> = []
        for case let file as URL in enumerator {
            let childValues = try file.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ])
            if childValues.isSymbolicLink == true {
                enumerator.skipDescendants()
            } else if childValues.isRegularFile == true {
                digests.insert(try contentDigest(of: file))
            }
        }
        return digests
    }

    private static func pruneObjects(
        withDigests digests: Set<String>,
        libraryRootURL: URL,
        fileManager: FileManager
    ) throws {
        let directory = objectDirectory(in: libraryRootURL)
        for digest in digests {
            let object = directory.appendingPathComponent(digest)
            guard fileManager.fileExists(atPath: object.path) else { continue }
            let attributes = try fileManager.attributesOfItem(atPath: object.path)
            let referenceCount = (attributes[.referenceCount] as? NSNumber)?.intValue ?? 2
            if referenceCount <= 1 {
                try fileManager.removeItem(at: object)
            }
        }
    }

    private static func objectDirectory(in libraryRootURL: URL) -> URL {
        libraryRootURL.standardizedFileURL
            .appendingPathComponent(agentWorkspacesDirectory, isDirectory: true)
            .appendingPathComponent(objectDirectoryName, isDirectory: true)
    }

    private static func contentDigest(of file: URL) throws -> String {
        let data = try Data(contentsOf: file, options: [.mappedIfSafe])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isSameFile(
        _ lhs: URL,
        _ rhs: URL,
        fileManager: FileManager
    ) throws -> Bool {
        let left = try fileManager.attributesOfItem(atPath: lhs.path)
        let right = try fileManager.attributesOfItem(atPath: rhs.path)
        return (left[.systemNumber] as? NSNumber) == (right[.systemNumber] as? NSNumber)
            && (left[.systemFileNumber] as? NSNumber) == (right[.systemFileNumber] as? NSNumber)
    }

    private static func makeReadOnly(_ file: URL, fileManager: FileManager) throws {
        try fileManager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
    }

    private static func availableDestination(
        named name: String,
        in directory: URL,
        reserving reserved: Set<String> = [],
        fileManager: FileManager
    ) -> URL {
        func isTaken(_ candidate: URL) -> Bool {
            fileManager.fileExists(atPath: candidate.path)
                || reserved.contains(
                    candidate.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
                )
        }
        let proposed = directory.appendingPathComponent(name)
        guard isTaken(proposed) else { return proposed }
        let source = URL(fileURLWithPath: name)
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !isTaken(candidate) { return candidate }
            index += 1
        }
    }

    private static func isContained(_ item: URL, in directory: URL) -> Bool {
        item.path.utf8.elementsEqual(directory.path.utf8) || LampPath.relativePath(of: item, under: directory) != nil
    }

    private static func unsafeContextItemError() -> CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [
            NSLocalizedDescriptionKey: "Context items must be regular files or directories without symbolic links.",
        ])
    }
}
