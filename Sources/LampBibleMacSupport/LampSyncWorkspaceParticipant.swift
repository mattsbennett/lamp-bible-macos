import Foundation
import LampCore
import LampModuleKit

/// The Mac's writing workspaces, as core's `LampSyncLibrarySide` takes them
/// in: workspace files, a writing's documents and its sources, by the
/// Mac's importer and ledgers.
///
/// Core does what is the same for every client: where a file goes, which
/// body a document keeps (`LampWritingDocumentStore`), and when a document
/// deleted here during a pass stays deleted. This is what only the Mac has:
/// the importer that reads a workspace as a tree and the file ledger
/// that says what the last sync held.
///
/// Unchecked because of its `FileManager`, which it only asks, as the pass
/// library it came out of did.
public struct LampSyncWorkspaceParticipant: LampSyncPassParticipant, @unchecked Sendable {
    private let libraryRoot: URL
    private let fileManager: FileManager
    /// Read once, where the pass starts (`WorkspaceFilesSync`).
    public let syncsWorkspaceFiles: Bool

    public init(libraryRoot: URL, syncsWorkspaceFiles: Bool = true, fileManager: FileManager = .default) {
        self.libraryRoot = libraryRoot
        self.syncsWorkspaceFiles = syncsWorkspaceFiles
        self.fileManager = fileManager
    }

    /// Asked each time, as the documents' store always was: finding the root
    /// also moves a library's workspaces out of their old folder.
    public var documentsRoot: URL {
        LampWritingWorkspace.root(libraryRootURL: libraryRoot, fileManager: fileManager)
    }

    public var deviceName: String { Host.current().localizedName ?? "Mac" }

    /// One call rather than one per file, because the importer reads a tree:
    /// it resolves each workspace's documents against its context, its
    /// enabled skills and its file ledger, and a document imported without
    /// them would be judged against nothing.
    @WritingWorkspaceFiles
    public func takeInWorkspaceFiles(stagedIn folder: URL) async throws {
        try LampWorkspaceSync.importPortableWorkspaces(
            from: folder, into: libraryRoot, writingFolder: .perFile, fileManager: fileManager
        )
    }

    /// Through the store, so the shared object goes when nothing links to it
    /// any more: a source removed without pruning leaves its bytes in the
    /// content-addressed store for ever, which is most of what this deletion
    /// exists to reclaim.
    ///
    /// A source this Mac does not have is nothing to do: it may have been
    /// offloaded, or never fetched here. The offload note goes either way, or
    /// the gather would go on withholding a member that no longer exists.
    @WritingWorkspaceFiles
    public func removeContextFile(
        folder: String, relativePath: String, expecting digest: String?, attachment: LampSyncSourceAttachment?
    ) async throws {
        try WorkspaceContextFileStore.removeDeletedSource(
            relativePath: relativePath, expecting: digest, attachment: attachment,
            in: documentsRoot.appendingPathComponent(folder, isDirectory: true),
            libraryRootURL: libraryRoot,
            fileManager: fileManager
        )
    }

    // MARK: - What a pass gathers

    /// By the workspace exporter, which knows the published shape
    /// (`LampSyncLocalFiles.workspaceFiles`).
    @WritingWorkspaceFiles
    public func workspaceCandidates(stagingIn folder: URL) async throws -> [LampSyncLocalFiles.Candidate] {
        try LampSyncLocalFiles.workspaceFiles(
            inLibraryAt: libraryRoot, stagingIn: folder,
            includingWorkspaceFiles: syncsWorkspaceFiles, fileManager: fileManager
        )
    }
}
