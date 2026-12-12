import Foundation
@testable import LampCore
@testable import LampModuleKit
import Synchronization
import Testing
@testable import LampBibleMacSupport

/// Two Macs syncing one devotional's workspace through a real sync archive.
struct WorkspaceFileDeletionSyncTests {
    // In the past, as real modification times are.
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private let devotional = "talk-123"

    private struct Macs {
        let root: URL
        let a: URL
        let b: URL

        init(devotional: String) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-workspace-deletions-\(UUID().uuidString)", isDirectory: true)
            a = root.appendingPathComponent("Mac A", isDirectory: true)
            b = root.appendingPathComponent("Mac B", isDirectory: true)
            for library in [a, b] {
                try FileManager.default.createDirectory(
                    at: library.appendingPathComponent("AgentWorkspaces/Writing/\(devotional)"),
                    withIntermediateDirectories: true
                )
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func sync(from source: URL, to destination: URL) async throws -> URL {
            let outgoing = root.appendingPathComponent("outgoing-\(UUID().uuidString)", isDirectory: true)
            try await LampWorkspaceSync.exportPortableWorkspaces(from: source, to: outgoing, installID: "mac")
            let archive = try LampSyncArchive.decode(
                compressedData: LampSyncArchive.create(from: outgoing).compressedData()
            )
            let incoming = root.appendingPathComponent("incoming-\(UUID().uuidString)", isDirectory: true)
            try archive.extract(to: incoming)
            try await LampWorkspaceSync.importPortableWorkspaces(from: incoming, into: destination)
            return incoming
        }
    }

    private func workspace(_ library: URL) -> URL {
        library.appendingPathComponent("AgentWorkspaces/Writing/\(devotional)", isDirectory: true)
    }

    private func write(_ text: String, to url: URL, at offset: TimeInterval) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: base.addingTimeInterval(offset)],
            ofItemAtPath: url.path
        )
    }

    private func documents(_ library: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: workspace(library).path)
            .filter { $0.hasSuffix(".md") }
            .sorted()
    }

    private func contextFiles(_ library: URL) async -> [String] {
        let context = workspace(library).appendingPathComponent("context").path
        let all = FileManager.default.enumerator(atPath: context)?.allObjects as? [String] ?? []
        return all.filter { !$0.hasPrefix(".") && $0.contains(".") }.sorted()
    }

    // MARK: - Documents

    /// A document deleted on this Mac is written down for the next pass to
    /// tombstone, under its name in NFC, so the phone deletes its copy too;
    /// one a pass removed, as another device's deletion, is not.
    @Test func aDocumentDeletedHereIsRecordedForEveryDevice() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let decomposed = "Ro\u{308}mer.md"
        let leadingMark = "\u{301}outline.md"
        try write("outline", to: workspace(macs.a).appendingPathComponent("outline.md"), at: 0)
        try write("marked", to: workspace(macs.a).appendingPathComponent(leadingMark), at: 0)
        try write("notes", to: workspace(macs.a).appendingPathComponent(decomposed), at: 0)
        try write("kept", to: workspace(macs.a).appendingPathComponent("kept.md"), at: 0)
        let outgoing = macs.root.appendingPathComponent("out", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macs.a, to: outgoing, installID: "mac")
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.isEmpty)
        let baseline = try #require(WorkspaceFileLedger.load(in: workspace(macs.a)).synced)
        #expect(baseline[WorkspaceFileLedger.documentKey(leadingMark)] != nil)

        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("outline.md"))
        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent(leadingMark))
        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent(decomposed))
        // Removed by a pass carrying out another device's deletion.
        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("kept.md"))
        var ledger = WorkspaceFileLedger.load(in: workspace(macs.a))
        ledger.noteSynced(WorkspaceFileLedger.documentKey("kept.md"), modified: nil)
        try await ledger.save(in: workspace(macs.a))

        try await LampWorkspaceSync.exportPortableWorkspaces(
            from: macs.a, to: macs.root.appendingPathComponent("out2", isDirectory: true), installID: "mac"
        )
        let recorded = Set(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.keys)
        #expect(recorded == [
            try LampWritingWorkspaceLayout.documentPath(folder: devotional, name: "outline.md"),
            try LampWritingWorkspaceLayout.documentPath(folder: devotional, name: leadingMark),
            try LampWritingWorkspaceLayout.documentPath(folder: devotional, name: "R\u{F6}mer.md"),
        ])
    }

    @Test func aMarkedDocumentIsDeletedOnlyAfterConfirmedAbsence() async throws {
        struct Portable: Decodable { let deletedAt: [String: Int64] }
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let name = "\u{301}outline.md"
        let key = "Documents/" + name
        let skipped = "\u{903}notes.md"
        let skippedKey = "Documents/" + skipped
        let stamp = Int64(base.timeIntervalSince1970 * 1_000)
        let sentinel = ["Context/old.pdf": Int64(1)]
        func deletions(in archive: URL) throws -> [String: Int64] {
            let file = archive.appendingPathComponent("Workspaces/Devotionals/\(devotional)/DeletedFiles.json")
            let bytes = try Data(contentsOf: file)
            let portable = try JSONDecoder().decode(Portable.self, from: bytes)
            return portable.deletedAt
        }
        for library in [macs.a, macs.b] {
            let folder = workspace(library)
            try write("live", to: folder.appendingPathComponent(name), at: 0)
            // A directory at a known document's name is skipped by the file inventory.
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(skipped), withIntermediateDirectories: false)
            var ledger = WorkspaceFileLedger()
            ledger.synced = [key: stamp, skippedKey: stamp]
            ledger.deletedAt = sentinel  // Force a portable ledger even before any document goes.
            try await ledger.save(in: folder)
        }

        let first = try await macs.sync(from: macs.a, to: macs.b)
        #expect(try deletions(in: first) == sentinel)
        #expect(try Data(contentsOf: first.appendingPathComponent(
            "Workspaces/Devotionals/\(devotional)/Documents/" + name
        )) == Data("live".utf8))
        for library in [macs.a, macs.b] {
            let ledger = try #require(WorkspaceFileLedger.loadIfReadable(in: workspace(library)))
            #expect(ledger.deletedAt == sentinel)
            #expect(ledger.synced?[key] == stamp)
            #expect(ledger.synced?[skippedKey] == stamp)
            #expect(LampSyncRemovedModules.load(fromLibraryAt: library).removedAt.isEmpty)
            #expect(try Data(contentsOf: workspace(library).appendingPathComponent(name)) == Data("live".utf8))
        }

        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent(name))
        let second = try await macs.sync(from: macs.a, to: macs.b)
        var expected = sentinel
        expected[key] = stamp
        #expect(try deletions(in: second) == expected)
        for library in [macs.a, macs.b] {
            #expect(WorkspaceFileLedger.load(in: workspace(library)).deletedAt == expected)
            #expect(!FileManager.default.fileExists(atPath: workspace(library).appendingPathComponent(name).path))
        }
        let queued = LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt
        #expect(Array(queued.keys) == ["Workspaces/Writing/\(devotional)/" + key])
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.b).removedAt.isEmpty)

        // Import kept the unresolved baseline, so a later real absence is still noticed.
        try FileManager.default.removeItem(at: workspace(macs.b).appendingPathComponent(skipped))
        let third = try await macs.sync(from: macs.b, to: macs.a)
        #expect(try deletions(in: third)[skippedKey] == stamp)
    }

    @Test(arguments: ["\u{301}talk", "\u{102B}talk"])
    func aMarkedWritingPublishesItsFilesAndSweepsItsDocument(_ id: String) async throws {
        let folder = LampWritingWorkspaceLayout.directoryName(for: id)
        try #require(folder.unicodeScalars.first == id.unicodeScalars.first)
        let macs = try Macs(devotional: folder)
        defer { macs.remove() }
        let store = LampWritingDocumentStore(rootURL: LampWritingWorkspace.root(libraryRootURL: macs.a))
        let directory = store.folderURL(writingID: id)
        let document = directory.appendingPathComponent("outline.md")
        try write("outline", to: document, at: 0)
        try write("source", to: directory.appendingPathComponent("context/book.pdf"), at: 0)
        try write("{}", to: directory.appendingPathComponent(".lamp/revisions/1-A.json"), at: 0)

        let prefix = "Workspaces/Writing/\(folder)/"
        let path = prefix + "Documents/outline.md"
        let candidates = try await LampSyncLocalFiles.workspaceFiles(
            inLibraryAt: macs.a, stagingIn: macs.root.appendingPathComponent("staging")
        )
        let paths = Set(candidates.map(\.path))
        #expect(paths.contains(path))
        #expect(paths.contains(prefix + "Context/book.pdf"))
        #expect(paths.contains(prefix + "Revisions/1-A.json"))
        let marks = LampSyncLocalWork.workspaceMarks(inLibraryAt: macs.a, includingWorkspaceFiles: true)
        #expect(marks["Workspaces/\(folder)/Documents/outline.md"] != nil)
        let tombstones = try store.deletions(deleted: [id], held: [], members: [path: 10], now: 9)
        #expect(tombstones == [path: 11])
        #expect(!FileManager.default.fileExists(atPath: document.path))
    }

    @Test func aSaveAfterPortableIntakeCannotRedateTheLedger() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.b)
        try write("Incoming", to: workspace(macs.a).appendingPathComponent("notes.md"), at: 0)
        _ = try await LampWorkspaceSync.$afterDocumentMerge.withValue({ url in
            try WorkspaceTextFileStore.writeOpened("Later", to: url, in: folder, expecting: .text("Incoming"))
        }) {
            try await macs.sync(from: macs.a, to: macs.b)
        }
        let key = WorkspaceFileLedger.documentKey("notes.md")
        #expect(WorkspaceFileLedger.load(in: folder).synced?[key] == WorkspaceFileLedger.milliseconds(base))
        let local = try WorkspaceTextFileStore.openableSnapshot(at: folder.appendingPathComponent("notes.md"), in: folder)
        #expect(local.contents == "Later" && local.generation == 2)
    }

    @Test func aDocumentDeletedOnOneMacIsRemovedFromTheOther() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let notes = workspace(macs.b).appendingPathComponent("notes.md")
        let watch = LampDocumentPublication.watch(notes)
        try write("Outline", to: workspace(macs.a).appendingPathComponent("outline.md"), at: 0)
        try write("Notes", to: workspace(macs.a).appendingPathComponent("notes.md"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        #expect(watch.latest?.installed == Data("Notes".utf8) && watch.latest?.generation == 1)
        #expect(watch.latest?.source == .download)
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(try await documents(macs.b) == ["notes.md", "outline.md"])

        // An agent or Finder removes it: Lamp only sees that it's gone.
        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("notes.md"))
        // B, which still has it, publishes first.
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(try await documents(macs.a) == ["outline.md"])
        try await macs.sync(from: macs.a, to: macs.b)
        #expect(try await documents(macs.b) == ["outline.md"])
        #expect(watch.latest?.source == .remoteRemoval && watch.latest?.generation == 2)
        #expect(watch.latest?.before.data == Data("Notes".utf8) && watch.latest?.installed == nil)
    }

    @Test func aDocumentEditedElsewhereAfterItsDeletionIsKept() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        try write("Draft", to: workspace(macs.a).appendingPathComponent("notes.md"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)

        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("notes.md"))
        try write("Still wanted", to: workspace(macs.b).appendingPathComponent("notes.md"), at: 60)

        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(try String(contentsOf: workspace(macs.a).appendingPathComponent("notes.md"), encoding: .utf8)
            == "Still wanted")
        #expect(try await documents(macs.b) == ["notes.md"])
    }

    @Test func aMacSyncingForTheFirstTimeSinceUpgradingCannotUndoADeletion() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        try write("Notes", to: workspace(macs.a).appendingPathComponent("notes.md"), at: 0)
        try write("Notes", to: workspace(macs.b).appendingPathComponent("notes.md"), at: 0)
        // A already tracks the file; B has never synced with this version.
        try await macs.sync(from: macs.b, to: macs.a)

        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("notes.md"))
        try await macs.sync(from: macs.b, to: macs.a)
        try await macs.sync(from: macs.a, to: macs.b)

        #expect(try await documents(macs.a).isEmpty)
        #expect(try await documents(macs.b).isEmpty)
    }

    // MARK: - Context

    @Test func aRemovedContextFileIsRemovedFromTheOtherMac() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try write("Commentary", to: context.appendingPathComponent("sources/commentary.txt"), at: 0)
        try write("Map", to: context.appendingPathComponent("map.txt"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(await contextFiles(macs.b) == ["map.txt", "sources/commentary.txt"])

        // Deleted through the act. Taking it off the disk is no longer a
        // deletion — see `aSourceThatMerelyGoesMissingIsNotDeletedEverywhere`.
        // Through the app's own Remove, which is the act that records it.
        try await WorkspaceContextFileStore.removeContextItem(
            at: context.appendingPathComponent("sources"),
            from: workspace(macs.a),
            libraryRootURL: macs.a
        )
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(await contextFiles(macs.a) == ["map.txt"])
        try await macs.sync(from: macs.a, to: macs.b)
        #expect(await contextFiles(macs.b) == ["map.txt"])
    }

    @Test func aContextSaveAfterTheDeletionCheckSurvivesImport() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let file = folder.appendingPathComponent("context/map.txt")
        try write("Old", to: file, at: 0)
        let incoming = macs.root.appendingPathComponent("incoming")
        let portable = incoming.appendingPathComponent("Workspaces/Writing/\(devotional)")
        try FileManager.default.createDirectory(at: portable, withIntermediateDirectories: true)
        var ledger = WorkspaceFileLedger()
        ledger.recordDeletion(of: WorkspaceFileLedger.contextKey("map.txt"), now: base.addingTimeInterval(1))
        try await ledger.portable.write(to: portable.appendingPathComponent(WorkspaceFileLedger.portableFilename))

        let watch = LampDocumentPublication.watch(file)
        let later = base.addingTimeInterval(2)
        try await WorkspaceContextFileStore.$beforeContextRemoval.withValue({ url in
            try WorkspaceTextFileStore.writeOpened("Later", to: url, in: folder, expecting: .text("Old"))
            try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
        }) {
            try await LampWorkspaceSync.importPortableWorkspaces(from: incoming, into: macs.a, writingFolder: .perFile)
        }
        #expect(watch.latest?.source == .localSave)
        #expect(try Data(contentsOf: file) == Data("Later".utf8))
    }

    @Test(arguments: [
        "changed", "reattached", "unreadable", "unchanged", "absent", "no record",
        "source import", "ledger import", "failed read", "unsafe context", "direct gather",
    ])
    @WritingWorkspaceFiles
    func aManifestRemovalChecksAgainOnTheOwner(_ scenario: String) async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let file = folder.appendingPathComponent("context/map.pdf")
        let path = "Workspaces/Writing/" + devotional + "/Context/map.pdf"
        let server = FakeWebDAVServer()
        let url = try #require(URL(string: "https://example.invalid/dav/"))
        let store = server.store(at: url, credentials: nil)
        try write("old", to: file, at: 0)
        let key = "Context/map.pdf"
        let replacement = folder.appendingPathComponent("context/new.pdf")
        let objects = macs.a.appendingPathComponent("AgentWorkspaces/.ContextObjects")
        let new = Data("new".utf8)
        let object = objects.appendingPathComponent(LampSyncContentRevision.digest(for: new))
        if scenario == "changed" { try write("new", to: replacement, at: 1) }
        try WorkspaceContextFileStore.consolidate(in: folder, libraryRootURL: macs.a)
        var ledger = WorkspaceFileLedger()
        try ledger.noteChanges(in: folder)
        try ledger.save(in: folder)
        try #require(ledger.synced?[key] != nil)
        let watch = LampDocumentPublication.watch(file)
        let digest = try LampSyncContentRevision.digest(forFileAt: file)
        server.put(Data("old".utf8), at: path)
        let revision = try #require(server.revision(at: path))
        var manifest = try LampSyncLibraryManifest().removing(path, at: 1000, revision: revision)
        var gathered = LampSyncBundlePass.Gathered()
        gathered.local = [.init(path: path, kind: .workspaceFile, url: file, digest: digest)]
        gathered.extraListing[path] = revision
        if scenario == "direct gather" {
            // A caller with only the original save time and bytes cannot
            // vouch for a later inventory of the same bytes.
            gathered.savedAt[path] = 500
            try WorkspaceContextFileStore.removeContextItem(at: file, from: folder, libraryRootURL: macs.a)
            try write("old", to: file, at: 0)
            var returned = WorkspaceFileLedger.load(in: folder)
            try returned.noteChanges(in: folder)
            try returned.save(in: folder)
            try #require((returned.presentSince[key] ?? 0) > 1000)
        } else {
            gathered.sourceAttachments = [path: .init(
                presentSince: ledger.presentSince[key], arrivedAt: ledger.arrivedAt[key]
            )]
        }
        let importing = scenario == "source import" || scenario == "ledger import"
        if importing {
            let other = "Workspaces/Writing/" + devotional + "/" +
                (scenario == "source import" ? "Context/other.pdf" : WorkspaceFileLedger.portableFilename)
            let body = try scenario == "source import"
                ? Data("other".utf8) : JSONEncoder().encode(WorkspaceFileLedger().portable)
            server.put(body, at: other)
            let tag = try #require(server.revision(at: other))
            manifest = try manifest.recordingWrite(other, revision: tag, replacing: nil, at: 1000)
            gathered.extraListing[other] = tag
            server.onRequest { request in
                guard request.path == other, request.method == .streamedGet else { return }
                try await WorkspaceContextFileStore.removeContextItem(at: file, from: folder, libraryRootURL: macs.a)
                try Data("old".utf8).write(to: file)
            }
        } else if scenario == "unsafe context" {
            let context = file.deletingLastPathComponent()
            let moved = folder.appendingPathComponent("moved")
            try FileManager.default.moveItem(at: context, to: moved)
            try FileManager.default.createSymbolicLink(at: context, withDestinationURL: moved)
        }
        server.put(try LampSyncSettingsBundle(manifest: manifest).encoded(), at: LampSyncSettingsStore.path)
        var records = LampSyncFileRecords()
        if scenario != "no record" {
            records.recordInstall(path, in: "server", revision: revision, digest: digest)
        }
        let before = records.record(path, in: "server")
        let side = LampSyncLibrarySide(
            library: LampLibrary(rootURL: macs.a), workspace: macs.root.appendingPathComponent("scratch"),
            participant: LampSyncWorkspaceParticipant(libraryRoot: macs.a)
        ) { _ in Data() }
        let pass = LampSyncBundlePass(store: store, library: side, source: "server", now: { 2000 })
        let outcome = try await WorkspaceContextFileStore.$beforeContextRemoval.withValue({ target in
            switch scenario {
            case "changed":
                try FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: replacement, to: target)
            case "reattached":
                try WorkspaceContextFileStore.removeContextItem(at: target, from: folder, libraryRootURL: macs.a)
                try Data("old".utf8).write(to: target)
            case "absent": try FileManager.default.removeItem(at: target)
            case "unreadable":
                try FileManager.default.removeItem(at: target)
                try FileManager.default.createSymbolicLink(at: target, withDestinationURL: folder.appendingPathComponent("gone"))
            default: break
            }
        }) {
            try await LampWritingDocumentStore.$readForRemoval.withValue({ url, options in
                if scenario == "failed read" { throw CocoaError(.fileReadNoPermission) }
                return try Data(contentsOf: url, options: options)
            }) {
                try await pass.run(gathering: { gathered }, records: &records)
            }
        }
        #expect(outcome.failures.isEmpty)
        #expect(outcome.reaped == [path])
        if scenario == "unchanged" || scenario == "no record" || scenario == "absent" {
            #expect(WorkspaceFileLedger.load(in: folder).synced?[key] == nil)
            if scenario != "absent" {
                #expect(watch.latest?.before.data == Data("old".utf8))
                #expect(!FileManager.default.fileExists(atPath: objects.appendingPathComponent(digest).path))
            }
            #expect(outcome.deletedLocally == [path])
            #expect(records.record(path, in: "server") == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        } else {
            #expect(outcome.deletedLocally.isEmpty)
            #expect(outcome.changedDuringPass == [path])
            #expect(watch.latest == nil)
            if scenario == "changed" { #expect(try Data(contentsOf: object) == new) }
            #expect(records.record(path, in: "server") == before)
            if importing {
                #expect(outcome.installed.count == 1)
                let current = WorkspaceFileLedger.load(in: folder)
                #expect(current.synced?[key] != nil)
                #expect(current.presentSince[key] != ledger.presentSince[key])
                #expect(try Data(contentsOf: objects.appendingPathComponent(digest)) == Data("old".utf8))
            }
            if scenario == "unreadable" {
                #expect(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
            } else {
                #expect(try Data(contentsOf: file) == Data((scenario == "changed" ? "new" : "old").utf8))
            }
        }
    }

    @Test(arguments: [false, true])
    @WritingWorkspaceFiles
    func aMissingSourceAtUnlinkNeedsAConfirmedRoute(_ redirect: Bool) throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let file = folder.appendingPathComponent("context/notes/map.pdf")
        let notes = file.deletingLastPathComponent()
        let moved = folder.appendingPathComponent("moved")
        let empty = folder.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        try write("old", to: file, at: 0)
        let key = "Context/notes/map.pdf"
        var ledger = WorkspaceFileLedger()
        try ledger.noteChanges(in: folder)
        try ledger.save(in: folder)
        let digest = try LampSyncContentRevision.digest(forFileAt: file)
        let locks = Mutex(0)
        try FileLocks.$onAcquisition.withValue({ url in
            guard url.path == file.path, locks.withLock({ $0 += 1; return $0 }) == 2 else { return }
            do {
                try FileManager.default.moveItem(at: notes, to: moved)
                if redirect { try FileManager.default.createSymbolicLink(at: notes, withDestinationURL: empty) }
            } catch { Issue.record(error) }
        }) {
            do {
                try WorkspaceContextFileStore.removeDeletedSource(
                    relativePath: "notes/map.pdf", expecting: digest,
                    attachment: .init(presentSince: ledger.presentSince[key], arrivedAt: ledger.arrivedAt[key]),
                    in: folder, libraryRootURL: macs.a
                )
                #expect(!redirect)
            } catch is LampSyncBundlePass.ChangedDuringPass {
                #expect(redirect)
            }
        }
        #expect(try Data(contentsOf: moved.appendingPathComponent("map.pdf")) == Data("old".utf8))
        let saved = WorkspaceFileLedger.load(in: folder)
        #expect(saved.synced?[key] == (redirect ? ledger.synced?[key] : nil))
    }

    @Test @WritingWorkspaceFiles
    func aPruningFailureStillSettlesTheUnlinkedSource() throws {
        struct PruningError: Error {}
        final class RefusePruning: FileManager {
            override func removeItem(at url: URL) throws {
                if url.deletingLastPathComponent().lastPathComponent == ".ContextObjects" { throw PruningError() }
                try super.removeItem(at: url)
            }
        }
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let file = folder.appendingPathComponent("context/map.pdf")
        try write("old", to: file, at: 0)
        try WorkspaceContextFileStore.consolidate(in: folder, libraryRootURL: macs.a)
        let digest = try LampSyncContentRevision.digest(forFileAt: file)
        let key = "Context/map.pdf"
        var ledger = WorkspaceFileLedger()
        try ledger.noteChanges(in: folder)
        ledger.noteLeaving(key)
        try ledger.save(in: folder)
        #expect(throws: PruningError.self) {
            try WorkspaceContextFileStore.removeDeletedSource(
                relativePath: "map.pdf", expecting: digest,
                attachment: .init(presentSince: ledger.presentSince[key], arrivedAt: ledger.arrivedAt[key]),
                in: folder, libraryRootURL: macs.a, fileManager: RefusePruning()
            )
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var saved = WorkspaceFileLedger.load(in: folder)
        #expect(saved.synced?[key] == nil)
        #expect(saved.acts[key] == nil)
        let object = macs.a.appendingPathComponent("AgentWorkspaces/.ContextObjects/" + digest)
        try FileManager.default.linkItem(at: object, to: file)
        try saved.noteChanges(in: folder)
        #expect(saved.presentSince[key] != nil)
    }

    @Test(arguments: ["directory", "file", "unlink error", "unchanged"])
    @WritingWorkspaceFiles
    func aRehashedSourceIsCheckedAgainBeforeUnlink(_ scenario: String) throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let context = folder.appendingPathComponent("context")
        let file = context.appendingPathComponent("map.pdf")
        let child = file.appendingPathComponent("inside.txt")
        try write("old", to: file, at: 0)
        var ledger = WorkspaceFileLedger()
        try ledger.noteChanges(in: folder)
        try ledger.save(in: folder)
        let key = WorkspaceFileLedger.contextKey("map.pdf")
        let digest = try LampSyncContentRevision.digest(forFileAt: file)
        let manager = FileManager.default
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: context.path) }
        WorkspaceContextFileStore.$afterSourceRehash.withValue({ target in
            switch scenario {
            case "directory":
                try manager.removeItem(at: target)
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
                try Data("child".utf8).write(to: child)
            case "file":
                try Data("old".utf8).write(to: target, options: .atomic)
            case "unlink error":
                try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: context.path)
            default: break
            }
        }) {
            do {
                try WorkspaceContextFileStore.removeDeletedSource(
                    relativePath: "map.pdf", expecting: digest,
                    attachment: .init(presentSince: ledger.presentSince[key], arrivedAt: ledger.arrivedAt[key]),
                    in: folder, libraryRootURL: macs.a
                )
                #expect(scenario == "unchanged")
                #expect(!manager.fileExists(atPath: file.path))
            } catch is LampSyncBundlePass.ChangedDuringPass {
                #expect(scenario == "directory" || scenario == "file")
            } catch {
                #expect(scenario == "unlink error")
                #expect((error as NSError).domain == NSPOSIXErrorDomain)
            }
        }
        if scenario == "directory" {
            #expect(try Data(contentsOf: child) == Data("child".utf8))
        } else if scenario != "unchanged" {
            #expect(try Data(contentsOf: file) == Data("old".utf8))
        }
    }

    // MARK: - Offloading

    /// A source is not offloaded unless the server has it.
    ///
    /// Offloading deletes the only local copy, so this is the rule the whole
    /// feature rests on: without a record of a completed upload, "free up
    /// space" would be "lose the source".
    @Test func refusesToOffloadAsourceTheServerHasNotTaken() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)

        await #expect(throws: WorkspaceContextFileStore.OffloadError.self) {
            try await WorkspaceContextFileStore.offloadSource(
                relativePath: "history.pdf", in: workspace(macs.a), libraryRootURL: macs.a,
                observation: ServerObservation(source: "webdav:example", members: []),
                server: serverAsUploaded(in: "webdav:example", library: macs.a)
            )
        }
        #expect(
            await contextFiles(macs.a) == ["history.pdf"],
            "and the file is still here"
        )
    }

    /// Offloaded with the server's copy recorded: the file goes, the note
    /// stays, and asking for it back clears the note so a pass fetches it.
    @Test func offloadsAsourceTheServerHolds() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)

        // As a completed upload leaves it.
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        #expect(await contextFiles(macs.a).isEmpty, "the space is back")
        #expect(
            await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(path),
            "and the pass withholds it rather than fetching it"
        )

        try await WorkspaceContextFileStore.fetchSource(
            relativePath: "history.pdf", in: workspaceURL
        )
        #expect(
            await !LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(path),
            "asked for, it is no longer withheld, so the next pass brings it"
        )
    }

    /// The unattended sweep's batch: the records are read once, every note is
    /// written before any file goes, and the two checks the pane does not make
    /// are made here.
    @Test func offloadsAbatchAgainstTheCurrentServerAndTheUploadedBytes() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        for name in ["one.pdf", "two.pdf", "stale.pdf", "elsewhere.pdf"] {
            try write(name, to: context.appendingPathComponent(name), at: 0)
        }
        func path(_ name: String) throws -> String {
            try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
        }
        func digest(_ name: String) throws -> String {
            try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent(name)
            )
        }

        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        let other = LampSyncFileRecords.webDAVSource(URL(string: "https://old.example.com/s/")!)
        var records = LampSyncFileRecords()
        var confirmations: [String: String] = [:]
        for name in ["one.pdf", "two.pdf"] {
            records.recordUpload(
                try path(name), in: source, digest: try digest(name), revision: "\"r1\""
            )
            confirmations[try path(name)] = "\"r1\""
        }
        // Uploaded, then changed on disk since: the digest recorded is not the
        // digest of what is here now.
        records.recordUpload(
            try path("stale.pdf"), in: source, digest: "something-else", revision: "\"r1\""
        )
        confirmations[try path("stale.pdf")] = "\"r1\""
        records.confirmRecorded(confirmations, in: source)
        // Confirmed, but against a server this Mac no longer syncs with.
        records.recordUpload(
            try path("elsewhere.pdf"), in: other,
            digest: try digest("elsewhere.pdf"), revision: "\"r1\""
        )
        records.confirmRecorded([try path("elsewhere.pdf"): "\"r1\""], in: other)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["one.pdf", "two.pdf", "stale.pdf", "elsewhere.pdf"],
            in: workspaceURL, libraryRootURL: macs.a, observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        #expect(result.offloaded == ["one.pdf", "two.pdf"])
        #expect(
            result.skipped["stale.pdf"] == .changedSinceUpload,
            """
            A confirmed revision says an upload completed, not that nothing has \
            happened since. The sweep runs with nobody watching, so it checks \
            the bytes it is about to delete are the bytes that went up.
            """
        )
        #expect(
            result.skipped["elsewhere.pdf"] == .notOnTheServer,
            """
            `mayOffload` accepts a confirmation from any server this Mac has \
            ever synced with; after a change of server that would delete the \
            only copy of a file the new one never took.
            """
        )
        #expect(
            await contextFiles(macs.a).sorted() == ["elsewhere.pdf", "stale.pdf"],
            "and the two it would not take are still here"
        )
        let withheld = await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a)
        #expect(withheld.contains(try path("one.pdf")))
        #expect(withheld.contains(try path("two.pdf")))
        #expect(
            !withheld.contains(try path("stale.pdf")),
            "nothing is noted for a source that stayed, or the pass would withhold a file this Mac holds"
        )
    }

    /// A file that will not go leaves no note behind.
    ///
    /// A note saying "offloaded" on a file that is still here is a lie in the
    /// one direction that shows: the pass would withhold a member this Mac
    /// holds, and the pane would offer Download for a file on disk.
    @Test func asourceThatWillNotGoIsNotMarkedOffloaded() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let folder = context.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("stuck", to: folder.appendingPathComponent("stuck.pdf"), at: 0)

        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "locked/stuck.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: folder.appendingPathComponent("stuck.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        // Unlinking needs write permission on the containing folder, not the file.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: folder.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: folder.path
            )
        }

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["locked/stuck.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        #expect(result.offloaded.isEmpty)
        #expect(result.skipped["locked/stuck.pdf"] == .couldNotRemove)
        #expect(
            FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("stuck.pdf").path
            ),
            "the file is still here"
        )
        #expect(
            await !LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(path),
            "so it must not be withheld from the pass"
        )
    }

    /// A source put back at an offloaded path is this Mac's again.
    ///
    /// Withholding on the note alone left it withheld for ever and never
    /// uploaded: nothing on the attaching side knew a note was there to
    /// clear. The note says what this Mac let go of; a file at that path says
    /// it has one again, however it got there.
    @Test func asourceAttachedWhereOneWasOffloadedIsNoLongerWithheld() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("first", to: context.appendingPathComponent("history.pdf"), at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(path))

        // The reader attaches something new under the same name.
        try write("second", to: context.appendingPathComponent("history.pdf"), at: 1)
        #expect(
            await !LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(path),
            """
            Otherwise the pane shows it as local while the pass withholds it, \
            and the replacement never reaches the server or the phone.
            """
        )
    }

    /// A nested source is offloaded and fetched by its path, not its name.
    @Test func anestedSourceIsWithheldUnderItsOwnPath() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let notes = context.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try write("nested", to: notes.appendingPathComponent("history.pdf"), at: 0)

        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "notes/history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: notes.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["notes/history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["notes/history.pdf"])
        #expect(
            await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL)
                == ["notes/history.pdf"],
            """
            The ledger holds the path under the context directory. A row that \
            actioned this by its last component would clear a note on a \
            top-level “history.pdf” that does not exist, and leave this one \
            withheld.
            """
        )

        try await WorkspaceContextFileStore.fetchSource(
            relativePath: "notes/history.pdf", in: workspaceURL
        )
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL).isEmpty)
    }

    /// The batch deletes the file it checked, not whatever is at the path.
    ///
    /// Every candidate is read before any is deleted, so a batch leaves a
    /// window in which Finder, a restore, or an agent running in this very
    /// workspace can put other bytes at an already-checked path — and those
    /// bytes were never on the server. The hold check runs in exactly that
    /// window, between the verification and each unlink, so it is where the
    /// replacement is made: through the real batch, not a stand-in for it.
    @Test func abatchWillNotDeleteBytesItDidNotVerify() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        for name in ["a.pdf", "b.pdf"] {
            try write(name, to: context.appendingPathComponent(name), at: 0)
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(
                    forFileAt: context.appendingPathComponent(name)
                ),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)

        // Written in place, keeping the inode — the harder case, and the one
        // a process writing over an open path produces.
        let b = context.appendingPathComponent("b.pdf")
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["a.pdf", "b.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            while: {
                if let handle = try? FileHandle(forWritingTo: b) {
                    try? handle.write(contentsOf: Data("different bytes entirely".utf8))
                    try? handle.close()
                }
                return true
            }
        )

        #expect(result.offloaded == ["a.pdf"], "the one whose bytes did not change goes")
        #expect(
            result.skipped["b.pdf"] == .changedSinceUpload,
            "and the one that changed under it is left alone"
        )
        #expect(
            try String(contentsOf: b, encoding: .utf8) == "different bytes entirely",
            "the bytes that arrived in the window are still here"
        )
        let member = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "b.pdf"
        )
        #expect(
            await !LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(member),
            "and nothing is left noted, so the new bytes go up on the next pass"
        )
    }

    /// The unlink will not remove a folder, whatever has been put at a
    /// checked path. `unlink(2)` refuses one, and the identity check before it
    /// refuses anything that is not a regular file.
    @Test func theUnlinkWillNotRemoveAfolderPutAtAcheckedPath() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)
        let verified = try #require(
            await VerifiedSource.verify(relativePath: "history.pdf", inContext: context)
        )

        try FileManager.default.removeItem(at: context.appendingPathComponent("history.pdf"))
        let folder = context.appendingPathComponent("history.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("unrelated", to: folder.appendingPathComponent("inside.md"), at: 0)

        await #expect(throws: (any Error).self) {
            try await WorkspaceContextFileStore.unlink(verified, libraryRootURL: macs.a)
        }
        #expect(
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("inside.md").path)
        )
    }

    /// A source asked back stays on the list until it arrives.
    ///
    /// Clearing the note is what lets a pass fetch it, and that also took it
    /// off the list — so a download that failed, or whose server was briefly
    /// unreachable, left no row, no reason and nothing to press again.
    @Test func asourceAskedBackIsStillListedUntilItArrives() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        try await WorkspaceContextFileStore.fetchSource(
            relativePath: "history.pdf", in: workspaceURL
        )
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL).isEmpty)
        #expect(
            await LampWorkspaceSync.awaitedSourceNames(in: workspaceURL) == ["history.pdf"],
            "still something to show, and something to press again"
        )

        // The pass brings it home.
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 1)
        #expect(
            await LampWorkspaceSync.awaitedSourceNames(in: workspaceURL).isEmpty,
            "and once it is here it is simply a source again"
        )

        // Offloaded a second time: one row, not two.
        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == ["history.pdf"])
        #expect(
            await LampWorkspaceSync.awaitedSourceNames(in: workspaceURL).isEmpty,
            """
            A source that has been asked back once and let go of again is on \
            the server, not on its way here — otherwise the pane draws it \
            twice, once as each.
            """
        )
    }

    /// Another device's removal of a source neither Mac holds is noticed.
    ///
    /// There is no local file for the plan to delete, so nothing carries the
    /// deletion out here: without this the note survives, the row keeps
    /// saying “On the server”, and a later attachment at that path is
    /// withheld against a member that no longer exists.
    @Test func anOffloadIsForgottenOnlyWhenTheServerRecordsItsDeletion() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        // A manifest that records no deletion of it changes nothing — even
        // one that does not count it at all, as an older manifest restored
        // on the server would not.
        await LampWorkspaceSync.forgetActsNoLongerOnTheServer(
            inLibraryAt: macs.a, deleted: ["something/else"]
        )
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == ["history.pdf"])

        // One that records its deletion is the other Mac's removal arriving.
        let forgotten = await LampWorkspaceSync.forgetActsNoLongerOnTheServer(
            inLibraryAt: macs.a, deleted: [path]
        )
        #expect(forgotten == [path])
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL).isEmpty)
        #expect(
            await LampWorkspaceSync.awaitedSourceNames(in: workspaceURL).isEmpty,
            "and it is not left waiting for something that is never coming"
        )
    }

    /// Attaching a file under an offloaded source's name gives it another
    /// name.
    ///
    /// The disk shows the path free. Given it, the new file would have been
    /// published over the server's copy on the next pass — the reader's
    /// offloaded source overwritten by something else, unasked.
    @Test(arguments: ["inside.pdf", "\u{FF9E}inside.pdf", "\u{301}inside.pdf"])
    func anAttachmentDoesNotTakeAnOffloadedSourcesName(_ child: String) async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        var ledger = await WorkspaceFileLedger.load(in: workspaceURL)
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("notes.pdf"))
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("folder/" + child))
        try await ledger.save(in: workspaceURL)

        let outside = macs.root.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try write("a different notes", to: outside.appendingPathComponent("notes.pdf"), at: 0)
        let folder = outside.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("x", to: folder.appendingPathComponent("other.pdf"), at: 0)

        let file = try await WorkspaceContextFileStore.addContextItem(
            from: outside.appendingPathComponent("notes.pdf"), to: workspaceURL, libraryRootURL: macs.a
        )
        #expect(file?.lastPathComponent == "notes 2.pdf")
        let added = try await WorkspaceContextFileStore.addContextItem(
            from: folder, to: workspaceURL, libraryRootURL: macs.a
        )
        #expect(
            added?.lastPathComponent == "folder 2",
            "a folder cannot land among offloaded files either"
        )
    }

    /// Offload deletes nothing when pressed: it records a request, which
    /// survives the file being here, is not withheld from the server, and can
    /// be withdrawn (owner's decision, `decisions/0021`).
    @Test func offloadIsArequestUntilTheNextSync() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)

        try await WorkspaceContextFileStore.queueOffload(relativePath: "history.pdf", in: workspaceURL)
        #expect(FileManager.default.fileExists(atPath: context.appendingPathComponent("history.pdf").path))
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL) == ["history.pdf"])
        #expect(
            await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).isEmpty,
            "still here, so still the server's to receive"
        )
        #expect(await LampWorkspaceSync.requestedOffloads(inLibraryAt: macs.a).first?.paths == ["history.pdf"])

        // A pass's gather sees the file present; the request is about exactly
        // that file, and must survive it.
        var ledger = await WorkspaceFileLedger.load(in: workspaceURL)
        ledger.synced = [:]
        ledger.noteChanges(present: [WorkspaceFileLedger.contextKey("history.pdf"): 1])
        try await ledger.save(in: workspaceURL)
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL) == ["history.pdf"])

        try await WorkspaceContextFileStore.cancelOffload(relativePath: "history.pdf", in: workspaceURL)
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL).isEmpty)
    }

    /// A request to offload a source that is not on the server yet is not
    /// forgotten by the server's manifest not counting it — it waits.
    @Test func arequestToOffloadSurvivesReconciliation() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("new", to: context.appendingPathComponent("fresh.pdf"), at: 0)
        try await WorkspaceContextFileStore.queueOffload(relativePath: "fresh.pdf", in: workspaceURL)

        let fresh = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "fresh.pdf"
        )
        let forgotten = await LampWorkspaceSync.forgetActsNoLongerOnTheServer(
            inLibraryAt: macs.a, deleted: [fresh]
        )
        #expect(forgotten.isEmpty)
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL) == ["fresh.pdf"])
    }

    /// A request that can never be met is dropped and said, rather than tried
    /// after every sync for ever; one that may succeed later stays.
    @Test func arequestIsDroppedOnlyForReasonsThatWillNotChange() {
        typealias Skipped = WorkspaceContextFileStore.Skipped
        #expect(Skipped.untrustedVolume.isLasting)
        #expect(Skipped.wouldLoseWhatNoStoreKeeps.isLasting)
        #expect(Skipped.notAsource.isLasting)
        #expect(!Skipped.notOnTheServer.isLasting, "it may finish uploading")
        #expect(!Skipped.serverCopyDiffers.isLasting)
        #expect(!Skipped.changedSinceUpload.isLasting, "it goes up on the next sync")
        #expect(!Skipped.couldNotRemove.isLasting)
    }

    /// A source with a resource fork is not offloaded: neither the digest nor
    /// any store carries the fork, so no download could bring it back.
    @Test func asourceWithAresourceForkStaysHere() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let file = context.appendingPathComponent("forked.pdf")
        try write("data", to: file, at: 0)
        let fork = Data("the resource fork".utf8)
        let set = fork.withUnsafeBytes { bytes in
            setxattr(file.path, XATTR_RESOURCEFORK_NAME, bytes.baseAddress, bytes.count, 0, 0)
        }
        #expect(set == 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "forked.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["forked.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.skipped["forked.pdf"] == .wouldLoseWhatNoStoreKeeps)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// A source the reader has tagged in Finder stays here: the tags are not
    /// in the bytes, no store keeps them, and a download would bring the file
    /// back without them.
    @Test func atTaggedSourceStaysHere() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let file = context.appendingPathComponent("tagged.pdf")
        try write("data", to: file, at: 0)
        try (file as NSURL).setResourceValue(["Reading"], forKey: .tagNamesKey)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "tagged.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["tagged.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.skipped["tagged.pdf"] == .wouldLoseWhatNoStoreKeeps)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// Keep Here wins even after the batch has begun: the request is read
    /// again at the moment the offload would be noted, with nothing
    /// suspending in between.
    @Test func keepHereWinsAfterTheBatchHasStarted() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let file = context.appendingPathComponent("history.pdf")
        try write("Daniell", to: file, at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        try await WorkspaceContextFileStore.queueOffload(relativePath: "history.pdf", in: workspaceURL)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            onlyWhileRequested: true,
            while: {
                // Pressed while the batch was reading the file.
                try? await WorkspaceContextFileStore.cancelOffload(
                    relativePath: "history.pdf", in: workspaceURL
                )
                return true
            }
        )
        #expect(result.offloaded.isEmpty)
        #expect(result.skipped["history.pdf"] == .withdrawn)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// Download plans a fetch only for a member the server lists with a
    /// revision. One it does not is not offloaded, whatever its bytes: it
    /// could never come back.
    @Test func amemberTheServerDoesNotListIsNotOffloaded() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        var records = LampSyncFileRecords()
        records.recordUpload(path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file), revision: "\"r1\"")
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path], listed: []),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.skipped["history.pdf"] == .notOnTheServer)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// Two members whose names differ only in case would land on one name
    /// fetched back, and the pass refuses such a pair: neither is offloaded.
    @Test func membersWhoseNamesFoldTogetherAreNotOffloaded() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        let folder = workspaceURL.lastPathComponent
        let path = try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "history.pdf")
        let other = try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "History.pdf")
        var records = LampSyncFileRecords()
        records.recordUpload(path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file), revision: "\"r1\"")
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path, other]),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.skipped["history.pdf"] == .nameCollides)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// A source with something in its way — a file where one of its folders
    /// should be — is not asked back by Download All, refuses its own
    /// Download, is withheld if already asked for, and is drawn as blocked.
    @Test func asourceSomethingStandsInTheWayOfStaysPut() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("a file where a folder was", to: context.appendingPathComponent("Research"), at: 0)
        var ledger = WorkspaceFileLedger()
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("Research/history.pdf"))
        ledger.noteWanted(WorkspaceFileLedger.contextKey("Research/asked.pdf"))
        try await ledger.save(in: workspaceURL)

        #expect(await LampWorkspaceSync.askForEverySourceOnTheServer(inLibraryAt: macs.a) == 0)
        await #expect(throws: WorkspaceContextFileStore.OffloadError.destinationObstructed("Research/history.pdf")) {
            try await WorkspaceContextFileStore.fetchSource(relativePath: "Research/history.pdf", in: workspaceURL)
        }
        let asked = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "Research/asked.pdf"
        )
        #expect(await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(asked), "withheld, not planned")
        let rows = await WorkspaceSourceOffload.rows(inWorkspaceAt: workspaceURL)
        #expect(rows.filter { $0.state == .blockedByAFolder }.map(\.relativePath).sorted()
            == ["Research/asked.pdf", "Research/history.pdf"])
    }

    /// The manifest naming a source neither as a member nor as a deletion —
    /// a tombstone expired, an older manifest restored — marks it; the act,
    /// and so the lock, stays until the reader removes it from the list,
    /// which touches nothing but this Mac's note.
    @Test func asourceTheServerNoLongerNamesWaitsForTheReader() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        try FileManager.default.createDirectory(
            at: workspaceURL.appendingPathComponent("context"), withIntermediateDirectories: true
        )
        var ledger = WorkspaceFileLedger()
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("gone.pdf"))
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("kept.pdf"))
        try await ledger.save(in: workspaceURL)
        let folder = workspaceURL.lastPathComponent
        let kept = try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "kept.pdf")

        await LampWorkspaceSync.noteSourcesTheServerDoesNotName(inLibraryAt: macs.a, members: [kept], deleted: [])
        #expect(await LampWorkspaceSync.unaccountedSourceNames(in: workspaceURL) == ["gone.pdf"])
        #expect(await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: macs.a).members.count == 2, "the lock still holds")

        // Removing a source the server still names does nothing.
        try await WorkspaceContextFileStore.forgetSourceNoLongerOnTheServer(relativePath: "kept.pdf", in: workspaceURL)
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == ["gone.pdf", "kept.pdf"])

        try await WorkspaceContextFileStore.forgetSourceNoLongerOnTheServer(relativePath: "gone.pdf", in: workspaceURL)
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == ["kept.pdf"])
        #expect(await LampWorkspaceSync.unaccountedSourceNames(in: workspaceURL).isEmpty)
    }

    /// A tool's output already on the server is queued for removal once,
    /// as a reader's removal would be, and the queue is written only when
    /// something is added — its date is the "work to publish" signal.
    @Test func toolOutputOnTheServerIsQueuedOnce() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a).lastPathComponent
        let lib = try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "deck-build/node_modules/a/index.js")
        let own = try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "deck-build/build.js")

        let members: [(path: String, presentSince: Int64?)] = [(lib, 1), (own, 1)]
        let added = try await LampSyncRemovedModules.queueToolOutput(amongMembers: members, inLibraryAt: macs.a)
        #expect(added == [lib])
        let queue = LampSyncRemovedModules.url(inLibraryAt: macs.a)
        let written = try FileManager.default.attributesOfItem(atPath: queue.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 1.1)

        #expect(try await LampSyncRemovedModules.queueToolOutput(amongMembers: members, inLibraryAt: macs.a).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: queue.path)[.modificationDate] as? Date == written,
                "not written again")
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.keys.sorted() == [lib])
    }

    /// Neither the ledger nor the offload sweep walks into a tool's folder:
    /// its files are not sources, and are thousands of them.
    @Test func neitherTheLedgerNorTheSweepWalksIntoAtoolsFolder() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let deck = workspaceURL.appendingPathComponent("context/deck-build", isDirectory: true)
        try write("build", to: deck.appendingPathComponent("build.js"), at: 0)
        try write("lib", to: deck.appendingPathComponent("node_modules/a/index.js"), at: 0)

        let ledgerKeys = try LampWorkspaceSync.workspaceFiles(in: workspaceURL, fileManager: .default).keys
        #expect(ledgerKeys.contains(WorkspaceFileLedger.contextKey("deck-build/build.js")))
        #expect(!ledgerKeys.contains { $0.contains("node_modules") })
        let swept = await WorkspaceSourceOffload.contextRelativePaths(in: workspaceURL)
        #expect(swept == ["deck-build/build.js"])
    }

    /// Removing a tool's folder itself queues nothing and walks nothing.
    @Test func removingAtoolsFolderQueuesNothing() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let modules = workspaceURL.appendingPathComponent("context/node_modules", isDirectory: true)
        try write("lib", to: modules.appendingPathComponent("a/index.js"), at: 0)
        try await WorkspaceContextFileStore.removeContextItem(at: modules, from: workspaceURL, libraryRootURL: macs.a)
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: modules.path))
    }

    /// Removing a folder queues the writer's own files in it, not the tool's
    /// output, which was never published.
    @Test func removingAfolderQueuesNoneOfItsToolOutput() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let deck = workspaceURL.appendingPathComponent("context/deck-build", isDirectory: true)
        try write("build", to: deck.appendingPathComponent("build.js"), at: 0)
        try write("lib", to: deck.appendingPathComponent("node_modules/a/index.js"), at: 0)

        try await WorkspaceContextFileStore.removeContextItem(at: deck, from: workspaceURL, libraryRootURL: macs.a)

        let folder = workspaceURL.lastPathComponent
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.keys.sorted()
            == [try LampWritingWorkspaceLayout.contextPath(folder: folder, relativePath: "deck-build/build.js")])
    }

    @Test func removingAMarkedFolderSkipsHiddenChildren() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspace = workspace(macs.a)
        let maps = workspace.appendingPathComponent("context/\u{301}maps", isDirectory: true)
        for name in ["book.pdf", ".DS_Store", ".\u{301}hidden/index"] {
            try write(name, to: maps.appendingPathComponent(name), at: 0)
        }
        try await WorkspaceContextFileStore.removeContextItem(at: maps, from: workspace, libraryRootURL: macs.a)
        let key = "Context/\u{301}maps/book.pdf"
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.keys.sorted()
            == ["Workspaces/Writing/\(workspace.lastPathComponent)/" + key])
        #expect(WorkspaceFileLedger.load(in: workspace).deletedAt.keys.sorted() == [key])
    }

    /// A read the server refuses costs nothing from the run's allowance, so
    /// one that fails every time cannot hold back the sources behind it.
    @Test func afailedReadCostsNothingFromTheAllowance() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        var paths: [String: String] = [:]
        for name in ["a.pdf", "b.pdf"] {
            try write("twelve bytes", to: context.appendingPathComponent(name), at: 0)
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            paths[name] = path
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(forFileAt: context.appendingPathComponent(name)),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)
        let refused = paths["a.pdf"]!
        let server = OffloadServer(source: source, account: "") { path, destination in
            if path == refused { throw URLError(.timedOut) }
            try Data("twelve bytes".utf8).write(to: destination)
            return true
        }
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["a.pdf", "b.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a), server: server,
            readBudget: 12
        )
        #expect(result.skipped["a.pdf"] == .couldNotReadTheServer)
        #expect(result.offloaded == ["b.pdf"])
        #expect(result.read == 12)
    }

    /// A returning source linked to an object other sources share is not
    /// marked where they carry something else: the mark would be theirs too.
    @Test func asharedObjectIsNotMarkedForOneSource() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let file = a.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        _ = Data("0083;6750a1b2;Safari;".utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        // The same bytes attached again here, unmarked, while it was away.
        let twin = a.appendingPathComponent("context/copy.pdf")
        try write("Daniell", to: twin, at: 0)
        try await WorkspaceContextFileStore.consolidate(in: a, libraryRootURL: macs.a)
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: a)
        try write("Daniell", to: workspace(macs.b).appendingPathComponent("context/history.pdf"), at: 0)

        try await macs.sync(from: macs.b, to: macs.a)

        #expect(getxattr(twin.path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "the other source is untouched")
        #expect(await LampWorkspaceSync.takeReturnNotices(inLibraryAt: macs.a).unmarked == ["history.pdf"])
    }

    /// Attaching needs the ledger that says which names offloaded sources
    /// still hold; one that will not read refuses the attachment rather than
    /// guess none, which could put a new file over an offloaded one's copy.
    @Test func attachingRefusesOverAnUnreadableLedger() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        try FileManager.default.createDirectory(
            at: workspaceURL.appendingPathComponent("context"), withIntermediateDirectories: true
        )
        let ledgerFile = workspaceURL.appendingPathComponent(".lamp/sync-files.json")
        try FileManager.default.createDirectory(
            at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("not a ledger".utf8).write(to: ledgerFile)
        let outside = macs.root.appendingPathComponent("history.pdf")
        try write("another", to: outside, at: 0)

        await #expect(throws: WorkspaceFileLedger.UnreadableLedger.self) {
            try await WorkspaceContextFileStore.addContextItem(
                from: outside, to: workspaceURL, libraryRootURL: macs.a
            )
        }
        #expect(await contextFiles(macs.a).isEmpty)
    }

    /// A copy that came back by an import which failed before checking it is
    /// checked at the next gather: the same bytes get their mark back, and
    /// the record of what left is not dropped unchecked.
    @Test func acopyAnInterruptedImportLeftIsCheckedAtTheNextGather() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let file = a.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let mark = "0083;6750a1b2;Safari;"
        _ = Data(mark.utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: a)
        // The import wrote it and stopped: no check ran.
        try write("Daniell", to: file, at: 0)

        let outgoing = macs.root.appendingPathComponent("outgoing", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macs.a, to: outgoing, installID: "mac")

        let size = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0)
        #expect(size > 0, "marked at the gather")
    }

    /// A file the reader puts where an offloaded source was is not news from
    /// the server: the gather drops what it kept about the old one and says
    /// nothing, and gives the new file no mark.
    @Test func afileTheReaderPutsInPlaceIsNotSaidToHaveComeBack() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let file = a.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        _ = Data("0083;6750a1b2;Safari;".utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        try write("my own notes", to: file, at: 0)

        let outgoing = macs.root.appendingPathComponent("outgoing", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macs.a, to: outgoing, installID: "mac")

        #expect(await LampWorkspaceSync.takeReturnNotices(inLibraryAt: macs.a).changed.isEmpty)
        #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) < 0)
    }

    /// A source comes back from the server with the quarantine it left with.
    ///
    /// No store carries extended attributes. The mark is kept while the
    /// source is away and put back when it arrives — after consolidation has
    /// made it a read-only shared object, which macOS will not write an
    /// attribute to unless the write bit is lifted for the call.
    @Test func asourceComesBackWithItsQuarantine() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let file = a.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let mark = "0083;6750a1b2;Safari;"
        let set = Data(mark.utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        #expect(set == 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        // Mac B holds the same source, as the server does.
        try write("Daniell", to: workspace(macs.b).appendingPathComponent("context/history.pdf"), at: 0)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: a)

        try await macs.sync(from: macs.b, to: macs.a)

        #expect(FileManager.default.fileExists(atPath: file.path), "downloaded")
        let size = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0)
        #expect(size > 0, "and marked again")
        var value = [UInt8](repeating: 0, count: max(size, 0))
        _ = getxattr(file.path, "com.apple.quarantine", &value, value.count, 0, 0)
        #expect(String(decoding: value, as: UTF8.self) == mark)
    }

    /// A download whose quarantine will not take is left where it is, and
    /// said: a missing mark is a thing to tell the reader, never a reason to
    /// delete a file (`decisions/0022`).
    @Test func adownloadWhoseQuarantineWillNotTakeIsKeptAndSaid() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let context = a.appendingPathComponent("context")
        let file = context.appendingPathComponent("history.pdf")
        try write("Daniell", to: file, at: 0)
        let mark = "0083;6750a1b2;Safari;"
        _ = Data(mark.utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        try write("Daniell", to: workspace(macs.b).appendingPathComponent("context/history.pdf"), at: 0)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: a)

        // Every attribute write refused in this Mac's library, as an ACL
        // would; removing a file is still allowed.
        let deny = Process()
        deny.executableURL = URL(fileURLWithPath: "/bin/chmod")
        deny.arguments = ["-R", "+a", "everyone deny writeextattr,file_inherit,directory_inherit", macs.a.path]
        try deny.run()
        deny.waitUntilExit()
        #expect(deny.terminationStatus == 0)

        try await macs.sync(from: macs.b, to: macs.a)

        #expect(FileManager.default.fileExists(atPath: file.path), "kept")
        #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "unmarked")
        let notices = await LampWorkspaceSync.takeReturnNotices(inLibraryAt: macs.a)
        #expect(notices.unmarked == ["history.pdf"], "and said")
        #expect(await LampWorkspaceSync.takeReturnNotices(inLibraryAt: macs.a).unmarked.isEmpty, "once")
    }

    /// A copy that comes back different from the one that left is said, and
    /// does not get the old file's quarantine: the mark was about that file.
    /// A file the reader put at the path is the same case, and is never
    /// touched.
    @Test func acopyComingBackDifferentIsSaidAndNotMarked() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let a = workspace(macs.a)
        let file = a.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        _ = Data("0083;6750a1b2;Safari;".utf8).withUnsafeBytes {
            setxattr(file.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0)
        }
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: a.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: a, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(result.offloaded == ["history.pdf"])
        try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: a)
        // Edited on Mac B meanwhile: the server's copy is another one.
        try write("Daniell, revised", to: workspace(macs.b).appendingPathComponent("context/history.pdf"), at: 10)

        try await macs.sync(from: macs.b, to: macs.a)

        #expect(try String(contentsOf: file, encoding: .utf8) == "Daniell, revised", "kept")
        #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "and not given the old mark")
        #expect(await LampWorkspaceSync.takeReturnNotices(inLibraryAt: macs.a).changed == ["history.pdf"])
    }

    /// A request to offload is about the file it was made about. One put in
    /// its place under the same name is not sent away.
    @Test func arequestGoesWithItsFileNotItsName() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        try await WorkspaceContextFileStore.queueOffload(relativePath: "history.pdf", in: workspaceURL)
        // Deleted in Finder and another dropped in under the name, with the
        // same bytes, so only which file it is differs.
        try FileManager.default.removeItem(at: file)
        try write("Daniell", to: file, at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            onlyWhileRequested: true
        )
        #expect(result.offloaded.isEmpty)
        #expect(result.skipped["history.pdf"] == .withdrawn)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL).isEmpty)
    }

    /// Remove reads the ledger before it touches anything: one that will not
    /// read cannot name a folder's offloaded sources, and the save that
    /// refuses it would come after the files had gone.
    @Test func removeTouchesNothingOverAnUnreadableLedger() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let ledgerFile = workspaceURL.appendingPathComponent(".lamp/sync-files.json")
        try FileManager.default.createDirectory(
            at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("not a ledger".utf8).write(to: ledgerFile)

        await #expect(throws: WorkspaceFileLedger.UnreadableLedger.self) {
            try await WorkspaceContextFileStore.removeContextItem(
                at: file, from: workspaceURL, libraryRootURL: macs.a
            )
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.isEmpty)
    }

    /// A pass never saves a fresh ledger over one it could not read: the file
    /// may hold the last offload, and left as it is, the lock on where sync
    /// points keeps reading it as unknown and holds.
    @Test func apassLeavesAnUnreadableLedgerAsItIs() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let b = workspace(macs.b)
        let ledgerFile = b.appendingPathComponent(".lamp/sync-files.json")
        try FileManager.default.createDirectory(
            at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let damaged = Data("not a ledger".utf8)
        try damaged.write(to: ledgerFile)
        try write("from A", to: workspace(macs.a).appendingPathComponent("context/notes.pdf"), at: 0)

        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)

        #expect(try Data(contentsOf: ledgerFile) == damaged, "left exactly as it was")
        #expect(await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: macs.b).isComplete == false)
    }

    /// A folder's removal is queued for the server before its acts are
    /// cleared, as a single source's is.
    @Test func afoldersRemovalIsQueuedBeforeItsActsAreCleared() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/WorkspaceTextFileSupport.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "public static func removeContextItem("))
        let end = try #require(source.range(of: "\n    /// ", range: start.upperBound..<source.endIndex))
        let body = source[start.upperBound..<end.lowerBound]
        let queued = try #require(body.range(of: "LampSyncRemovedModules.update("))
        let cleared = try #require(body.range(of: "ledger.recordDeletion("))
        #expect(queued.lowerBound < cleared.lowerBound)
    }

    /// Removing a file that stands where a folder of offloaded sources used
    /// to be removes the file, and nothing of the folder's.
    @Test func removingAfileTakesNoneOfAfoldersOffloadedChildren() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        var ledger = await WorkspaceFileLedger.load(in: workspaceURL)
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("notes/history.pdf"))
        try await ledger.save(in: workspaceURL)
        // A file put where the folder was.
        try write("a file now", to: workspaceURL.appendingPathComponent("context/notes"), at: 0)

        try await WorkspaceContextFileStore.removeContextItem(
            at: workspaceURL.appendingPathComponent("context/notes"),
            from: workspaceURL, libraryRootURL: macs.a
        )

        let child = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "notes/history.pdf"
        )
        #expect(await LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt[child] == nil)
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == ["notes/history.pdf"])
    }

    /// No mutation writes a fresh ledger over one that will not read: the
    /// button fails instead, and the file is left for the lock to keep
    /// reading as unknown.
    @Test func amutationRefusesToWriteOverAnUnreadableLedger() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let ledgerFile = workspaceURL.appendingPathComponent(".lamp/sync-files.json")
        try FileManager.default.createDirectory(
            at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let damaged = Data("not a ledger".utf8)
        try damaged.write(to: ledgerFile)
        try write("x", to: workspaceURL.appendingPathComponent("context/other.pdf"), at: 0)

        await #expect(throws: WorkspaceFileLedger.UnreadableLedger.self) {
            try await WorkspaceContextFileStore.queueOffload(relativePath: "other.pdf", in: workspaceURL)
        }
        await #expect(throws: WorkspaceFileLedger.UnreadableLedger.self) {
            try await WorkspaceContextFileStore.fetchSource(relativePath: "other.pdf", in: workspaceURL)
        }
        #expect(try Data(contentsOf: ledgerFile) == damaged)
    }

    /// On a case-insensitive volume `History.pdf` and an offloaded
    /// `history.pdf` are one path, so the attachment takes another name —
    /// whichever side carries the capital.
    @Test func anAttachmentDoesNotTakeAnOffloadedNameInAnotherCase() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        var ledger = await WorkspaceFileLedger.load(in: workspaceURL)
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("history.pdf"))
        ledger.noteOffloaded(WorkspaceFileLedger.contextKey("NOTES.pdf"))
        try await ledger.save(in: workspaceURL)
        let outside = macs.root.appendingPathComponent("incoming-case", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // Different bytes each: an attachment whose bytes are already in the
        // workspace is the file already there, whatever it is called.
        try write("a different history", to: outside.appendingPathComponent("History.pdf"), at: 0)
        try write("different notes", to: outside.appendingPathComponent("notes.pdf"), at: 0)

        let upper = try await WorkspaceContextFileStore.addContextItem(
            from: outside.appendingPathComponent("History.pdf"), to: workspaceURL, libraryRootURL: macs.a
        )
        #expect(upper?.lastPathComponent == "History 2.pdf")
        let lower = try await WorkspaceContextFileStore.addContextItem(
            from: outside.appendingPathComponent("notes.pdf"), to: workspaceURL, libraryRootURL: macs.a
        )
        #expect(lower?.lastPathComponent == "notes 2.pdf")
    }

    /// Opening the writing part way through a batch stops the rest of it.
    @Test func abatchStopsWhenTheWritingIsOpened() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        for name in ["a.pdf", "b.pdf"] {
            try write(name, to: context.appendingPathComponent(name), at: 0)
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(
                    forFileAt: context.appendingPathComponent(name)
                ),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)

        let opened = OpenedPartWay()
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["a.pdf", "b.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            while: { await opened.stillClosed() }
        )
        #expect(result.offloaded == ["a.pdf"])
        #expect(result.skipped["b.pdf"] == .nowHeld)
        #expect(
            FileManager.default.fileExists(atPath: context.appendingPathComponent("b.pdf").path),
            "the rest of the workspace's sources stay where the reader can see them"
        )
    }

    /// A folder holding a source that is only on the server is not removed:
    /// that would delete the only copy. Download it first (`decisions/0022`).
    @Test(arguments: ["offloaded.pdf", "\u{FF9E}offloaded.pdf", "\u{301}offloaded.pdf"])
    func afolderHoldingAnOffloadedSourceWaitsForItsDownload(_ child: String) async throws {
        let relative = "notes/" + child
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let notes = context.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try write("kept", to: notes.appendingPathComponent("stays.pdf"), at: 0)
        try write("gone", to: notes.appendingPathComponent(child), at: 0)

        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        let offloadedPath = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: relative
        )
        var records = LampSyncFileRecords()
        records.recordUpload(
            offloadedPath, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: notes.appendingPathComponent(child)
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([offloadedPath: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        _ = try await WorkspaceContextFileStore.offloadSources(
            [relative], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == [relative])

        await #expect(throws: WorkspaceContextFileStore.OffloadError.waitsForDownload("notes")) {
            try await WorkspaceContextFileStore.removeContextItem(
                at: notes, from: workspaceURL, libraryRootURL: macs.a
            )
        }
        #expect(FileManager.default.fileExists(atPath: notes.appendingPathComponent("stays.pdf").path))
        #expect(await LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.isEmpty)
        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL) == [relative])
    }

    /// The server's copy is the proof: an offload goes only where the copy
    /// read back is these bytes. A server holding something else at the path
    /// — whatever the records, the listing or the tags say — keeps the file
    /// here; one that cannot be read does too.
    @Test func anOffloadGoesOnlyWhereTheServersCopyIsTheseBytes() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        var paths: [String: String] = [:]
        for name in ["same.pdf", "other.pdf", "missing.pdf", "unreadable.pdf"] {
            try write(name, to: context.appendingPathComponent(name), at: 0)
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            paths[name] = path
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(forFileAt: context.appendingPathComponent(name)),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)
        let held: [String: Data] = [
            paths["same.pdf"]!: Data("same.pdf".utf8),
            paths["other.pdf"]!: Data("another copy".utf8),
        ]
        let unreadable = paths["unreadable.pdf"]!
        let server = OffloadServer(source: source, account: "") { path, destination in
            if path == unreadable { throw URLError(.timedOut) }
            guard let data = held[path] else { return false }
            try data.write(to: destination)
            return true
        }

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["same.pdf", "other.pdf", "missing.pdf", "unreadable.pdf"],
            in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a), server: server
        )
        #expect(result.offloaded == ["same.pdf"])
        #expect(result.skipped["other.pdf"] == .serverCopyDiffers)
        #expect(result.skipped["missing.pdf"] == .serverCopyDiffers)
        #expect(result.skipped["unreadable.pdf"] == .couldNotReadTheServer)
        #expect(await contextFiles(macs.a) == ["missing.pdf", "other.pdf", "unreadable.pdf"])
    }

    /// The server is read only as the look was taken: reached as another
    /// account, nothing is read and nothing goes.
    @Test func anOffloadReadsOnlyAsTheLooksAccount() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("Daniell", to: file, at: 0)
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        var records = LampSyncFileRecords()
        records.recordUpload(path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file), revision: "\"r1\"")
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, account: "user:anna", members: [path]),
            server: serverAsUploaded(in: source, library: macs.a, account: "user:ben")
        )
        #expect(result.offloaded.isEmpty)
        #expect(result.skipped["history.pdf"] == .couldNotReadTheServer)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// One run reads back only so much; the rest wait for the next.
    @Test func anOffloadRunReadsBackOnlyItsBudget() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        for name in ["a.pdf", "b.pdf"] {
            try write("twelve bytes", to: context.appendingPathComponent(name), at: 0)
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(forFileAt: context.appendingPathComponent(name)),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)
        let result = try await WorkspaceContextFileStore.offloadSources(
            ["a.pdf", "b.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            readBudget: 12
        )
        #expect(result.offloaded.count == 1)
        #expect(result.skipped.values.first == .later)

        // What is left of a run's allowance is checked before a read: a file
        // larger than what remains waits, rather than going over.
        let rest = try await WorkspaceContextFileStore.offloadSources(
            result.skipped.keys.sorted(), in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            readBudget: 5
        )
        #expect(rest.offloaded.isEmpty)
        #expect(rest.read == 0)
    }

    @Test(arguments: [WorkspaceFileLedger.SourceAct.offloaded, .wanted])
    func offloadCannotReplaceAMalformedAct(_ act: WorkspaceFileLedger.SourceAct) async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let name = "a\\b.pdf"
        let key = WorkspaceFileLedger.contextKey(name)
        try write("literal", to: folder.appendingPathComponent("context/" + name), at: 0)
        var ledger = WorkspaceFileLedger()
        ledger.acts[key] = act
        try await ledger.save(in: folder)

        await #expect(throws: WorkspaceContextFileStore.OffloadError.notAsource(name)) {
            try await WorkspaceContextFileStore.queueOffload(relativePath: name, in: folder)
        }
        await #expect(throws: WorkspaceContextFileStore.OffloadError.waitsForDownload(name)) {
            try await WorkspaceContextFileStore.removeContextItem(
                at: folder.appendingPathComponent("context/" + name), from: folder, libraryRootURL: macs.a
            )
        }
        #expect(WorkspaceFileLedger.loadIfReadable(in: folder)?.acts[key] == act)
        #expect(await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: macs.a).unrepresentableCount == 1)
    }

    @Test(.enabled(if: geteuid() != 0, "root is not refused by permission bits"),
          arguments: [WorkspaceFileLedger.SourceAct.offloaded, .wanted])
    func importAnswersOnlyReadableValidSources(_ act: WorkspaceFileLedger.SourceAct) async throws {
        // Lose access as consolidation places the local link, after the
        // initial gather and before the importer records what landed.
        final class LoseAccess: FileManager {
            override func linkItem(at srcURL: URL, to dstURL: URL) throws {
                try super.linkItem(at: srcURL, to: dstURL)
                if try Data(contentsOf: dstURL) == Data("blocked.pdf".utf8) {
                    try setAttributes([.posixPermissions: 0o000], ofItemAtPath: dstURL.path)
                }
            }
        }
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let incoming = macs.root.appendingPathComponent("incoming", isDirectory: true)
        let context = incoming.appendingPathComponent("Workspaces/Writing/\(devotional)/Context")
        let blocked = folder.appendingPathComponent("context/blocked.pdf")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: blocked.path) }
        var ledger = WorkspaceFileLedger()
        for name in ["a\\b.pdf", "blocked.pdf", "returned.pdf"] {
            try write(name, to: context.appendingPathComponent(name), at: 0)
            ledger.acts[WorkspaceFileLedger.contextKey(name)] = act
        }
        try await ledger.save(in: folder)

        try await LampWorkspaceSync.importPortableWorkspaces(
            from: incoming, into: macs.a, writingFolder: .perFile, fileManager: LoseAccess()
        )
        let saved = try #require(WorkspaceFileLedger.loadIfReadable(in: folder))
        #expect(saved.synced?.count == 3)
        #expect(!FileManager.default.isReadableFile(atPath: blocked.path))
        #expect(saved.acts == ["Context/a\\b.pdf": act, "Context/blocked.pdf": act])
        let inventory = await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: macs.a)
        #expect(inventory.unrepresentableCount == 1)
        #expect(inventory.unreadableMembers == ["Workspaces/Writing/\(devotional)/Context/blocked.pdf"])
    }

    @Test(.enabled(if: geteuid() != 0, "root is not refused by permission bits"),
          arguments: [WorkspaceFileLedger.SourceAct.offloaded, .wanted])
    func anUnreadableFileCannotReplaceAnOutstandingAct(_ act: WorkspaceFileLedger.SourceAct) async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let file = workspaceURL.appendingPathComponent("context/history.pdf")
        try write("here", to: file, at: 0)
        var ledger = WorkspaceFileLedger()
        ledger.acts["Context/history.pdf"] = act
        try await ledger.save(in: workspaceURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        await #expect(throws: WorkspaceContextFileStore.OffloadError.notAsource("history.pdf")) {
            try await WorkspaceContextFileStore.queueOffload(relativePath: "history.pdf", in: workspaceURL)
        }
        #expect(WorkspaceFileLedger.load(in: workspaceURL).acts["Context/history.pdf"] == act)
        #expect(await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: macs.a).members.count == 1)
        let rows = await WorkspaceSourceOffload.rows(inWorkspaceAt: workspaceURL)
        #expect(rows == [SourceRow(relativePath: "history.pdf", state: .unreadable)])
        #expect(await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).count == 1)
        await #expect(throws: WorkspaceContextFileStore.OffloadError.destinationObstructed("history.pdf")) {
            try await WorkspaceContextFileStore.fetchSource(relativePath: "history.pdf", in: workspaceURL)
        }

        let incoming = macs.root.appendingPathComponent("incoming")
        try write("other", to: incoming.appendingPathComponent("Workspaces/Writing/\(devotional)/Context/other.pdf"), at: 0)
        try await LampWorkspaceSync.importPortableWorkspaces(from: incoming, into: macs.a, writingFolder: .perFile)
        #expect(try Data(contentsOf: workspaceURL.appendingPathComponent("context/other.pdf")) == Data("other".utf8))
        #expect(!FileManager.default.isReadableFile(atPath: file.path))
        #expect(WorkspaceFileLedger.load(in: workspaceURL).acts["Context/history.pdf"] == act)
    }

    /// A request to offload is made about a file that is here, or not made.
    @Test func arequestNeedsAfileToBeAbout() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        try FileManager.default.createDirectory(
            at: workspaceURL.appendingPathComponent("context"), withIntermediateDirectories: true
        )
        await #expect(throws: WorkspaceContextFileStore.OffloadError.self) {
            try await WorkspaceContextFileStore.queueOffload(relativePath: "gone.pdf", in: workspaceURL)
        }
        // Nor through a linked folder, which the gather follows no more than
        // the offload does: the file there is not a source here.
        let elsewhere = macs.a.appendingPathComponent("elsewhere", isDirectory: true)
        try write("x", to: elsewhere.appendingPathComponent("x.pdf"), at: 0)
        try FileManager.default.createSymbolicLink(
            at: workspaceURL.appendingPathComponent("context/linked"), withDestinationURL: elsewhere
        )
        await #expect(throws: WorkspaceContextFileStore.OffloadError.self) {
            try await WorkspaceContextFileStore.queueOffload(relativePath: "linked/x.pdf", in: workspaceURL)
        }
        #expect(await LampWorkspaceSync.leavingSourceNames(in: workspaceURL).isEmpty)
    }

    /// Another device's deletion leaves no row waiting for it.
    ///
    /// Asking for a source back records the ask, so that a failed download
    /// still has a row and something to press. Carrying out somebody else's
    /// deletion goes through the same note — and recording an ask there would
    /// leave the pane saying "Coming back" for something that is never
    /// coming.
    @Test func adeletionFromElsewhereLeavesNothingComingBack() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source,
            digest: try LampSyncContentRevision.digest(
                forFileAt: context.appendingPathComponent("history.pdf")
            ),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)
        try await WorkspaceContextFileStore.offloadSource(
            relativePath: "history.pdf", in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: source, members: [path]),
            server: serverAsUploaded(in: source, library: macs.a)
        )

        try await WorkspaceContextFileStore.removeDeletedSource(
            relativePath: "history.pdf", expecting: nil, attachment: nil, in: workspaceURL, libraryRootURL: macs.a
        )

        #expect(await LampWorkspaceSync.offloadedSourceNames(in: workspaceURL).isEmpty)
        #expect(
            await LampWorkspaceSync.awaitedSourceNames(in: workspaceURL).isEmpty,
            "and nothing is drawn as on its way"
        )
    }

    /// A workspace holding the same file twice offloads one copy now and the
    /// other on the next sweep.
    ///
    /// A source is a hard link into the library's object store, so two copies
    /// of one file are two links to one inode — and unlinking either moves
    /// that inode's change time. The unlink requires the whole identity,
    /// change time included, because that is the only thing that notices a
    /// file rewritten at the same size with its date put back
    /// (`decisions/0007`). So the twin reads as changed and waits: it is
    /// left un-noted, and the next sweep reads it afresh. Ignoring the change
    /// time made both go at once, and cost that guard.
    @Test func atwinCopyWaitsForTheNextSweep() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("identical", to: context.appendingPathComponent("one.pdf"), at: 0)
        try FileManager.default.linkItem(
            at: context.appendingPathComponent("one.pdf"),
            to: context.appendingPathComponent("two.pdf")
        )

        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        for name in ["one.pdf", "two.pdf"] {
            let path = try LampWritingWorkspaceLayout.contextPath(
                folder: workspaceURL.lastPathComponent, relativePath: name
            )
            records.recordUpload(
                path, in: source,
                digest: try LampSyncContentRevision.digest(
                    forFileAt: context.appendingPathComponent(name)
                ),
                revision: "\"r1\""
            )
            records.confirmRecorded([path: "\"r1\""], in: source)
        }
        try records.save(toLibraryAt: macs.a)

        let first = try await WorkspaceContextFileStore.offloadSources(
            ["one.pdf", "two.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(first.offloaded == ["one.pdf"])
        #expect(first.skipped["two.pdf"] == .changedSinceUpload)
        let twin = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "two.pdf"
        )
        #expect(
            await !LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).contains(twin),
            "left un-noted, so nothing is withheld for a file still here"
        )

        let second = try await WorkspaceContextFileStore.offloadSources(
            ["two.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a)
        )
        #expect(second.offloaded == ["two.pdf"], "read afresh, it goes")
        #expect(await contextFiles(macs.a).isEmpty)
    }

    /// A source rewritten in place at the same size, with its date put back,
    /// between being verified and being unlinked, is left alone.
    ///
    /// The change time is the only thing that notices it (`decisions/0007`),
    /// and those bytes were never on the server.
    @Test func asourceRewrittenWithItsDatePutBackIsNotDeleted() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        let file = context.appendingPathComponent("history.pdf")
        try write("first", to: file, at: 0)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspaceURL.lastPathComponent, relativePath: "history.pdf"
        )
        let source = LampSyncFileRecords.webDAVSource(URL(string: "https://dav.example.com/s/")!)
        var records = LampSyncFileRecords()
        records.recordUpload(
            path, in: source, digest: try LampSyncContentRevision.digest(forFileAt: file),
            revision: "\"r1\""
        )
        records.confirmRecorded([path: "\"r1\""], in: source)
        try records.save(toLibraryAt: macs.a)

        let result = try await WorkspaceContextFileStore.offloadSources(
            ["history.pdf"], in: workspaceURL, libraryRootURL: macs.a,
            observation: everythingRecorded(in: source, library: macs.a),
            server: serverAsUploaded(in: source, library: macs.a),
            while: {
                // Same size, written in place, and the exact times put back.
                var original = stat()
                guard stat(file.path, &original) == 0,
                      let handle = try? FileHandle(forWritingTo: file)
                else { return true }
                try? handle.write(contentsOf: Data("other".utf8))
                try? handle.close()
                var times = [original.st_atimespec, original.st_mtimespec]
                _ = utimensat(AT_FDCWD, file.path, &times, 0)
                return true
            }
        )
        #expect(result.offloaded.isEmpty)
        #expect(result.skipped["history.pdf"] == .changedSinceUpload)
        #expect(try String(contentsOf: file, encoding: .utf8) == "other", "the new bytes are still here")
    }

    /// Nothing reopens the source between the check and the unlink.
    ///
    /// The ordinary removal hashes the file and then deletes it, which put a
    /// second read — of a source that may be 90 MB — after the check that
    /// said deleting was safe; anything arriving in that window went
    /// unchecked. The batch carries the digest it already took instead.
    ///
    /// Read from the source, as `WorkspaceFileOwnershipTests` does: the
    /// window is between two calls inside one function, with no seam a test
    /// can reach, and an assertion about the file afterwards passes either
    /// way.
    @Test func thebatchDoesNotReopenAsourceAfterCheckingIt() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/WorkspaceTextFileSupport.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "public static func offloadSources("))
        // To the next declaration at this level: the function holds nested
        // closures, so the first `}` at four spaces is not its end.
        let end = try #require(
            source.range(of: "\n    /// ", range: start.upperBound..<source.endIndex)
        )
        // Code only: the function's own comment names the call it avoids.
        let body = source[start.upperBound..<end.lowerBound]
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(
            body.contains("try unlink(verified"),
            "the unlink that takes the digest already taken"
        )
        #expect(
            !body.contains("removeSyncedContextFile"),
            """
            `removeSyncedContextFile` hashes the file and then unlinks it, so \
            using it here reopens a source the batch has just finished \
            checking — and deletes whatever the second read found.
            """
        )
    }

    /// Asked for nothing, it reads nothing and writes nothing.
    @Test func anEmptyBatchTouchesNeitherRecordsNorLedger() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspaceURL = workspace(macs.a)
        let context = workspaceURL.appendingPathComponent("context")
        try write("kept", to: context.appendingPathComponent("kept.pdf"), at: 0)

        let result = try await WorkspaceContextFileStore.offloadSources(
            [], in: workspaceURL, libraryRootURL: macs.a,
            observation: ServerObservation(source: "webdav:example", members: []),
            server: serverAsUploaded(in: "webdav:example", library: macs.a)
        )
        #expect(result.offloaded.isEmpty)
        #expect(result.skipped.isEmpty)
        #expect(await contextFiles(macs.a) == ["kept.pdf"])
        #expect(await LampWorkspaceSync.offloadedSources(inLibraryAt: macs.a).isEmpty)
    }

    /// A tombstone naming one source does not remove a folder put at that
    /// path since.
    @Test func adeletionDoesNotRemoveAfolderStandingWhereTheSourceWas() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try FileManager.default.createDirectory(
            at: context.appendingPathComponent("history.pdf"), withIntermediateDirectories: true
        )
        try write("Inside", to: context.appendingPathComponent("history.pdf/page.txt"), at: 0)

        await #expect(throws: LampSyncBundlePass.ChangedDuringPass.self) {
            try await WorkspaceContextFileStore.removeDeletedSource(
                relativePath: "history.pdf", expecting: nil, attachment: nil, in: workspace(macs.a), libraryRootURL: macs.a
            )
        }

        #expect(
            FileManager.default.fileExists(
                atPath: context.appendingPathComponent("history.pdf/page.txt").path
            ),
            "a folder is not the file the tombstone named"
        )
    }

    /// A source carries when it was attached here, so a replacement can
    /// supersede another Mac's deletion of the same path.
    ///
    /// Without it the plan takes the replacement for the copy the deletion
    /// was of, removes it, and prunes its stored object — so the new file is
    /// gone for good.
    @Test func asourceCarriesWhenItWasAttached() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("history.pdf"), at: 0)
        // A sync is what notices it and stamps `presentSince`.
        try await macs.sync(from: macs.a, to: macs.b)

        let times = await LampWorkspaceSync.sourceAttachmentTimes(inLibraryAt: macs.a)
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: workspace(macs.a).lastPathComponent, relativePath: "history.pdf"
        )

        #expect(times[path] != nil, "the plan can tell a replacement from the deleted copy")
    }

    @Test(arguments: ["\u{FF9E}", "\u{1F3FB}", "\u{301}", "\u{102B}"])
    @WritingWorkspaceFiles
    func aSourceKeepsItsExactPathThroughGatherAndMerge(_ first: String) async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let folder = workspace(macs.a)
        let context = folder.appendingPathComponent("context", isDirectory: true)
        let original = macs.root.appendingPathComponent("original")
        let file = first + "history.pdf"
        let maps = first + "maps"
        let paths = [file, maps + "/" + first + "book.pdf"]
        for path in paths { try write(path, to: original.appendingPathComponent(path), at: 0) }
        try FileManager.default.createSymbolicLink(
            at: original.appendingPathComponent(maps + "/link"), withDestinationURL: original
        )
        var skipped: [String] = []
        for name in [file, maps] {
            let added = try WorkspaceContextFileStore.addContextItem(
                from: original.appendingPathComponent(name), to: folder, libraryRootURL: macs.a,
                reportingSkipped: { skipped.append($0) }
            )
            #expect(added?.lastPathComponent == name)
        }
        #expect(skipped == ["link"])
        let marks = LampSyncLocalWork.workspaceMarks(inLibraryAt: macs.a, includingWorkspaceFiles: true)
        let candidates = try LampSyncLocalFiles.workspaceFiles(
            inLibraryAt: macs.a, stagingIn: macs.root.appendingPathComponent("staging")
        )
        let swept = WorkspaceSourceOffload.contextRelativePaths(in: folder)
        let baseline = try #require(WorkspaceFileLedger.load(in: folder).synced)
        for path in paths {
            let key = "Context/" + path
            let member = "Workspaces/Writing/\(devotional)/" + key
            #expect(WorkspaceContextFileStore.contextMember(forKey: key, folder: devotional) == member)
            #expect(marks["Workspaces/\(devotional)/" + key] != nil)
            #expect(baseline[key] != nil)
            #expect(candidates.contains { $0.path.utf8.elementsEqual(member.utf8) })
            #expect(swept.contains { $0.utf8.elementsEqual(path.utf8) })
            let verified = try #require(VerifiedSource.verify(relativePath: path, inContext: context))
            #expect(verified.isStillInside)
        }

        try await macs.sync(from: macs.a, to: macs.b)
        let received = await contextFiles(macs.b)
        for path in paths {
            #expect(received.contains { $0.utf8.elementsEqual(path.utf8) })
            let copy = workspace(macs.b).appendingPathComponent("context/" + path)
            #expect(try Data(contentsOf: copy) == Data(path.utf8))
        }
        for library in [macs.a, macs.b] {
            let rows = WorkspaceSourceOffload.rows(inWorkspaceAt: workspace(library))
            #expect(rows.first { $0.relativePath == file }?.state == .here)
            #expect(rows.first { $0.relativePath == maps }?.state == .folder(holdsSourcesNotHere: false))
        }
        for name in [file, maps] {
            try WorkspaceContextFileStore.removeContextItem(
                at: context.appendingPathComponent(name), from: folder, libraryRootURL: macs.a
            )
        }
        #expect(WorkspaceSourceOffload.rows(inWorkspaceAt: folder).isEmpty)
        let deleted = WorkspaceFileLedger.load(in: folder).deletedAt
        let queued = LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt
        #expect(Set(queued.keys) == Set(paths.map { "Workspaces/Writing/\(devotional)/Context/" + $0 }))
        let plan = LampSyncFilePlan.plan(manifest: .init(), local: [], deletedLocally: queued, listing: [:])
        #expect(plan.tombstone == queued)
        #expect(deleted.count == paths.count)
        for path in paths {
            #expect(deleted.keys.contains { $0.utf8.elementsEqual(("Context/" + path).utf8) })
        }
    }

    @Test func aLeadingMarkInAnIncomingTreeSurvivesPerFileImport() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let incoming = macs.root.appendingPathComponent("incoming", isDirectory: true)
        let context = incoming.appendingPathComponent("Workspaces/Writing/\(devotional)/Context")
        let paths = ["\u{301}history.pdf", "\u{301}notes/other.pdf", "kept.pdf"]
        for path in paths { try write(path, to: context.appendingPathComponent(path), at: 0) }
        try await LampWorkspaceSync.importPortableWorkspaces(from: incoming, into: macs.a, writingFolder: .perFile)
        #expect(await contextFiles(macs.a) == paths.sorted())
    }

    /// Removing a source queues it for the **server**, so the store stops
    /// holding the bytes.
    ///
    /// Until a source became a deletable kind its removal travelled only
    /// inside the workspace tree: every device dropped its copy and the store
    /// kept the file for ever. On the measured library that was 355 MB of
    /// PDFs nothing could reclaim (`decisions/0019`).
    @Test func removingAsourceQueuesItForTheServer() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try write("Daniell", to: context.appendingPathComponent("sources/history.pdf"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)

        try await WorkspaceContextFileStore.removeContextItem(
            at: context.appendingPathComponent("sources"),
            from: workspace(macs.a),
            libraryRootURL: macs.a
        )

        let queued = LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt.keys
        let expected = try LampWritingWorkspaceLayout.contextPath(
            folder: workspace(macs.a).lastPathComponent,
            relativePath: "sources/history.pdf"
        )
        #expect(
            queued.contains(expected),
            "the file, by its published path, so the pass tombstones and reaps it"
        )
        #expect(
            !queued.contains { $0.hasSuffix("/Context/sources") },
            "the folder is not a member and nothing on the server is named that"
        )
    }

    /// A deletion arriving from another device removes the local copy and
    /// prunes the shared object, and is content with the file being absent —
    /// this Mac may have offloaded it.
    @Test func adeletionFromElsewhereToleratesAnOffloadedSource() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let relative = "sources/history.pdf"

        try await WorkspaceContextFileStore.removeDeletedSource(
            relativePath: relative, expecting: nil, attachment: nil,
            in: workspace(macs.b),
            libraryRootURL: macs.b
        )

        #expect(await contextFiles(macs.b).isEmpty, "nothing to remove, and no complaint")
    }

    /// A source that merely goes missing is **not** deleted everywhere.
    ///
    /// Absence says nothing about intent: a file may be gone because the
    /// reader removed it in Finder, because this Mac offloaded it to free
    /// space, or because something in the workspace tidied up. Reading any of
    /// those as "delete it from every device" is how an 86 MB source nobody
    /// meant to touch disappears — the mistake `decisions/0016` and `0017`
    /// were each written about. The other Mac keeps its copy, and this one
    /// withholds the member rather than refetching it.
    @Test func aSourceThatMerelyGoesMissingIsNotDeletedEverywhere() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let context = workspace(macs.a).appendingPathComponent("context")
        try write("Map", to: context.appendingPathComponent("map.txt"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)
        try #require(await contextFiles(macs.b) == ["map.txt"])

        try FileManager.default.removeItem(at: context.appendingPathComponent("map.txt"))
        try await macs.sync(from: macs.a, to: macs.b)

        #expect(
            await contextFiles(macs.b) == ["map.txt"],
            "the other Mac keeps a source this one merely stopped holding"
        )
    }

    @Test(arguments: ["same", "different", "folder", "import"])
    @WritingWorkspaceFiles
    func reattachmentBeforeTheFirstPassSurvivesBothArchives(_ mode: String) async throws {
        let folder = LampWritingWorkspaceLayout.directoryName(for: devotional)
        let macs = try Macs(devotional: folder)
        defer { macs.remove() }
        func workspaceAt(_ library: URL) -> URL {
            LampWritingWorkspace.url(libraryRootURL: library, writingID: devotional)
        }
        let workspace = workspaceAt(macs.a)
        let nested = mode == "folder" || mode == "import"
        let path = nested ? "maps/east/map.txt" : "map.txt"
        let key = WorkspaceFileLedger.contextKey(path)
        let item = nested ? "maps" : path
        let context = workspace.appendingPathComponent("context")
        try write("Map", to: context.appendingPathComponent(path), at: 0)
        try WorkspaceContextFileStore.removeContextItem(
            at: context.appendingPathComponent(item), from: workspace, libraryRootURL: macs.a
        )
        var before = WorkspaceFileLedger.load(in: workspace)
        #expect(before.synced == nil)
        try #require(before.deletedAt[key] != nil)
        // Put the removal ahead of the inventory clock, regardless of how
        // long it takes to create the archive.
        let deletion: Int64 = 4_000_000_000_000
        before.deletedAt[key] = deletion
        try before.save(in: workspace)
        let bytes = mode == "different" ? "New" : "Map"
        let source = macs.root.appendingPathComponent(path)
        try write(bytes, to: source, at: -100)
        if mode == "import" {
            let file = LampWritingImportWorkspaceFile(
                kind: .source, path: path, name: path, bytes: 3, root: macs.root, relativePath: path,
                byteLimit: 10, digest: try LampSyncContentRevision.digest(forFileAt: source)
            )
            let result = try WritingImportWorkspaceFiles.add(
                file, writingID: devotional, libraryRootURL: macs.a
            )
            #expect(result == .added(placedAs: path))
            let again = try WritingImportWorkspaceFiles.add(
                file, writingID: devotional, libraryRootURL: macs.a
            )
            #expect(again == .alreadyThere)
        } else {
            let picked = macs.root.appendingPathComponent(item)
            try WorkspaceContextFileStore.addContextItem(
                from: picked, to: workspace, libraryRootURL: macs.a
            )
            if !nested {
                try WorkspaceContextFileStore.addContextItem(
                    from: picked, to: workspace, libraryRootURL: macs.a
                )
            }
        }
        #expect(WorkspaceFileLedger.load(in: workspace).presentSince.isEmpty)
        var portable: Data?
        for (from, to) in [(macs.a, macs.b), (macs.b, macs.a), (macs.a, macs.b)] {
            let archive = try await macs.sync(from: from, to: to)
            let data = try Data(contentsOf: archive.appendingPathComponent("Workspaces/Devotionals/\(folder)/DeletedFiles.json"))
            if let portable { #expect(data == portable) }
            portable = data
            for library in [macs.a, macs.b] {
                let local = workspaceAt(library)
                #expect(try Data(contentsOf: local.appendingPathComponent("context/" + path)) == Data(bytes.utf8))
                let ledger = WorkspaceFileLedger.load(in: local)
                #expect(ledger.presentSince == [key: deletion + 1])
                #expect(ledger.deletedAt == [key: deletion])
            }
        }
    }

    @Test(arguments: [false, true])
    @WritingWorkspaceFiles
    func aSecondRemovalQueuesTheAttachmentTimeOnASlowClock(_ undo: Bool) throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let workspace = LampWritingWorkspace.url(libraryRootURL: macs.a, writingID: devotional)
        let path = try LampWritingWorkspaceLayout.contextPath(folder: workspace.lastPathComponent, relativePath: "map.pdf")
        let key = "Context/map.pdf"
        let file = workspace.appendingPathComponent("context/map.pdf")
        try write("map", to: file, at: 0)
        var ledger = WorkspaceFileLedger()
        ledger.recordDeletion(of: key, now: Date(timeIntervalSince1970: 4_000_000_000))
        try ledger.noteChanges(in: workspace)
        try ledger.save(in: workspace)
        try #require(ledger.presentSince[key] == 4_000_000_000_001)
        if undo {
            let entry = LampWritingImportUndo.WorkspaceFile(
                writingID: devotional, kind: .source, name: "map.pdf",
                digest: try LampSyncContentRevision.digest(forFileAt: file), bytes: 3
            )
            let removed = try WritingImportWorkspaceFiles.remove(entry, libraryRootURL: macs.a) { _ in }
            #expect(removed == .removed)
        } else {
            try WorkspaceContextFileStore.removeContextItem(at: file, from: workspace, libraryRootURL: macs.a)
        }
        #expect(LampSyncRemovedModules.load(fromLibraryAt: macs.a).removedAt[path] == 4_000_000_000_001)
        #expect(WorkspaceFileLedger.load(in: workspace).deletedAt[key] == 4_000_000_000_001)
    }

    @Test func aContextFileAddedAgainAfterRemovalStays() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        let contextA = workspace(macs.a).appendingPathComponent("context")
        try write("Map", to: contextA.appendingPathComponent("map.txt"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)

        try await WorkspaceContextFileStore.removeContextItem(
            at: contextA.appendingPathComponent("map.txt"),
            from: workspace(macs.a),
            libraryRootURL: macs.a
        )
        try await macs.sync(from: macs.a, to: macs.b)
        #expect(await contextFiles(macs.b).isEmpty)

        // The same file, added again: still carrying its original, older date.
        try write("Map", to: workspace(macs.b).appendingPathComponent("context/map.txt"), at: 0)
        try await macs.sync(from: macs.b, to: macs.a)
        try await macs.sync(from: macs.a, to: macs.b)
        try await macs.sync(from: macs.b, to: macs.a)
        #expect(await contextFiles(macs.a) == ["map.txt"])
        #expect(await contextFiles(macs.b) == ["map.txt"])
    }

    // MARK: - Format

    @Test func deletionsTravelBesideTheWorkspaceRatherThanAsAFile() async throws {
        let macs = try Macs(devotional: devotional)
        defer { macs.remove() }
        try write("Notes", to: workspace(macs.a).appendingPathComponent("notes.md"), at: 0)
        try await macs.sync(from: macs.a, to: macs.b)
        try FileManager.default.removeItem(at: workspace(macs.a).appendingPathComponent("notes.md"))

        let outgoing = macs.root.appendingPathComponent("outgoing", isDirectory: true)
        try await LampWorkspaceSync.exportPortableWorkspaces(from: macs.a, to: outgoing, installID: "mac")
        let paths = try LampSyncArchive.create(from: outgoing).entries.map(\.path)
        #expect(paths.contains("Workspaces/Devotionals/\(devotional)/DeletedFiles.json"))
        // Earlier versions import only Documents and Context as files.
        #expect(!paths.contains { $0.contains("/Documents/") || $0.contains("/Context/") })
    }
}


/// Says the writing is closed once, then open: the reader arriving while the
/// batch is working.
private actor OpenedPartWay {
    private var asked = 0

    func stillClosed() -> Bool {
        asked += 1
        // Asked twice a file: before its server copy is read, and again
        // after, before anything is noted.
        return asked <= 2
    }
}

/// A look at the server whose manifest counts every source this Mac has a
/// record of uploading or downloading — what a pass would see had nothing
/// changed on the server since. Which of them the server really holds is
/// `serverAsUploaded`'s to say.
private func everythingRecorded(in source: String, library: URL) -> ServerObservation {
    let records = LampSyncFileRecords.load(fromLibraryAt: library)
    let members = (records.sources[source]?.files ?? [:]).filter { $0.value.uploadedDigest != nil }.keys
    return ServerObservation(source: source, members: Set(members))
}

/// A server holding, at each path this Mac has a record for, the bytes it
/// uploaded: the local file as it is when this is called, where its digest is
/// the recorded one. What `offloadSources` reads back to decide.
func serverAsUploaded(in source: String, library: URL, account: String = "") -> OffloadServer {
    let records = LampSyncFileRecords.load(fromLibraryAt: library)
    var held: [String: Data] = [:]
    for (path, record) in records.sources[source]?.files ?? [:] {
        guard let (folder, relative) = LampWritingWorkspaceLayout.contextFile(ofPath: path) else { continue }
        let file = library.appendingPathComponent("AgentWorkspaces/Writing/\(folder)/context/\(relative)")
        guard let digest = try? LampSyncContentRevision.digest(forFileAt: file),
              digest == record.uploadedDigest,
              let data = try? Data(contentsOf: file) else { continue }
        held[path] = data
    }
    return serverHolding(held, source: source, account: account)
}

/// A server holding exactly `held`.
func serverHolding(_ held: [String: Data], source: String, account: String = "") -> OffloadServer {
    OffloadServer(source: source, account: account) { path, destination in
        guard let data = held[path] else { return false }
        try data.write(to: destination)
        return true
    }
}

