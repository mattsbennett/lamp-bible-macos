import Foundation
@testable import LampCore
@testable import LampModuleKit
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
