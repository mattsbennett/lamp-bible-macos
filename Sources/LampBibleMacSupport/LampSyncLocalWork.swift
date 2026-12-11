import Foundation
import LampCore
import LampModuleKit

/// What this Mac has to publish that no ledger records, with its workspaces.
///
/// Core's `LampSyncLocalWork.marks(inLibraryAt:fileManager:)` reads the
/// library's half: the modules, a commentary's pictures, the record of
/// removed modules, the decks and the review marks. This adds what only the
/// Mac publishes: its custom skills, and each writing workspace's own files
/// and skill selection. Without it a workspace document edited, a source
/// gathered or a skill ticked waited on this Mac until somebody pressed Sync.
extension LampSyncLocalWork {
    /// Every mark this Mac compares, the library's and its workspaces'.
    ///
    /// `includingWorkspaceFiles` false where this Mac does not sync them
    /// (`WorkspaceFilesSync`): an attached PDF, a skill edited, a chat
    /// message would otherwise each start a pass with nothing to publish.
    /// Its label is required, so a call without it reads core's library half
    /// alone.
    public static func marks(
        inLibraryAt libraryRoot: URL,
        includingWorkspaceFiles: Bool,
        fileManager: FileManager = .default
    ) -> [String: Int64] {
        marks(inLibraryAt: libraryRoot, fileManager: fileManager).merging(
            workspaceMarks(
                inLibraryAt: libraryRoot, includingWorkspaceFiles: includingWorkspaceFiles,
                fileManager: fileManager
            )
        ) { first, _ in first }
    }

    /// The workspaces' half: the custom skills, and each workspace's own
    /// files and skill selection.
    public static func workspaceMarks(
        inLibraryAt libraryRoot: URL,
        includingWorkspaceFiles: Bool,
        fileManager: FileManager = .default
    ) -> [String: Int64] {
        let root = libraryRoot.standardizedFileURL
        var marks: [String: Int64] = [:]

        // The custom skills, which sync as one catalog for every workspace.
        // Walked, since a skill is a small folder of files somebody edits.
        if includingWorkspaceFiles {
            marks.merge(
                fileMarks(under: WorkspaceSkillStore.catalogDirectory(in: root), from: root, fileManager: fileManager)
                    .filter { !LampWritingWorkspaceLayout.hasPartStartingWithMark($0.key) }
            ) { first, _ in first }
        }

        // Each workspace's own files, by the same reading the export takes:
        // the documents a person wrote and the context they gathered. Not the
        // bookkeeping a pass writes beside them — the file ledger, the
        // compacted revisions — because a pass writing those would leave work
        // behind for the next pass to find, and the two would chase each
        // other for as long as the app was open.
        for workspace in (try? LampWorkspaceSync.workspaces(in: root, fileManager: fileManager)) ?? [] {
            let files = (try? LampWorkspaceSync.workspaceFiles(
                in: workspace, fileManager: fileManager
            )) ?? [:]
            for (key, file) in files
            where includingWorkspaceFiles || WorkspaceFileLedger.isDocumentKey(key) {
                marks["\(LampWorkspaceSync.portableDirectoryName)/\(workspace.lastPathComponent)/\(key)"] =
                    file.modified
            }
            // Which skills the writing has, its own and Lamp's: ticking one
            // writes only this file, and nothing else recorded it, so a tick
            // waited for some other change to be published.
            if includingWorkspaceFiles,
               let time = mark(of: WorkspaceSkillStore.selectionURL(in: workspace)) {
                marks["\(LampWorkspaceSync.portableDirectoryName)/\(workspace.lastPathComponent)/\(WorkspaceSkillStore.selectionFilename)"] = time
            }
        }

        return marks
    }
}
