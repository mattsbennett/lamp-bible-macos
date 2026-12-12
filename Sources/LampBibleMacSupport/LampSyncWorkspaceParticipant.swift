import Foundation
import LampCore
import LampModuleKit

/// Supplies the Mac's workspace exporter and importer to a library pass.
/// Core owns the stores, including the ledger and source removals.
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
