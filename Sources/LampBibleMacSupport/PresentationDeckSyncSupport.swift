import Foundation
import LampCore
import LampModuleKit

/// Carries presentation decks between Macs, and out to iPhone and iPad.
///
/// Each deck is one `.lampdeck` file, so decks merge the way workspace files do:
/// the most recently saved copy of each wins. The deletion ledger and its
/// carrying out are core's (`LampPresentationDeckSync`, in `LampCore`); this
/// is the Mac's half: decks to and from a backup, and the pictures no deck
/// names any more.
public extension LampPresentationDeckSync {
    /// `removeDecksOfDeletedWritings`, pruning the pictures no deck names
    /// once decks have gone, as every caller on the Mac does.
    @discardableResult
    static func removeDecksOfDeletedWritings(
        heldWritingIDs: Set<String>,
        deletedWritings: LampPersonalDeletionLedger,
        in libraryRoot: URL,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> [String] {
        try removeDecksOfDeletedWritings(
            heldWritingIDs: heldWritingIDs, deletedWritings: deletedWritings,
            in: libraryRoot, fileManager: fileManager, now: now,
            afterRemovingDecks: { try? pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager) }
        )
    }

    static func exportDecks(
        from libraryRoot: URL,
        to backupRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        let source = decksDirectory(in: libraryRoot)
        let destination = portableDirectory(in: backupRoot)
        for deck in try deckFiles(in: source, fileManager: fileManager) {
            // A deck this Mac can't read stays where it is rather than spreading.
            guard (try? LampPresentationDeckStore.decode(Data(contentsOf: deck.url))) != nil
            else { continue }
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            let copy = destination.appendingPathComponent(deck.url.lastPathComponent)
            if fileManager.fileExists(atPath: copy.path) { try fileManager.removeItem(at: copy) }
            try fileManager.copyItem(at: deck.url, to: copy)
            try fileManager.setAttributes([.modificationDate: deck.modified], ofItemAtPath: copy.path)
        }
        let deletions = try loadDeletions(in: source, fileManager: fileManager)
        if !deletions.isEmpty {
            try saveDeletions(deletions, in: destination, fileManager: fileManager)
        }
        try copyAssets(
            from: assetsDirectory(in: libraryRoot),
            to: portableAssetsDirectory(in: backupRoot),
            fileManager: fileManager
        )
    }

    static func importDecks(
        from backupRoot: URL,
        into libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        let source = portableDirectory(in: backupRoot)
        let destination = decksDirectory(in: libraryRoot)
        guard isPlainDirectory(source, fileManager: fileManager) else { return }
        if fileManager.fileExists(atPath: destination.path) {
            guard isPlainDirectory(destination, fileManager: fileManager) else { return }
        }

        var deletions = try loadDeletions(in: destination, fileManager: fileManager)
        deletions.merge(try loadDeletions(in: source, fileManager: fileManager))

        // Found by the deck's ID rather than its filename, so each deck keeps
        // the one file the store would give it.
        var localFiles: [String: URL] = [:]
        var local: [LampPresentationDeckRevision] = []
        for file in try deckFiles(in: destination, fileManager: fileManager) {
            guard let data = try? Data(contentsOf: file.url),
                  let deck = try? LampPresentationDeckStore.decode(data)
            else { continue }
            localFiles[deck.id] = file.url
            local.append(.init(deck: deck, data: data, modifiedAt: file.modified))
        }

        var incomingFilenames: [String: String] = [:]
        var incoming: [LampPresentationDeckRevision] = []
        for file in try deckFiles(in: source, fileManager: fileManager) {
            guard let data = try? Data(contentsOf: file.url),
                  let deck = try? LampPresentationDeckStore.decode(data)
            else { continue }
            incomingFilenames[deck.id] = file.url.lastPathComponent
            incoming.append(.init(deck: deck, data: data, modifiedAt: file.modified))
        }

        let plan = LampPresentationDeckPortablePull.plan(
            incoming: incoming,
            deletions: deletions,
            local: local
        )

        for revision in plan.decksToSave {
            let target = localFiles[revision.id]
                ?? destination.appendingPathComponent(
                    incomingFilenames[revision.id] ?? "\(revision.id).\(deckExtension)"
                )
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            try revision.data.write(to: target, options: .atomic)
            try fileManager.setAttributes(
                [.modificationDate: revision.modifiedAt],
                ofItemAtPath: target.path
            )
            localFiles[revision.id] = target
        }

        // Deleted elsewhere since this copy was last saved.
        for id in plan.deckIDsToDelete {
            guard let url = localFiles[id] else { continue }
            try fileManager.removeItem(at: url)
        }

        if !deletions.isEmpty {
            try saveDeletions(deletions, in: destination, fileManager: fileManager)
        }

        // Images have no deletion ledger of their own, so they union-merge and
        // are then kept only for as long as some deck still names them. A
        // deletion ledger for assets would race the deck that still needs the
        // file; reachability cannot.
        try copyAssets(
            from: portableAssetsDirectory(in: backupRoot),
            to: assetsDirectory(in: libraryRoot),
            fileManager: fileManager
        )
    }

    /// Removes images no deck in `libraryRoot` references any more, and
    /// nothing in the app holds (`LampPresentationAssetHolds`): a picture
    /// Studio is adding, a still being drawn, and what Studio's undo or its
    /// deck on screen names before it is saved. Called when a deck is
    /// deleted, not on every sync.
    static func pruneUnreferencedAssets(
        in libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        try pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager, afterReading: {})
    }

    /// The prune, with `afterReading` run once the holds are read and
    /// before anything is removed: for a test to take a hold between.
    internal static func pruneUnreferencedAssets(
        in libraryRoot: URL, fileManager: FileManager, afterReading: () throws -> Void
    ) throws {
        // Read once the folder is listed (core record 0137): what the app
        // holds (`LampPresentationAssetHolds`), and the pictures a deck an
        // import changed or made would show again if that import were undone,
        // kept while it can be, from the import's undo record on disk.
        try LampPresentationDeckStore(rootURL: libraryRoot).pruneUnreferencedAssets(keeping: {
            let undoable = LampAgentDescriptorStore.defaultApplicationSupportURL().map {
                LampWritingImportUndoHistory.deckAssetNames(inApplicationSupport: $0)
            } ?? []
            let kept = undoable.union(LampPresentationAssetHolds.held())
            try afterReading()
            return kept
        }, removing: LampPresentationAssetHolds.removeUnheld, fileManager: fileManager)
    }

    // MARK: - Files

    private static func assetsDirectory(in libraryRoot: URL) -> URL {
        LampPresentationDeckStore(rootURL: libraryRoot).assetsDirectoryURL
    }

    private static func portableAssetsDirectory(in backupRoot: URL) -> URL {
        portableDirectory(in: backupRoot)
            .appendingPathComponent(
                LampPresentationDeckStore.assetsDirectoryName,
                isDirectory: true
            )
    }

    /// Newest-wins per file, the way workspace documents merge. Nothing here
    /// deletes: an image only leaves when no deck references it.
    private static func copyAssets(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        guard isPlainDirectory(source, fileManager: fileManager) else { return }
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
        ]
        for url in try fileManager.contentsOfDirectory(
            at: source, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            // Newest wins, to the millisecond as the merge counts, so a copy
            // already held that is newer would be kept anyway: don't read
            // either. One as new and the same size is taken to be the same
            // file, as the phone takes it: the bytes would only decide a tie
            // between two different files of one name, written in the same
            // millisecond at the same size, and Slide Studio names every
            // file it writes afresh. A deck's videos run to many megabytes,
            // and this runs on every sync.
            if let held = try? destination.appendingPathComponent(url.lastPathComponent)
                .resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
               held.isRegularFile == true,
               let heldDate = held.contentModificationDate,
               let incomingDate = values.contentModificationDate {
                let heldTick = (heldDate.timeIntervalSince1970 * 1_000).rounded(.down)
                let incomingTick = (incomingDate.timeIntervalSince1970 * 1_000).rounded(.down)
                if heldTick > incomingTick || (heldTick == incomingTick && held.fileSize == values.fileSize) {
                    continue
                }
            }
            let incoming = LampPresentationAssetRevision(
                name: url.lastPathComponent, data: try Data(contentsOf: url),
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
            try LampPresentationAssetFiles.merge([incoming], into: destination, fileManager: fileManager)
        }
    }

    private static func portableDirectory(in backupRoot: URL) -> URL {
        backupRoot
            .appendingPathComponent(LampPortableBackupLayout.workspacesDirectory, isDirectory: true)
            .appendingPathComponent(portableDirectoryName, isDirectory: true)
    }

}
