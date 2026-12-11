import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing

/// A writing's documents through core's `LampSyncLibrarySide` and the Mac's
/// workspaces (`LampSyncWorkspaceParticipant`): where a document lands, the
/// copy kept when both sides changed it, and the ledger that says a document
/// deleted here stays deleted. Core holds the order the participant is told
/// things in (`LampSyncLibrarySideTests`); this holds the Mac's answers.
struct LampSyncWorkspaceParticipantTests {
    private func makeLibrary() throws -> (library: LampLibrary, root: URL, workspace: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-workspace-participant-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return (LampLibrary(rootURL: root), root, workspace)
    }

    private func passLibrary(_ library: LampLibrary, workspace: URL) -> LampSyncLibrarySide {
        LampSyncLibrarySide(
            library: library, workspace: workspace,
            participant: LampSyncWorkspaceParticipant(libraryRoot: library.rootURL)
        ) { _ in Data() }
    }

    private func documentFile(_ text: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// The editor's record of what a pass wrote hears of each body the pass
    /// puts in a workspace, the server's at the document's name and this
    /// Mac's kept as a copy, so its poll marks neither as the assistant's.
    @Test func eachBodyAPassWritesIsKnownAsThePasss() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let writingID = "w-\(UUID().uuidString)"
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: writingID, name: "outline.md")
        let outline = LampWritingWorkspace.url(libraryRootURL: root, writingID: writingID)
            .appendingPathComponent("outline.md")
        let taken = WorkspaceDocumentsTakenIn.shared

        _ = try await pass.install(path, from: try documentFile("theirs, first", in: workspace), agreedDigest: nil)
        #expect(taken.tookIn("theirs, first", at: path))

        try Data("mine, unsent".utf8).write(to: outline)
        _ = try await pass.install(
            path, from: try documentFile("theirs, second", in: workspace),
            agreedDigest: LampSyncContentRevision.digest(for: Data("theirs, first".utf8))
        )
        let copy = try #require(
            LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))
                .documents(writingID: writingID).first { $0.isKeptCopy }
        )
        let copyPath = try LampWritingWorkspaceLayout.documentPath(writingID: writingID, name: copy.name)
        #expect(taken.tookIn("theirs, second", at: path))
        #expect(taken.tookIn("mine, unsent", at: copyPath))
    }

    /// A body beginning with a byte-order mark is known by its text, as the
    /// editor reads the file, so its poll still takes it for the pass's.
    @Test func aBodyWithAByteOrderMarkIsKnownByItsText() {
        let path = "Workspaces/Writing/test-\(UUID().uuidString)/Documents/outline.md"
        LampSyncWorkspaceParticipant(libraryRoot: FileManager.default.temporaryDirectory)
            .willTakeIn(Data([0xEF, 0xBB, 0xBF]) + Data("An outline.".utf8), at: path)
        #expect(WorkspaceDocumentsTakenIn.shared.tookIn("An outline.", at: path))
    }

    /// A body that is not UTF-8 is not recorded, since the editor does not
    /// read it: a lossy reading would be the baseline a later review of the
    /// file starts from.
    @Test func aBodyThatIsNotUTF8IsNotRecorded() {
        let path = "Workspaces/Writing/test-\(UUID().uuidString)/Documents/outline.md"
        let latin1 = Data("Caf\u{E9}".data(using: .isoLatin1)!)
        LampSyncWorkspaceParticipant(libraryRoot: FileManager.default.temporaryDirectory).willTakeIn(latin1, at: path)
        #expect(WorkspaceDocumentsTakenIn.shared.lastTakenIn(at: path) == nil, "no lossy baseline")
    }

    /// Trashed by the writer after a pass put it there and before the pass
    /// noted it synced: still held at the last sync, so the next export sees
    /// the writer's deletion and publishes it, rather than the pass taking
    /// the document back.
    @Test func aDocumentTrashedBeforeItIsNotedSyncedStaysTheWritersDeletion() async throws {
        let (_, root, _) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let participant = LampSyncWorkspaceParticipant(libraryRoot: root)
        let folder = "w-\(UUID().uuidString)"
        let landed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.createDirectory(
            at: participant.documentsRoot.appendingPathComponent(folder, isDirectory: true),
            withIntermediateDirectories: true
        )

        await participant.didSync(document: "outline.md", inFolder: folder, modified: landed)

        #expect(await participant.lastSyncHeld(document: "outline.md", inFolder: folder))
    }

    /// A document arrives into the writing's workspace, where the editor's
    /// tabs read it; both changed, this Mac's edits are kept beside the
    /// server's copy and nothing goes back up at the path.
    @Test func aDocumentIsTakenInAndBothSidesEditsAreKept() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let folder = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let outline = folder.appendingPathComponent("outline.md")

        _ = try await pass.install(path, from: try documentFile("theirs, first", in: workspace), agreedDigest: nil)
        #expect(try String(contentsOf: outline, encoding: .utf8) == "theirs, first")
        // Unedited since: taken over it.
        let first = LampSyncContentRevision.digest(for: Data("theirs, first".utf8))
        _ = try await pass.install(path, from: try documentFile("theirs, second", in: workspace), agreedDigest: first)
        #expect(try String(contentsOf: outline, encoding: .utf8) == "theirs, second")

        try Data("mine".utf8).write(to: outline)
        #expect(try await pass.reconcile([path: try documentFile("theirs, again", in: workspace)]).isEmpty)
        let documents = try LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))
            .documents(writingID: "w")
        #expect(documents.first { $0.name == "outline.md" }?.text == "theirs, again")
        #expect(documents.contains { $0.isKeptCopy && $0.text == "mine" })
    }

    /// Deleted on another device: removed here, unless edited here since
    /// this Mac last agreed with the server, when it is kept as a copy.
    @Test func aDocumentDeletedElsewhereKeepsAnEditMadeHere() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let outline = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w").appendingPathComponent("outline.md")
        let store = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))

        _ = try await pass.install(path, from: try documentFile("agreed", in: workspace), agreedDigest: nil)
        try await pass.deleteLocally(path, agreedDigest: LampSyncContentRevision.digest(for: Data("agreed".utf8)))
        #expect(try store.documents(writingID: "w").isEmpty)

        _ = try await pass.install(path, from: try documentFile("agreed", in: workspace), agreedDigest: nil)
        try Data("edited here".utf8).write(to: outline)
        try await pass.deleteLocally(path, agreedDigest: LampSyncContentRevision.digest(for: Data("agreed".utf8)))
        let kept = try store.documents(writingID: "w")
        #expect(kept.count == 1 && kept[0].isKeptCopy && kept[0].text == "edited here")
    }

    /// A document deleted here after the pass gathered is not brought back
    /// by that pass's download; and one a pass brings into a workspace with
    /// no ledger yet is one whose removal the next export notices.
    @Test func aDocumentDeletedHereDuringAPassStaysDeleted() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let pass = passLibrary(library, workspace: workspace)
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let folder = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let outline = folder.appendingPathComponent("outline.md")

        _ = try await pass.install(path, from: try documentFile("first", in: workspace), agreedDigest: nil)
        try FileManager.default.removeItem(at: outline)
        let second = try documentFile("second", in: workspace)
        await #expect(throws: LampSyncLibrarySide.PassError.deletedHereDuringThePass(path)) {
            _ = try await pass.install(
                path, from: second, agreedDigest: LampSyncContentRevision.digest(for: Data("first".utf8))
            )
        }
        #expect(!FileManager.default.fileExists(atPath: outline.path))

        let exports = workspace.appendingPathComponent("exports-\(UUID().uuidString)", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: root, to: exports, writingFolder: .perFile)
        #expect(LampSyncRemovedModules.load(fromLibraryAt: root).removedAt.keys.contains(path))
    }
}
