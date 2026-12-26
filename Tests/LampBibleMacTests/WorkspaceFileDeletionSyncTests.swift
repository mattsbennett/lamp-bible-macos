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
            deviceName: "Test Mac", syncsWorkspaceFiles: true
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
        // The pane dates what it attaches. An import leaves that to the pass.
        #expect(WorkspaceFileLedger.load(in: workspace).presentSince == (mode == "import" ? [:] : [key: deletion + 1]))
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
}
