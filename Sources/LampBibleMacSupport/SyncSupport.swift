import CryptoKit
import Foundation
import LampCore
import LampModuleKit

/// Preserve the support module's public archive name while the codec lives in core.
public typealias LampSyncArchive = LampModuleKit.LampSyncArchive

/// Copies the user-authored portion of devotional agent workspaces, and
/// presentation decks, into and out of a portable backup. Custom skills are synchronized once as a shared catalog,
/// along with each workspace's enabled-skill selection. Generated instructions,
/// provider configuration, provider skill copies, and the primary draft are
/// deliberately rebuilt from their canonical sources on each Mac.
/// What a sync pass may say about itself in a log anybody can read.
public enum LampSyncDiagnostics {
    /// The folders a set of member paths falls under, for a line that says
    /// where a fault is without naming the reader's own files.
    ///
    /// Only the layout's own folder names are ever said, and a second
    /// component only where the layout fixes it. Everything else is the first
    /// component alone.
    ///
    /// Two reviewer findings, in order. Taking the first two components of
    /// the whole path named the reader's file: a path two deep is a folder
    /// and a filename, so a review at `WritingReview/<id>__<document>.json`
    /// gave up the document's name. Taking two components of the *directory*
    /// part fixed that one and not the next: a book's picture lives at
    /// `BookMedia/<module-id>/…`, and a module id carries words from the
    /// book's title, so a shared diagnostic still said which books the reader
    /// has. The only safe rule is to say nothing a reader or a publisher
    /// named, so the second component is kept for the layout's own folders
    /// and dropped everywhere else.
    public static func folders(named paths: some Sequence<String>) -> String {
        /// The layout's own second components — names the app chose, not the
        /// reader. `Workspaces/` holds several kinds and which one is the
        /// diagnosis, so these are worth telling apart.
        let fixedSecondComponents: Set<String> = [
            "Workspaces/Writing", "Workspaces/Devotionals", "Workspaces/Presentations",
            "Workspaces/Skills", "Workspaces/Conversations",
        ]
        var folders: Set<String> = []
        for path in paths {
            let parts = LampPath.components(path)
            guard let first = parts.first, parts.count > 1 else {
                folders.insert("(the library's own folder)")
                continue
            }
            let directory = parts.dropLast()
            let twoDeep = directory.prefix(2).joined(separator: "/")
            folders.insert(fixedSecondComponents.contains(twoDeep) ? twoDeep : first)
        }
        return folders.sorted().joined(separator: ", ")
    }
}

public typealias WorkspaceFileLedger = LampWorkspaceFileLedger
public typealias WorkspaceSourceAct = LampWorkspaceSourceAct

public enum LampWorkspaceSync {
    public static let portableDirectoryName = LampWorkspaceSources.portableDirectoryName
    public typealias WritingFolder = LampWorkspaceSources.WritingFolder

    private static var bundledSkillNames: Set<String> { WorkspaceSkillStore.bundledSkillNames }

    /// Run legacy workspace migration during the local pull transaction so
    /// exporting the prepared library does not change the live workspace.
    /// Migrates and compacts a library's workspaces before they are published.
    ///
    /// On the owner: the import below calls this with the live library root,
    /// and `migrateAllWorkspaces` rewrites every workspace's skills there.
    @WritingWorkspaceFiles
    public static func prepareLibraryForSync(
        at libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        try WorkspaceSkillStore.migrateAllWorkspaces(
            in: libraryRoot,
            fileManager: fileManager
        )
        // Compacted here, inside the staged transaction, so what gets published
        // is the merged history rather than every autosave since the last sync.
        for workspace in try childDirectoriesIfPresent(
            of: LampWritingWorkspace.root(libraryRootURL: libraryRoot, fileManager: fileManager),
            fileManager: fileManager
        ) {
            try DevotionalAgentRevisionStore.compact(in: workspace)
        }
    }

    /// Writes a portable copy of every workspace for a sync pass to publish.
    ///
    /// On the owner because it reads the live library: a workspace read while
    /// a pane was part-way through rewriting its skills or context would be
    /// published half-written.
    /// `record`, where one is given, is filled with what the export would
    /// have placed and the files are left where they are — see
    /// `WorkspaceExportRecord`. The side effects are unchanged either way:
    /// each workspace's file ledger is still saved and its document
    /// deletions still recorded, which is why this runs on every pass rather
    /// than being replaced by path arithmetic in the caller.
    @WritingWorkspaceFiles
    public static func exportPortableWorkspaces(
        from libraryRoot: URL,
        to backupRoot: URL,
        writingFolder: WritingFolder = .backup,
        installID: String = LampInstallIdentity.current(),
        recording record: WorkspaceExportRecord? = nil,
        includingWorkspaceFiles: Bool = true,
        fileManager: FileManager = .default
    ) throws {
        // `includingWorkspaceFiles` false where this Mac does not sync them
        // (`decisions/0024`): only the documents, and the bookkeeping of
        // their deletions, are exported — nothing else is read or staged, so
        // an unreadable skill or chat cannot stop the documents' pass.
        //
        // A record and a backup are different jobs and cannot be done at
        // once: a backup must hold every byte in its own layout, while a
        // record deliberately leaves most files where they are, and the
        // decks a backup carries are copied without being recorded. Asking
        // for both would quietly give neither.
        precondition(
            record == nil || writingFolder == .perFile,
            "a workspace export records what it would place only for a per-file pass"
        )
        let portableRoot = backupRoot
            .appendingPathComponent(portableDirectoryName, isDirectory: true)
        let catalogRoot = WorkspaceSkillStore.catalogDirectory(in: libraryRoot)
        for skill in includingWorkspaceFiles ? try childDirectoriesIfPresent(of: catalogRoot, fileManager: fileManager) : []
        where WorkspaceSkillStore.isValidSkillName(skill.lastPathComponent)
            && !bundledSkillNames.contains(skill.lastPathComponent.lowercased()) {
            try copyTree(
                from: skill,
                to: portableRoot
                    .appendingPathComponent("Skills", isDirectory: true)
                    .appendingPathComponent(skill.lastPathComponent, isDirectory: true),
                recordingUnder: backupRoot,
                into: record,
                staging: true,
                fileManager: fileManager
            )
        }

        // Only for a backup, which carries the decks inside it. The per-file
        // pass gathers decks and their images from the library itself and
        // `LampSyncLocalFiles.workspaceFiles` skips whatever this staged, so
        // exporting them here copied every deck and every deck image into a
        // scratch directory, on every pass, to be ignored.
        if writingFolder == .backup {
            try LampPresentationDeckSync.exportDecks(
                from: libraryRoot, to: backupRoot, fileManager: fileManager
            )
        }

        let sourceRoot = LampWritingWorkspace.root(libraryRootURL: libraryRoot, fileManager: fileManager)
        guard fileManager.fileExists(atPath: sourceRoot.path) else { return }

        let destinationRoot = appending([portableDirectoryName, writingFolder.rawValue], to: backupRoot)
        for workspace in try childDirectories(of: sourceRoot, fileManager: fileManager) {
            let portableWorkspace = destinationRoot
                .appendingPathComponent(workspace.lastPathComponent, isDirectory: true)

            for document in try childFiles(of: workspace, fileManager: fileManager)
            where isPortableDocument(document) {
                // Copied even when the rest is recorded, and the *copy* is
                // what goes into the record: see
                // `snapshotsWhatCanChangeUnderAPass`. A document's digest is
                // the agreedDigest a later pass judges "edited here since"
                // by, so what was hashed has to be what was sent, whatever a
                // pane or an agent writes meanwhile.
                try copyPreservingModificationDate(
                    from: document,
                    to: portableWorkspace
                        .appendingPathComponent("Documents", isDirectory: true)
                        .appendingPathComponent(document.lastPathComponent),
                    recordingUnder: backupRoot,
                    into: record,
                    staging: true,
                    fileManager: fileManager
                )
            }

            if includingWorkspaceFiles {
            try copyTree(
                from: workspace.appendingPathComponent("context", isDirectory: true),
                to: portableWorkspace.appendingPathComponent("Context", isDirectory: true),
                skippingToolFolders: true,
                recordingUnder: backupRoot,
                into: record,
                fileManager: fileManager
            )

            // Staged, not recorded: a pane rewrites this the moment somebody
            // ticks a skill. `isPlainFile` rather than `fileExists`, which
            // follows a link: recording a symlink's own path would have a
            // pass read, hash and publish whatever it pointed at, where
            // copying one left the scratch enumeration to skip it.
            // `childFiles` and `copyTree` exclude links already; this was the
            // one path reached without them.
            let selection = WorkspaceSkillStore.selectionURL(in: workspace)
            if isPlainFile(selection) {
                try copyPreservingModificationDate(
                    from: selection,
                    to: portableWorkspace.appendingPathComponent("EnabledSkills.json"),
                    recordingUnder: backupRoot,
                    into: record,
                    staging: true,
                    fileManager: fileManager
                )
            }

            try copyTree(
                from: workspace
                    .appendingPathComponent(".lamp", isDirectory: true)
                    .appendingPathComponent("revisions", isDirectory: true),
                to: portableWorkspace.appendingPathComponent("Revisions", isDirectory: true),
                allowedExtensions: ["json"],
                recordingUnder: backupRoot,
                into: record,
                fileManager: fileManager
            )

            // Written rather than placed: a transcript is re-encoded on the
            // way out, so there is no live file that holds those bytes. It
            // goes into the staging directory either way, and is recorded
            // from there.
            try exportConversations(
                from: workspace,
                to: portableWorkspace.appendingPathComponent(
                    conversationsDirectoryName,
                    isDirectory: true
                ),
                installID: installID,
                recordingUnder: backupRoot,
                into: record,
                fileManager: fileManager
            )
            }

            // A ledger that is there and will not read is left exactly as it
            // is: it may hold the last offload, and the lock on where sync
            // points reads it as unknown and holds. This pass works from a
            // fresh one in memory — the worst that does is fetch an offloaded
            // source back, which loses nothing.
            let readable = WorkspaceFileLedger.loadIfReadable(in: workspace)
            var fileLedger = readable ?? WorkspaceFileLedger()
            // A source that came back and was never checked — an import that
            // failed after writing it — is checked here, before the gather
            // answers its act.
            fileLedger.checkReturns(inContextOf: workspace, sayChanged: false)
            let deleted = try fileLedger.noteChanges(in: workspace, fileManager: fileManager)
            try recordDocumentDeletions(deleted, inWorkspace: workspace, libraryRoot: libraryRoot, fileManager: fileManager)
            if readable != nil { try fileLedger.save(in: workspace) }
            if includingWorkspaceFiles, !fileLedger.isEmpty {
                // Possibly all that's left of the workspace to send. Written,
                // not placed: these bytes exist nowhere else.
                let published = LampPath.relativePath(
                    of: portableWorkspace
                        .appendingPathComponent(WorkspaceFileLedger.portableFilename),
                    under: backupRoot
                )
                // Staged by its published path's digest where a record is
                // being kept, as a transcript is: two workspace folder names
                // differing only in case are two published paths and one
                // file on a case-insensitive scratch volume, so the second
                // workspace's deletions would go up under both names.
                let ledgerFile = if let record, let published {
                    Self.stagedURL(for: published, under: backupRoot)
                } else {
                    portableWorkspace
                        .appendingPathComponent(WorkspaceFileLedger.portableFilename)
                }
                try fileManager.createDirectory(
                    at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try fileLedger.portable.write(to: ledgerFile)
                if let record, let published { record.place(ledgerFile, at: published) }
            }
        }
    }

    @TaskLocal static var afterDocumentMerge: (@Sendable (URL) throws -> Void)?

    /// Takes a synced copy of every workspace into the live library.
    ///
    /// On `WritingWorkspaceFiles` because `libraryRoot` here is the library
    /// itself, not a staged copy: this merges each workspace's documents and
    /// context, consolidates and removes context files, and rewrites the
    /// skills selection — the same files a pane's writes and a preparation
    /// rewrite whole. A pane preparing while a pass lands simply waits for it,
    /// which is file work either way.
    @WritingWorkspaceFiles
    public static func importPortableWorkspaces(
        from backupRoot: URL,
        into libraryRoot: URL,
        writingFolder: WritingFolder = .backup,
        fileManager: FileManager = .default
    ) throws {
        // Preserve and catalog any pre-centralization local skills before
        // applying an incoming workspace selection.
        try prepareLibraryForSync(at: libraryRoot, fileManager: fileManager)

        let portableRoot = backupRoot
            .appendingPathComponent(portableDirectoryName, isDirectory: true)
        let portableCatalog = portableRoot.appendingPathComponent("Skills", isDirectory: true)
        for skill in try childDirectoriesIfPresent(of: portableCatalog, fileManager: fileManager)
        where WorkspaceSkillStore.isValidSkillName(skill.lastPathComponent)
            && !bundledSkillNames.contains(skill.lastPathComponent.lowercased()) {
            try mergeTree(
                from: skill,
                to: WorkspaceSkillStore.catalogDirectory(in: libraryRoot)
                    .appendingPathComponent(skill.lastPathComponent, isDirectory: true),
                fileManager: fileManager
            )
        }

        try LampPresentationDeckSync.importDecks(from: backupRoot, into: libraryRoot, fileManager: fileManager)

        let sourceRoot = appending([portableDirectoryName, writingFolder.rawValue], to: backupRoot)
        guard fileManager.fileExists(atPath: sourceRoot.path) else { return }

        let destinationRoot = LampWritingWorkspace.root(libraryRootURL: libraryRoot, fileManager: fileManager)
        for portableWorkspace in try childDirectories(of: sourceRoot, fileManager: fileManager) {
            let workspace = destinationRoot
                .appendingPathComponent(portableWorkspace.lastPathComponent, isDirectory: true)

            // Deletions made here since the last sync are noted before anything
            // arrives, or the incoming copies would simply put the files back.
            // An unreadable ledger is left as it is; see the export.
            let readableLedger = WorkspaceFileLedger.loadIfReadable(in: workspace)
            var fileLedger = readableLedger ?? WorkspaceFileLedger()
            fileLedger.checkReturns(inContextOf: workspace, sayChanged: false)
            let deleted = try fileLedger.noteChanges(in: workspace, fileManager: fileManager)
            try recordDocumentDeletions(deleted, inWorkspace: workspace, libraryRoot: libraryRoot, fileManager: fileManager)
            fileLedger.merge(WorkspaceFileLedger.portable(
                in: portableWorkspace.appendingPathComponent(WorkspaceFileLedger.portableFilename)
            ))

            // A later editor save must not supply the installation date.
            var landed: [String: Int64] = [:]
            let documents = portableWorkspace.appendingPathComponent("Documents", isDirectory: true)
            for document in try childFilesIfPresent(of: documents, fileManager: fileManager)
            where isPortableDocument(document) {
                let key = WorkspaceFileLedger.documentKey(document.lastPathComponent)
                if fileLedger.isDeleted(key, modified: modificationTime(of: document)) { continue }
                if let modified = try mergeDocument(
                    from: document,
                    to: workspace.appendingPathComponent(document.lastPathComponent),
                    fileManager: fileManager
                ) {
                    landed[key] = WorkspaceFileLedger.milliseconds(modified)
                    try afterDocumentMerge?(workspace.appendingPathComponent(document.lastPathComponent))
                }
            }

            try mergeTree(
                from: portableWorkspace.appendingPathComponent("Context", isDirectory: true),
                to: workspace.appendingPathComponent("context", isDirectory: true),
                contextInstalled: { path, date in
                    landed[WorkspaceFileLedger.contextKey(path)] = WorkspaceFileLedger.milliseconds(date)
                },
                skipping: { path, modified in
                    fileLedger.isDeleted(WorkspaceFileLedger.contextKey(path), modified: modified)
                },
                fileManager: fileManager
            )
            try WorkspaceContextFileStore.consolidate(
                in: workspace,
                libraryRootURL: libraryRoot,
                fileManager: fileManager
            )
            // Deleted elsewhere since this Mac's copy was saved. In a sync, a
            // document's deletion is the manifest's, carried out through
            // `LampWritingDocumentStore`, which keeps an edit made here; the
            // ledger judges by dates, and a slow clock dates a later edit
            // before the deletion it would then lose to.
            for (key, file) in try workspaceFiles(in: workspace, fileManager: fileManager)
            where fileLedger.isDeleted(key, modified: file.modified) {
                if writingFolder == .perFile, !WorkspaceFileLedger.isContextKey(key) { continue }
                if WorkspaceFileLedger.isContextKey(key) {
                    try WorkspaceContextFileStore.removeSyncedContextFile(
                        at: file.url, libraryRootURL: libraryRoot, fileManager: fileManager
                    ) {
                        fileLedger.isDeleted(key, modified: $0)
                    }
                } else {
                    try LampWritingDocumentStore.removeDownloaded(at: file.url, fileManager: fileManager) {
                        fileLedger.isDeleted(key, modified: $0)
                    }
                }
            }
            var dates = try workspaceFiles(in: workspace, fileManager: fileManager).mapValues(\.modified)
            for key in dates.keys {
                if let date = landed[key] {
                    dates[key] = date
                } else if writingFolder == .perFile, WorkspaceFileLedger.isDocumentKey(key),
                          let date = readableLedger?.synced?[key] {
                    // Per-file document intake already recorded its own baseline.
                    dates[key] = date
                }
            }
            fileLedger.recordSynced(dates, in: workspace, fileManager: fileManager)
            // A source that has come back is checked against what left.
            fileLedger.checkReturns(inContextOf: workspace, sayChanged: true)
            if readableLedger != nil { try fileLedger.save(in: workspace) }

            let portableSelection = portableWorkspace.appendingPathComponent("EnabledSkills.json")
            let hasPortableSelection = fileManager.fileExists(atPath: portableSelection.path)
            if hasPortableSelection {
                try mergeFile(
                    from: portableSelection,
                    to: WorkspaceSkillStore.selectionURL(in: workspace),
                    fileManager: fileManager
                )
            } else {
                // Backward compatibility: older backups stored complete custom
                // skill folders under every workspace instead of a shared catalog.
                let portableSkills = portableWorkspace.appendingPathComponent(
                    "Skills",
                    isDirectory: true
                )
                var enabled = try WorkspaceSkillStore.enabledSkillNames(
                    in: workspace,
                    libraryRootURL: libraryRoot,
                    fileManager: fileManager
                )
                for skill in try childDirectoriesIfPresent(
                    of: portableSkills,
                    fileManager: fileManager
                ) where WorkspaceSkillStore.isValidSkillName(skill.lastPathComponent)
                    && !bundledSkillNames.contains(skill.lastPathComponent.lowercased()) {
                    enabled.insert(try WorkspaceSkillStore.importLegacySkill(
                        from: skill,
                        libraryRootURL: libraryRoot,
                        fileManager: fileManager
                    ))
                }
                if !enabled.isEmpty {
                    try WorkspaceSkillStore.applySelectionData(
                        JSONEncoder().encode(WorkspaceSkillSelection(names: enabled)),
                        to: workspace,
                        libraryRootURL: libraryRoot,
                        fileManager: fileManager
                    )
                }
            }

            try WorkspaceSkillStore.synchronizeWorkspace(
                workspace,
                libraryRootURL: libraryRoot,
                fileManager: fileManager
            )

            try mergeTree(
                from: portableWorkspace.appendingPathComponent("Revisions", isDirectory: true),
                to: workspace
                    .appendingPathComponent(".lamp", isDirectory: true)
                    .appendingPathComponent("revisions", isDirectory: true),
                allowedExtensions: ["json"],
                fileManager: fileManager
            )
            // The union merge above brings back any original that another Mac
            // still holds, even after it was compacted away here. Compacting the
            // merged set recognises those against the revisions that replaced them.
            //
            // The server is such a holder too, and the one that never lets go:
            // nothing compacts it and no tombstone covers a revision, so every
            // revision ever uploaded is still listed there. That is why the
            // gather claims the ones it has compacted away — otherwise each of
            // them arrives here, is written, and is deleted again on the line
            // below, on every pass, for ever
            // (`lamp-bible-core/Documentation/decisions/0016`).
            try DevotionalAgentRevisionStore.compact(in: workspace)

            try importConversations(
                from: portableWorkspace.appendingPathComponent(
                    conversationsDirectoryName,
                    isDirectory: true
                ),
                into: workspace,
                fileManager: fileManager
            )
        }
    }

    /// Chat transcripts travel; the providers' own session stores do not. A
    /// transcript is enough to read a conversation on another Mac and to carry it
    /// on from a recap, at a few kilobytes rather than the providers' private,
    /// version-specific files.
    private static let conversationsDirectoryName = "Conversations"

    private static func exportConversations(
        from workspace: URL,
        to destination: URL,
        installID: String,
        recordingUnder root: URL? = nil,
        into record: WorkspaceExportRecord? = nil,
        fileManager: FileManager
    ) throws {
        let source = AgentChatTranscriptStore.directory(in: workspace)
        guard fileManager.fileExists(atPath: source.path) else { return }
        for url in try childFiles(of: source, fileManager: fileManager)
        where AgentChatTranscriptStore.isTranscriptFilename(url.lastPathComponent) {
            // An unreadable transcript stays where it is rather than spreading.
            guard let transcript = try? AgentChatTranscriptStore.decode(Data(contentsOf: url))
            else { continue }
            let published = LampPath.relativePath(
                of: destination.appendingPathComponent(url.lastPathComponent), under: root ?? destination
            )
            // Written where the record can tell two published paths apart,
            // for the same reason a document is staged there: two transcript
            // names differing only in case are two published paths and one
            // file on a case-insensitive scratch volume, so the second would
            // go up under both names.
            let target = if let record, let root, let published {
                Self.stagedURL(for: published, under: root)
            } else {
                destination.appendingPathComponent(url.lastPathComponent)
            }
            try ensureSafeDestination(target, fileManager: fileManager)
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            // Stamped on the way out, so the other Mac can tell the session is
            // this one's even if the transcript predates ownership being recorded.
            try AgentChatTranscriptStore
                .encode(transcript.attributingSession(toInstall: installID))
                .write(to: target, options: .atomic)
            if let record, let published { record.place(target, at: published) }
        }
    }

    private static func importConversations(
        from source: URL,
        into workspace: URL,
        fileManager: FileManager
    ) throws {
        for incomingURL in try childFilesIfPresent(of: source, fileManager: fileManager)
        where AgentChatTranscriptStore.isTranscriptFilename(incomingURL.lastPathComponent) {
            guard let incoming = try? AgentChatTranscriptStore.decode(Data(contentsOf: incomingURL))
            else { continue }
            let localURL = AgentChatTranscriptStore.directory(in: workspace)
                .appendingPathComponent(incomingURL.lastPathComponent)

            let merged: AgentChatTranscript
            if fileManager.fileExists(atPath: localURL.path) {
                let values = try localURL.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey,
                ])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw LampSyncError.unsafeArchivePath
                }
                // Last-writer-wins by modification date would drop whichever side
                // chatted less recently, so the two copies are reconciled instead.
                if let local = try? AgentChatTranscriptStore.decode(Data(contentsOf: localURL)) {
                    merged = AgentChatTranscriptMerge.merge(local: local, incoming: incoming)
                    guard merged != local else { continue }
                } else {
                    merged = incoming
                }
            } else {
                merged = incoming
            }

            try ensureSafeDestination(localURL, fileManager: fileManager)
            try fileManager.createDirectory(
                at: localURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try AgentChatTranscriptStore.encode(merged).write(to: localURL, options: .atomic)
        }
    }

    /// Writes down the documents the ledger has just found gone from a
    /// workspace, for the next pass to tombstone (`LampSyncRemovedModules`),
    /// so the phone and other Macs delete theirs. A document is deleted
    /// everywhere by the manifest, as a deck is; the ledger's own record
    /// goes on serving the workspace's other files. Recorded once, as the
    /// deletion is first noticed, and dated then.
    static func recordDocumentDeletions(
        _ keys: [String], inWorkspace workspace: URL, libraryRoot: URL, fileManager: FileManager
    ) throws {
        let paths = keys.compactMap { key -> String? in
            guard let name = WorkspaceFileLedger.documentName(forKey: key) else { return nil }
            // Never one still there, however its name is spelled.
            guard !fileManager.fileExists(atPath: workspace.appendingPathComponent(name).path) else { return nil }
            return try? LampWritingWorkspaceLayout.documentPath(folder: workspace.lastPathComponent, name: name)
        }
        guard !paths.isEmpty else { return }
        let now = WorkspaceFileLedger.milliseconds(Date())
        try LampSyncRemovedModules.update(inLibraryAt: libraryRoot, fileManager: fileManager) { removed in
            for path in paths { removed.record(path, at: now) }
        }
    }

    private static func appending(_ components: [String], to root: URL) -> URL {
        components.reduce(root) { result, component in
            result.appendingPathComponent(component, isDirectory: true)
        }
    }

    private static func childDirectories(
        of directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        guard isSafeDirectory(directory) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ).filter { url in
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                return false
            }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private static func childDirectoriesIfPresent(
        of directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try childDirectories(of: directory, fileManager: fileManager)
    }

    private static func copyTree(
        from source: URL,
        to destination: URL,
        allowedExtensions: Set<String>? = nil,
        skippingToolFolders: Bool = false,
        recordingUnder root: URL? = nil,
        into record: WorkspaceExportRecord? = nil,
        staging: Bool = false,
        fileManager: FileManager
    ) throws {
        guard isSafeDirectory(source),
              let enumerator = fileManager.enumerator(
                at: source,
                includingPropertiesForKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
                ],
                options: [.skipsHiddenFiles]
              ) else { return }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            // A tool's output — `node_modules` and the like — is not a
            // source and is not published (`decisions/0023`).
            if skippingToolFolders, values.isDirectory == true,
               LampWritingWorkspaceLayout.toolFolders.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let allowedExtensions,
               !allowedExtensions.contains(url.pathExtension.lowercased()) { continue }
            guard let relativePath = LampPath.relativePath(of: url, under: source) else {
                throw LampSyncError.unsafeArchivePath
            }
            try copyPreservingModificationDate(
                from: url,
                to: destination.appendingPathComponent(relativePath),
                recordingUnder: root,
                into: record,
                staging: staging,
                fileManager: fileManager
            )
        }
    }

    @WritingWorkspaceFiles
    private static func mergeTree(
        from source: URL,
        to destination: URL,
        allowedExtensions: Set<String>? = nil,
        contextInstalled: ((String, Date) -> Void)? = nil,
        skipping shouldSkip: ((_ relativePath: String, _ modified: Int64) -> Bool)? = nil,
        fileManager: FileManager
    ) throws {
        guard isSafeDirectory(source),
              let enumerator = fileManager.enumerator(
                at: source,
                includingPropertiesForKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ],
                options: [.skipsHiddenFiles]
              ) else { return }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let allowedExtensions,
               !allowedExtensions.contains(url.pathExtension.lowercased()) { continue }
            guard let relativePath = LampPath.relativePath(of: url, under: source) else {
                throw LampSyncError.unsafeArchivePath
            }
            if let shouldSkip, shouldSkip(relativePath, modificationTime(of: url)) { continue }
            let target = destination.appendingPathComponent(relativePath)
            if let contextInstalled {
                if let date = try mergeDocument(from: url, to: target, context: true, fileManager: fileManager) {
                    contextInstalled(relativePath, date)
                }
            } else {
                try mergeFile(from: url, to: target, fileManager: fileManager)
            }
        }
    }

    /// What an export placed, and where it came from, for a caller that
    /// wants the paths rather than a second copy of the files.
    ///
    /// A pass stages a workspace so the exporter — the one place that knows
    /// what each published path is — decides the paths, and then enumerates
    /// what it wrote. Copying the files to do that was 2.9 s at two hundred
    /// and fifty workspaces, which with the per-pass compile cached and the
    /// hashing identity-keyed made it the largest thing a pass does. The cost
    /// is **per file, not per byte**: `copyItem` on APFS clones, so hard
    /// linking instead measured *slower* (4.8 s — tried and reverted), and
    /// what is left is five or so syscalls a file, fifteen thousand times.
    ///
    /// So a pass records instead: the path mapping stays exactly where it
    /// was, and nothing is copied for the kinds whose live file is what
    /// would be published anyway. What a writer can rewrite mid-pass is
    /// still copied — see `snapshotsWhatCanChangeUnderAPass`.
    public final class WorkspaceExportRecord: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [(path: String, url: URL, isFixedAtItsPath: Bool)] = []
        /// Where each path sits in `files`, so placing a path a second time
        /// replaces the first without a scan. A linear `removeAll` here cost
        /// more than the copying this record was written to remove: at two
        /// hundred and fifty workspaces it is fifteen thousand files, and the
        /// gather measured 7.1 s of string comparisons against 2.9 s of
        /// actual copies.
        private var placements: [String: Int] = [:]

        public init() {}

        /// - Parameter isFixedAtItsPath: whether nothing rewrites this file
        ///   where it sits. True for a file recorded in place whose bytes
        ///   only ever change by the file being replaced — a revision, a
        ///   context object. False for anything staged into the scratch
        ///   directory, which has a new path every pass, and false for a
        ///   file this export wrote there itself. Carried to
        ///   `LampSyncLocalFiles.Candidate`, where it decides whether a
        ///   digest may be kept against the file's identity
        ///   (`lamp-bible-core/Documentation/decisions/0011`).
        func place(_ source: URL, at path: String, isFixedAtItsPath: Bool = false) {
            lock.lock()
            defer { lock.unlock() }
            if let placement = placements[path] {
                files[placement] = (path, source, isFixedAtItsPath)
                return
            }
            placements[path] = files.count
            files.append((path, source, isFixedAtItsPath))
        }

        /// Everything the export placed, by its path within the backup root.
        public var placed: [(path: String, url: URL, isFixedAtItsPath: Bool)] {
            lock.lock()
            defer { lock.unlock() }
            return files
        }
    }

    /// Whether a file is one this may record or one it must snapshot.
    ///
    /// A recorded path is read again later, at the gather and at the upload,
    /// so recording the live file is only sound where nothing rewrites the
    /// file at that path in between.
    ///
    /// The upload no longer trusts the gather's digest — it takes its own
    /// copy and hashes that (`lamp-bible-core/Documentation/decisions/0009`),
    /// which is what makes a *recorded* path safe at all. What that does not
    /// buy is a path whose file is rewritten under the reader between the two:
    /// the digest the plan was made from would describe bytes nobody holds,
    /// and the pass would publish a file the plan never saw.
    ///
    /// Recorded, because the path's bytes are fixed: a revision (written once
    /// under a timestamped name) and a context file (content-addressed and
    /// read-only).
    ///
    /// Snapshotted, because a writer can rewrite them mid-pass: a document
    /// (a pane, an agent or a command-line tool), a custom skill
    /// (`WorkspaceSkillStore.saveSkill`) and the enabled-skills selection
    /// (`WorkspaceSkillStore.writeSelection`, on every tick of a checkbox).
    /// Those are five or six
    /// files a workspace against fifty-odd revisions, so the copy costs
    /// almost nothing and buys the whole question away.
    ///
    /// Transcripts and the portable ledger are produced into the scratch
    /// directory in any case: there is no live file holding those bytes.
    private static let snapshotsWhatCanChangeUnderAPass = true

    /// A real file, not a link to one and not a directory.
    private static func isPlainFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// Places a file: copied, or recorded where a record is being kept.
    ///
    /// `staging` copies it even then, and records the copy — for a file that
    /// can be rewritten at its path while the pass runs. See
    /// `snapshotsWhatCanChangeUnderAPass`.
    private static func copyPreservingModificationDate(
        from source: URL,
        to destination: URL,
        recordingUnder root: URL? = nil,
        into record: WorkspaceExportRecord? = nil,
        staging: Bool = false,
        fileManager: FileManager
    ) throws {
        guard let record, let root, let path = LampPath.relativePath(of: destination, under: root) else {
            try copyPreservingModificationDate(
                from: source, to: destination, fileManager: fileManager
            )
            return
        }
        if !staging {
            record.place(source, at: path, isFixedAtItsPath: true)
            return
        }
        // Staged under the published path's own digest rather than at the
        // destination, because two published paths can want the same file
        // there. A library on a case-sensitive volume can hold both
        // `Outline.md` and `outline.md`; the scratch directory is on the
        // system volume, which is case-insensitive, so the second copy
        // replaces the first and both paths would be published with the
        // second one's bytes. Caught by a Codex review. Nothing reads this
        // tree by name any more — the record carries the mapping — so the
        // name only has to be unique per published path.
        let staged = Self.stagedURL(for: path, under: root)
        try copyPreservingModificationDate(
            from: source, to: staged, fileManager: fileManager
        )
        record.place(staged, at: path)
    }

    /// Where a staged copy of `path` goes: one directory per published path,
    /// named by its digest, so no two published paths share a file.
    static func stagedURL(for path: String, under root: URL) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(20)
        return root
            .appendingPathComponent(stagedDirectoryName, isDirectory: true)
            .appendingPathComponent(String(digest), isDirectory: true)
            .appendingPathComponent((path as NSString).lastPathComponent)
    }

    /// Holds the staged copies of files a pass publishes from a snapshot.
    /// Hidden, so a tree walk that skips hidden files does not meet it.
    private static let stagedDirectoryName = ".staged"

    private static func copyPreservingModificationDate(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        let modifiedAt = LampFileModification.date(of: source)
        try ensureSafeDestination(destination, fileManager: fileManager)
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
        if let modifiedAt {
            try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: destination.path)
        }
    }

    @WritingWorkspaceFiles
    private static func mergeDocument(
        from source: URL, to destination: URL, context: Bool = false, fileManager: FileManager
    ) throws -> Date? {
        let values = try source.resourceValues(forKeys: [
            .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        try ensureSafeDestination(destination, fileManager: fileManager)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try LampWritingDocumentStore.mergeDownloaded(
            Data(contentsOf: source), modified: values.contentModificationDate, at: destination,
            fileManager: fileManager, notify: context ? nil : WorkspaceDocumentsTakenIn.shared.didPublish
        )?.modified
    }

    private static func mergeFile(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        let sourceValues = try source.resourceValues(forKeys: [
            .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else { return }
        let sourceData = try Data(contentsOf: source)

        if fileManager.fileExists(atPath: destination.path) {
            let destinationValues = try destination.resourceValues(forKeys: [
                .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
            ])
            guard destinationValues.isRegularFile == true,
                  destinationValues.isSymbolicLink != true else {
                throw LampSyncError.unsafeArchivePath
            }
            let destinationData = try Data(contentsOf: destination)
            guard shouldReplace(
                destinationData: destinationData,
                destinationDate: destinationValues.contentModificationDate,
                with: sourceData,
                sourceDate: sourceValues.contentModificationDate
            ) else { return }
        }

        try ensureSafeDestination(destination, fileManager: fileManager)
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try sourceData.write(to: destination, options: .atomic)
        if let modifiedAt = sourceValues.contentModificationDate {
            try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: destination.path)
        }
    }

    private static func shouldReplace(
        destinationData: Data,
        destinationDate: Date?,
        with sourceData: Data,
        sourceDate: Date?
    ) -> Bool {
        LampSyncMerge.shouldReplaceFile(
            currentData: destinationData,
            currentDate: destinationDate,
            incomingData: sourceData,
            incomingDate: sourceDate
        )
    }

    private static func ensureSafeDestination(
        _ destination: URL,
        fileManager: FileManager
    ) throws {
        var parent = destination.deletingLastPathComponent()
        while parent.path != "/" {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: parent.path, isDirectory: &isDirectory) {
                let values = try parent.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true, isDirectory.boolValue else {
                    throw LampSyncError.unsafeArchivePath
                }
                return
            }
            parent.deleteLastPathComponent()
        }
    }
}

/// The Mac's existing query names forward to the shared workspace queries.
extension LampWorkspaceSync {
    public static func claimableRevisionMembers(
        among members: some Collection<String>,
        heldAsFiles: Set<String>
    ) -> Set<String> {
        LampWorkspaceSources.claimableRevisionMembers(among: members, heldAsFiles: heldAsFiles)
    }

    @WritingWorkspaceFiles
    public static func sourceAttachmentTimes(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> [String: Int64] {
        LampWorkspaceSources.sourceAttachmentTimes(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    static func isHere(
        _ relativePath: String, inContextOf workspace: URL, fileManager: FileManager = .default
    ) -> Bool {
        LampWorkspaceSources.isHere(relativePath, inContextOf: workspace, fileManager: fileManager)
    }

    static func reachesWithoutALink(_ relativePath: String, under context: URL) -> Bool {
        LampWorkspaceSources.reachesWithoutALink(relativePath, under: context)
    }

    @WritingWorkspaceFiles
    public static func sourcesNotHere(
        in workspace: URL, fileManager: FileManager = .default
    ) -> [String: WorkspaceSourceAct] {
        LampWorkspaceSources.sourcesNotHere(in: workspace, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func requestedOffloads(
        inLibraryAt libraryRoot: URL, fileManager: FileManager = .default
    ) -> [(workspace: URL, paths: [String])] {
        LampWorkspaceSources.requestedOffloads(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func leavingSourceNames(
        in workspace: URL, fileManager: FileManager = .default
    ) -> [String] {
        LampWorkspaceSources.leavingSourceNames(in: workspace, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func offloadedSourceNames(in workspace: URL) -> [String] {
        LampWorkspaceSources.offloadedSourceNames(in: workspace)
    }

    @WritingWorkspaceFiles
    public static func takeReturnNotices(
        inLibraryAt libraryRoot: URL, fileManager: FileManager = .default
    ) -> (changed: [String], unmarked: [String]) {
        LampWorkspaceSources.takeReturnNotices(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func awaitedSourceNames(in workspace: URL) -> [String] {
        LampWorkspaceSources.awaitedSourceNames(in: workspace)
    }

    @discardableResult
    @WritingWorkspaceFiles
    public static func forgetActsNoLongerOnTheServer(
        inLibraryAt libraryRoot: URL,
        deleted: Set<String>,
        fileManager: FileManager = .default
    ) -> [String] {
        LampWorkspaceSources.forgetActsNoLongerOnTheServer(
            inLibraryAt: libraryRoot, deleted: deleted, fileManager: fileManager
        )
    }

    static func destinationIsObstructed(_ relativePath: String, inContextOf workspace: URL) -> Bool {
        LampWorkspaceSources.destinationIsObstructed(relativePath, inContextOf: workspace)
    }

    @WritingWorkspaceFiles
    public static func noteSourcesTheServerDoesNotName(
        inLibraryAt libraryRoot: URL,
        members: Set<String>,
        deleted: Set<String>,
        fileManager: FileManager = .default
    ) {
        LampWorkspaceSources.noteSourcesTheServerDoesNotName(
            inLibraryAt: libraryRoot, members: members, deleted: deleted, fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    static func unaccountedSourceNames(in workspace: URL) -> Set<String> {
        LampWorkspaceSources.unaccountedSourceNames(in: workspace)
    }

    @WritingWorkspaceFiles
    public static func sourcesOnlyOnTheServer(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> LampWorkspaceSources.ServerSourceInventory {
        LampWorkspaceSources.sourcesOnlyOnTheServer(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @discardableResult
    @WritingWorkspaceFiles
    public static func askForEverySourceOnTheServer(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Int {
        LampWorkspaceSources.askForEverySourceOnTheServer(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    public static func mayPointSync(at destination: String?, heldBy: String?) -> Bool {
        LampWorkspaceSources.mayPointSync(at: destination, heldBy: heldBy)
    }

    public static func mayReconcileOffloads(
        withManifestOf observed: String, heldBy: String?
    ) -> Bool {
        LampWorkspaceSources.mayReconcileOffloads(withManifestOf: observed, heldBy: heldBy)
    }

    @WritingWorkspaceFiles
    public static func offloadedSources(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Set<String> {
        LampWorkspaceSources.offloadedSources(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    public static func namesAsource(_ path: String) -> Bool {
        LampWorkspaceSources.namesAsource(path)
    }

    @WritingWorkspaceFiles
    public static func revisionMembersHeldWithoutAFile(
        members: some Collection<String>,
        heldAsFiles: Set<String>,
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Set<String> {
        LampWorkspaceSources.revisionMembersHeldWithoutAFile(
            members: members, heldAsFiles: heldAsFiles, inLibraryAt: libraryRoot, fileManager: fileManager
        )
    }

    static func workspaces(
        in libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws -> [URL] {
        try LampWorkspaceSources.workspaces(in: libraryRoot, fileManager: fileManager)
    }

    private static func isPortableDocument(_ url: URL) -> Bool {
        LampWorkspaceSources.isPortableDocument(url)
    }

    private static func childFiles(
        of directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try LampWorkspaceSources.childFiles(of: directory, fileManager: fileManager)
    }

    private static func childFilesIfPresent(
        of directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try LampWorkspaceSources.childFilesIfPresent(of: directory, fileManager: fileManager)
    }

    private static func modificationTime(of url: URL) -> Int64 {
        LampWorkspaceSources.modificationTime(of: url)
    }

    static func workspaceFiles(
        in workspace: URL,
        fileManager: FileManager
    ) throws -> [String: (url: URL, modified: Int64)] {
        try LampWorkspaceSources.workspaceFiles(in: workspace, fileManager: fileManager)
    }

    private static func isSafeDirectory(_ directory: URL) -> Bool {
        LampWorkspaceSources.isSafeDirectory(directory)
    }
}

public struct LampWebDAVCredentials: Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public struct LampWebDAVClient: Sendable, LampSyncRemoteStore {
    public let baseURL: URL
    public let credentials: LampWebDAVCredentials?
    private let storage: LampWebDAVStorage

    public init(
        baseURL: URL,
        credentials: LampWebDAVCredentials? = nil,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.storage = LampWebDAVStorage(
            baseURL: baseURL,
            credentials: credentials.map {
                .init(username: $0.username, password: $0.password)
            },
            session: session
        )
    }

    public func download(filename: String) async throws -> Data? {
        try validateFilename(filename)
        return try await mapped { try await storage.download(filename) }
    }

    public func download(relativePath: String) async throws -> Data? {
        try await mapped { try await storage.download(relativePath) }
    }

    public func read(path: String) async throws -> LampSyncRemoteFile? {
        try await mapped { try await storage.read(path: path) }
    }

    /// Forwarded, or the protocol's default fetches the whole body: an
    /// offload's read-back asks for no more than the copy it expects.
    public func readPrefix(path: String, count: Int) async throws -> LampSyncRemoteFile? {
        try await mapped { try await storage.readPrefix(path: path, count: count) }
    }

    public func list(directory: String) async throws -> [LampSyncRemoteEntry]? {
        try await mapped { try await storage.list(directory: directory) }
    }

    public func revision(path: String) async throws -> String? {
        try await mapped { try await storage.revision(path: path) }
    }

    public func write(
        _ data: Data,
        to path: String,
        condition: LampSyncWriteCondition
    ) async throws -> String? {
        try await mapped { try await storage.write(data, to: path, condition: condition) }
    }

    /// The streaming counterparts, forwarded so the Mac streams too. Without
    /// them the protocol's defaults hold the whole body in memory, and the
    /// archive is the whole library.
    public func read(path: String, into url: URL) async throws -> LampSyncDownloadedFile? {
        try await mapped { try await storage.read(path: path, into: url) }
    }

    public func write(
        fileAt url: URL,
        to path: String,
        condition: LampSyncWriteCondition
    ) async throws -> String? {
        try await mapped { try await storage.write(fileAt: url, to: path, condition: condition) }
    }

    /// Forwarded rather than left to the protocol's default, which throws
    /// `deleteUnsupported`: a store that cannot delete never reaps a
    /// tombstoned file, so the bytes would stay on the server for good.
    public func delete(path: String, condition: LampSyncWriteCondition) async throws {
        try await mapped { try await storage.delete(path: path, condition: condition) }
    }

    public func upload(_ data: Data, filename: String) async throws {
        try validateFilename(filename)
        try await mapped { try await storage.upload(data, to: filename) }
    }

    public func upload(_ data: Data, relativePath: String) async throws {
        try await mapped { try await storage.upload(data, to: relativePath) }
    }

    public func createDirectory(_ directory: String) async throws {
        let path = directory.unicodeScalars.last == "/" ? directory : directory + "/"
        try await mapped { try await storage.createDirectory(path) }
    }

    public func listModuleFilenames(directory: String) async throws -> [String] {
        let items = try await LampSyncModuleFolder.list(in: self, directory: directory)
        var seen = Set<String>()
        return items.compactMap { seen.insert($0.name).inserted ? $0.name : nil }
    }

    public func makeRequest(method: String, filename: String) throws -> URLRequest {
        try validateFilename(filename)
        do {
            return try storage.makeRequest(method: method, path: filename)
        } catch LampWebDAVStorage.StorageError.invalidPath {
            throw LampSyncError.unsafeArchivePath
        }
    }

    private func validateFilename(_ filename: String) throws {
        guard !filename.unicodeScalars.contains("/"), !filename.contains("..") else {
            throw LampSyncError.unsafeArchivePath
        }
    }

    private func mapped<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch LampWebDAVStorage.StorageError.invalidPath {
            throw LampSyncError.unsafeArchivePath
        } catch LampWebDAVStorage.StorageError.invalidResponse,
                LampWebDAVStorage.StorageError.invalidXML {
            throw LampSyncError.invalidResponse
        } catch LampWebDAVStorage.StorageError.preconditionFailed {
            throw LampSyncError.remoteChanged
        } catch LampWebDAVStorage.StorageError.httpStatus(let code) {
            throw LampSyncError.httpStatus(code)
        }
    }
}

/// Compatibility adapters are shared with iOS through LampModuleKit.
public typealias LampWebDAVPersonalArchiveKind = LampModuleKit.LampWebDAVPersonalArchiveKind
public typealias LampWebDAVPersonalArchiveAdapter = LampModuleKit.LampWebDAVPersonalArchiveAdapter

/// `LampSyncRefusal` because `mapped` translates the storage layer's errors
/// into these for the user's sake, and a translated refusal is still a
/// refusal. `LampSyncConditionalWrite.isRefusal` decides whether a
/// read-merge-retry reads again or gives up, and it recognises the storage
/// error, not this one — so without the conformance the settings bundle's
/// `update` would abandon a pass every time another device wrote first,
/// which is the one case it exists to recover from.
public enum LampSyncError: LocalizedError, LampSyncRefusal {
    case unsafeArchivePath
    case unsupportedArchiveVersion
    case invalidResponse
    case httpStatus(Int)
    case remoteChanged
    case archiveConversionFailed
    case invalidModuleJSON

    public var errorDescription: String? {
        switch self {
        case .unsafeArchivePath: "The sync archive contains an unsafe file path."
        case .unsupportedArchiveVersion: "This Lamp Bible sync archive version is not supported."
        case .invalidResponse: "The sync server returned an invalid response."
        case .httpStatus(let status): "The sync server returned HTTP status \(status)."
        case .remoteChanged: "The remote library changed while syncing. Sync again to merge it."
        case .archiveConversionFailed: "Lamp Bible could not prepare personal content for cross-device sync."
        case .invalidModuleJSON: "The WebDAV module JSON is not in a supported Lamp Bible format."
        }
    }

    /// Only `remoteChanged`, which is what a 412 or 428 becomes. The storage
    /// layer raises `preconditionFailed` for both and never reports either as
    /// an `httpStatus`, so no status code needs reading here.
    public var isRefusal: Bool {
        if case .remoteChanged = self { return true }
        return false
    }
}

/// What the Sync pane says above the list of decisions waiting.
///
/// Counted by kind rather than lumped together: "2 notes" tells someone where
/// to look in a way "2 items" does not.
public enum SyncConflictSummary {
    public static func text(for conflicts: [LampSyncConflict]) -> String {
        guard !conflicts.isEmpty else { return "" }
        let notes = conflicts.filter { $0.kind == .note }.count
        let writings = conflicts.count - notes
        var phrases: [String] = []
        if writings > 0 { phrases.append(writings == 1 ? "one writing" : "\(writings) writings") }
        if notes > 0 { phrases.append(notes == 1 ? "one note" : "\(notes) notes") }
        let subject = phrases.joined(separator: " and ")
        let capitalised = subject.prefix(1).uppercased() + subject.dropFirst()
        let verb = conflicts.count == 1 ? "was" : "were"
        let kept = conflicts.count == 1
            ? "Your copy is the one being kept"
            : "Your copies are the ones being kept"
        return "\(capitalised) \(verb) changed on two devices at the same moment, "
            + "so sync cannot tell which came later. \(kept) until you choose."
    }
}

/// The document bodies a sync pass has installed in a workspace, by digest.
///
/// The editor's poll sees any change to a document on disk, and cannot tell
/// the assistant writing one from a pass taking the phone's copy in: both
/// are a file that changed under it. Marking what the pass wrote would mark
/// the writer's own edits, made on their phone, as the assistant's.
///
/// A time would not settle it — the pass and the poll are not in step, and
/// a slow pass's write looks like a fast agent's. The pass knows the bytes
/// it writes, so it says so here, and the poll compares what it found with
/// them. Content is exact; it holds however late the poll is.
///
/// A few are kept for each document rather than one, so a poll that was
/// behind two of the pass's writes still recognises the older of them.
public final class WorkspaceDocumentsTakenIn: @unchecked Sendable {
    public static let shared = WorkspaceDocumentsTakenIn()

    private let lock = NSLock()
    private var digests: [Data: [String]] = [:]
    /// The last body a pass put at each path, kept whole.
    ///
    /// A digest answers "was this the pass's?", which is not enough: the
    /// editor can poll after a pass installed one body and the assistant
    /// then wrote over it, and the change it sees is the two together.
    /// Marked from the text the editor last held, the writer's own words
    /// — arrived from another device — are marked as the assistant's,
    /// and a restore would offer to take them out again. The pass's body
    /// is where the assistant's change actually begins.
    private var bodies: [Data: String] = [:]
    /// Enough to cover a poll that fell behind a pass; small enough that a
    /// workspace of documents costs nothing to remember.
    private static let kept = 8

    /// The route includes the library. Retain one body and the same small
    /// digest window the editor already uses. Decode outside the lock.
    func didPublish(_ change: LampDocumentPublication) {
        guard let data = change.installed else { return }
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data
        guard let text = String(validating: bytes, as: UTF8.self) else { return }
        let digest = Self.digest(of: bytes)
        lock.withLock {
            var kept = digests[change.route, default: []].filter { $0 != digest }
            kept.append(digest)
            digests[change.route] = Array(kept.suffix(Self.kept))
            bodies[change.route] = text
        }
    }

    public func lastTakenIn(at url: URL) -> String? {
        let route = LampDocumentPublication.route(url)
        return lock.withLock { bodies.removeValue(forKey: route) }
    }

    public func tookIn(_ text: String, at url: URL) -> Bool {
        let route = LampDocumentPublication.route(url)
        let digest = Self.digest(of: Data(text.utf8))
        return lock.withLock { digests[route, default: []].contains(digest) }
    }

    private static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

    /// A pass this Mac has been asked for that its own work would not start.
    ///
    /// The automatic pass runs when something a pass *carries* has changed —
    /// `LampSyncLocalWork.marks` reads the workspaces' files, and deliberately
    /// not the bookkeeping beside them, so that a pass writing its own ledger
    /// does not wake the next one. Asking for an offloaded source back writes
    /// only that bookkeeping: no file changes, so nothing would notice, and
    /// on an idle library Download waited for some unrelated edit before the
    /// file came home.
    ///
    /// So the ask is recorded here, and picked up by whichever comes first:
    /// the pane asking the controller directly, the reader window's poll, or
    /// the end of a pass that was already running when it was made.
    @MainActor
    public enum LampSyncRequest {
        private static var isPending = false

        /// Ask for a pass. Costs nothing if one is already wanted.
        public static func wantAPass() { isPending = true }

        /// Whether a pass was asked for, clearing the ask.
        public static func takePending() -> Bool {
            defer { isPending = false }
            return isPending
        }
    }
