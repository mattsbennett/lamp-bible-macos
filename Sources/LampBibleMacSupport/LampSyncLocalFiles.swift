import Foundation
import LampCore
import LampModuleKit

/// The files this Mac publishes from its agent workspaces.
///
/// Core gathers what a library holds (`LampCore`'s `LampSyncLocalFiles`
/// extension): its modules, its collections, the files a writing or a note
/// embeds, a book's and a commentary's pictures, its decks and its review
/// marks. This is what only the Mac keeps: each writing workspace's own files
/// and documents, which its exporter places.
extension LampSyncLocalFiles {
    /// The files in the Mac's agent workspaces.
    ///
    /// Not enumerated from the library directly, because the published shape
    /// is not the stored one: `AgentWorkspaces/Writing/<ws>/outline.md`
    /// becomes `Workspaces/Writing/<ws>/Documents/outline.md`, with
    /// context, enabled skills, revisions and conversations each moved and
    /// some of them transformed. That mapping has one home — the exporter —
    /// and reimplementing it here as path arithmetic would be a second copy
    /// to drift.
    ///
    /// So the real exporter runs and says what it placed and where each file
    /// came from (`LampWorkspaceSync.WorkspaceExportRecord`). Its top folder
    /// is already `Workspaces`, so each relative path *is* the remote path.
    ///
    /// It used to copy every file into the scratch directory and enumerate
    /// what it had written — 2.9 s at two hundred and fifty workspaces,
    /// which made it the largest thing a pass did. Nothing is copied now
    /// except the documents, whose digest a later pass judges an edit by, and
    /// the transcripts and ledgers, whose bytes exist nowhere else.
    ///
    /// Decks and their images come out of the same exporter, since it calls
    /// the deck export too, and are skipped here: they are their own kinds,
    /// enumerated from the library. The deck deletion ledger is skipped for
    /// the same reason it is everywhere — it travels in the bundle. Both fall
    /// out of asking the layout what each path is, rather than being listed
    /// by hand.
    /// On `WritingWorkspaceFiles`: this exports the live library into the
    /// scratch directory, so it reads workspaces a pane may be writing.
    ///
    /// `includingWorkspaceFiles` false where this Mac does not sync them
    /// (`WorkspaceFilesSync`): the export still runs, for the documents and
    /// for what it records of them, and only documents are offered.
    @WritingWorkspaceFiles
    public static func workspaceFiles(
        inLibraryAt libraryRoot: URL,
        stagingIn scratch: URL,
        includingWorkspaceFiles: Bool = true,
        fileManager: FileManager = .default
    ) throws -> [Candidate] {
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
        let record = LampWorkspaceSync.WorkspaceExportRecord()
        try LampWorkspaceSync.exportPortableWorkspaces(
            from: libraryRoot, to: scratch, writingFolder: .perFile,
            recording: record, includingWorkspaceFiles: includingWorkspaceFiles, fileManager: fileManager
        )
        return record.placed.compactMap { path, url, isFixedAtItsPath in
            switch LampSyncFolderLayout.kind(of: path) {
            case .workspaceFile where includingWorkspaceFiles:
                return Candidate(
                    path: path, kind: .workspaceFile, url: url,
                    isFixedAtItsPath: isFixedAtItsPath
                )
            case .writingDocument:
                // Published under its name in NFC, as the phone names it: a
                // name macOS hands back decomposed is the same document.
                guard let document = LampWritingWorkspaceLayout.document(ofPath: path),
                      let published = try? LampWritingWorkspaceLayout.documentPath(
                          folder: document.folder, name: document.name
                      ) else { return nil }
                return Candidate(
                    path: published, kind: .writingDocument, url: url,
                    isFixedAtItsPath: isFixedAtItsPath
                )
            default:
                // Decks and their images, and anything else the exporter
                // places that is not a workspace's: each kind has its own
                // gatherer. A commentary's pictures never come out of it.
                return nil
            }
        }
    }
}
