import Foundation
import LampCore
import LampModuleKit

/// The Mac also prunes assets after a deck deletion, respecting Studio and import undo.
public extension LampPresentationDeckSync {
    /// `removeDecksOfDeletedWritings`, pruning the pictures no deck names
    /// once decks have gone, as every caller on the Mac does.
    @discardableResult
    static func removeDecksOfDeletedWritings(
        heldWritingIDs: Set<String>, openWritingIDs: Set<String> = [],
        deletedWritings: LampPersonalDeletionLedger,
        in libraryRoot: URL,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> [String] {
        try removeDecksOfDeletedWritings(
            heldWritingIDs: heldWritingIDs, openWritingIDs: openWritingIDs, deletedWritings: deletedWritings,
            in: libraryRoot, fileManager: fileManager, now: now,
            afterRemovingDecks: { try? pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager) }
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

}
