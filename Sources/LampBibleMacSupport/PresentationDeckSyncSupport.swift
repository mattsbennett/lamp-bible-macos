import Foundation
import LampCore
import LampModuleKit

/// Carries presentation decks between Macs, and out to iPhone and iPad.
///
/// Each deck is one `.lampdeck` file, so decks merge the way workspace files do:
/// the most recently saved copy of each wins. Deletions are recorded too —
/// without that, the next sync would bring a deleted deck back from a copy that
/// predates its deletion. A deck saved after it was deleted elsewhere is kept,
/// as the newer change.
///
/// The paths, the deletion ledger, and the merge decision all live in
/// `LampCore` so the read-only iOS deck viewer resolves exactly the same
/// winners this does.
public enum LampPresentationDeckSync {
    static var portableDirectoryName: String { LampPresentationDeckStore.directoryName }
    static var deletionsFilename: String { LampPresentationDeckPortableLayout.deletionsFilename }
    private static var deckExtension: String { LampPresentationDeckPortableLayout.deckExtension }

    /// Records that a deck was deleted on this Mac, for sync to pass on.
    public static func recordDeletion(
        of deckID: String,
        in libraryRoot: URL,
        at date: Date = Date(),
        fileManager: FileManager = .default
    ) throws {
        let directory = decksDirectory(in: libraryRoot)
        var deletions = try loadDeletions(in: directory, fileManager: fileManager)
        deletions.record(deckID, at: date)
        try saveDeletions(deletions, in: directory, fileManager: fileManager)
    }

    /// This library's record of the decks it has deleted.
    ///
    /// Public because under Design B the record travels in the settings
    /// bundle rather than as a file beside the decks: a ledger published as a
    /// file would be won rather than merged, and two Macs deleting different
    /// decks would overwrite each other's record.
    public static func deletions(
        in libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws -> LampPresentationDeckDeletionLedger {
        try loadDeletions(in: decksDirectory(in: libraryRoot), fileManager: fileManager)
    }

    /// Folds another device's record into this library's and carries out
    /// whatever it says: a deck deleted elsewhere after this copy was saved
    /// goes, and one saved here since the deletion stays.
    ///
    /// The same decision `importDecks` makes, through the same planner, with
    /// nothing incoming — under B the decks themselves arrive as their own
    /// files, so only the deletions are left to apply.
    ///
    /// A deck file that does not decode and validate is skipped, as it is
    /// everywhere else here, which means a deletion can never be applied to
    /// one. Worth knowing before concluding a deletion was ignored: the
    /// planner only ever sees decks it could read.
    @discardableResult
    public static func applyDeletions(
        _ incoming: LampPresentationDeckDeletionLedger,
        in libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        let directory = decksDirectory(in: libraryRoot)
        let before = try loadDeletions(in: directory, fileManager: fileManager)
        var deletions = before
        deletions.merge(incoming)

        var localFiles: [String: URL] = [:]
        var local: [LampPresentationDeckRevision] = []
        for file in try deckFiles(in: directory, fileManager: fileManager) {
            guard let data = try? Data(contentsOf: file.url),
                  let deck = try? LampPresentationDeckStore.decode(data)
            else { continue }
            localFiles[deck.id] = file.url
            local.append(.init(deck: deck, data: data, modifiedAt: file.modified))
        }

        let plan = LampPresentationDeckPortablePull.plan(
            incoming: [], deletions: deletions, local: local
        )
        var removed: [String] = []
        for id in plan.deckIDsToDelete {
            guard let url = localFiles[id] else { continue }
            try fileManager.removeItem(at: url)
            removed.append(id)
        }
        // Only when the join moved it. Rewriting an unchanged ledger on
        // every pass is a write for nothing, and it dates a file that other
        // things read: it is how this library came to look as though it had
        // work to publish each time it published (`LampSyncLocalWork`).
        if deletions != before {
            try saveDeletions(deletions, in: directory, fileManager: fileManager)
        }
        return removed.sorted()
    }

    /// Removes the decks of writings that have been deleted.
    ///
    /// Deleting a writing used to leave its decks behind for ever: nothing on
    /// either delete path touched them, so they sat in Slide Studio pointing
    /// at nothing, and the phone showed them too.
    ///
    /// Read off the deletion ledger rather than told what a pass removed,
    /// which is what makes it work in the three cases a report cannot reach.
    /// A writing's row and its deletion record commit in one transaction and
    /// its decks cannot be in it, so a crash between the two would lose the
    /// list for good. A deck that arrives *after* its writing was deleted —
    /// from another Mac, or a later pull — was never in any such list to
    /// begin with. And a deletion made on the phone reaches this library as a
    /// ledger entry and nothing else, since the phone never publishes decks.
    /// Against the ledger all three are the same case, and running it twice
    /// changes nothing the first run did not.
    ///
    /// A writing still held is not deleted whatever the ledger says, and a
    /// ledger with no record of a writing deletes none of its decks — so a
    /// library that is empty, or half way through its first sync, removes
    /// nothing. The deed itself goes through `applyDeletions`, so a deck saved
    /// since its writing went is kept by the same rule that keeps one saved
    /// since it was deleted elsewhere.
    @discardableResult
    public static func removeDecksOfDeletedWritings(
        heldWritingIDs: Set<String>,
        deletedWritings: LampPersonalDeletionLedger,
        in libraryRoot: URL,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> [String] {
        // Folded, because a writing's identifier is not spelled the same on
        // every platform and both the ledger and a deck's source are matched
        // exactly everywhere else.
        var deletedAt: [String: Int64] = [:]
        for (key, entry) in deletedWritings.entries(of: .devotional) {
            guard let when = entry.deletedAt else { continue }
            let folded = key.lowercased()
            deletedAt[folded] = max(deletedAt[folded] ?? Int64.min, when)
        }
        guard !deletedAt.isEmpty else { return [] }
        let held = Set(heldWritingIDs.map { $0.lowercased() })

        var incoming = LampPresentationDeckDeletionLedger()
        for file in try deckFiles(in: decksDirectory(in: libraryRoot), fileManager: fileManager) {
            guard let data = try? Data(contentsOf: file.url),
                  let deck = try? LampPresentationDeckStore.decode(data),
                  // Either of the format's names for a writing: a deck that
                  // came in with an imported writing is named `writing`.
                  let writing = deck.writingID?.lowercased(),
                  !held.contains(writing),
                  let when = deletedAt[writing]
            else { continue }
            // The writing's own time, not now: a deck edited since is newer
            // than its writing's deletion and survives, which is the rule
            // already in force for a deck deleted on another Mac. The ledger
            // counts in milliseconds and this one in seconds. But never
            // later than now: a writing's deletion is stamped after the copy
            // it removed, which can be dated ahead of this clock, and a deck
            // tombstone that far on would take a deck saved here afterwards,
            // even one restored with its writing.
            let deleted = Date(timeIntervalSince1970: Double(when) / 1000)
            incoming.record(deck.id, at: min(deleted, now))
        }
        guard !incoming.isEmpty else { return [] }

        let removed = try applyDeletions(incoming, in: libraryRoot, fileManager: fileManager)
        if !removed.isEmpty {
            try? pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager)
        }
        return removed
    }

    public static func exportDecks(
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

    public static func importDecks(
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
    public static func pruneUnreferencedAssets(
        in libraryRoot: URL,
        fileManager: FileManager = .default
    ) throws {
        try pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager, afterReading: {})
    }

    /// The prune, with `afterReading` run once the holds are read and
    /// before anything is removed: for a test to take a hold between.
    static func pruneUnreferencedAssets(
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

    private struct DeckFile {
        let url: URL
        let modified: Date
    }

    private static func decksDirectory(in libraryRoot: URL) -> URL {
        LampPresentationDeckStore(rootURL: libraryRoot).decksDirectoryURL
    }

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

    /// Regular `.lampdeck` files directly in `directory`, never followed links.
    private static func deckFiles(in directory: URL, fileManager: FileManager) throws -> [DeckFile] {
        guard isPlainDirectory(directory, fileManager: fileManager) else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension.lowercased() == deckExtension }
        .compactMap { url in
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return DeckFile(url: url, modified: values.contentModificationDate ?? .distantPast)
        }
    }

    private static func isPlainDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        else { return false }
        return true
    }

    // MARK: - Deletions

    private static func loadDeletions(
        in directory: URL,
        fileManager: FileManager
    ) throws -> LampPresentationDeckDeletionLedger {
        let url = directory.appendingPathComponent(deletionsFilename)
        guard fileManager.fileExists(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
              let data = try? Data(contentsOf: url)
        else { return LampPresentationDeckDeletionLedger() }
        return LampPresentationDeckDeletionLedger.decoded(from: data)
    }

    private static func saveDeletions(
        _ deletions: LampPresentationDeckDeletionLedger,
        in directory: URL,
        fileManager: FileManager
    ) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try deletions.encoded()
            .write(to: directory.appendingPathComponent(deletionsFilename), options: .atomic)
    }
}
