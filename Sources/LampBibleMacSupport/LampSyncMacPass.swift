import Foundation
import LampCore
import LampModuleKit
import os

/// One Design B pass over this Mac's library, from reading its records to
/// recording what the pass did: the gather of everything it holds, the
/// engine's run, and the settings, ledgers and records around it.
///
/// Lifted out of `LibrarySyncController`, which supplies what it holds as
/// inputs — its defaults, whether workspace files sync this pass, the
/// account, the digests it keeps — and applies what comes back: status,
/// reports, the reading state and the notifications are still its own. On
/// the main actor, as the controller is, so the pass runs where it always
/// has.
@MainActor
public struct LampSyncMacPass {
    /// What the pass did, for the controller to show and keep.
    public struct Result {
        public let outcome: LampSyncBundlePass.Outcome
        public let gaps: [LampSyncLocalFiles.Unreadable]
        public let skippedHighlightSets: [String]
        public let manifest: LampSyncLibraryManifest
        /// The shared preferences' merge, when the pass planned settings, so
        /// the disputed ones can be shown.
        public let preferences: LampSharedPreferenceLedger.Merge?
    }

    let library: LampLibrary
    let store: any LampSyncRemoteStore
    let source: String
    let preferenceSource: String
    let workspace: URL
    let defaults: UserDefaults
    let fileManager: FileManager
    /// Read once, where the pass starts.
    let syncsWorkspaceFiles: Bool
    /// The account this pass's store was built with.
    let account: String
    /// Nil where the library's filesystem keeps no identity worth trusting.
    let digests: LampSyncDigestCache?
    /// Told what the gather saw of the server as soon as it is known, and
    /// again as the pass leaves it: what runs after a pass, an offload
    /// among them, judges against it, even when the pass fails later.
    let observe: (ServerObservation) -> Void

    public init(
        library: LampLibrary,
        store: any LampSyncRemoteStore,
        source: String,
        preferenceSource: String,
        workspace: URL,
        defaults: UserDefaults,
        fileManager: FileManager,
        syncsWorkspaceFiles: Bool,
        account: String,
        digests: LampSyncDigestCache?,
        observe: @escaping (ServerObservation) -> Void
    ) {
        self.library = library
        self.store = store
        self.source = source
        self.preferenceSource = preferenceSource
        self.workspace = workspace
        self.defaults = defaults
        self.fileManager = fileManager
        self.syncsWorkspaceFiles = syncsWorkspaceFiles
        self.account = account
        self.digests = digests
        self.observe = observe
    }

    /// Kept by the system log, under the controller's own subsystem and
    /// category, so a pass's lines read as they always have.
    private nonisolated static let log = Logger(subsystem: "com.neus.Lamp-Bible.macOS", category: "sync")

    /// Core's lines, in this log: the message public, the detail private.
    nonisolated static let coreLog: LampSyncLog = { level, message, detail in
        let type: OSLogType = switch level {
        case .info: .info
        case .notice: .default
        case .warning: .error
        }
        if let detail {
            log.log(level: type, "\(message, privacy: .public) (\(detail, privacy: .private))")
        } else {
            log.log(level: type, "\(message, privacy: .public)")
        }
    }

    /// The highlight set mapping as an older Mac kept it in its defaults.
    private static let iOSHighlightModuleIDsBySetKey = "sync.webdav.iosHighlightModuleIDsBySet"

    public func run() async throws -> Result {
        // The records are read and written away from the main thread. A
        // library's records name every file it has synced, and decoding them
        // (each path brought to the current layout as it is read) held the
        // main thread 20 ms and more, at the start of every pass, and writing
        // them again at its end: a pass follows each autosave, while the
        // writer is typing. Only the pass writes them, one pass at a time
        // (`saveRecords`).
        let recordsRoot = library.rootURL
        let recordsFiles = fileManager
        var records = await Task.detached {
            LampSyncFileRecords.load(fromLibraryAt: recordsRoot, fileManager: recordsFiles)
        }.value
        // The mapping used to live in UserDefaults alone. Seeded rather than
        // read, so a Mac that has synced before does not mint fresh module
        // IDs and publish a second module for every highlight set it has.
        records.seedHighlightModuleIDs(
            defaults.dictionary(forKey: Self.iOSHighlightModuleIDsBySetKey) as? [String: String]
                ?? [:],
            in: source
        )

        let exports = workspace.appendingPathComponent("Exports", isDirectory: true)
        let staging = workspace.appendingPathComponent("Staging", isDirectory: true)
        let settings = LampSyncBundleSettings(
            defaults: defaults, libraryRoot: library.rootURL,
            source: preferenceSource, fileManager: fileManager
        )
        // What the pass learns while installing, which it cannot write to the
        // records itself: the pass holds those exclusively while it runs.
        let learned = LampSyncLibrarySide.Learned()
        // Copied out before the pass, which holds `records` exclusively while
        // it runs. Inverted for the pass: a tombstone names a module path and
        // deleting the set behind it needs the set's own ID.
        let highlightModuleIDs = records.highlightModuleIDs(in: source)
        // And what each file was last agreed as, for the same reason: a
        // skill file's save time is judged against it.
        let agreedAtStart = records
        // Built from the sets that *exist*, not from the whole mapping.
        //
        // `forget(path:)` clears a file's record and leaves the set mapping
        // alone, so a set deleted here leaves its entry behind — and the
        // phone names a new set on the same translation `<translation>-
        // highlights` again, so the same module ID comes back pointing at a
        // different set. Inverting the whole mapping then resolves that module
        // ID to whichever entry Dictionary happened to yield first, which is
        // unordered and seeded per process: the same library would delete the
        // right set on one run and silently delete nothing on the next.
        let setIDsByModule = LampSyncHighlightModules.setIDsByModule(
            highlightModuleIDs,
            existingSetIDs: try await library.highlightSets().map(\.id)
        )
        let passLibrary = LampSyncLibrarySide(
            library: library, workspace: staging, fileManager: fileManager, learned: learned,
            highlightSetIDsByModule: setIDsByModule,
            participant: LampSyncWorkspaceParticipant(libraryRoot: library.rootURL, fileManager: fileManager),
            log: Self.coreLog
        ) { path in
            guard let file = try await store.read(path: path) else {
                throw LibrarySyncError.incompleteRemoteImport([path])
            }
            return file.data
        }

        // What `receiving` prepared against. A contribution is computed from
        // the bundle as read — the preference merge in particular — so
        // applying it to a newer one would publish a decision made about
        // something else, and quietly drop whatever the other device wrote.
        var preparedFrom: LampSyncSettingsBundle?

        var plannedSettings: LampSyncBundleSettings.Planned?
        var ledgers: LampSyncBundleLedgers.Contribution?
        var manifest = LampSyncLibraryManifest()
        var gaps: [LampSyncLocalFiles.Unreadable] = []
        var skippedHighlightSets: [String] = []
        // What the gather saw of the server, handed to `observe` as soon as
        // it is known, and again as the pass leaves the server.
        var observation: ServerObservation?
        // When each deletion the pass was handed was made, for forgetting
        // only those, not one made again while it ran.
        var carriedDeletions: [String: Int64] = [:]

        // What the server sent, when it sent something unusable.
        //
        // Both requests, labelled, because they can disagree: the read that
        // failed used the **GET's** ETag, while a PROPFIND is a different
        // request and some WebDAV servers answer only one of them. Reporting
        // the PROPFIND alone could show a perfectly good value for a GET that
        // carried none, and send the next day's work in the wrong direction.
        func reportingWeakRevision<T>(_ work: () async throws -> T) async throws -> T {
            do {
                return try await work()
            } catch LampSyncSettingsStore.StoreError.unversioned {
                let path = LampSyncFolderLayout.bundlePath
                let onGet = try? await store.read(path: path)?.revision
                let onPropfind = try? await store.revision(path: path)
                func shown(_ revision: String??) -> String {
                    guard let revision, let revision else { return "none" }
                    return "“\(revision)”"
                }
                throw LibrarySyncError.weakBundleETag(
                    "GET \(shown(onGet)), PROPFIND \(shown(onPropfind))"
                )
            }
        }

        let outcome: LampSyncBundlePass.Outcome
        do {
        outcome = try await reportingWeakRevision {
            try await LampSyncBundlePass(
            store: store, library: passLibrary, source: source
        ).run(
            gathering: {
                let gathered = try await self.gather(
                    library: library, store: store, source: source,
                    exports: exports, staging: staging,
                    highlightModuleIDs: highlightModuleIDs, manifest: manifest,
                    agreed: agreedAtStart,
                    passLibrary: passLibrary, learned: learned
                )
                gaps = gathered.gaps
                skippedHighlightSets = gathered.skippedHighlightSets
                observation = gathered.observation
                carriedDeletions = gathered.gathered.deletedLocally
                return gathered.gathered
            },
            records: &records,
            mergingVersion: { bundle, version in try bundle.merge(version: version.bundle) },
            // Off, the Mac-only part of the workspaces is what the phone has
            // always treated it as: nothing uploaded, fetched, tombstoned or
            // reaped, and what is on the server left as it is (`decisions/0024`).
            plannedKinds: { [workspaceFiles = syncsWorkspaceFiles] kind in
                kind != .workspaceFile || workspaceFiles
            },
            receiving: { snapshot in
                let bundle = snapshot.bundle
                manifest = bundle.manifest
                preparedFrom = bundle
                plannedSettings = try settings.receive(bundle)
                let root = library.rootURL
                let fileManager = self.fileManager
                try await LampSyncBundleLedgers.apply(
                    bundle, to: library, fileManager: fileManager,
                    afterRemovingDecks: {
                        try? LampPresentationDeckSync.pruneUnreferencedAssets(in: root, fileManager: fileManager)
                    }
                )
                // Read after applying, so what goes back up includes what was
                // just taken in, and read here because the update's change
                // cannot await.
                ledgers = try await LampSyncBundleLedgers.prepareContribution(
                    from: library, fileManager: self.fileManager
                )
            },
            contributing: { bundle in
                guard bundle == preparedFrom else {
                    // Another device wrote between the read and this write.
                    // The pass takes it from the top rather than publishing a
                    // merge decided against a bundle that has moved on.
                    throw LampSyncBundlePass.PrepareAgain()
                }
                if let plannedSettings {
                    try settings.contribute(plannedSettings, to: &bundle)
                }
                try ledgers?.apply(to: &bundle)
            }
        )
        }
        } catch {
            // Kept even so: a pass that stopped after writing files leaves
            // their revisions in `records`, unrecorded in the manifest, and
            // the next pass records them. Lost, a copy this Mac sent and then
            // deleted reads as one someone else put back, and comes back.
            try? await Self.saveRecords(records, inLibraryAt: recordsRoot, fileManager: recordsFiles)
            throw error
        }

        // A highlight set's module ID lives only in the module on the server,
        // so a set stays unpublished until a pass has read one.
        for (setID, moduleID) in learned.highlightModuleIDsBySet {
            records.setHighlightModuleID(moduleID, forSet: setID, in: source)
        }
        try await Self.saveRecords(records, inLibraryAt: recordsRoot, fileManager: recordsFiles)
        // The manifest carries these now, so this Mac need not. `tombstoned`
        // is what the manifest took, not what the plan asked for, which
        // matters here more than anywhere: this Mac's deletions come from the
        // deck ledger and the personal ledger, which keep their records for
        // ever, so it asks for the same tombstones on every pass. Keyed on
        // the ask, and writing regardless, this dated a file
        // `LampSyncLocalWork` reads — so the Mac saw work to publish every
        // time it published, and synced every six seconds for as long as it
        // was open. `forget` writes only where the record moved as well.
        // `settled` too: deletions the manifest already carried, from a pass
        // that stopped before forgetting them, with a copy written since put
        // back. Kept, each would plan its path as deleted here for good.
        try LampSyncRemovedModules.forget(
            outcome.tombstoned + outcome.settled, carried: carriedDeletions,
            inLibraryAt: library.rootURL, fileManager: fileManager
        )
        if let plannedSettings {
            try settings.remember(plannedSettings)
        }
        // Membership as the pass leaves the server, not as it found it. An
        // update that retried against another device's deletion finishes
        // with that deletion in, and reconciling against the opening manifest
        // would leave its source drawn as "On the server". The listing stays
        // the gather's: revisions are what was seen, not what was written.
        if let written = outcome.written?.bundle, let opened = observation {
            observe(opened.with(
                members: Set(written.manifest.members.map(\.path)),
                deleted: Set(written.manifest.tombstones.map(\.path))
            ))
        }
        return Result(
            outcome: outcome, gaps: gaps, skippedHighlightSets: skippedHighlightSets,
            manifest: manifest, preferences: plannedSettings?.merge
        )
    }

    private struct GatheredLibrary {
        var gathered = LampSyncBundlePass.Gathered()
        var gaps: [LampSyncLocalFiles.Unreadable] = []
        var skippedHighlightSets: [String] = []
        var observation: ServerObservation?
    }

    /// Everything this Mac holds, as remote paths with digests.
    ///
    /// Every kind the archive used to carry has a home here: the installed
    /// modules, the three editable collections, the files a writing embeds,
    /// the pictures a book or a commentary shows, the decks and their images, and the
    /// workspaces. A kind left out would simply stop syncing, quietly, so
    /// this is the list to check against the layout when one is added.
    private func gather(
        library: LampLibrary,
        store: any LampSyncRemoteStore,
        source: String,
        exports: URL,
        staging: URL,
        highlightModuleIDs: [String: String],
        manifest: LampSyncLibraryManifest,
        agreed: LampSyncFileRecords,
        passLibrary: LampSyncLibrarySide,
        learned: LampSyncLibrarySide.Learned
    ) async throws -> GatheredLibrary {
        var result = GatheredLibrary()
        var candidates: [LampSyncLocalFiles.Candidate] = []

        let modules = try await library.installedModuleFiles()
        let placed = LampSyncLocalFiles.installedModules(modules)
        candidates += placed.candidates
        result.gaps += placed.unplaceable

        // A set's module ID exists only inside the module it was published
        // under, so a Mac that has not recorded one asks the server before
        // concluding anything. Learning it only when a module was *installed*
        // left a set whose bytes this Mac already had waiting for ever.
        var moduleIDs = highlightModuleIDs
        let sets = try await library.highlightSets()
        if sets.contains(where: { moduleIDs[$0.id] == nil }) {
            let onServer = try await LampSyncHighlightModules.discover(in: store)
            // What is recorded wins: it is this Mac's own history with this
            // source, and discovery is only filling gaps.
            moduleIDs.merge(onServer) { recorded, _ in recorded }
            for (setID, moduleID) in onServer { learned.note(setID: setID, moduleID: moduleID) }

            // Anything still unknown is a set no module on the server claims,
            // which is the one case where minting an ID is right rather than
            // the way a library ends up holding the same highlights twice.
            // Avoiding every module ID already spoken for — discovered on the
            // server or recorded here for another set — and each one minted
            // just now, so two unclaimed sets cannot land on one file either.
            var taken = Set(moduleIDs.values)
            for set in sets where moduleIDs[set.id] == nil {
                let minted = LampSyncHighlightModules.mintedModuleID(
                    forSet: set.id, avoiding: taken
                )
                taken.insert(minted)
                moduleIDs[set.id] = minted
                learned.note(setID: set.id, moduleID: minted)
            }
        }

        let collections = try await passLibrary.editableCollections { setID in
            moduleIDs[setID]
        }
        candidates += collections.candidates
        result.skippedHighlightSets = collections.skipped

        // An editable collection is merged *into* the library rather than
        // kept as a file, so a member of one of these kinds may leave no file
        // at its path — and a member with no local copy is downloaded, every
        // pass, for ever. The content is in the library; it simply is not a
        // file. Only for paths this Mac has actually installed, which is what
        // makes it true rather than convenient: core ignores a claim with no
        // recorded install behind it.
        //
        // Two ways a path lands here. A highlight set with nothing in it
        // exports to nothing — the bug this started as. And a notes or
        // writings module that is not this Mac's own: `install` merges every
        // module of those kinds into this Mac's collection, so an imported
        // one leaves nothing of its own behind. Only highlights were covered
        // at first, which left the second as the same loop waiting for
        // somebody to publish a second notes module.
        let produced = Set(candidates.map(\.path))
        for member in manifest.members
        where member.kind.map(LampSyncLibrarySide.mergedIntoTheLibrary.contains) == true
            && !produced.contains(member.path) {
            result.gathered.heldWithoutAFile.insert(member.path)
        }

        let writings = try await library.personalDevotionals()
        // The media the manifest already names. Disk discovery may only
        // answer for one of these: a file at a path nobody names would be
        // uploaded, and a writing deleted before its first sync leaves its
        // pictures on disk — publishing those would send the reader
        // something they deleted.
        let mediaMembers = Set(
            manifest.members.lazy
                .filter { $0.kind?.isMedia == true }
                .map(\.path)
        )
        let media = LampSyncLocalFiles.devotionalMedia(
            for: writings,
            remoteModuleID: LampSyncLibrarySide.remoteWritingModuleID,
            inLibraryAt: library.rootURL,
            members: mediaMembers,
            fileManager: fileManager
        )
        candidates += media.candidates

        // A note's pictures, for the notes that have any.
        let notesWithMedia = try await library.personalNotesWithMedia()
        let notePictures = LampSyncLocalFiles.noteMedia(
            for: notesWithMedia,
            remoteModuleID: LampSyncLibrarySide.remoteNotesModuleID,
            inLibraryAt: library.rootURL,
            members: mediaMembers,
            fileManager: fileManager
        )
        candidates += notePictures.candidates
        result.gaps += LampSyncLocalFiles.unresolved(
            notePictures.missing, candidates: notePictures.candidates, manifest: manifest
        )

        // A notes module's pictures, which are not inside its .lamp either.
        let notesModulePictures = LampSyncLocalFiles.noteModuleMedia(
            for: try await library.noteModuleMediaFilenames(),
            inLibraryAt: library.rootURL,
            fileManager: fileManager
        )
        candidates += notesModulePictures.candidates
        // Said rather than swallowed, as a writing's are: a picture a note
        // refers to and the library does not hold is published as a
        // reference to bytes that were never sent, and the other device has
        // no way to find out.
        result.gaps += LampSyncLocalFiles.unresolved(
            notesModulePictures.missing,
            candidates: notesModulePictures.candidates, manifest: manifest
        )

        // A book's pictures, for the books in the library and any the
        // manifest already names — the gate that keeps a picture belonging to
        // something else from going up as a book's.
        // Every module this Mac knows of another kind, not just those with a
        // file to publish: one whose file has gone is still read from its
        // database, and still keeps pictures under its ID.
        let modulesHere = try await library.installedModules()
        // These two walk the media folders, and are worked out away from the
        // main thread: there they held it 30 to 60 ms in a pass, measured,
        // and a pass follows each autosave while the writer is typing. A
        // commentary installed while they run is not in this pass's
        // placement, as it was not when they ran on the main thread: the
        // library installs on its own actor either way, and the next pass's
        // placement has it.
        let books = Set(modules.filter { $0.module.kind == .book }.map(\.module.id))
        let otherModules = Set(modulesHere.filter { $0.kind != .book }.map(\.id))
        let commentariesHere = modulesHere.filter { $0.kind == .commentary }.map(\.id)
        let commentariesWithFiles = Set(modules.filter { $0.module.kind == .commentary }.map(\.module.id))
        let remotePaths = manifest.members.map(\.path)
        let mediaRoot = library.rootURL
        let mediaFiles = self.fileManager
        let (pictures, placement, commentaryPictures) = await Task.detached {
            let pictures = LampSyncLocalFiles.bookMedia(
                books: books,
                otherModules: otherModules,
                remotePaths: remotePaths,
                inLibraryAt: mediaRoot,
                fileManager: mediaFiles
            )

            // A commentary's pictures, by the same gate: the commentaries with a
            // file to publish, and any the manifest already names. This Mac
            // publishes the first copies, from `Media/Commentaries/<module>`.
            // Where each commentary's pictures go, decided once for the pass
            // from what is read here, so installing a picture asks the library
            // nothing (`LampCommentaryMediaPlacement`).
            let placement = LampCommentaryMediaPlacement(
                libraryRoot: mediaRoot,
                commentariesHere: commentariesHere,
                remotePaths: remotePaths,
                fileManager: mediaFiles
            )
            let commentaryPictures = LampSyncLocalFiles.commentaryMedia(
                commentaries: commentariesWithFiles,
                remotePaths: remotePaths,
                placement: placement,
                fileManager: mediaFiles
            )
            return (pictures, placement, commentaryPictures)
        }.value
        candidates += pictures.candidates
        result.gaps += pictures.unplaceable
        passLibrary.placement.set(placement)
        // A picture's first copy goes up only in a pass that installs no
        // commentary new to this Mac, and whose listing of `Commentaries/`
        // was read. A commentary installed in the pass can share the folder
        // a picture is sent from, as the volume compares names, and core's
        // pass has no point at which an upload already planned can be asked
        // again: its upload loop copies each planned file and sends it. So
        // where anything could go up, which is any picture the manifest does
        // not name, whatever this Mac recorded of it, and any it names that
        // this Mac has no revision of, every such upload is held back for
        // the next pass while a commentary new to this Mac is arriving, or
        // while the listing cannot be read. Arriving means in the server's
        // listing of `Commentaries/`, which is what the pass installs from:
        // a manifest naming a module whose file is gone installs nothing,
        // and holds nothing back. A listing error is an error, never an
        // empty folder.
        // The next pass's placement is built from what is then installed.
        // The cost: a first copy waits one pass after a commentary new to
        // this Mac arrives. One already installed and changed is no new
        // name, and changes no folder's owner.
        let installedCommentaries = modulesHere.filter { $0.kind == .commentary }.map(\.id)
        func isInstalled(_ moduleID: String) -> Bool {
            installedCommentaries.contains { $0.utf8.elementsEqual(moduleID.utf8) }
        }
        let memberPaths = Set(manifest.members.map(\.path))
        let firstCopies = commentaryPictures.candidates.filter {
            !memberPaths.contains($0.path) || agreed.record($0.path, in: source)?.effectiveRevision == nil
        }
        if !firstCopies.isEmpty {
            var holdBack: String?
            do {
                let folder = LampSyncContentKind.commentaries.folder
                for entry in try await store.list(directory: folder + "/") ?? [] where !entry.isDirectory {
                    let path = "\(folder)/\(entry.name)"
                    guard LampSyncFolderLayout.kind(of: path) == .module(.commentaries),
                          let moduleID = LampSyncFolderLayout.remoteModuleID(of: path),
                          !isInstalled(moduleID) else { continue }
                    holdBack = "\(moduleID) arrives by the listing"
                    break
                }
            } catch {
                holdBack = "the server's list of commentaries could not be read"
            }
            if let holdBack {
                Self.log.notice("Holding back \(firstCopies.count, privacy: .public) commentary pictures until the next pass: \(holdBack, privacy: .private)")
                result.gathered.withheld.formUnion(firstCopies.map(\.path))
            }
        }
        candidates += commentaryPictures.candidates
        result.gaps += commentaryPictures.unplaceable
        // To the pass alone, which reports each (`decisions/0013`).
        for refusal in commentaryPictures.refused { result.gathered.refused[refusal.path] = refusal.reason }

        let decks = LampSyncLocalFiles.decks(
            inLibraryAt: library.rootURL, fileManager: fileManager
        )
        candidates += decks.candidates
        result.gaps += decks.unplaceable

        // Each writing's review marks. A deleted writing's go with it
        // everywhere, and are swept first, so a file removed here is not
        // also offered for upload.
        let personalLedger = try await library.personalDeletionLedger()
        let reviewDeletions = try LampWritingReviewStore(rootURL: library.rootURL).deletions(
            deleted: LampWritingReviewStore.deletedWritings(in: personalLedger),
            held: Set(writings.map(\.id)),
            members: Dictionary(manifest.members.map { ($0.path, $0.presentSince ?? 0) }, uniquingKeysWith: max),
            now: Int64(Date().timeIntervalSince1970 * 1_000)
        )
        candidates += LampSyncLocalFiles.writingReviews(inLibraryAt: library.rootURL, fileManager: fileManager)
        // And its documents, the outline and notes beside it, swept before
        // the workspaces are gathered below for the same reason.
        let documentDeletions = try LampWritingDocumentStore(
            rootURL: LampWritingWorkspace.root(libraryRootURL: library.rootURL, fileManager: fileManager)
        ).deletions(
            deleted: LampWritingReviewStore.deletedWritings(in: personalLedger),
            held: Set(writings.map(\.id)),
            members: Dictionary(manifest.members.map { ($0.path, $0.presentSince ?? 0) }, uniquingKeysWith: max),
            now: Int64(Date().timeIntervalSince1970 * 1_000)
        )

        // Off the main thread, which this controller otherwise holds. Hashing
        // every file is most of a pass's own work, a second and a half on a
        // full library, and a launch sync doing it here froze the splash half
        // faded over the reader until it was done.
        //
        // The first pass of a session reads every file. After that the bytes
        // — modules and media — are answered from what this session already
        // read, where the library's filesystem keeps an identity worth
        // trusting (`lamp-bible-core/Documentation/decisions/0007`).
        let gatheredSoFar = candidates
        let libraryRoot = library.rootURL
        let fileManager = self.fileManager
        let workspaceFiles = syncsWorkspaceFiles
        let described = try await Task.detached {
            let workspaces = try await LampSyncLocalFiles.workspaceFiles(
                inLibraryAt: libraryRoot,
                stagingIn: exports,
                includingWorkspaceFiles: workspaceFiles,
                fileManager: fileManager
            )
            return LampSyncLocalFiles.describe(
                gatheredSoFar + workspaces, fileManager: fileManager, digests: digests
            )
        }.value
        result.gathered.local = described.files
        // A revision this Mac compacted away leaves no file at its path, and
        // a member with no local copy is downloaded — then written back by
        // the merge and deleted again by the compaction that follows it, on
        // every pass, for ever. The history is held; it is in the revision
        // that replaced it. (`lamp-bible-core/Documentation/decisions/0016`.)
        //
        // After the locals, not beside the other claim above, because this
        // one asks what the gather actually produced for every workspace,
        // which is not known until the workspaces have been described.
        //
        // Except the ids an untagged merge here still needs a file for: a
        // demotion wants every id the merge replaced, so claiming one would
        // leave a turn's changes under no turn's name for good.
        // The sources this Mac has **offloaded**: still on the server,
        // dropped here to free space. The pass takes no part in them —
        // nothing fetched, nothing deleted, nothing recorded — so they come
        // down again when something asks.
        //
        // Read from each workspace's ledger, not from what is missing. The
        // first version of this withheld every absent source, which cannot
        // tell a file this Mac offloaded from one it has never seen: a new
        // Mac withheld the whole library's sources and had no way to fetch
        // one. Absence is not a fact about intent, and this is the fourth
        // place tonight that has had to be said
        // (`lamp-bible-core/Documentation/decisions/0016`, `0017`, `0018`).
        let offloaded = syncsWorkspaceFiles
            ? await LampWorkspaceSync.offloadedSources(inLibraryAt: library.rootURL, fileManager: fileManager)
            : []
        if !offloaded.isEmpty {
            let members = Set(manifest.members.lazy.map(\.path))
            result.gathered.withheld.formUnion(offloaded.intersection(members))
        }

        result.gathered.heldWithoutAFile.formUnion(
            await LampWorkspaceSync.revisionMembersHeldWithoutAFile(
                members: manifest.members.map(\.path),
                heldAsFiles: Set(described.files.map(\.path)),
                inLibraryAt: library.rootURL,
                fileManager: fileManager
            )
        )
        // Said to the pass rather than only to the person: a path left out of
        // the locals reads as one this Mac does not hold, so the plan used to
        // fetch the server's copy and install it over the file it could not
        // read (`lamp-bible-core/Documentation/decisions/0013`).
        //
        // And *only* to the pass, which reports a line per refused path —
        // adding them to `gaps` as well put each unreadable file in the
        // status line twice, and two of them crowded out whatever else had
        // gone wrong in the pass.
        for gap in described.unreadable { result.gathered.refused[gap.path] = gap.reason }
        result.gaps += LampSyncLocalFiles.unresolved(
            media.missing, candidates: media.candidates, manifest: manifest
        )

        // What this Mac has deleted, so the manifest can carry it. Without
        // this nothing deleted here is ever tombstoned: the file stays a
        // member, this Mac stops producing it, and the next pass downloads it
        // back — a deck deleted here would be removed by its own ledger and
        // fetched again on every pass, for ever.
        let deckLedger = try LampPresentationDeckSync.deletions(
            in: library.rootURL, fileManager: fileManager
        )
        for (deckID, deletedAt) in deckLedger.deletedAt {
            guard let path = try? LampSyncFolderLayout.deckPath(deckID: deckID) else { continue }
            result.gathered.deletedLocally[path] = Int64(deletedAt.timeIntervalSince1970 * 1_000)
        }
        // Modules removed here. Nothing else records them: a note, a writing
        // and a highlight set each leave a trace in the personal ledger as
        // they go, and a deck in its own, but removing a module leaves none.
        // A writing's documents deleted here are written down the same way.
        // One that is here again, restored or brought back by a newer write
        // elsewhere, is no longer deleted, and is forgotten. The pass dates
        // one still gone past the server's write of the copy this Mac last
        // had (core's `queuedDeletionTime`), so neither a slow clock here nor
        // an upload sent while it was deleted brings it back.
        let heldDocuments = Set((try? LampWritingDocumentStore(
            rootURL: LampWritingWorkspace.root(libraryRootURL: library.rootURL, fileManager: fileManager)
        ).held().keys).map(Array.init) ?? [])
        // A tool's output under a writing's sources — `node_modules` and the
        // like — is no longer gathered, and a copy already on the server is
        // removed from it, queued as a reader's removal would be: left there
        // with nothing here, it would be planned as a download on every pass
        // (`decisions/0023`). Once; the file is written only when something
        // is added.
        let toolOutput = syncsWorkspaceFiles
            ? try await LampSyncRemovedModules.queueToolOutput(
                amongMembers: manifest.members.map { (path: $0.path, presentSince: $0.presentSince) },
                inLibraryAt: library.rootURL, fileManager: fileManager
            )
            : []
        if !toolOutput.isEmpty {
            Self.log.info("Queued \(toolOutput.count, privacy: .public) tool-output file(s) for removal from the server")
        }
        let removals = LampSyncRemovedModules.load(fromLibraryAt: library.rootURL, fileManager: fileManager).removedAt
        // Sources too, now that one can be deleted. A reader who removes a
        // source and attaches another at the same name before the next pass
        // would otherwise have the queued deletion win: the path tombstoned,
        // the server's copy reaped, and a later pass deleting the
        // replacement here. A file that is present again is not deleted.
        let heldSources = Set(described.files.lazy.map(\.path).filter(LampWorkspaceSync.namesAsource))
        // And a skill's files: one removed and made again under its name
        // before the next pass is the new skill, not the old one's deletion.
        let heldSkillFiles = Set(described.files.lazy.map(\.path).filter {
            LampWritingWorkspaceLayout.skillFile(ofPath: $0) != nil
        })
        let restored = removals.keys.filter {
            heldDocuments.contains($0) || heldSources.contains($0) || heldSkillFiles.contains($0)
        }
        if !restored.isEmpty {
            try LampSyncRemovedModules.forget(restored, inLibraryAt: library.rootURL, fileManager: fileManager)
        }
        // A document deleted on its own, rather than with its writing.
        // Its marks go with it: a record left behind is fetched from the
        // server for ever, and a later document of the same name would
        // wear another file's marks.
        let reviewStore = LampWritingReviewStore(rootURL: library.rootURL)
        var reviewRemovals: [String: Int64?] = [:]
        let manifestTimes = Dictionary(
            manifest.members.map { ($0.path, $0.presentSince ?? 0) }, uniquingKeysWith: max
        )
        // Not what was restored above either: forgetting it in the queue on
        // disk is for later passes, and this one read the queue first.
        let restoredNow = Set(restored)
        for (path, removedAt) in removals where !heldDocuments.contains(path) && !restoredNow.contains(path) {
            result.gathered.deletedLocally[path] = removedAt
        }
        // What becomes of each document's review record, decided by
        // core (`LampWritingDocumentReview.fate`) and by nothing here.
        // The Mac answered this three times and was wrong three times,
        // each costing a live document every mark on it: a tombstone
        // dated now beat another device's later save; dated from the
        // document's own deletion it still beat a record older than
        // both; and sweeping a record whose document was merely absent
        // swept the records of documents whose own upload had failed.
        // The rule is modelled (`Verification/SyncMerge.lean`:
        // `reviewFate`) and the phone calls the same one.
        // Every record here, and every record a deletion is already
        // queued for. A record removed by an earlier gather is not in
        // the folder any more, so looking only at the files there could
        // never take its deletion back — and a document that came back
        // after a failed pass would lose its marks on the server.
        var toWeigh = ((try? reviewStore.reviewed()) ?? []).map {
            (writingID: $0.writingID, documentKey: $0.documentKey)
        }
        let queued = Set(removals.keys).union(result.gathered.deletedLocally.keys)
        for path in queued {
            guard let target = LampSyncFolderLayout.reviewTarget(ofPath: path),
                  target.documentKey != nil,
                  !toWeigh.contains(where: {
                      $0.writingID == target.writingID && $0.documentKey == target.documentKey
                  })
            else { continue }
            toWeigh.append((target.writingID, target.documentKey))
        }
        for kept in toWeigh {
            guard let key = kept.documentKey,
                  let reviewPath = try? LampSyncFolderLayout.writingReviewPath(
                      writingID: kept.writingID, documentKey: key
                  ),
                  let name = LampWritingDocumentReview.place(
                      of: reviewPath,
                      record: (try? reviewStore.review(
                          writingID: kept.writingID, documentKey: key
                      )) ?? nil
                  )?.document,
                  let documentPath = try? LampWritingWorkspaceLayout.documentPath(
                      folder: LampWritingWorkspaceLayout.directoryName(for: kept.writingID),
                      name: name
                  )
            else { continue }
            let entry = manifest.entry(at: documentPath)
            switch LampWritingDocumentReview.fate(
                held: heldDocuments.contains(documentPath),
                // The revision the deletion was of, which the manifest
                // keeps: without it a deletion is weighed by time alone
                // and the one distinction that settles it is lost.
                deletedHere: removals[documentPath].map {
                    (at: $0, revision: entry?.deletedRevision)
                },
                document: entry.map { (revision: $0.revision, isMember: $0.isMember) },
                // The document's time, not the record's. A record may
                // not have been touched for months while the document
                // was saved yesterday, and it is the document's save
                // that overtakes a deletion of the document.
                documentWritten: entry?.presentSince,
                asked: result.gathered.deletedLocally[reviewPath],
                now: Int64(Date().timeIntervalSince1970 * 1_000)
            ) {
            case .deleted(let at):
                try? reviewStore.remove(writingID: kept.writingID, documentKey: key)
                let dated = manifestTimes[reviewPath].map { max(at, $0 + 1) } ?? at
                result.gathered.deletedLocally[reviewPath] = dated
                // Written down beside the documents' own removals, so a
                // pass that fails does not lose the only thing that
                // would sweep again.
                reviewRemovals[reviewPath] = dated
            case .cancelled:
                result.gathered.deletedLocally.removeValue(forKey: reviewPath)
                // `updateValue`, not the subscript: assigning nil
                // through the subscript of a dictionary of optionals
                // takes the entry out instead of storing a nil, so the
                // cancellations below found nothing to forget.
                reviewRemovals.updateValue(nil, forKey: reviewPath)
            case .none:
                break
            }
        }
        if !reviewRemovals.isEmpty {
            try? LampSyncRemovedModules.update(inLibraryAt: library.rootURL, fileManager: fileManager) { records in
                for (path, removedAt) in reviewRemovals {
                    guard let removedAt else { continue }
                    records.record(path, at: removedAt)
                }
            }
            let cancelled = reviewRemovals.filter { $0.value == nil }.map(\.key)
            if !cancelled.isEmpty {
                try? LampSyncRemovedModules.forget(
                    cancelled, inLibraryAt: library.rootURL, fileManager: fileManager
                )
            }
        }
        // A highlight set's deletion is recorded per item; the file that
        // carried it is the module this source published it under.
        let personal = personalLedger
        result.gathered.deletedLocally.merge(reviewDeletions) { max($0, $1) }
        result.gathered.deletedLocally.merge(documentDeletions) { max($0, $1) }
        let setDeletions = LampSyncHighlightModules.queuedDeletions(
            in: personal, moduleIDs: moduleIDs, held: Set(result.gathered.local.map(\.path)),
            lastModified: Dictionary(
                sets.map { ($0.id, Int($0.lastModified.timeIntervalSince1970)) }
            ) { a, _ in a }
        )
        result.gathered.deletedLocally.merge(setDeletions) { _, set in set }

        // When this Mac last saved each thing it publishes, so that content
        // edited here after another device deleted it survives rather than
        // being deleted. The ledger records a presence for every item as it
        // is written, so the latest of those is the collection's last change.
        // Sources carry when they were attached here, so a replacement put
        // at a path another Mac deleted supersedes that deletion rather than
        // being taken for the copy it deleted.
        let sourceTimes = syncsWorkspaceFiles
            ? await LampWorkspaceSync.sourceAttachmentTimes(inLibraryAt: library.rootURL, fileManager: fileManager)
            : [:]
        result.gathered.savedAt = LampSyncSavedAt.paths(
            notesLastSaved: LampSyncSavedAt.lastSaved(.note, in: personal),
            writingsLastSaved: writings.compactMap(\.lastModified).max(),
            highlightSets: sets.map { ($0.id, $0.lastModified) },
            highlightModuleIDs: moduleIDs,
            highlightSetsPresentSince: { personal.entry(.highlightSet, $0)?.presentSince },
            decks: decks.candidates.compactMap { candidate in
                guard let modified = LampFileModification.date(of: candidate.url) else { return nil }
                return (candidate.path, modified)
            }
        )
        result.gathered.savedAt.merge(sourceTimes) { _, source in source }
        // A skill file changed here since it was last agreed with the server
        // is saved "now", raised past any deletion of it, so an edit another
        // Mac's removal never saw outlives the removal. One that is the agreed
        // copy has no save time and goes with a removal: its modification
        // time cannot say, since a download dates a file when it arrives and
        // would outrank a removal made before it (`decisions/0049`). The same
        // test the deletion applies to the live file
        // (`LampWritingDocumentMerge.keepsOnDeletion`), so the plan and the
        // act agree.
        // Judged by the digest of the copy this pass sends, not the live
        // file: an edit made after staging is the next pass's to publish.
        if syncsWorkspaceFiles {
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            for file in described.files {
                guard LampWritingWorkspaceLayout.skillFile(ofPath: file.path) != nil,
                      let saved = WorkspaceSkillStore.skillFileSavedAt(
                          file.path, digest: file.digest, agreed: agreed, source: source,
                          deletedAt: manifest.entry(at: file.path)?.deletedAt, now: now
                      )
                else { continue }
                result.gathered.savedAt[file.path] = saved
            }
        }

        // The paths no folder listing reaches: the manifest names them, and
        // their folders are listed for them — one request a folder rather
        // than one a file. See `revisionsOfUnlistedMembers`.
        // Withheld paths are not asked about either. A folder provider's
        // listing carries no revision, so the fallback asks the file itself —
        // which on iCloud materialises an evicted copy and hashes it. A pass
        // that will not install a source has no business pulling its bytes
        // into the sync folder to find out its revision.
        let withheld = result.gathered.withheld
        let unlisted = await LampSyncLocalFiles.revisionsOfUnlistedMembers(
            manifest.members
                .filter { !($0.kind?.isListed ?? true) && !withheld.contains($0.path) }
                // A kind this Mac does not sync costs no listing either.
                .filter { $0.kind != .workspaceFile || syncsWorkspaceFiles }
                // Nor does a commentary's picture: the plan decides one by
                // whether this Mac holds it, never by its revision
                // (`LampSyncFilePlan.change` for media), and on a folder
                // provider asking would read, and on iCloud download, every
                // picture the manifest names on every pass.
                .filter { $0.kind != .commentaryMedia }
                .map(\.path),
            from: store
        )
        // Which server this pass looked at, as whom, and what its manifest
        // counts — for what runs after it. Labelled with the source and the
        // account this gather's store was built with, not whatever the
        // settings say by the time anyone reads it. Not proof of any file:
        // an offload reads the server's copy back (`decisions/0022`).
        result.observation = ServerObservation(
            source: source,
            account: account,
            members: Set(manifest.members.map(\.path)),
            listed: Set(unlisted.keys),
            deleted: Set(manifest.tombstones.map(\.path))
        )
        if let observation = result.observation { observe(observation) }
        result.gathered.extraListing.merge(unlisted) { _, listed in listed }
        // What a pass costs, in the terms that drive it: what this Mac
        // offers, what the server counts, and what had to be listed for it.
        // One line a pass, to compare before and after a change like
        // `decisions/0023`'s.
        Self.log.notice("Gathered \(result.gathered.local.count, privacy: .public) local, \(manifest.members.count, privacy: .public) members, \(unlisted.count, privacy: .public) listed by folder")
        return result
    }

    /// Writes the pass's records away from the main thread, as they are
    /// read, with quitting held until they are written, however long that
    /// takes (`LampPendingWrites.beginLasting`): written on the main
    /// thread, a quit could not land in the middle, and a record of an
    /// upload lost to one reads, next pass, as someone else's copy.
    private static func saveRecords(
        _ records: LampSyncFileRecords, inLibraryAt root: URL, fileManager: FileManager
    ) async throws {
        LampPendingWrites.shared.beginLasting()
        defer { LampPendingWrites.shared.endLasting() }
        try await Task.detached {
            try records.save(toLibraryAt: root, fileManager: fileManager)
        }.value
    }
}

public enum LibrarySyncError: LocalizedError {
    case providerNotConfigured
    case folderNotConfigured
    case invalidWebDAVURL
    case incompleteRemoteImport([String])
    /// The keychain refused to hold the WebDAV password.
    case passwordNotStored(OSStatus)
    /// A password may be stored and could not be read.
    case passwordNotRead(OSStatus)
    /// Sources are only on the server, reached another way than this.
    case offloadsHeldElsewhere
    case missingRemoteRevision(String)
    case archiveUnreadable
    case libraryMovedOn
    case oldLibraryNotKept(String)
    case oldLibraryRefused
    case notMovedYet
    case weakBundleETag(String)

    public var errorDescription: String? {
        switch self {
        case .providerNotConfigured: "Choose a sync provider first."
        case .passwordNotStored(let status):
            // Named rather than numbered where macOS has a name for it: the
            // common causes are a locked login keychain or a denied prompt,
            // and both have messages a person can act on.
            """
            Your password could not be saved to the keychain\
            \(SecCopyErrorMessageString(status, nil).map { " (\($0))" } ?? " (error \(status))").
            Sync is otherwise set up; unlock your login keychain and enter it again.
            """
        case .passwordNotRead(let status):
            """
            Your WebDAV password couldn't be read from the keychain\
            \(SecCopyErrorMessageString(status, nil).map { " (\($0))" } ?? " (error \(status))").
            Lamp didn't sync rather than connect without it. Unlock your login keychain and try again.
            """
        case .offloadsHeldElsewhere:
            """
            Some sources are only on the server, and Lamp is now set to reach it as \
            a different account from the one they were put there as, so it didn't \
            sync. Sign in as that account again, or download them first.
            """
        case .folderNotConfigured: "Choose an iCloud Drive or local folder for sync."
        case .invalidWebDAVURL: "Enter a valid HTTP or HTTPS WebDAV folder URL."
        case .archiveUnreadable:
            "Sync stopped before publishing because the remote library could not be read. Publishing now would have written over it as though it were not there. Nothing was changed; try again."
        case .incompleteRemoteImport(let failures):
            "Sync stopped before publishing because \(failures.count) remote item\(failures.count == 1 ? "" : "s") could not be imported: \(failures.prefix(3).joined(separator: "; "))"
        case .missingRemoteRevision(let path):
            "Sync stopped because the server did not provide an ETag for \(path)."
        case .weakBundleETag(let seen):
            "The server did not give the sync file a strong ETag, so it could not be written over safely. Nothing was changed. It answered: \(seen)."
        case .notMovedYet:
            "This library is still in the older layout, so it was not synced. Move it to the new one from Sync settings, after updating Lamp Bible on your other devices."
        case .libraryMovedOn:
            "The library on the server changed after the last sync, so the move was not started. Nothing was changed. Sync Now again, then move."
        case .oldLibraryRefused:
            "The server wouldn't keep a copy of the old library, so the move was not started. Nothing was changed."
        case .oldLibraryNotKept(let path):
            "Lamp couldn't confirm a copy of the old library was kept on the server: “\(path)” there isn't it, so the move was not started. Nothing was changed. If that file is left from an earlier try, move it aside on the server, then move again."
        }
    }
}
