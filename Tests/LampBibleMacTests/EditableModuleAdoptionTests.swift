import Combine
import Foundation
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SQLite3
import SwiftUI
import Testing
@testable import LampBibleMac

extension LibrarySyncControllerPassTests {
    private func notesFile(
        _ harness: SyncHarness, id: String = "study", name: String = "Study",
        twins: Bool = false, readOnly: Bool = false
    ) throws -> URL {
        let notes = (twins ? ["one", "two"] : ["one"]).map {
            LampVerseNote(id: $0, reference: 1_001_001, content: $0, lastModified: Date(timeIntervalSince1970: 1000))
        }
        let url = harness.root.appendingPathComponent("\(id).lamp")
        let data = try LampPersonalFile.archive(
            kind: .notes, moduleID: id, schema: LampPersonalFile.metaSchema + LampPersonalNotesFile.schema
        ) { db in
            try db.execute(sql: "INSERT INTO module_meta(id, name, is_editable) VALUES (?, ?, ?)",
                           arguments: [id, name, readOnly ? 0 : 1])
            for note in notes { try LampPersonalNotesFile.write(note, moduleID: id, into: db) }
        }
        try data.write(to: url)
        return url
    }

    private func model(_ h: SyncHarness) -> LibraryModel {
        let reader = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        reader.installController = h.controller
        return reader
    }

    @Test func aPassMakesInstalledNotesEditableAndNamesThem() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        _ = try await h.library.install(from: notesFile(h))
        #expect(await h.controller.sync(library: h.library))
        #expect(try await h.library.editableModules().map(\.name) == ["Study"])
        #expect(try await h.library.verseNotes(reference: 1_001_001, moduleID: "study").map(\.content) == ["one"])
        #expect(try await h.library.installedModuleFiles().isEmpty)
        #expect(h.controller.statusMessage?.contains("made editable: Study") == true)
    }

    @Test(arguments: [true, false])
    func refusedNotesStayOnTheShelfWithAReason(twins: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        let file = try notesFile(h, twins: twins, readOnly: !twins)
        let installed = try await h.library.install(from: file)
        let reason = twins ? "two notes on one verse" : "the file is marked read-only"
        #expect(await h.controller.sync(library: h.library))
        #expect(h.controller.modulesLeftReadOnly[LampExactID(installed.id)] == reason)
        let status = try #require(h.controller.statusMessage)
        if twins {
            #expect(status.contains("left read-only: Study (\(reason))"))
        } else {
            #expect(!status.contains("left read-only:"))
        }
        #expect(try await h.library.installedModuleFiles().map(\.module.id) == [installed.id])
        #expect(try await h.library.editableModules().isEmpty)
        #expect(h.defaults.object(forKey: LibrarySyncController.noticeKey) == nil)
        let passes = h.server.passes
        #expect(await !h.controller.syncLocalWorkIfAppeared(library: h.library))
        #expect(h.server.passes == passes)
    }

    @Test func refusalWordingKeepsInternalDetailsOutOfTheReport() {
        #expect(LibrarySyncController.wording(.idRefused) == "its identifier is already in use")
        #expect(LibrarySyncController.wording(.unreadable("details")) == "couldn't be read")
    }

    private func installStudyWithHeldWriting(in h: SyncHarness, secondHolder: String? = nil) async throws {
        _ = try await h.library.savePersonalDevotional(LampDevotional(
            id: "morning", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
            title: "Sunrise", content: "Already here"))
        let entry = LampDevotional(id: "morning", moduleID: "study", moduleName: "Study",
                                   title: "Dawn", content: "Incoming")
        var entries = [entry]
        if let secondHolder {
            let personal = secondHolder == LampPersonalModule.writing.id
            if !personal {
                _ = try await h.library.createEditableModule(kind: .devotional, name: "Daily", id: secondHolder)
            }
            _ = try await h.library.savePersonalDevotional(LampDevotional(
                id: "evening", moduleID: secondHolder, moduleName: personal ? "My Writing" : "Daily",
                title: "Sunset", content: "Already here"))
            entries.append(LampDevotional(id: "evening", moduleID: "study", moduleName: "Study",
                                          title: "Dusk", content: "Incoming"))
        }
        let file = h.root.appendingPathComponent("study.lamp")
        try LampPersonalWritingFile.archive(entries, moduleID: "study", name: "Study").write(to: file)
        _ = try await h.library.install(from: file)
    }

    @Test func heldWritingCaptionSurvivesRelaunch() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await installStudyWithHeldWriting(in: h)
        try #require(await h.controller.sync(library: h.library))
        #expect(h.controller.statusMessage?.contains("made editable: Study (1 item stays in My Writing)") == true)
        let reader = model(h)
        await reader.refreshNow()
        #expect(reader.editableModules.map(\.id) == ["study"])
        let caption = "Sunrise stays in My Writing"
        let expected = [LampExactID("study"): LibraryModel.HeldItemCaption(text: caption, details: [caption])]
        #expect(reader.heldItemCaptions == expected)

        h.controller.dismissMadeEditable()
        let controller = LibrarySyncController(defaults: h.defaults, passwords: h.passwords.seam)
        let reopened = LibraryModel(library: LampLibrary(rootURL: h.root), defaults: h.defaults,
                                    agentApplicationSupportURL: nil)
        reopened.installController = controller
        await reopened.refreshNow()
        #expect(reopened.editableModules.map(\.id) == ["study"])
        #expect(reopened.heldItemCaptions == expected)
    }

    @Test(arguments: [true, false])
    func heldWritingCaptionFollowsEdits(delete: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await installStudyWithHeldWriting(in: h)
        try #require(await h.controller.sync(library: h.library))
        let reader = model(h)
        await reader.refreshNow()
        let study = LampExactID("study")
        try #require(reader.heldItemCaptions[study]?.text == "Sunrise stays in My Writing")
        if delete {
            try await reader.deletePersonalDevotional(id: "morning")
            #expect(reader.heldItemCaptions.isEmpty)
        } else {
            _ = try await reader.savePersonalDevotional(LampDevotional(
                id: "morning", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                title: "First light", content: "Already here"))
            #expect(reader.heldItemCaptions[study]?.text == "First light stays in My Writing")
        }
    }

    @Test(arguments: [true, false])
    func noteSaveRefreshesCaptionsWithHandmadeHolderRow(delete: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        _ = try await h.library.createEditableModule(kind: .notes, name: "Study", id: "study")
        let reference = 1_001_001
        let note = try #require(try await h.library.setPersonalVerseNote(
            reference: reference, title: "Beginning", content: "Mine"))
        // This hand-made holder row points to an editable note so we can check only
        // that saving refreshes captions. Core records a legacy key the editor can't reach.
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(h.root.appendingPathComponent("UserData.sqlite").path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, """
            INSERT INTO items_held_elsewhere (module_id, kind, item_key, title, holder_id, holder_key)
            VALUES ('study', 'note', 'study:1001001', 'Incoming', '\(note.moduleID)', '\(note.id)')
            """, nil, nil, nil) == SQLITE_OK)
        let reader = model(h)
        await reader.refreshNow()
        let study = LampExactID("study")
        try #require(reader.heldItemCaptions[study]?.text == "Beginning stays in My Notes")
        try await reader.savePersonalNote(reference: reference, title: delete ? nil : "Creation",
                                          content: delete ? "" : "Mine", verseReferences: [], footnotes: [])
        if delete {
            #expect(reader.heldItemCaptions.isEmpty)
        } else {
            #expect(reader.heldItemCaptions[study]?.text == "Creation stays in My Notes")
        }
    }

    @Test(arguments: [true, false])
    func heldWritingPluralStatusAndCard(sameHolder: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await installStudyWithHeldWriting(in: h, secondHolder: sameHolder ? LampPersonalModule.writing.id : "daily")
        try #require(await h.controller.sync(library: h.library))
        let status = try #require(h.controller.statusMessage)
        let reader = model(h)
        await reader.refreshNow()
        let caption = try #require(reader.heldItemCaptions[LampExactID("study")])
        if sameHolder {
            #expect(status.contains("made editable: Study (2 items stay in My Writing)"))
            #expect(caption.text == "2 items stay in My Writing")
        } else {
            #expect(status.contains("made editable: Study (2 items stay in other modules)"))
            #expect(caption.text == "2 items stay in other modules")
        }
        let sunset = sameHolder ? "Sunset stays in My Writing" : "Sunset stays in Daily"
        #expect(caption.details.sorted() == ["Sunrise stays in My Writing", sunset])
    }

    private func sendHeldWriting(to h: SyncHarness) async throws {
        let other = try SyncHarness(server: h.server)
        defer { other.tearDown() }
        _ = try await h.library.createEditableModule(kind: .devotional, name: "Daily", id: "daily")
        _ = try await h.library.savePersonalDevotional(LampDevotional(
            id: "entry", moduleID: "daily", moduleName: "Daily", title: "Here", content: "Held"))
        _ = try await other.library.savePersonalDevotional(LampDevotional(
            id: "entry", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
            title: "Sunrise", content: "Away"))
        try #require(await other.controller.sync(library: other.library))
    }

    @Test func aSkippedWritingIsNamedByItsIncomingTitle() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await sendHeldWriting(to: h)
        #expect(await h.controller.sync(library: h.library))
        #expect(h.controller.statusMessage?.contains("skipped 1 held by another module: Sunrise") == true)
        #expect(try await h.library.heldWriting(id: "entry")?.title == "Here")
    }

    @Test func localWorkAdoptionRefreshesQuietly() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        _ = try await h.library.install(from: notesFile(h))
        let reader = model(h)
        await reader.refreshNow()
        try #require(reader.modules.map(\.id) == ["study"])
        var overlays = 0
        let watch = reader.$isRefreshing.sink { if $0 { overlays += 1 } }
        defer { watch.cancel() }
        await reader.syncLocalWorkIfAppeared(using: h.controller)
        #expect(reader.editableNoteModules.map(\.name) == ["Study"])
        #expect(reader.modules.isEmpty)
        #expect(overlays == 0)
        #expect(await !h.controller.syncLocalWorkIfAppeared(library: h.library))
    }

    @Test func aRequestedLocalPassReportsAnIncomingNote() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let other = try SyncHarness(server: h.server)
        defer { other.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        try #require(await h.controller.sync(library: h.library))
        _ = try await other.library.setPersonalVerseNote(reference: 1_001_001, content: "Arrived")
        try #require(await other.controller.sync(library: other.library))
        LampSyncRequest.wantAPass()
        #expect(await h.controller.syncLocalWorkIfAppeared(library: h.library))
        #expect(try await h.library.verseNotes(reference: 1_001_001).map(\.content) == ["Arrived"])
    }

    @Test func aLocalPassRefreshesForASelectionWithoutAFile() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let other = try SyncHarness(server: h.server)
        defer { other.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        try #require(await h.controller.sync(library: h.library))
        try await other.library.setPlanSelected(moduleID: "daily", selected: true)
        try #require(await other.controller.sync(library: other.library))
        LampSyncRequest.wantAPass()
        let reader = model(h)
        await reader.syncLocalWorkIfAppeared(using: h.controller)
        #expect(h.controller.tookInLastPass.isEmpty)
        #expect(try await h.library.selectedPlanIDs() == ["daily"])
        #expect(reader.selectedPlanIDs == ["daily"])
    }

    @Test func aFailedPassStillAnnouncesACommittedAdoption() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try #require(await h.controller.sync(library: h.library))
        _ = try await h.library.install(from: notesFile(h))
        struct Offline: Error {}
        h.server.onRequest { request in
            if request.method == .put, request.path == LampSyncFolderLayout.bundlePath { throw Offline() }
        }
        #expect(await !h.controller.sync(library: h.library))
        #expect(try await h.library.editableModules().map(\.name) == ["Study"])
        #expect(h.controller.madeEditableIDs == ["study"])
    }

    @Test func launchWithSyncOffMakesModulesEditable() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.controller.provider = .off
        _ = try await h.library.install(from: notesFile(h))
        #expect(await h.controller.syncAutomaticallyIfNeeded(library: h.library))
        #expect(try await h.library.editableModules().map(\.name) == ["Study"])
        #expect(h.controller.madeEditableIDs == ["study"])
        #expect(h.server.writes.isEmpty)
    }

    @Test func handInstallAdoptsEvenBeforeABadFileAndNamesAHeldModule() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.controller.provider = .off
        let reader = model(h)
        let file = try notesFile(h)
        await reader.install([file, h.root.appendingPathComponent("missing.lamp")])?.value
        #expect(reader.errorMessage != nil)
        #expect(reader.editableNoteModules.map(\.name) == ["Study"])
        #expect(h.controller.madeEditableIDs == ["study"])
        let bible = try ModuleMediaFixture.translation(id: "BIB", in: h.root)
        await reader.install([bible, file])?.value
        #expect(reader.errorMessage == "Couldn't install study.lamp: you already have an editable module named Study. To replace it, delete that module first.")
    }

    @Test(arguments: [LampModuleKind.translation, .book, .notes, .devotional])
    func onlyAdoptableInstallsWaitForThePass(kind: LampModuleKind) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let file: URL
        switch kind {
        case .translation: file = try ModuleMediaFixture.translation(id: "BIB", in: h.root)
        case .book: file = try ModuleMediaFixture.book(id: "BOOK", pictures: [], in: h.root)
        case .notes: file = try notesFile(h)
        case .devotional:
            file = h.root.appendingPathComponent("daily.lamp")
            let entry = LampDevotional(id: "entry", moduleID: "daily", moduleName: "Daily",
                                       title: "Advent", content: "Reading")
            try LampPersonalWritingFile.archive([entry], moduleID: "daily", name: "Daily").write(to: file)
        default: return
        }
        // Release the server on either outcome, even with a broken gate.
        var install: Task<LampModuleInstallation, Error>?
        h.duringThePass {
            let (events, signal) = AsyncStream<Bool>.makeStream()
            install = Task {
                defer { signal.yield(false) }
                return try await h.controller.installReporting(from: file, library: h.library) {
                    signal.yield(true)
                }
            }
            var first = events.makeAsyncIterator()
            let waited = await first.next()
            #expect(waited == (kind == .notes || kind == .devotional))
            signal.finish()
        }
        #expect(await h.controller.sync(library: h.library))
        let task = try #require(install)
        #expect(try await task.value.module.kind == kind)
    }

    @Test(arguments: [true, false])
    func adoptionFailureBelongsOnModules(launch: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.controller.provider = .off
        let file = try notesFile(h)
        let lock = h.root.appendingPathComponent(".module-ids.lock")
        // Let installation finish, then fail the next module lock acquisition.
        let obstruct: @Sendable () throws -> Void = {
            try FileManager.default.removeItem(at: lock)
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        }
        if launch {
            _ = try await h.library.install(from: file)
            try obstruct()
            #expect(await !h.controller.syncAutomaticallyIfNeeded(library: h.library))
        } else {
            let reader = model(h)
            await LampLibrary.$beforeModuleReplacements.withValue(obstruct) {
                await reader.install([file])?.value
            }
            #expect(reader.errorMessage == nil)
        }
        #expect(h.controller.adoptionError?.contains("make installed modules editable") == true)
        #expect(h.controller.errorMessage == nil)
        try FileManager.default.removeItem(at: lock)
        #expect(await h.controller.makeInstalledModulesEditable(library: h.library))
        #expect(h.controller.adoptionError == nil)
    }

    @Test func noticeFollowsTheModuleAcrossRenameDeletionAndReinstall() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let reader = model(h)
        let file = try notesFile(h)
        await reader.install([file])?.value
        let module = try #require(reader.editableModules.first)
        try await reader.renameEditableModule(module, name: "Revised")
        #expect(h.controller.madeEditable(in: reader.editableModules) == ["Revised"])
        try await h.library.deleteEditableModule(id: module.id)
        await reader.refreshNow()
        #expect(h.controller.madeEditable(in: reader.editableModules).isEmpty)
        await reader.install([file])?.value
        #expect(h.controller.madeEditable(in: reader.editableModules) == ["Study"])
        #expect(h.controller.madeEditableIDs == ["study"])
    }

    @Test func pendingInstallCleanupIsNotAnnouncedAgain() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        _ = try await h.library.install(from: notesFile(h))
        struct Busy: Error {}
        await LampLibrary.$beforeRemovingAdoptedInstall.withValue({ _ in throw Busy() }) {
            #expect(await h.controller.makeInstalledModulesEditable(library: h.library))
        }
        try #require(try await h.library.installedModuleFiles().count == 1)
        try #require(h.controller.madeEditableIDs == ["study"])
        h.controller.dismissMadeEditable()
        #expect(await h.controller.sync(library: h.library))
        #expect(try await h.library.installedModuleFiles().isEmpty)
        #expect(h.controller.madeEditableIDs.isEmpty)
        #expect(h.controller.statusMessage?.contains("made editable:") == false)
    }

    private final class NoticeDefaults: UserDefaults, @unchecked Sendable {
        private let lock = NSLock()
        private var writes = 0
        var noticeWrites: Int { lock.withLock { writes } }
        override func set(_ value: Any?, forKey key: String) {
            if key == LibrarySyncController.noticeKey { lock.withLock { writes += 1 } }
            super.set(value, forKey: key)
        }
    }

    @Test func onlyAdoptionWritesTheNoticeAndItStaysUntilDismissed() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let defaults = try #require(NoticeDefaults(suiteName: h.suite))
        let controller = LibrarySyncController(defaults: defaults, passwords: h.passwords.seam,
            makeWebDAVStore: { [server = h.server] in server.store(at: $0, credentials: $1) })
        let key = LibrarySyncController.noticeKey
        for id in ["first", "second"] {
            _ = try await h.library.install(from: notesFile(h, id: id, name: id.capitalized))
            #expect(await controller.sync(library: h.library))
        }
        #expect(defaults.stringArray(forKey: key) == ["first", "second"])
        #expect(defaults.noticeWrites == 2)
        #expect(await controller.sync(library: h.library))
        #expect(defaults.noticeWrites == 2)
        let reopened = LibrarySyncController(defaults: defaults, passwords: h.passwords.seam)
        let modules = try await h.library.editableModules()
        #expect(reopened.madeEditable(in: modules) == ["First", "Second"])
        reopened.dismissMadeEditable()
        #expect(reopened.madeEditable(in: modules).isEmpty)
        #expect(defaults.object(forKey: key) == nil)
    }
}

extension LibrarySyncControllerPassTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"] != nil))
    func adoptionNoticeCardAndSyncLineDrawOffScreen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_EDITABLE_MODULE_CAPTURES"])
        let out = path.isEmpty || path == "1"
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lamp-captures-\(UUID().uuidString)")
            : URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let capture = EditableModuleListsTests()
        for (label, names) in [
            ("one", ["John"]),
            ("held", []),
            ("four", ["John", "Sunday School", "Psalms", "Romans"]),
            ("long", [String(repeating: "Notes from our winter study of the Gospel according to John ", count: 3)])
        ] {
            let h = try SyncHarness()
            defer { h.tearDown() }
            try await sendHeldWriting(to: h)
            if label == "held" { try await installStudyWithHeldWriting(in: h) }
            for (index, name) in names.enumerated() {
                _ = try await h.library.install(from: notesFile(h, id: "study-\(index)", name: name))
            }
            _ = try await h.library.install(from: notesFile(h, id: "twins", name: "Parallel Notes", twins: true))
            try #require(await h.controller.sync(library: h.library))
            let reader = model(h)
            await reader.refreshNow()
            let status = try #require(h.controller.statusMessage)
            try #require(status.contains("made editable:") && status.contains("left read-only:")
                         && status.contains("skipped 1 held by another module: Sunrise"))
            for dark in [false, true] {
                let appearance = dark ? "dark" : "light"
                let shelf = InstalledModulesView(showImporter: {}).environmentObject(reader)
                    .environmentObject(h.controller!).defaultAppStorage(h.defaults)
                try await capture.capture(shelf, size: CGSize(width: 1050, height: 1150), dark: dark,
                                          to: out.appendingPathComponent("adoption-\(label)-\(appearance).png"))
                if label == "one" || label == "held" {
                    try await capture.capture(SyncStatusLine(status: status).padding(),
                                              size: CGSize(width: 460, height: 200), dark: dark,
                                              to: out.appendingPathComponent("sync-status-\(label == "held" ? "held-" : "")\(appearance).png"))
                }
            }
        }
    }
}
