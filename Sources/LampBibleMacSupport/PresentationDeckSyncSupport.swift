import Foundation
import LampCore
import LampModuleKit
import OSLog

public extension LampLibrary {
    /// Core's sweep of the decks of deleted writings, pruning the pictures no
    /// deck names once decks have gone.
    nonisolated func removeDecksOfDeletedWritings(inUse: @escaping LampSyncWritingFiles.InUse) async throws {
        let root = rootURL
        try await removeDecksOfDeletedWritings(inUse: inUse, afterRemovingDecks: {
            LampPresentationDeckSync.pruneAssetsAfterRemovingDecks(in: root)
        })
    }
}

/// The Mac also prunes assets after a deck deletion, respecting Studio and import undo.
public extension LampPresentationDeckSync {
    /// Removes images no deck in `libraryRoot` references any more, and
    /// nothing in the app holds (`LampPresentationAssetHolds`): a picture
    /// Studio is adding, a still being drawn, and what Studio's undo or its
    /// deck on screen names before it is saved. Nor what an import's undo or
    /// a draft shows, both kept in `applicationSupportURL`. Called when a
    /// deck is deleted, not on every sync.
    static func pruneUnreferencedAssets(
        in libraryRoot: URL,
        applicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL(),
        fileManager: FileManager = .default
    ) throws {
        try pruneUnreferencedAssets(
            in: libraryRoot, applicationSupportURL: applicationSupportURL, fileManager: fileManager, afterReading: {})
    }

    /// The prune after decks have gone, which their removal doesn't fail
    /// over. What stopped it is logged, or pictures nothing shows would pile
    /// up with no trace of why: one file that can't be read stops every one.
    static func pruneAssetsAfterRemovingDecks(
        in libraryRoot: URL, fileManager: FileManager = .default,
        log: (_ reason: String) -> Void = { reason in
            Logger(subsystem: "com.neus.Lamp-Bible.macOS", category: "presentations")
                .error("Unused presentation pictures were not removed (\(reason, privacy: .private))")
        }
    ) {
        do {
            try pruneUnreferencedAssets(in: libraryRoot, fileManager: fileManager)
        } catch {
            log(error.localizedDescription)
        }
    }

    /// The prune, with `afterReading` run once the holds are read and
    /// before anything is removed: for a test to take a hold between.
    internal static func pruneUnreferencedAssets(
        in libraryRoot: URL, applicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL(),
        fileManager: FileManager, afterReading: () throws -> Void
    ) throws {
        // Read once the folder is listed (core record 0137): what the app
        // holds (`LampPresentationAssetHolds`), the pictures a deck an
        // import changed or made would show again if that import were undone,
        // kept while it can be, from the import's undo record on disk, and
        // those a draft shows.
        try LampPresentationDeckStore(rootURL: libraryRoot).pruneUnreferencedAssets(keeping: {
            let shown = applicationSupportURL.map {
                LampWritingImportUndoHistory.deckAssetNames(inApplicationSupport: $0)
                    .union(LampSlideStudioDrafts.assetNames(inApplicationSupport: $0))
            } ?? []
            let kept = shown.union(LampPresentationAssetHolds.held())
            try afterReading()
            return kept
        }, removing: LampPresentationAssetHolds.removeUnheld, fileManager: fileManager)
    }

}
