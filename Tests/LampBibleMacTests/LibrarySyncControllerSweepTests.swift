import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Core tests the sweep policies. This suite exercises the Mac controller.
extension LibrarySyncControllerPassTests {
    @Test func aDeletedNotesPicturesWaitForTheLastEditorToClose() async throws {
        let harness = try SyncHarness()
        defer { harness.tearDown() }
        let verse = 43_003_020
        let library = harness.library
        let destination = NoteMediaDestination(reference: verse, moduleID: LampPersonalModule.notes.id)
        let source = harness.root.appendingPathComponent("sun.png")
        let bytes = Data("sunrise".utf8)
        try bytes.write(to: source)
        let picture = try await destination.store(source, in: library)
        let name = picture.lastPathComponent
        let path = "NoteMedia/notes/\(verse)/\(name)"
        let media = try LampPortableDevotionalMedia.appending(
            LampMediaReference(id: "s", type: .image, filename: name, mimeType: "image/png"), to: nil)
        try await library.setPersonalVerseNote(reference: verse, content: "Dawn", mediaJSON: media)
        try #require(await harness.controller.sync(library: library))
        try #require(harness.server.data(at: path) == bytes)

        // An empty save removes the local folder. A new draft can attach
        // another picture before its first save on that same verse.
        try await library.setPersonalVerseNote(reference: verse, content: "")
        try #require(!FileManager.default.fileExists(atPath: picture.path))
        let draft: URL
        do {
            let editor = OpenNoteEditors.Hold(verse)
            defer { withExtendedLifetime(editor) {} }
            draft = try await destination.store(source, in: library)
            #expect(await harness.controller.sync(library: library))
            #expect(FileManager.default.fileExists(atPath: draft.path))
            #expect(harness.server.data(at: path) == bytes)
        }
        #expect(await harness.controller.sync(library: library))
        #expect(!FileManager.default.fileExists(atPath: draft.path))
        #expect(harness.server.data(at: path) == nil)
    }

    /// Sources on the server for an old writing, attached long ago, with the
    /// sweep turned on only now, so the setup's passes did not sweep.
    private func idleWriting(_ names: [String], inModule: Bool = false) async throws -> SyncHarness {
        let harness = try SyncHarness()
        let moduleID = inModule
            ? try await harness.library.createEditableModule(kind: .devotional, name: "Study").id
            : "personal-devotionals"
        let long = Date(timeIntervalSince1970: 1_600_000_000)
        try await harness.library.savePersonalDevotional(
            LampDevotional(
                id: SyncHarness.writingID, moduleID: moduleID, moduleName: inModule ? "Study" : "My Writing",
                title: "Advent", content: "x", created: long, lastModified: long, isEditable: true
            ),
            preserveLastModified: true
        )
        for name in names { try await harness.attach(name, "bytes of \(name)") }
        _ = await harness.controller.sync(library: harness.library)
        _ = await harness.controller.sync(library: harness.library)
        var ledger = await WorkspaceFileLedger.load(in: harness.workspace)
        for name in names { ledger.arrivedAt[WorkspaceFileLedger.contextKey(name)] = 0 }
        try await ledger.save(in: harness.workspace)
        harness.defaults.set(
            WorkspaceSourceOffload.After.oneMonth.rawValue,
            forKey: WorkspaceSourceOffload.After.settingKey
        )
        return harness
    }

    /// A writing left alone past the setting has its sources put back.
    @Test func anIdleWritingsSourcesGoAfterAPass() async throws {
        let harness = try await idleWriting(["history.pdf"])
        defer { harness.tearDown() }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(!harness.isHere("history.pdf"))
        #expect(harness.controller.statusMessage == "1 source put back on the server.")
        #expect(harness.controller.destinationIsLocked)
    }

    @Test func theSweepChecksAModuleSourceAndKeepsItWhenTheServerDiffers() async throws {
        let harness = try await idleWriting(["history.pdf"], inModule: true)
        defer { harness.tearDown() }
        let path = try #require(harness.serverPath(of: "history.pdf"))
        let server = harness.server
        server.onRequest { request in
            if request.isAReadBack { server.put(Data("Different".utf8), at: path) }
        }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(server.readBacks == [path])
        #expect(harness.isHere("history.pdf"))
    }

    /// An editor open on the writing keeps its sources: the sweep is not
    /// something the reader asked for.
    @Test func anOpenEditorKeepsItsSources() async throws {
        let harness = try await idleWriting(["history.pdf"])
        defer { harness.tearDown() }
        let token = UUID()
        OpenWritingEditors.register(PaneVisibility(), writingID: SyncHarness.writingID, token: token)
        defer { OpenWritingEditors.unregister(writingID: SyncHarness.writingID, token: token) }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(harness.isHere("history.pdf"))
        #expect(harness.server.readBacks.isEmpty)
    }

    /// An editor opened while the sweep reads keeps what is left.
    @Test func anEditorOpenedMidSweepKeepsTheRest() async throws {
        let harness = try await idleWriting(["a.pdf", "b.pdf", "c.pdf"])
        defer { harness.tearDown() }
        let token = UUID()
        harness.onReadBack(2) {
            OpenWritingEditors.register(PaneVisibility(), writingID: SyncHarness.writingID, token: token)
        }
        defer { OpenWritingEditors.unregister(writingID: SyncHarness.writingID, token: token) }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
    }

    /// Set to Never part way through a sweep, nothing more goes.
    @Test func settingNeverMidSweepStopsIt() async throws {
        let harness = try await idleWriting(["a.pdf", "b.pdf", "c.pdf"])
        defer { harness.tearDown() }
        let defaults = harness.defaults
        harness.onReadBack(2) {
            defaults.set(WorkspaceSourceOffload.After.never.rawValue, forKey: WorkspaceSourceOffload.After.settingKey)
        }

        #expect(await harness.controller.sync(library: harness.library))

        #expect(["a.pdf", "b.pdf", "c.pdf"].filter { harness.isHere($0) }.count == 2)
        #expect(harness.server.readBacks.count == 2)
    }
}
