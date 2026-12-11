import Foundation
import LampCore
import LampModuleKit

/// The Mac's writing workspaces, as core's `LampSyncLibrarySide` takes them
/// in: workspace files, a writing's documents, its sources and the custom
/// skills, each by the Mac's own stores and ledgers.
///
/// Core does what is the same for every client: where a file goes, which
/// body a document keeps (`LampWritingDocumentStore`), and when a document
/// deleted here during a pass stays deleted. This is what only the Mac has:
/// the importer that reads a workspace as a tree, the workspace file ledger
/// that says what the last sync held, and the editor's record of what a
/// pass wrote (`WorkspaceDocumentsTakenIn`).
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
    public func removeContextFile(folder: String, relativePath: String) async throws {
        try WorkspaceContextFileStore.removeDeletedSource(
            relativePath: relativePath,
            in: documentsRoot.appendingPathComponent(folder, isDirectory: true),
            libraryRootURL: libraryRoot,
            fileManager: fileManager
        )
    }

    /// On the workspace files' owner, as the reader's own removal is, and
    /// against the live file: one edited here since it was last agreed is
    /// kept. A skill no longer whole leaves the writings that used it.
    @WritingWorkspaceFiles
    public func removeSkillFile(name: String, relativePath: String, agreedDigest: String?) async throws {
        try WorkspaceSkillStore.removeDeletedSkillFile(
            name: name, relativePath: relativePath,
            in: libraryRoot, agreedDigest: agreedDigest, fileManager: fileManager
        )
    }

    /// By the workspace's file ledger, which records what the last sync
    /// held, read on its owner.
    @WritingWorkspaceFiles
    public func lastSyncHeld(document name: String, inFolder folder: String) async -> Bool {
        let key = WorkspaceFileLedger.documentKey(name)
        return WorkspaceFileLedger.load(in: workspace(folder)).synced.map { synced in
            synced.keys.contains { WorkspaceFileLedger.normalized($0) == key }
        } == true
    }

    /// The editor's poll sees only that a file changed, and between a write
    /// and its provenance being recorded it would read a pass's work as the
    /// assistant's, marking the writer's own words from another device.
    ///
    /// Recorded as the editor reads the file, without a byte-order mark, so
    /// a body that begins with one is still recognised as the pass's; and
    /// not at all where it is not UTF-8, which the editor does not read, so
    /// no lossy reading of it becomes the baseline a later review starts from.
    public func willTakeIn(_ body: Data, at path: String) {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        let text = body.starts(with: mark) ? Data(body.dropFirst(mark.count)) : body
        guard String(data: text, encoding: .utf8) != nil else { return }
        WorkspaceDocumentsTakenIn.shared.tookIn(text, at: path)
    }

    /// Noted in the workspace's ledger, on its owner, so a source asked for
    /// back at the same moment is not written over, and at the date core
    /// read as the pass left it, not at the file as it is by now. Best
    /// effort: a ledger that cannot be written leaves the next comparison to
    /// find it.
    @WritingWorkspaceFiles
    public func didSync(document name: String, inFolder folder: String, modified: Date?) async {
        let workspace = workspace(folder)
        var ledger = WorkspaceFileLedger.load(in: workspace)
        // A workspace a pass has just made has no baseline yet, and with
        // none a document removed before the next export would never be
        // seen to go: the first comparison only records what is there.
        if ledger.synced == nil, let files = try? LampWorkspaceSync.workspaceFiles(in: workspace, fileManager: fileManager) {
            ledger.noteChanges(present: files.mapValues(\.modified))
        }
        ledger.noteSynced(
            WorkspaceFileLedger.documentKey(name),
            modified: modified.map(WorkspaceFileLedger.milliseconds)
        )
        try? ledger.save(in: workspace)
    }

    private func workspace(_ folder: String) -> URL {
        documentsRoot.appendingPathComponent(folder, isDirectory: true)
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

    /// Read from each workspace's ledger, never from what is missing: absence
    /// is not a fact about intent.
    @WritingWorkspaceFiles
    public func offloadedSources() async -> Set<String> {
        LampWorkspaceSync.offloadedSources(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    /// The revisions compaction folded into the one that replaced them.
    @WritingWorkspaceFiles
    public func membersHeldWithoutAFile(members: [String], heldAsFiles: Set<String>) async -> Set<String> {
        LampWorkspaceSync.revisionMembersHeldWithoutAFile(
            members: members, heldAsFiles: heldAsFiles, inLibraryAt: libraryRoot, fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    public func queueToolOutput(amongMembers members: [(path: String, presentSince: Int64?)]) async throws -> [String] {
        try LampSyncRemovedModules.queueToolOutput(
            amongMembers: members, inLibraryAt: libraryRoot, fileManager: fileManager
        )
    }

    public func namesASource(_ path: String) -> Bool {
        LampWorkspaceSync.namesAsource(path)
    }

    @WritingWorkspaceFiles
    public func sourceAttachmentTimes() async -> [String: Int64] {
        LampWorkspaceSync.sourceAttachmentTimes(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    public func skillFileSavedAt(
        _ path: String, digest: String, agreed: LampSyncFileRecords, source: String,
        deletedAt: Int64?, now: Int64
    ) -> Int64? {
        WorkspaceSkillStore.skillFileSavedAt(
            path, digest: digest, agreed: agreed, source: source, deletedAt: deletedAt, now: now
        )
    }
}
