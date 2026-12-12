import CryptoKit
import Darwin
import Foundation
@testable import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// A writing import's documents and sources placed in a writing's workspace
/// on this Mac: through the real plan, apply and undo, with this Mac's
/// workspace and store, onto the disk. Every fixture is made up, and every
/// library is in a scratch folder.
struct WritingImportWorkspaceTests {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        func mark() { lock.withLock { asked = true } }
        var done: Bool { lock.withLock { asked } }
    }

    private let talk = "---\nid: days-of-noah\ntitle: The Days of Noah\nlastModified: 2026-01-02T10:00:00Z\n---\n\nAs it was in the days of Noah.\n"

    private struct Fixture {
        let root: URL
        let folder: URL
        let library: LampLibrary
        var libraryRoot: URL { library.rootURL }
        var workspaceURL: URL { LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: "days-of-noah") }
        /// Where the stand-in Trash puts what an undo trashes.
        var trashFolder: URL { root.appendingPathComponent("Trash", isDirectory: true) }
        var workspace: LampMacWritingImportWorkspace {
            let trash = trashFolder
            return LampMacWritingImportWorkspace(libraryRootURL: libraryRoot, trash: { url in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            })
        }
        var store: LampMacWritingImportStore { LampMacWritingImportStore(library: library) }
    }

    private func write(_ text: String, to path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func fixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mac-import-workspace-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try write(talk, to: "talks/noah.md", in: folder)
        try write("# Outline\n\n1. The ark", to: "talks/noah/outline.md", in: folder)
        try write("Flood narratives compared.", to: "talks/noah/research/flood.txt", in: folder)
        try write("%PDF made up", to: "talks/noah/research/maps/ararat.pdf", in: folder)
        try write("""
            {"writings": [{"file": "talks/noah.md",
              "documents": [{"file": "talks/noah/outline.md"}],
              "sources": [{"folder": "talks/noah/research"}]}]}
            """, to: "lamp-import.json", in: folder)
        // A quarantine mark, as a downloaded file has, and an attribute of
        // an app's own.
        let flood = folder.appendingPathComponent("talks/noah/research/flood.txt").path
        let mark = "0081;00000000;Safari;"
        #expect(setxattr(flood, "com.apple.quarantine", mark, mark.utf8.count, 0, 0) == 0)
        #expect(setxattr(flood, "com.example.lamp-test", "kept", 4, 0, 0) == 0)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library"), withIntermediateDirectories: true)
        return Fixture(root: root, folder: folder, library: LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true)))
    }

    private func plan(_ f: Fixture, limits: LampWritingImportWorkspaceLimits = .standard) async throws -> LampWritingImportPlan {
        try await LampWritingImport.plan(LampWritingImport.files(at: f.folder, limits: limits), in: f.library, workspace: f.workspace)
    }

    @discardableResult
    private func importAll(_ f: Fixture, _ plan: LampWritingImportPlan) async throws -> LampWritingImportResult {
        try await LampWritingImport.apply(plan, selecting: Set(plan.items.map(\.id)), to: f.store, workspace: f.workspace)
    }

    /// Every file in a folder, with its bytes and modification time.
    private func snapshot(_ folder: URL) -> [String: String] {
        var found: [String: String] = [:]
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = walk?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let data = try? Data(contentsOf: url) else { continue }
            found[url.path] = "\(sha256(data)) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return found
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func stat(_ url: URL) -> Darwin.stat? {
        var info = Darwin.stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    @Test func aDocumentAndASourceFolderLandInTheWorkspaceAndTheBundleIsLeftAsItWas() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let before = snapshot(f.folder)
        let plan = try await plan(f)
        #expect(plan.items.map(\.action) == [.create, .create])
        let watch = LampDocumentPublication.watch(f.workspaceURL.appendingPathComponent("outline.md"))
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.state == .imported)

        let outline = f.workspaceURL.appendingPathComponent("outline.md")
        #expect(try String(contentsOf: outline, encoding: .utf8) == "# Outline\n\n1. The ark")
        let flood = f.workspaceURL.appendingPathComponent("context/research/flood.txt")
        let ararat = f.workspaceURL.appendingPathComponent("context/research/maps/ararat.pdf")
        #expect(try String(contentsOf: flood, encoding: .utf8) == "Flood narratives compared.")
        #expect(FileManager.default.fileExists(atPath: ararat.path))
        // A read-only hard link into the library's shared objects.
        let digest = sha256(Data("Flood narratives compared.".utf8))
        let object = f.libraryRoot.appendingPathComponent("AgentWorkspaces/.ContextObjects/\(digest)")
        let linked = try #require(stat(flood))
        let shared = try #require(stat(object))
        #expect(linked.st_ino == shared.st_ino)
        #expect(linked.st_nlink == 2)
        #expect(linked.st_mode & 0o777 == 0o444)
        // Its extended attributes came with it, the quarantine mark among
        // them (which the system may rewrite, so only its presence is asked).
        #expect(getxattr(flood.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        var kept = [UInt8](repeating: 0, count: 8)
        #expect(getxattr(flood.path, "com.example.lamp-test", &kept, kept.count, 0, 0) == 4)
        #expect(Array(kept.prefix(4)) == Array("kept".utf8))
        #expect(watch.latest?.source == .imported && watch.latest?.installed == Data("# Outline\n\n1. The ark".utf8))
        #expect(try WorkspaceTextFileStore.openableSnapshot(at: outline, in: f.workspaceURL).generation == 1)
        // Nothing in the bundle was written.
        #expect(snapshot(f.folder) == before)

        // Again: every file is there with the same bytes.
        let again = try await self.plan(f)
        #expect(again.items.map(\.action) == [.unchanged, .unchanged])
    }

    /// The trap that refused every deck: a concrete call by name on a
    /// conformer can reach a protocol default instead of its own method. The
    /// protocol has none, and this calls each answer both ways.
    @Test func eachAnswerIsTheWorkspacesOwnCalledConcretelyOrGenerically() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let file = try #require(try LampWritingImport.files(at: f.folder).first?.workspace?.documents.first)
        let read = LampWritingImportWorkspaceFile(
            kind: file.kind, path: file.path, name: file.name, bytes: file.bytes, root: file.root,
            relativePath: file.relativePath, byteLimit: file.byteLimit, digest: try file.readDigest().digest
        )
        func generic(_ workspace: some LampWritingImportWorkspace) async throws -> (String?, LampWritingImportWorkspaceState, Bool) {
            (workspace.workspaceRefusal, try await workspace.workspaceState(of: read, writingID: "days-of-noah"),
             try await workspace.workspaceHoldsFiles(writingID: "days-of-noah"))
        }
        let concrete = f.workspace
        #expect(concrete.workspaceRefusal == nil)
        #expect(try await concrete.workspaceState(of: read, writingID: "days-of-noah") == .free)
        #expect(try await concrete.workspaceHoldsFiles(writingID: "days-of-noah") == false)
        let viaGeneric = try await generic(concrete)
        #expect(viaGeneric.0 == nil && viaGeneric.1 == .free && viaGeneric.2 == false)

        #expect(try await concrete.addImportedWorkspaceFile(read, writingID: "days-of-noah") == .added(placedAs: "outline.md"))
        #expect(try await concrete.workspaceHoldsFiles(writingID: "days-of-noah"))
        let any: any LampWritingImportWorkspace = concrete
        #expect(try await any.addImportedWorkspaceFile(read, writingID: "days-of-noah") == .alreadyThere)
        #expect(try await generic(concrete).1 == .sameBytes)
        let entry = LampWritingImportUndo.WorkspaceFile(
            writingID: "days-of-noah", kind: .document, name: read.name, digest: try #require(read.digest), bytes: read.bytes
        )
        #expect(try await any.removeImportedWorkspaceFile(entry) == .removed)
        #expect(try await concrete.removeImportedWorkspaceFile(entry) == .gone)
        #expect(file.name == read.name)
    }

    @Test func aCollisionAtTheExclusiveRenamePublishesNothing() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let plan = try await plan(f)
        let watch = LampDocumentPublication.watch(f.workspaceURL.appendingPathComponent("outline.md"))
        let readers = DispatchGroup()
        let result = try await WritingImportWorkspaceFiles.$beforeDocumentPlacement.withValue({ url in
            let attempted = DispatchSemaphore(value: 0)
            let contended = Flag()
            DispatchQueue.global().async(group: readers) {
                defer { attempted.signal() }
                FileLocks.$onContention.withValue({ destination in
                    #expect(destination == url)
                    contended.mark()
                    attempted.signal()
                }) {
                    let observed = try? WorkspaceTextFileStore.observeOpened(at: url, in: url.deletingLastPathComponent())
                    #expect(observed?.text == "Won the name" && observed?.generation == 0)
                }
            }
            attempted.wait()
            #expect(contended.done)
            try Data("Won the name".utf8).write(to: url, options: .withoutOverwriting)
        }) {
            try await importAll(f, plan)
        }
        await withCheckedContinuation { continuation in
            readers.notify(queue: .global()) { continuation.resume() }
        }
        #expect(result.outcomes.last?.workspace?.first?.state == .nameTaken)
        let url = f.workspaceURL.appendingPathComponent("outline.md")
        let read = try WorkspaceTextFileStore.openableSnapshot(at: url, in: f.workspaceURL)
        #expect(read.contents == "Won the name" && read.generation == 0)
        #expect(watch.latest == nil)
    }

    @Test func aDifferentFileOfTheSameNameStaysByteForByteEvenIfMadeAfterThePlan() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // The writer's own outline, its name in another case, before the plan.
        try write("Mine.", to: "Outline.md", in: f.workspaceURL)
        let plan = try await plan(f)
        #expect(plan.items[1].workspace?.files.map(\.plan) == [.nameTaken, .add, .add])
        // Their own flood notes, after the plan.
        try write("My own flood notes.", to: "context/research/flood.txt", in: f.workspaceURL)
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.nameTaken, .nameTaken, .added])
        #expect(try String(contentsOf: f.workspaceURL.appendingPathComponent("Outline.md"), encoding: .utf8) == "Mine.")
        #expect(try String(contentsOf: f.workspaceURL.appendingPathComponent("context/research/flood.txt"), encoding: .utf8) == "My own flood notes.")
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: f.workspaceURL.path)).contains("outline.md"))
        #expect(result.undo.workspaceFiles?.map(\.name) == ["research/maps/ararat.pdf"])
    }

    @Test func aSourcesFolderMadeALinkToElsewhereIsNeverWrittenThrough() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let outside = f.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f.workspaceURL.appendingPathComponent("context"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: f.workspaceURL.appendingPathComponent("context/research"), withDestinationURL: outside
        )
        let plan = try await plan(f)
        let rows = try #require(plan.items[1].workspace?.files)
        #expect(rows.map(\.plan) == [.add, .nameTaken, .nameTaken])
        try await importAll(f, plan)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

        // Made a link after the plan saw it free.
        let g = try fixture()
        defer { try? FileManager.default.removeItem(at: g.root) }
        let later = try await self.plan(g)
        let gOutside = g.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: gOutside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: g.workspaceURL.appendingPathComponent("context"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: g.workspaceURL.appendingPathComponent("context/research"), withDestinationURL: gOutside)
        let result = try await importAll(g, later)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added, .nameTaken, .nameTaken])
        #expect(try FileManager.default.contentsOfDirectory(atPath: gOutside.path).isEmpty)
    }

    @Test func aSourceCannotLandAboveOrBelowAnOffloadedName() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let id = "\u{301}talk"
        let workspace = LampWritingWorkspace.url(libraryRootURL: f.libraryRoot, writingID: id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        func state(_ name: String, held: String) -> LampWritingImportWorkspaceState {
            let file = LampWritingImportWorkspaceFile(
                kind: .source, path: name, name: name, bytes: 1, root: f.folder, relativePath: name, byteLimit: 10
            )
            return WritingImportWorkspaceState.state(
                of: file, writingID: id, libraryRootURL: f.libraryRoot,
                offloaded: [WritingImportWorkspaceState.fold(held)]
            )
        }
        let nested = "notes/\u{FF9E}history.pdf"
        #expect(state(nested, held: "NOTES") != .free)
        #expect(state("NOTES", held: nested) != .free)
        #expect(state("note", held: nested) == .free)
        #expect(state("notebook", held: "notes") == .free)

        // If the slash before the generated folder disappears, openat
        // would follow this intermediate link despite O_NOFOLLOW.
        let writing = workspace.deletingLastPathComponent()
        let moved = f.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: writing, to: moved)
        try FileManager.default.createSymbolicLink(at: writing, withDestinationURL: moved)
        #expect(state("notebook", held: "notes") != .free)
    }

    @Test func aNameAnOffloadedSourceHoldsIsTaken() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var ledger = WorkspaceFileLedger()
        ledger.acts[WorkspaceFileLedger.contextKey("research/flood.txt")] = .offloaded
        try await ledger.save(in: f.workspaceURL)
        let plan = try await plan(f)
        #expect(plan.items[1].workspace?.files.map(\.plan) == [.add, .nameTaken, .add])
    }

    @Test func aFileThatGrowsPastItsLimitAfterThePlanIsNotPlaced() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var limits = LampWritingImportWorkspaceLimits.standard
        limits.sourceBytes = 26
        let plan = try await plan(f, limits: limits)
        #expect(plan.items[1].workspace?.files.map(\.plan) == [.add, .add, .add])
        try write("Flood narratives compared!!", to: "talks/noah/research/flood.txt", in: f.folder)
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added, .tooLarge, .added])
        #expect(!FileManager.default.fileExists(atPath: f.workspaceURL.appendingPathComponent("context/research/flood.txt").path))
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: f.libraryRoot.appendingPathComponent("AgentWorkspaces/.ContextObjects").path
        ).filter { $0.hasPrefix(".") }
        #expect(leftovers.isEmpty)
    }

    @Test func undoTrashesAnUnchangedDocumentRemovesAnUnchangedSourceEverywhereAndKeepsTheRest() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let watch = LampDocumentPublication.watch(f.workspaceURL.appendingPathComponent("outline.md"))
        let result = try await importAll(f, try await plan(f))
        let imported = try #require(watch.latest)
        #expect(imported.source == .imported && imported.before.data == nil)
        // The flood notes edited since, by writing a new file in its place.
        let flood = f.workspaceURL.appendingPathComponent("context/research/flood.txt")
        try FileManager.default.removeItem(at: flood)
        try Data("Edited since.".utf8).write(to: flood)

        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(Set(undone.removedFiles) == ["outline.md", "research/maps/ararat.pdf"])
        let removed = try #require(watch.latest)
        #expect(removed.source == .trash && removed.installed == nil)
        #expect(removed.before.data == imported.installed && removed.generation == imported.generation + 1)
        #expect(undone.keptFiles == ["research/flood.txt changed since the import, so it was left as it is."])
        // The document went to the Trash, the source is gone and recorded
        // as removed, so sync takes it away everywhere.
        #expect(FileManager.default.fileExists(atPath: f.trashFolder.appendingPathComponent("outline.md").path))
        #expect(!FileManager.default.fileExists(atPath: f.workspaceURL.appendingPathComponent("outline.md").path))
        // Its folder is left, empty: it may as well have been the writer's.
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.workspaceURL.appendingPathComponent("context/research/maps").path).isEmpty)
        let member = try LampWritingWorkspaceLayout.contextPath(
            folder: f.workspaceURL.lastPathComponent, relativePath: "research/maps/ararat.pdf"
        )
        #expect(LampSyncRemovedModules.load(fromLibraryAt: f.libraryRoot).removedAt[member] != nil)
        #expect(WorkspaceFileLedger.load(in: f.workspaceURL).deletedAt[WorkspaceFileLedger.contextKey("research/maps/ararat.pdf")] != nil)
        // The writing it made stays: its workspace still holds a source.
        #expect(undone.kept == ["The Days of Noah"])
        #expect(try await f.library.importableWritings().map(\.id) == ["days-of-noah"])
    }

    @Test func undoVerifiesALocalSourceWithABackslashUnlessAnActProtectsIt() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let name = "research/a\\b.pdf"
        try write("local", to: "talks/noah/" + name, in: f.folder)
        let result = try await importAll(f, try await plan(f))
        let source = f.workspaceURL.appendingPathComponent("context/" + name)
        try #require(try Data(contentsOf: source) == Data("local".utf8))

        var ledger = WorkspaceFileLedger.load(in: f.workspaceURL)
        let key = WorkspaceFileLedger.contextKey(name)
        ledger.noteWanted(key)
        try await ledger.save(in: f.workspaceURL)
        let protected = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(protected.kept == ["The Days of Noah"])
        #expect(try Data(contentsOf: source) == Data("local".utf8))
        ledger = WorkspaceFileLedger.load(in: f.workspaceURL)
        #expect(ledger.acts[key] == .wanted)

        ledger.forgetAct(key)
        try await ledger.save(in: f.workspaceURL)
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(undone.removedFiles == [name])
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(undone.undone == ["The Days of Noah"])
    }

    @Test func undoKeepsASourceLetGoToTheServerAndTakesTheWritingOnceNothingIsLeft() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let result = try await importAll(f, try await plan(f))
        // Ararat let go to the server: not here, its act recorded.
        try FileManager.default.removeItem(at: f.workspaceURL.appendingPathComponent("context/research/maps/ararat.pdf"))
        var ledger = WorkspaceFileLedger.load(in: f.workspaceURL)
        ledger.acts[WorkspaceFileLedger.contextKey("research/maps/ararat.pdf")] = .offloaded
        try await ledger.save(in: f.workspaceURL)
        let first = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(first.keptFiles == ["research/maps/ararat.pdf was let go to the server since the import, so it was left there."])
        #expect(first.kept == ["The Days of Noah"])

        // Forgotten from the server, the workspace holds nothing: the
        // writing goes on the next undo.
        ledger = WorkspaceFileLedger.load(in: f.workspaceURL)
        ledger.acts = [:]
        try await ledger.save(in: f.workspaceURL)
        #expect(try await f.workspace.workspaceHoldsFiles(writingID: "days-of-noah") == false)
        let second = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(second.undone == ["The Days of Noah"])
        #expect(try await f.library.importableWritings().isEmpty)
    }

    /// After the review, a writing whose document was left out is in Lamp
    /// only in part, and says which file and why; one passed over by rule
    /// does not count against it.
    @Test func aWritingWithAFileLeftOutIsInLampOnlyInPart() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try write("Mine.", to: "Outline.md", in: f.workspaceURL)
        try write("x", to: "talks/noah/research/.DS_Store", in: f.folder)
        let result = try await importAll(f, try await plan(f))
        let outcome = LampWritingImportRequests.Outcome(requestID: "r", result: result, libraryRoot: f.libraryRoot)
        let parts = try #require(outcome.writings.first)
        let workspace = try #require(parts.workspace)
        #expect(workspace.state == .imported)
        #expect(workspace.documents == .init(sent: 1, added: 0, alreadyThere: 0, notAdded: 1))
        #expect(workspace.sources == .init(sent: 3, added: 2, alreadyThere: 0, notAdded: 1))
        #expect(workspace.notInLamp.map(\.state) == [.nameTaken, .skipped])
        #expect(!workspace.complete)
        #expect(!parts.complete)
        #expect(parts.isPartial)
        #expect(parts.isWorthListing)
        #expect(outcome.imported == ["bundle/talks/noah.md"])

        // Stored and read back as the status tool reads it.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(LampWritingImportRequests.Outcome.self, from: encoder.encode(outcome))
        #expect(back.writings == outcome.writings)

        // Only a file passed over by rule left out: whole.
        try FileManager.default.removeItem(at: f.workspaceURL.appendingPathComponent("Outline.md"))
        let g = try await importAll(f, try await plan(f))
        let again = LampWritingImportRequests.Outcome(requestID: "r", result: g, libraryRoot: f.libraryRoot)
        #expect(again.writings.first?.workspace?.notInLamp.map(\.state) == [.skipped])
        #expect(again.writings.first?.complete == true)
    }

    /// A request carries a walk that stopped short, so Lamp's own plan
    /// refuses the row whole, as the helper's did, rather than add the
    /// files the walk happened to reach.
    @Test func aRequestCarriesAWalkThatStoppedShort() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let found = try #require(try LampWritingImport.files(at: f.folder).first)
        let workspace = try #require(found.workspace)
        let stopped = LampWritingImportFile(
            path: found.path, markdown: found.markdown, modified: found.modified, created: found.created,
            workspace: LampWritingImportWorkspaceFiles(files: workspace.files, skipped: workspace.skipped, walkStopped: true)
        )
        let support = f.root.appendingPathComponent("Support", isDirectory: true)
        let request = try LampWritingImportRequests.write(
            sourceName: "bundle", files: [stopped], note: nil, inApplicationSupport: support
        )
        let files = LampWritingImportRequests.importFiles(of: request, inApplicationSupport: support)
        #expect(files.first?.workspace?.walkStopped == true)
        let plan = try await LampWritingImport.plan(files, in: f.library, workspace: f.workspace)
        #expect(plan.items.last?.action == .rejected)
    }

    @Test func aFileWhereTheSourcesFolderWouldBeIsANameTakenNotACrash() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try write("not a folder", to: "context", in: f.workspaceURL)
        let plan = try await plan(f)
        #expect(plan.items[1].workspace?.files.map(\.plan) == [.add, .nameTaken, .nameTaken])
        #expect(plan.items[1].workspace?.files[1].reason?.hasPrefix("context in the writing\u{2019}s workspace is not a plain folder") == true)
    }

    @Test func aDocumentNamedAsLongAsANameMayBeIsAdded() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let long = String(repeating: "o", count: 240) + ".md"
        try write("# Long", to: "talks/noah/\(long)", in: f.folder)
        try write("""
            {"writings": [{"file": "talks/noah.md", "documents": [{"file": "talks/noah/\(long)"}]}]}
            """, to: "lamp-import.json", in: f.folder)
        let result = try await importAll(f, try await plan(f))
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added])
        #expect(FileManager.default.fileExists(atPath: f.workspaceURL.appendingPathComponent(long).path))
    }

    @Test func aSharedObjectsFolderMadeALinkIsNeverWrittenThrough() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let plan = try await plan(f)
        let outside = f.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f.libraryRoot.appendingPathComponent("AgentWorkspaces"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: f.libraryRoot.appendingPathComponent("AgentWorkspaces/.ContextObjects"), withDestinationURL: outside
        )
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added, .failed, .failed])
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func undoNeverReachesThroughAWorkspaceMadeALink() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let result = try await importAll(f, try await plan(f))
        // The workspace moved aside and a link to it put in its place.
        let aside = f.root.appendingPathComponent("aside", isDirectory: true)
        try FileManager.default.moveItem(at: f.workspaceURL, to: aside)
        try FileManager.default.createSymbolicLink(at: f.workspaceURL, withDestinationURL: aside)
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(undone.removedFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: aside.appendingPathComponent("context/research/flood.txt").path))
        #expect(FileManager.default.fileExists(atPath: aside.appendingPathComponent("outline.md").path))
    }

    @Test func undoRecordsASourceAsTheDiskSpellsItsFolder() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        // An existing `Research` folder. On a volume that folds case the
        // import's `research` lands in it; on one that does not, the import
        // makes `research` beside it. Either way undo names what is there.
        try write("Mine.", to: "context/Research/mine.txt", in: f.workspaceURL)
        let result = try await importAll(f, try await plan(f))
        let context = f.workspaceURL.appendingPathComponent("context")
        let spelling = try FileManager.default.contentsOfDirectory(atPath: context.path)
            .first { FileManager.default.fileExists(atPath: context.appendingPathComponent("\($0)/flood.txt").path) }
        let folderName = try #require(spelling, "the imported source landed nowhere")
        // The undo record holds the folder as the disk spells it.
        #expect(result.undo.workspaceFiles?.map(\.name).contains("\(folderName)/flood.txt") == true)
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(!FileManager.default.fileExists(atPath: context.appendingPathComponent("\(folderName)/flood.txt").path),
                "\(undone.removedFiles) \(undone.keptFiles) \(undone.failedFiles) \(folderName)")
        #expect(FileManager.default.fileExists(atPath: context.appendingPathComponent("Research/mine.txt").path))
        let removed = LampSyncRemovedModules.load(fromLibraryAt: f.libraryRoot).removedAt.keys
        let folder = f.workspaceURL.lastPathComponent
        #expect(removed.contains(try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "\(folderName)/flood.txt")))
        if folderName != "research" {
            #expect(!removed.contains(try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "research/flood.txt")))
        }
    }

    @Test func aWorkspaceThatCannotBeReadHoldsItsWriting() async throws {
        let f = try fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.workspaceURL.path)
            try? FileManager.default.removeItem(at: f.root)
        }
        let plan = try await plan(f)
        // The writing alone, then its workspace made unreadable.
        let result = try await LampWritingImport.apply(plan, selecting: [plan.items[0].id], to: f.store, workspace: f.workspace)
        try FileManager.default.createDirectory(at: f.workspaceURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: f.workspaceURL.path)
        #expect(try await f.workspace.workspaceHoldsFiles(writingID: "days-of-noah"))
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(undone.kept == ["The Days of Noah"])
        #expect(try await f.library.importableWritings().map(\.id) == ["days-of-noah"])
    }

    @Test func aSourceMissingBeforeUndoIsSaidGoneAndNeverRecordedAsDeleted() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let result = try await importAll(f, try await plan(f))
        // Published, then gone from this Mac by other means.
        var ledger = WorkspaceFileLedger.load(in: f.workspaceURL)
        ledger.synced = [WorkspaceFileLedger.contextKey("research/flood.txt"): 1]
        try await ledger.save(in: f.workspaceURL)
        try FileManager.default.removeItem(at: f.workspaceURL.appendingPathComponent("context/research/flood.txt"))
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(undone.goneFiles == ["research/flood.txt"])
        #expect(!undone.removedFiles.contains("research/flood.txt"))
        let member = try LampWritingWorkspaceLayout.contextPath(folder: f.workspaceURL.lastPathComponent, relativePath: "research/flood.txt")
        #expect(LampSyncRemovedModules.load(fromLibraryAt: f.libraryRoot).removedAt[member] == nil)
    }

    @Test func aRemovalThatCannotBeRecordedFailsTheUndoAndARetryRecordsNothing() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let result = try await importAll(f, try await plan(f))
        // The removal queue cannot be written: a folder where its file goes.
        let queue = LampSyncRemovedModules.url(inLibraryAt: f.libraryRoot)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        let first = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(first.failedFiles.count == 2)
        #expect(first.failedFiles.allSatisfy { $0.contains("could not be taken back") })
        // Asked again: the sources are gone, said, and nothing is recorded.
        try FileManager.default.removeItem(at: queue)
        let again = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(Set(again.goneFiles) == ["outline.md", "research/flood.txt", "research/maps/ararat.pdf"])
        #expect(again.failedFiles.isEmpty)
        #expect(LampSyncRemovedModules.load(fromLibraryAt: f.libraryRoot).removedAt.isEmpty)
    }

    @Test func anEditAfterTheUndoDigestCheckSurvivesTrash() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let original = "Caf\u{e9} e\u{301}"
        let edited = "Cafe\u{301} \u{e9}"
        try write(original, to: "talks/noah/outline.md", in: f.folder)
        let result = try await importAll(f, plan(f))
        let entry = try #require(result.undo.workspaceFiles?.first { $0.kind == .document })
        let file = f.workspaceURL.appendingPathComponent(entry.name)
        let watch = LampDocumentPublication.watch(file)
        // Undo has matched the size and digest by the time Trash takes the
        // lock. Simulate an external edit with equal text and byte count.
        let answer = try await FileLocks.$onAcquisition.withValue({ url in
            guard url == file else { return }
            do { try Data(edited.utf8).write(to: url, options: .atomic) }
            catch { Issue.record(error) }
        }) {
            try await f.workspace.removeImportedWorkspaceFile(entry)
        }
        #expect(answer == .changed)
        #expect(try Data(contentsOf: file) == Data(edited.utf8))
        #expect(watch.latest == nil)
        #expect(!FileManager.default.fileExists(atPath: f.trashFolder.path))
    }

    @Test func aDocumentIsTrashedOnlyByteForByte() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-trash-bytes-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let workspace = root.appendingPathComponent("AgentWorkspaces/Writing/noah", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let file = workspace.appendingPathComponent("notes.md")
        // Decomposed on disk; the same text precomposed is another file.
        try Data("Cafe\u{301}".utf8).write(to: file)
        await #expect(throws: WorkspaceTextFileStore.TrashRefusal.self) {
            try await WorkspaceTextFileStore.moveToTrash(file, in: workspace, expectingBytes: Data("Caf\u{E9}".utf8), trash: { _ in })
        }
        let trashed = Flag()
        try await WorkspaceTextFileStore.moveToTrash(file, in: workspace, expectingBytes: Data("Cafe\u{301}".utf8), trash: { _ in trashed.mark() })
        #expect(trashed.done)
    }

    @Test func aWritableSharedObjectIsMadeReadOnlyBeforeItIsLinked() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let plan = try await plan(f)
        let objects = f.libraryRoot.appendingPathComponent("AgentWorkspaces/.ContextObjects")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        let object = objects.appendingPathComponent(sha256(Data("Flood narratives compared.".utf8)))
        try Data("Flood narratives compared.".utf8).write(to: object)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: object.path)
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added, .added, .added])
        #expect(try #require(stat(object)).st_mode & 0o777 == 0o444)
    }

    @Test func aSharedObjectThatIsNotAFileDoesNotHoldTheOwner() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let plan = try await plan(f)
        let objects = f.libraryRoot.appendingPathComponent("AgentWorkspaces/.ContextObjects")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        let fifo = objects.appendingPathComponent(sha256(Data("Flood narratives compared.".utf8))).path
        #expect(mkfifo(fifo, 0o644) == 0)
        // Its other end held open, so an open that regressed to blocking
        // returns rather than waiting for ever: the type check is what must
        // turn it away.
        let held = open(fifo, O_RDWR | O_NONBLOCK)
        #expect(held >= 0)
        defer { close(held) }
        let result = try await importAll(f, plan)
        #expect(result.outcomes.last?.workspace?.map(\.state) == [.added, .failed, .added])
        #expect(result.outcomes.last?.workspace?[1].reason?.contains("not a plain file") == true)
    }

    @Test func aRequestCopiesNothingOfARowRefusedWhole() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var limits = LampWritingImportWorkspaceLimits.standard
        limits.sources = 1
        let files = try LampWritingImport.files(at: f.folder, limits: limits)
        #expect(files.first?.workspace?.overLimit != nil)
        let support = f.root.appendingPathComponent("Support", isDirectory: true)
        let request = try LampWritingImportRequests.write(sourceName: "bundle", files: files, note: nil, inApplicationSupport: support)
        #expect(request.files.first?.workspace?.files.allSatisfy { $0.stored == nil } == true)
        let plan = try await LampWritingImport.plan(
            LampWritingImportRequests.importFiles(of: request, inApplicationSupport: support), in: f.library, workspace: f.workspace
        )
        // Refused again from what the request carries: two sources over one.
        #expect(plan.items.last?.action == .rejected)
    }

    @Test func aLibraryOnADiskThatTellsCaseApartTakesNoFilesAndKeepsItsUndo() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let result = try await importAll(f, try await plan(f))
        let caseSensitive = LampMacWritingImportWorkspace(
            libraryRootURL: f.libraryRoot, trash: { _ in }, volumeIgnoresCase: { _ in false }
        )
        let refused = try await LampWritingImport.plan(LampWritingImport.files(at: f.folder), in: f.library, workspace: caseSensitive)
        let row = try #require(refused.items.last)
        #expect(row.action == .rejected)
        #expect(row.errors == [WritingImportWorkspaceState.caseSensitiveRefusal])
        let file = try #require(try LampWritingImport.files(at: f.folder).first?.workspace?.documents.first)
        #expect(try await caseSensitive.addImportedWorkspaceFile(file, writingID: "days-of-noah")
            == .nameTaken(WritingImportWorkspaceState.caseSensitiveRefusal))
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: caseSensitive)
        #expect(undone.failedFiles.count == 3)
        #expect(undone.removedFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.workspaceURL.appendingPathComponent("outline.md").path))
        // The real answer for a scratch folder on this Mac's disk.
        #expect(f.workspace.workspaceRefusal == nil || !WritingImportWorkspaceState.volumeIgnoresCase(f.libraryRoot))
    }

    @Test func aSourceBehindAFolderLampCannotSearchFailsRatherThanReadsAsGone() async throws {
        let f = try fixture()
        let locked = f.workspaceURL.appendingPathComponent("context/research")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: f.root)
        }
        let result = try await importAll(f, try await plan(f))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let undone = try await LampWritingImport.undo(result.undo, in: f.store, workspace: f.workspace)
        #expect(undone.goneFiles.isEmpty)
        #expect(undone.failedFiles.count == 2)
        // Still there, for the undo asked again.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        #expect(FileManager.default.fileExists(atPath: locked.appendingPathComponent("flood.txt").path))
    }

    @Test func anUndoRecordKeptBeforeWorkspaceFilesStillReads() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mac-import-undo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let directory = LampWritingImportUndoHistory.directoryURL(inApplicationSupport: support)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("""
            {"sourceName": "talks", "undo": {"id": "6F1C2D3E-0000-4000-8000-000000000001",
             "importedAt": "2026-12-01T10:00:00Z", "writings": [], "decks": []}}
            """.utf8).write(to: directory.appendingPathComponent("6F1C2D3E-0000-4000-8000-000000000001.json"))
        let entries = LampWritingImportUndoHistory.entries(inApplicationSupport: support)
        #expect(entries.count == 1)
        #expect(entries.first?.undo.workspaceFiles == nil)
    }
}
