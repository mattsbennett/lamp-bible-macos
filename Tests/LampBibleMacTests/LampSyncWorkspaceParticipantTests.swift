import Foundation
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A writing's documents through core's `LampSyncLibrarySide` and the Mac's
/// workspaces (`LampSyncWorkspaceParticipant`): where a document lands, the
/// copy kept when both sides changed it, and what the editor records about
/// the bodies a pass wrote. Core holds the order and the ledger in
/// `LampSyncLibrarySideTests`.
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
        let taken = WorkspaceDocumentsTakenIn(in: outline.deletingLastPathComponent())

        _ = try await pass.install(path, from: try documentFile("theirs, first", in: workspace), agreedDigest: nil)
        #expect(try taken.latest(at: outline) == "theirs, first")

        try Data("mine, unsent".utf8).write(to: outline)
        _ = try await pass.install(
            path, from: try documentFile("theirs, second", in: workspace),
            agreedDigest: LampSyncContentRevision.digest(for: Data("theirs, first".utf8))
        )
        let copy = try #require(
            LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: root))
                .documents(writingID: writingID).first { $0.isKeptCopy }
        )
        let copyPath = outline.deletingLastPathComponent().appendingPathComponent(copy.name)
        #expect(try taken.latest(at: outline) == "theirs, second")
        #expect(try taken.latest(at: copyPath) == "mine, unsent")
    }

    @Test(arguments: [Data([0xef, 0xbb, 0xbf]) + Data("An outline.".utf8), Data([0xff])])
    func aDownloadIsKnownOnlyByItsDecodedSpelling(bytes: Data) async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let outline = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w").appendingPathComponent("outline.md")
        let taken = WorkspaceDocumentsTakenIn(in: outline.deletingLastPathComponent())
        let incoming = workspace.appendingPathComponent("incoming")
        try bytes.write(to: incoming)
        _ = try await passLibrary(library, workspace: workspace).install(path, from: incoming, agreedDigest: nil)
        #expect(try taken.latest(at: outline) == (bytes.count > 1 ? "An outline." : nil))
    }

    @Test func unreadableBytesCannotDisplaceTheLastReadableBaseline() async throws {
        let (library, root, workspace) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "notes.md")
        let file = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w").appendingPathComponent("notes.md")
        let pass = passLibrary(library, workspace: workspace)
        let taken = WorkspaceDocumentsTakenIn(in: file.deletingLastPathComponent())
        let incoming = try documentFile("First", in: workspace)
        _ = try await pass.install(path, from: incoming, agreedDigest: nil)
        try Data([0xff]).write(to: incoming)
        _ = try await pass.install(path, from: incoming, agreedDigest: LampSyncContentRevision.digest(for: Data("First".utf8)))
        #expect(try taken.changes(at: file, after: 0, through: 1).first?.bodies.read().after == Data("First".utf8))
    }

    @Test func twoLibrariesWithTheSameServerPathHaveIndependentObservations() async throws {
        let first = try makeLibrary()
        let second = try makeLibrary()
        defer {
            try? FileManager.default.removeItem(at: first.root)
            try? FileManager.default.removeItem(at: second.root)
        }
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let a = LampWritingWorkspace.url(libraryRootURL: first.root, writingID: "w")
        let b = LampWritingWorkspace.url(libraryRootURL: second.root, writingID: "w")
        let one = a.appendingPathComponent("outline.md")
        let two = b.appendingPathComponent("outline.md")
        let taken = WorkspaceDocumentsTakenIn(in: a), other = WorkspaceDocumentsTakenIn(in: b)
        for (fixture, body) in [(first, "A"), (second, "B")] {
            let pass = passLibrary(fixture.library, workspace: fixture.workspace)
            _ = try await pass.install(path, from: try documentFile(body, in: fixture.workspace), agreedDigest: nil)
        }
        #expect(try WorkspaceTextFileStore.openableSnapshot(at: one, in: a).generation == 1)
        #expect(try WorkspaceTextFileStore.openableSnapshot(at: two, in: b).generation == 1)
        #expect(try taken.latest(at: two) == nil)
        #expect(try taken.latest(at: one) == "A")
        #expect(try other.latest(at: two) == "B")
    }

    @Test func nestedContextSavesObserveWorkspaceIntakeAndRemoval() async throws {
        let (library, root, staging) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let participant = LampSyncWorkspaceParticipant(libraryRoot: library.rootURL)
        let workspace = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let folder = workspace.lastPathComponent
        let file = workspace.appendingPathComponent("context/notes.txt")
        let watch = LampDocumentPublication.watch(file)
        let pass = passLibrary(library, workspace: staging)
        let document = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        _ = try await pass.install(document, from: try documentFile("A", in: staging), agreedDigest: nil)
        let key = WorkspaceFileLedger.documentKey("outline.md")
        let date = try #require(WorkspaceFileLedger.load(in: workspace).synced?[key])
        let outline = workspace.appendingPathComponent("outline.md")
        try await WorkspaceTextFileStore.writeOpened("mine", to: outline, in: workspace, expecting: .text("A"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123)], ofItemAtPath: outline.path)
        let staged = staging.appendingPathComponent("Workspaces/Writing/\(folder)/Context/notes.txt")
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("arrived".utf8).write(to: staged)
        try await participant.takeInWorkspaceFiles(stagedIn: staging)
        #expect(WorkspaceFileLedger.load(in: workspace).synced?[key] == date)
        let installed = try #require(watch.latest)
        #expect(installed.source == .download && installed.installed == Data("arrived".utf8))
        let changed = try await WorkspaceTextFileStore.writeOpened("mine", to: file, in: workspace, expecting: .absent)
        #expect(changed.result == .changed("arrived") && changed.observed.generation == installed.generation)
        let ledger = WorkspaceFileLedger.load(in: workspace)
        let source = WorkspaceFileLedger.contextKey("notes.txt")
        try await WorkspaceContextFileStore.removeDeletedSource(
            relativePath: "notes.txt", expecting: LampSyncContentRevision.digest(for: Data("arrived".utf8)),
            attachment: .init(presentSince: ledger.presentSince[source], arrivedAt: ledger.arrivedAt[source]),
            in: workspace, libraryRootURL: library.rootURL
        )
        let removed = try await WorkspaceTextFileStore.writeOpened("mine", to: file, in: workspace, expecting: .text("arrived"))
        #expect(removed.result == .removed && removed.observed.generation == installed.generation + 1)
        #expect(watch.latest?.source == .remoteRemoval && watch.latest?.before.data == installed.installed)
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

    @Test func trashAfterIntakeBeforeReviewIsFoundByTheNextGather() async throws {
        let (library, root, staging) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await library.savePersonalDevotional(LampDevotional(
            id: "w", moduleID: "personal-devotionals", moduleName: "My Writing", title: "Writing", content: "Draft"
        ))
        let folder = LampWritingWorkspace.url(libraryRootURL: root, writingID: "w")
        let path = try LampWritingWorkspaceLayout.documentPath(writingID: "w", name: "outline.md")
        let held = "Alpha BETA gamma."
        let arrived = "First paragraph.\n\n" + held
        let outline = try WorkspaceTextFileStore.createMarkdownDocument(named: "outline", in: folder, initialContents: held)
        let reviews = LampWritingReviewStore(rootURL: root)
        try reviews.save(LampWritingReview(writingID: "w", document: outline.id).markingAssistantChange(
            from: "Alpha beta gamma.", to: held
        ))
        let incoming = try documentFile(arrived, in: staging)
        let pass = passLibrary(library, workspace: staging)
        let watch = LampDocumentPublication.watch(outline.url)
        _ = try await LampSyncLibrarySide.$afterDocumentIntake.withValue({ intake in
            #expect(intake.observed.data == Data(held.utf8))
            let copy = try #require(intake.copy)
            #expect(try Data(contentsOf: copy.url) == Data(held.utf8))
            try WorkspaceTextFileStore.moveToTrash(outline.url, in: folder, expecting: arrived) {
                try FileManager.default.removeItem(at: $0)
            }
        }) {
            try await pass.install(path, from: incoming, agreedDigest: nil)
        }
        #expect(watch.latest?.source == .trash)
        #expect(try reviews.review(writingID: "w", document: outline.id).anchors == [LampWritingReview.digest(of: arrived)])
        let key = WorkspaceFileLedger.documentKey(outline.id)
        let landed = try #require(WorkspaceFileLedger.load(in: folder).synced?[key])
        let participant = LampSyncWorkspaceParticipant(libraryRoot: root)
        let gathered = try await participant.workspaceCandidates(stagingIn: staging.appendingPathComponent("export"))
        #expect(!gathered.contains { $0.path == path })
        #expect(WorkspaceFileLedger.load(in: folder).deletedAt[key] == landed)
        #expect(LampSyncRemovedModules.load(fromLibraryAt: root).removedAt[path] != nil)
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

private extension WorkspaceDocumentsTakenIn {
    func latest(at url: URL) throws -> String? {
        let pair = try changes(at: url, after: 0, through: .max).last?.bodies.read()
        return pair?.after.flatMap(WorkspaceTextFileStore.editableText)
    }
}
