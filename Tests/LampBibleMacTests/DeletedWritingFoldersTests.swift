import Combine
import Foundation
import GRDB
import Testing
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
@testable import LampBibleMac

/// A Trash of a test's own, beside the library it takes from.
final class FakeTrash: @unchecked Sendable {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("lamp-trash-\(UUID().uuidString)", isDirectory: true)
    private let lock = NSLock()
    private var asked: [String] = []
    private var isFull = false

    /// The folders a move was tried for, in order.
    var tried: [String] { lock.withLock { asked } }
    var refuses: Bool {
        get { lock.withLock { isFull } }
        set { lock.withLock { isFull = newValue } }
    }

    func holds(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    func take(_ url: URL) throws {
        lock.withLock { asked.append(url.lastPathComponent) }
        if refuses {
            throw NSError(domain: "Test", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The disk is full", NSLocalizedFailureReasonErrorKey: "The disk is full"])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

extension LibrarySyncControllerPassTests {
    /// The days counted of a writing's folder at the server `c` syncs with.
    private func days(_ id: String, _ h: SyncHarness, _ c: LibrarySyncController? = nil) throws -> Int64? {
        let c = try #require(c ?? h.controller)
        let database = try DatabaseQueue(path: h.root.appendingPathComponent("UserData.sqlite").path)
        defer { try? database.close() }
        let server: StatementArguments = [
            LampSyncFileRecords.webDAVSource(try #require(URL(string: c.endpoint))),
            SyncAccount.identity(username: c.username, password: h.passwords.password ?? ""),
            h.workspace(id).lastPathComponent
        ]
        return try database.read { db in
            try Int64.fetchOne(
                db, sql: "SELECT days FROM workspace_waits WHERE source = ? AND account = ? AND folder = ?", arguments: server)
        }
    }

    /// Leaves the writings' folders here, and their deletions on the server
    /// as another Mac's. Its days are counted only for a deletion of its own.
    private func seedDeletedFolders(_ h: SyncHarness, ids: [String], at server: FakeWebDAVServer? = nil) async throws {
        var ledger = LampPersonalDeletionLedger()
        for id in ids {
            ledger.recordDeletion(.devotional, id, at: 90_000)
            let folder = h.workspace(id).appendingPathComponent(".lamp")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("sync-files.json"))
        }
        let store = (server ?? h.server).store(at: try #require(URL(string: SyncHarness.endpoint)), credentials: nil)
        _ = try await LampSyncSettingsStore.update(in: store) { [ledger] in
            try LampSyncBundleLedgers.Contribution(personal: ledger).apply(to: &$0)
        }
    }

    private func deletedFolders(_ h: SyncHarness, ids: [String]) async throws {
        try await seedDeletedFolders(h, ids: ids)
        // Hear the deletion history and create this Mac’s file records.
        // Neither is available to count until the next pass.
        try #require(await h.controller.sync(library: h.library))
    }

    @Test func deletedWritingReadsHoldsWhenAsked() throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let unknown = h.workspace("unknown-at-read")
        KeptAgentChats.beginTurn(in: unknown)
        defer { KeptAgentChats.endTurn(in: unknown) }
        // Nothing here waits, so no other test sees this folder.
        let named = WritingActivity(["named-beside-unknown"])
        WritingActivity.$testUnnamedChat.withValue(nil) {
            #expect(WritingActivity.inUse() == nil)
            // Those that can be named are, for the files that are to go on arriving.
            #expect(WritingActivity.known.contains("named-beside-unknown"))
            #expect(!WritingActivity.known.contains("unknown-at-read"))
        }
        withExtendedLifetime(named) {}
        WritingActivity.identify(unknown, as: "unknown-at-read")
        #expect(WritingActivity.inUse()?.contains("unknown-at-read") == true)
    }

    /// A chat runs whose writing isn't known, so any deleted one may be in
    /// use. What is sure to be open still gets what others add to it.
    @Test func anOpenWritingsFilesArriveBesideAnUnnamedChat() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        let folder = h.workspace("gone")
        let path = "Workspaces/Writing/\(folder.lastPathComponent)/Context/New.txt"
        let store = h.server.store(at: try #require(URL(string: SyncHarness.endpoint)), credentials: nil)
        let revision = try await store.write(Data("New".utf8), to: path, condition: .unconditional)
        _ = try await LampSyncSettingsStore.update(in: store) { bundle in
            bundle.manifest = try bundle.manifest.recordingWrite(path, revision: revision, replacing: nil, at: 1)
        }
        let file = folder.appendingPathComponent("context/New.txt")
        try await WritingActivity.$testUnnamedChat.withValue(true) {
            try #require(await h.controller.sync(library: h.library))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let open = WritingActivity(["gone"])
            defer { withExtendedLifetime(open) {} }
            try #require(await h.controller.sync(library: h.library))
            #expect(FileManager.default.contents(atPath: file.path) == Data("New".utf8))
        }
    }

    enum Transfer: CaseIterable { case succeeds, offline, damaged }

    @Test(arguments: Transfer.allCases, [false, true])
    func deletedWritingDownload(transfer: Transfer, existing: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let peer = try SyncHarness(server: h.server)
        defer { peer.tearDown() }
        let c = try #require(h.controller)
        c.remoteCheckQuiet = -1
        c.checkTime = { Date(timeIntervalSince1970: Double(LampLibrary.nowMilliseconds()) / 1000) }
        h.defaults.set(true, forKey: "sync.automatic")
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            if existing {
                try await h.library.savePersonalDevotional(LampDevotional(
                    id: "old", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                    title: "Earlier", content: "Before"))
            }
            try await deletedFolders(h, ids: ["gone"])
            try #require(await c.sync(library: h.library))
            try #require(try days("gone", h) == 0)
            try #require(await peer.controller.sync(library: peer.library))
        }
        try await LampLibrary.$fixedMilliseconds.withValue(101 * 86_400_000) {
            let module = LampPersonalModule.writing
            try await peer.library.savePersonalDevotional(LampDevotional(
                id: "new", moduleID: module.id, moduleName: module.name, title: "Today", content: "Notes"))
            try #require(await peer.controller.sync(library: peer.library))
            let path = "Writing/writing.lamp"
            try #require(h.server.data(at: path) != nil)
            let fails = transfer != .succeeds
            if transfer == .damaged { h.server.put(Data("damaged".utf8), at: path) }
            let gets = Counter()
            h.server.onRequest { request in
                guard request.path == path, request.method == .get || request.method == .streamedGet else { return }
                _ = gets.next()
                if transfer == .offline { throw URLError(.networkConnectionLost) }
            }
            try #require(await c.syncRemoteChangesIfAny(library: h.library))
            try #require(gets.next() > 1)
            #expect(try days("gone", h) == 0)
            #expect(c.tookInLastPass.contains(path) == !fails)
            if fails {
                let reason = transfer == .offline ? URLError(.networkConnectionLost).localizedDescription
                    : LampLibraryError.decompressionFailed.localizedDescription
                #expect(c.statusMessage?.contains("\(path): \(reason)") == true)
            }
            #expect(await c.syncRemoteChangesIfAny(library: h.library) == !fails)
            #expect(try days("gone", h) == (fails ? 0 : 1))
            // A later directory listing can independently rediscover a failed transfer.
            if !fails { #expect(await c.syncRemoteChangesIfAny(library: h.library) == false) }
        }
    }

    @Test func deletedWritingHoldsReachThePass() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let ids = ["editor", "held", "bar", "notice", "pane", "watch", "preparing", "queue", "terminal",
                   "opening", "import", "saving", "phone", "late", "free"]
        try await deletedFolders(h, ids: ids)
        let claim = WritingEditorClaim()
        try #require(claim.reserve("editor"))
        let hold = WritingChatTurns.hold("held", revision: .distantPast, digest: nil)
        let watch = WritingChatTurns.watch(writingID: "watch", editor: nil)
        WritingChatTurns.bar(["bar"])
        WritingChatAsked.ids.insert("notice")
        WritingPaneVisibility.register(PaneVisibility(), writingID: "pane", token: "held")
        for id in ["preparing", "queue", "terminal"] { WritingActivity.identify(h.workspace(id), as: id) }
        KeptAgentChats.beginTurn(in: h.workspace("preparing"))
        let terminal = UUID()
        _ = AgentTerminalHolds.shared.claim(terminal, in: h.workspace("terminal"), provider: .claude) {}
        let model = WritingChatTurns.model(provider: .codex, workspace: h.workspace("queue"))
        let uses = ["opening", "import", "saving", "phone"].map { WritingActivity([$0]) }
        defer {
            withExtendedLifetime(uses) {}
            claim.cancelReservation()
            WritingChatAsked.ids.remove("notice")
            WritingPaneVisibility.unregister(writingID: "pane", token: "held")
            hold.release()
            watch.end()
            WritingChatTurns.lift(["bar", "late"])
            KeptAgentChats.endTurn(in: h.workspace("preparing"))
            AgentTerminalHolds.shared.ended(terminal)
            KeptAgentChats.release(provider: .codex, workspace: h.workspace("queue"))
        }
        let message = try #require(model.enqueue("Still waiting"))
        defer { model.removeQueued(message) }
        WritingChatTurns.bar(["late"])
        #expect(WritingActivity.inUse()?.contains("late") == true)
        try #require(await h.controller.sync(library: h.library))
        #expect(try days("free", h) == 0)
        for id in ids.dropLast() {
            #expect(try days(id, h) == nil, "Counted \(id)")
        }
    }

    private func relaunched(
        _ h: SyncHarness, files: FileManager = .default, server: FakeWebDAVServer? = nil,
        trash: LampSyncWorkspaceGate.Trash? = nil
    ) -> LibrarySyncController {
        let store = server ?? h.server
        let c = LibrarySyncController(defaults: h.defaults, fileManager: files, passwords: h.passwords.seam,
            makeWebDAVStore: { store.store(at: $0, credentials: $1) }, trash: trash)
        c.remoteCheckQuiet = -1
        // A folder listing may independently start sync. Isolate the daily check.
        c.folderProbeSpacing = .infinity
        c.checkTime = { Date(timeIntervalSince1970: Double(LampLibrary.nowMilliseconds()) / 1000) }
        return c
    }

    @Test func deletedWritingFirstPassReopensOnce() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        for (user, address) in [(SyncHarness.username, SyncHarness.endpoint),
                                ("second", SyncHarness.endpoint), ("second", "https://elsewhere.invalid/")] {
            let server = FakeWebDAVServer()
            try await seedDeletedFolders(h, ids: ["gone"], at: server)
            // The first pass takes this in, too late for its own count.
            let peer = try SyncHarness(server: server)
            defer { peer.tearDown() }
            let module = LampPersonalModule.writing
            try await peer.library.savePersonalDevotional(LampDevotional(
                id: UUID().uuidString, moduleID: module.id, moduleName: module.name, title: "Theirs", content: "Notes"))
            try #require(await peer.controller.sync(library: peer.library))
            let c = relaunched(h, server: server)
            c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
            c.username = user
            h.signIn(at: address, on: c)
            try #require(await c.sync(library: h.library))
            #expect(try days("gone", h, c) == nil)
            let next = relaunched(h, server: server)
            next.checkTime = c.checkTime
            #expect(await next.syncRemoteChangesIfAny(library: h.library))
            #expect(try days("gone", h, next) == 0)
            #expect(await next.syncRemoteChangesIfAny(library: h.library) == false)
        }
    }

    /// Without records of the server's files, a pass finds them the same but
    /// too late for its own count. That isn't a missing version.
    @Test func deletedWritingFilesFoundTheSameReopenOnce() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        h.controller.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        let module = LampPersonalModule.writing
        try await h.library.savePersonalDevotional(LampDevotional(
            id: "kept", moduleID: module.id, moduleName: module.name, title: "Kept", content: "Notes"))
        try await deletedFolders(h, ids: ["gone"])
        try FileManager.default.removeItem(at: LampSyncFileRecords.url(inLibraryAt: h.library.rootURL))
        let c = relaunched(h)
        c.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
        try #require(await c.sync(library: h.library))
        try #require(!c.tookInLastPass.contains("Writing/writing.lamp"))
        #expect(try days("gone", h) == nil)
        #expect(await c.syncRemoteChangesIfAny(library: h.library))
        #expect(try days("gone", h) == 0)
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
    }

    @Test func deletedWritingRepeatedUntaggedDownload() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        let peer = try SyncHarness(server: h.server)
        defer { peer.tearDown() }
        let path = "Writing/writing.lamp"
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            h.controller.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
            try await deletedFolders(h, ids: ["gone"])
            try #require(await h.controller.sync(library: h.library))
            let module = LampPersonalModule.writing
            try await peer.library.savePersonalDevotional(LampDevotional(
                id: "new", moduleID: module.id, moduleName: module.name, title: "Today", content: "Notes"))
            try #require(await peer.controller.sync(library: peer.library))
        }
        h.server.omitDownloadTag(for: path)
        for day in [101, 102] {
            try await LampLibrary.$fixedMilliseconds.withValue(Int64(day) * 86_400_000) {
                let before = h.server.passes
                for _ in 0..<2 {
                    let c = relaunched(h)
                    try #require(await c.syncRemoteChangesIfAny(library: h.library))
                    try #require(c.tookInLastPass.contains(path))
                }
                let again = relaunched(h)
                for _ in 0..<4 { _ = await again.syncRemoteChangesIfAny(library: h.library) }
                #expect(h.server.passes == before + 2)
            }
        }
    }

    @Test(.withAnUnnamedChat) func deletedWritingDailyAttempt() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["free"])
        h.defaults.set(true, forKey: "sync.automatic")
        var c = relaunched(h)
        func probes(_ expected: Int, _ label: String) async {
            var starts = 0
            let subscription = c.$isSyncing.dropFirst().sink { if $0 { starts += 1 } }
            defer { subscription.cancel() }
            for _ in 0..<3 { _ = await c.syncRemoteChangesIfAny(library: h.library) }
            #expect(starts == expected, "\(label)")
        }
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            try #require(await c.sync(library: h.library))
            #expect(try days("free", h) == nil)
            await probes(0, "closed")
            c.endpoint = SyncHarness.endpoint
            c.username = SyncHarness.username
            c.username = "second"
            try #require(await c.sync(library: h.library))
        }
        await LampLibrary.$fixedMilliseconds.withValue(101 * 86_400_000) {
            c = relaunched(h)
            c.provider = .off
            await probes(0, "off")
            c.provider = .webDAV
            h.defaults.set(false, forKey: "sync.automatic")
            await probes(0, "paused")
            h.defaults.set(true, forKey: "sync.automatic")
            c.syncsWorkspaceFiles = false
            await probes(0, "writing sync off")
            c.syncsWorkspaceFiles = true
            struct Offline: Error {}
            h.server.onRequest { _ in throw Offline() }
            await probes(0, "offline")
            h.server.onRequest(nil)
            c.endpoint = "https://elsewhere.invalid/"
            await probes(0, "other address")
            c.endpoint = SyncHarness.endpoint
            await probes(1, "second account")
            c = relaunched(h)
            await probes(0, "relaunch")
            c.username = SyncHarness.username
            await probes(1, "first account")
            c.username = "second"
            await probes(0, "return")
        }
    }

    @Test func deletedWritingMidnightDuringPass() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        h.defaults.set(true, forKey: "sync.automatic")
        let controller = try #require(h.controller)
        controller.remoteCheckQuiet = -1
        controller.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        h.duringThePass {
            controller.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
        }
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            try #require(await controller.sync(library: h.library))
        }
        h.server.onRequest(nil)
        try await LampLibrary.$fixedMilliseconds.withValue(101 * 86_400_000) {
            #expect(await controller.syncRemoteChangesIfAny(library: h.library))
            let counted = try days("gone", h)
            #expect(counted == 1)
        }
    }

    /// What a pass finds at the server just left isn't said at the next.
    @Test func deletedWritingChangeDuringLayoutCheck() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        let c = relaunched(h, trash: trash.take)
        try await almostOver(h, c)
        let calls = Counter()
        h.server.onRequest { _ in
            guard calls.next() == 1 else { return }
            await MainActor.run { c.username = "other" }
        }
        try await on(101) {
            #expect(await !c.sync(library: h.library), "stopped")
            #expect(c.username == "other" && trash.tried.isEmpty && c.failures == [])
        }
    }

    @Test func deletedWritingReportKeepsNamesOutOfPassLog() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        try Data("# PrivateTitle".utf8).write(to: h.workspace("gone").appendingPathComponent("draft.md"))
        try await h.attach("PrivateSource.pdf", "test", to: "gone")
        let totals = Counter()
        h.controller.passLog = { _, message, detail in
            if message.hasPrefix("Writing workspaces owned 0, leftover 1,") { _ = totals.next() }
            let text = message + (detail ?? "")
            #expect(!text.contains("PrivateTitle"))
            #expect(!text.contains("PrivateSource"))
        }
        try #require(await h.controller.sync(library: h.library))
        #expect(totals.next() == 2)
    }

    @Test func deletedWritingAccountsCountApart() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        func count(_ day: Int64, _ user: String) async throws -> Int64? {
            h.controller.username = user
            return try await LampLibrary.$fixedMilliseconds.withValue(day * 86_400_000) {
                // The first pass has only another account's records to go by.
                for _ in 1...2 { try #require(await h.controller.sync(library: h.library)) }
                return try days("gone", h)
            }
        }
        #expect(try await count(100, "a") == 0)
        #expect(try await count(101, "b") == 0)
        #expect(try await count(101, "a") == 1)
    }
}

@MainActor
struct DeletedWritingFoldersTests {
    typealias Report = DeletedWritingFolders
    typealias Gate = LampSyncWorkspaceGate
    typealias Inventory = LampSyncWorkspaceInventory

    // Only private actions that require a paired connection or a live SwiftUI
    // pane remain here. Exercise the registrations themselves through sync.
    @Test func privatePaneAndPairedDeviceRegistrations() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library")
        let calls = [
            ("AgentRemoteHost", "func startChat(", "newChat.writingID.map { WritingActivity"),
            ("AgentRemoteHost", "func model(for chat:", "WritingActivity.identify(workspace, as: id)"),
            ("DevotionalAgentWorkspaceView", "func prepareWorkspace(", "WritingActivity.identify(workspace, as: devotionalID)"),
            ("DevotionalAgentWorkspaceView", "func addContextFiles(_ urls:", "WritingActivity([devotionalID])"),
            ("DevotionalAgentWorkspaceView", #"task(id: "\(libraryRootURL.path)|\(devotionalID)")"#,
             "WritingChatTurns.watch(writingID: devotionalID, editor: editorToken)"),
            ("DevotionalEditorView", "var agentWorkspacePane:", "editorToken: editorClaim.token"),
            ("DevotionalEditorView", "func saveNow(", "WritingActivity([identifier], editor: editorClaim.token)"),
            ("DevotionalEditorView", "func saveEditsAsCopy(", "WritingActivity([originalID, copyID])"),
            ("DevotionalsAndQuizzesView", "func choose(_ chosen:", "openingWriting = chosen.map"),
        ]
        for (file, function, call) in calls {
            let source = try String(contentsOf: root.appendingPathComponent(file + ".swift"), encoding: .utf8)
            let start = try #require(source.range(of: function))
            let body = source[start.upperBound...].prefix(1500).components(separatedBy: "\n    }")[0]
            #expect(body.contains(call), "\(file) \(function)")
        }
    }

    private func folder(_ name: String, _ kind: Inventory.Kind = .leftover, isHere: Bool = true) -> Inventory.Folder {
        .init(name: name, kind: kind, isHere: isHere, serverOnly: [])
    }

    @Test func whatThePassBroughtIsNoGap() {
        let inventory = Inventory.Report(folders: [folder("a")], gaps: [])
        let path = "Writing/Notes.lamp"
        func retries(_ gaps: [Gate.Gap], _ inStep: [String]) -> Bool {
            let report = Report(inventory: inventory, gate: .init(gaps: gaps), inStep: inStep)
            #expect(report.needsDailyCheck)
            return report.retryAfterPass
        }
        let missing: [Gate.Gap] = [.missingModule(path), .revision(path)]
        #expect(!retries(missing, []))
        #expect(!retries(missing, ["Writing/Other.lamp"]))
        #expect(retries(missing, [path]))
        #expect(!retries([.holds, .revision(path)], [path]))
        #expect(retries([.noRecordsYet, .noDeletionsYet], []))
        #expect(!retries([.unrecorded("other")], []))
    }

    @Test func onlyADeletedWritingOrTroubleNeedsACheck() {
        func needs(_ kind: Inventory.Kind?, _ gate: Gate.Result? = .init()) -> Bool {
            Report(inventory: .init(folders: kind.map { [folder("a", $0)] } ?? [], gaps: []), gate: gate).needsDailyCheck
        }
        #expect(!needs(nil) && !needs(.owned) && !needs(.unrecorded))
        #expect(!needs(nil, nil))
        #expect(needs(.leftover) && needs(.leftover, nil))
        // Only the check of a day can move a folder whose days are over.
        #expect(needs(.leftover, .init(days: ["a": 31])))
    }

    /// What was said of a folder is dropped only once that is no longer so.
    @Test func aFolderNobodyCouldLookAtMayStillBeLeft() {
        func mayBeLeft(_ kind: Inventory.Kind?, _ gaps: [Inventory.Report.Gap] = [], isHere: Bool = true) -> Bool {
            Report(inventory: .init(folders: kind.map { [folder("a", $0, isHere: isHere)] } ?? [], gaps: gaps), gate: .init())
                .mayBeLeft("a")
        }
        // Though the server still has files of it.
        #expect(!mayBeLeft(.leftover, isHere: false) && mayBeLeft(.leftover, [.workspaces], isHere: false))
        #expect(mayBeLeft(.leftover) && mayBeLeft(.unknown, [.folders(["a"])]) && mayBeLeft(nil, [.workspaces]))
        #expect(!mayBeLeft(.owned) && !mayBeLeft(.unrecorded) && !mayBeLeft(nil) && !mayBeLeft(nil, [.moduleList]))
    }
}

extension DeletedWritingFoldersTests {
    @Test func installProblemsOnlyWhenTheyCanHideAFolder() {
        let file = "a.sqlite"
        func report(_ kind: Inventory.Kind) -> Report {
            Report(inventory: .init(folders: [folder("folder", kind)], gaps: [.installs([file]), .moduleList]),
                   gate: .init(gaps: [.database(file)]))
        }
        #expect(!report(.owned).needsDailyCheck)
        #expect(report(.unknown).needsDailyCheck)
    }

    @Test func irrelevantCountGapsStayQuiet() {
        let inventory = Inventory.Report(folders: [], gaps: [])
        let gate = Gate.Result(gaps: [.holds, .revision("Writing/a.lamp"), .missingModule("Writing/a.lamp"),
                                      .database("a.sqlite"), .records], days: ["absent": 4])
        #expect(!Report(inventory: inventory, gate: gate).needsDailyCheck)
        for problem in [Gate.Gap.workspaces, .userDatabase, .localLedger, .writings, .moves] {
            #expect(Report(inventory: inventory, gate: .init(gaps: [problem])).needsDailyCheck)
        }
    }

}

extension LibrarySyncControllerPassTests {
    @Test(.withAnUnnamedChat) func deletedWritingNoFoldersNoDailyPass() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let c = try #require(h.controller)
        c.remoteCheckQuiet = -1
        h.defaults.set(true, forKey: "sync.automatic")
        c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        try #require(await c.sync(library: h.library))
        c.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
    }

}

extension LibrarySyncControllerPassTests {
    @Test func deletedWritingNoMoreFoldersStopsProbes() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        try await deletedFolders(h, ids: ["gone"])
        try FileManager.default.removeItem(at: h.workspace("gone"))
        try #require(await h.controller.sync(library: h.library))
        let c = relaunched(h)
        c.checkTime = { Date(timeIntervalSince1970: 200 * 86_400) }
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
    }

    @Test func deletedWritingOrdinaryAttemptSurvivesFailure() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        try await deletedFolders(h, ids: ["gone"])
        let c = relaunched(h)
        c.checkTime = { Date(timeIntervalSince1970: 200 * 86_400) }
        let reads = Counter()
        h.server.onRequest { request in
            // The layout read succeeds. The bundle pass itself fails.
            if request.path == LampSyncSettingsStore.path, request.method == .streamedGet, reads.next() == 2 {
                throw URLError(.networkConnectionLost)
            }
        }
        try #require(await !c.sync(library: h.library))
        h.server.onRequest(nil)
        let next = relaunched(h)
        next.checkTime = c.checkTime
        #expect(await next.syncRemoteChangesIfAny(library: h.library) == false)
    }

    @Test(arguments: [false, true])
    func deletedWritingMoveAndJoinAccount(join: Bool) async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        h.defaults.set(true, forKey: "sync.automatic")
        let c = try #require(h.controller)
        c.remoteCheckQuiet = -1
        c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            try await deletedFolders(h, ids: ["gone"])
            try #require(await c.sync(library: h.library))
            try #require(try days("gone", h) == 0)
            // No Mac preferences or bookmarks in either archive.
            var archive = try Self.phoneArchive()
            if !join {
                archive = try archive.replacingEntry(at: "Study/Notes/john.json", with: Data("{}".utf8))
            }
            h.server.put(try archive.compressedData(), at: LampSyncSettingsStore.path)
            try #require(await !c.sync(library: h.library))
            try #require(c.moveOffer == (join ? .join : .migrate))
            c.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
            let connections = h.server.connections.count
            _ = await c.syncRemoteChangesIfAny(library: h.library)
            #expect(h.server.connections.count == connections + 1, "Only the probe while the offer is up")
            c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
            try #require(await c.move(library: h.library))
            await c.passAfterMove?.value
            // Only this address and account already have a count on this day.
            #expect(try days("gone", h) == 0)
        }
    }

    @Test func deletedWritingDestinationChangedWhileProbing() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        h.defaults.set(true, forKey: "sync.automatic")
        let c = relaunched(h)
        let calls = Counter()
        h.server.onRequest { _ in
            if calls.next() == 1 { await MainActor.run { c.username = "different" } }
        }
        let before = h.server.passes
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
        #expect(h.server.passes == before)
        h.server.onRequest(nil)
        c.username = SyncHarness.username
        #expect(await c.syncRemoteChangesIfAny(library: h.library))
    }

    @Test func deletedWritingPassStartedDuringProbe() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        h.defaults.set(true, forKey: "sync.automatic")
        let c = relaunched(h)
        let (events, started) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        h.server.onRequest { _ in
            started.finish()
            for await _ in resume {}
        }
        let probe = Task {
            defer { started.finish() }
            return await c.syncRemoteChangesIfAny(library: h.library)
        }
        for await _ in events {}
        defer { release.finish() }
        let first = Counter()
        h.server.onRequest { _ in
            guard first.next() == 1 else { return }
            // The ordinary pass is reading the layout and hasn't marked today yet.
            release.finish()
            _ = await probe.value
            await MainActor.run { #expect(!LampSyncRequest.takePending()) }
        }
        let before = h.server.passes
        try #require(await c.sync(library: h.library))
        #expect(h.server.passes == before + 1)
    }

    @Test func deletedWritingHandInstallStopsProbe() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        h.defaults.set(true, forKey: "sync.automatic")
        let c = relaunched(h)
        let file = h.root.appendingPathComponent("study.lamp")
        let writing = LampDevotional(id: "entry", moduleID: "study", moduleName: "Study", title: "Day", content: "Notes")
        try LampPersonalWritingFile.archive([writing], moduleID: "study", name: "Study").write(to: file)
        let (events, started) = AsyncStream<Void>.makeStream()
        let finish = DispatchSemaphore(value: 0)
        let install = Task {
            defer { started.finish() }
            return try await LampLibrary.$beforeModuleReplacements.withValue({
                started.finish()
                finish.wait()
            }) { try await c.installReporting(from: file, library: h.library) }
        }
        for await _ in events {}
        let before = h.server.connections.count
        #expect(c.isPassRunning && !c.isSyncing)
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
        #expect(h.server.connections.count == before)
        finish.signal()
        _ = try await install.value
        #expect(await c.syncRemoteChangesIfAny(library: h.library))
    }

    private final class CancelInventory: FileManager, @unchecked Sendable {
        let visits = Counter()
        override func contentsOfDirectory(
            at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: DirectoryEnumerationOptions = []
        ) throws -> [URL] {
            if url.lastPathComponent == "Writing", url.deletingLastPathComponent().lastPathComponent == "AgentWorkspaces",
               keys == [.isRegularFileKey], visits.next() == 3 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    @Test func deletedWritingCancellationKeepsLastCheck() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let files = CancelInventory(), trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        let c = relaunched(h, files: files, trash: trash.take)
        try await almostOver(h, c)
        try await on(101) {
            try #require(await c.sync(library: h.library))
            let said = c.failures
            try #require(said.count == 1)
            try FileManager.default.removeItem(at: h.workspace("gone"))
            // The pass's own task, cancelled once the pass has committed.
            try #require(await c.sync(library: h.library))
            #expect(files.visits.next() > 3)
            #expect(c.failures == said)
            #expect(await c.sync(library: h.library))
            #expect(c.failures == [])
        }
    }
}

extension LibrarySyncControllerPassTests {
    @Test func deletedWritingHoldsUntilLastRelease() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let id = "waiting"
        try await deletedFolders(h, ids: [id])
        let first = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        let last = WritingChatTurns.hold(id, revision: .distantPast, digest: nil)
        var finished = false
        let waiting = Task {
            await WritingChatTurns.waitUntilReleased(id)
            finished = true
        }
        while !finished, WritingChatTurns.waitingToOpen(id) == 0 { await Task.yield() }
        first.release()
        #expect(WritingChatTurns.waitingToOpen(id) == 1)
        let ran = await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) { await h.controller.sync(library: h.library) }
        last.release()
        await waiting.value
        try #require(ran)
        // Held through the pass, it is in use, and nobody's leftover.
        #expect(try days(id, h) == nil)
        try await on(101) { try #require(await h.controller.sync(library: h.library)) }
        #expect(try days(id, h) == 0)
        #expect(WritingChatTurns.waitingToOpen(id) == 0)
        #expect(WritingActivity.inUse()?.contains(id) == false)
    }

    @Test func deletedWritingLiveChatHolds() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["reply", "approval", "remote", "idle"])
        func model(_ id: String) -> NativeAgentChatModel {
            let url = h.workspace(id)
            WritingActivity.identify(url, as: id)
            return WritingChatTurns.model(provider: .codex, workspace: url)
        }
        let reply = model("reply"), approval = model("approval")
        let remote = AgentRemoteHost.OpenChat(chat: .writing("remote"), workspace: h.workspace("remote"), model: model("remote"))
        reply.setReplyForTesting(running: true)
        approval.setReplyForTesting(running: false, approvals: [.init(id: "a", toolName: "Read", toolInputJSON: "{}")])
        defer {
            withExtendedLifetime(remote) {}
            reply.setReplyForTesting(running: false)
            approval.setReplyForTesting(running: false)
            for id in ["reply", "approval", "remote"] { KeptAgentChats.release(provider: .codex, workspace: h.workspace(id)) }
        }
        try #require(await h.controller.sync(library: h.library))
        #expect(try days("idle", h) == 0)
        for id in ["reply", "approval", "remote"] {
            #expect(try days(id, h) == nil, "Counted \(id)")
        }
    }

    @Test func deletedWritingOpenAndSaveLifetimes() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let id = UUID().uuidString
        var duringPublish = [Bool]()
        let token = model.writings.changes.dropFirst().sink { _ in duringPublish.append(WritingActivity.inUse()?.contains(id) == true) }
        defer { token.cancel() }
        let row = try await model.startWriting(id: id, title: "Day", draft: "Notes")
        #expect(duringPublish.last == true)
        #expect(WritingActivity.inUse()?.contains(id) == false)
        duringPublish.removeAll()
        try await model.savePersonalDevotional(row.withContent("Updated"))
        #expect(duringPublish.last == true)
        #expect(WritingActivity.inUse()?.contains(id) == false)
        var heldWhileOpening = false
        await WritingEditorLoad.open(id: id, in: model, active: { true }, beforeApplying: {
            heldWhileOpening = WritingActivity.inUse()?.contains(id) == true
        }, apply: { _ in })
        #expect(heldWhileOpening)
        #expect(WritingActivity.inUse()?.contains(id) == false)
        // The inner write has returned when the missing-module recovery asks.
        let missing = LampDevotional(id: "draft", moduleID: "lost", moduleName: "Lost", title: "Day", content: "Text")
        var heldDuringRecovery = false
        _ = try await model.saveHeldWriting(missing, heldAt: nil) {
            heldDuringRecovery = WritingActivity.inUse()?.contains(missing.id) == true
            return false
        }
        #expect(heldDuringRecovery)
        #expect(WritingActivity.inUse()?.contains(missing.id) == false)
    }

    @Test func deletedWritingImportHoldsSelection() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let model = LibraryModel(library: h.library, defaults: h.defaults, agentApplicationSupportURL: nil)
        let folder = h.root.appendingPathComponent("import")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for title in ["Morning", "Evening"] {
            try "# \(title)\n\nNotes".write(to: folder.appendingPathComponent(title + ".md"), atomically: true, encoding: .utf8)
        }
        let plan = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: h.library,
                                                   workspace: LampWritingImportNoWorkspace())
        try #require(plan.items.count == 2)
        let item = plan.items[0]
        model.applyWritingImport(PendingWritingImport(sourceName: "Example", plan: plan), selecting: [item.id])
        #expect(WritingActivity.inUse()?.contains(item.writingID) == true)
        #expect(WritingActivity.inUse()?.contains(plan.items[1].writingID) == false)
        for await busy in model.$isImportingStudyData.values where !busy { break }
        #expect(WritingActivity.inUse()?.contains(item.writingID) == false)
    }
}

/// A folder whose days are over goes to the Trash by itself, and only one
/// that couldn't is spoken of.
extension LibrarySyncControllerPassTests {
    /// A titled folder that the check of day 101 may move, the day it counts.
    private func almostOver(_ h: SyncHarness, _ c: LibrarySyncController) async throws {
        h.defaults.set(true, forKey: "sync.automatic")
        try await deletedFolders(h, ids: ["gone"])
        try Data("# A quiet morning".utf8).write(to: h.workspace("gone").appendingPathComponent("draft.md"))
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            try #require(await c.sync(library: h.library))
        }
        try #require(try days("gone", h) == 0)
        try change(h, "UPDATE workspace_waits SET days = 30")
    }

    private func change(_ h: SyncHarness, _ sql: String, _ arguments: StatementArguments = []) throws {
        let database = try DatabaseQueue(path: h.root.appendingPathComponent("UserData.sqlite").path)
        defer { try? database.close() }
        try database.write { db in
            try db.execute(sql: sql, arguments: arguments)
            try #require(db.changesCount == 1)
        }
    }

    private func on(_ day: Int64, _ body: () async throws -> Void) async throws {
        try await LampLibrary.$fixedMilliseconds.withValue(day * 86_400_000, operation: body)
    }

    @Test func aDeletedWritingsFolderGoesToTheTrashByItself() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        let c = relaunched(h, trash: trash.take)
        try await almostOver(h, c)
        #expect(trash.tried == [])
        let folder = h.workspace("gone")
        try await on(101) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(trash.tried == [folder.lastPathComponent] && trash.holds(folder.lastPathComponent))
            #expect(!FileManager.default.fileExists(atPath: folder.path))
            // Nothing is said of it, and nothing is left to check.
            #expect(c.failures == [] && c.errorMessage == nil && c.statusMessage?.contains("Trash") == false)
        }
        try await on(102) { #expect(await c.syncRemoteChangesIfAny(library: h.library) == false) }
    }

    @Test func aFolderThatCouldNotGoIsSaidOnceADay() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        let c = relaunched(h, trash: trash.take)
        try await almostOver(h, c)
        let folder = h.workspace("gone")
        let said = "Lamp couldn’t move the files of “A quiet morning” to the Trash. The disk is full. Nothing was removed."
        try await on(101) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(c.failures == [said])
            #expect(c.statusMessage?.contains(said) == true)
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("draft.md").path))
            // It starts no pass of its own, and a pass for any other reason
            // tries nothing again and says no more.
            let hourLater: Int64 = 101 * 86_400_000 + 3_600_000
            let again = await LampLibrary.$fixedMilliseconds.withValue(hourLater) {
                await c.syncRemoteChangesIfAny(library: h.library)
            }
            #expect(!again)
            #expect(await c.sync(library: h.library))
            #expect(trash.tried.count == 1 && c.failures == [said])
        }
        try await on(102) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(trash.tried.count == 2 && c.failures == [said])
        }
        trash.refuses = false
        try await on(103) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(c.failures == [] && !FileManager.default.fileExists(atPath: folder.path))
        }
    }

    enum Leaves: CaseIterable { case folder, folderButNotTheServersCopies, account, address, provider, writingFiles }

    @Test func whatIsSaidOfAFolderEndsWithTheFolderOrTheServer() async throws {
        for leaves in Leaves.allCases {
            let h = try SyncHarness()
            defer { h.tearDown() }
            let trash = FakeTrash()
            defer { trash.remove() }
            trash.refuses = true
            let c = relaunched(h, trash: trash.take)
            try await almostOver(h, c)
            if leaves == .folderButNotTheServersCopies {
                let store = h.server.store(at: try #require(URL(string: SyncHarness.endpoint)), credentials: nil)
                let path = "Workspaces/Writing/\(h.workspace("gone").lastPathComponent)/Context/New.txt"
                let revision = try await store.write(Data("New".utf8), to: path, condition: .unconditional)
                _ = try await LampSyncSettingsStore.update(in: store) { bundle in
                    bundle.manifest = try bundle.manifest.recordingWrite(path, revision: revision, replacing: nil, at: 1)
                }
            }
            try await on(101) {
                #expect(await c.syncRemoteChangesIfAny(library: h.library))
                #expect(c.failures.count == 1)
                switch leaves {
                case .folder, .folderButNotTheServersCopies: try FileManager.default.removeItem(at: h.workspace("gone"))
                case .account: c.username = "second"
                case .address: c.endpoint = "https://elsewhere.invalid/"
                case .provider: c.provider = .off
                case .writingFiles: c.syncsWorkspaceFiles = false
                }
                if [.account, .address, .provider].contains(leaves) {
                    #expect(c.failures == [] && c.statusMessage?.contains("Trash") != true)
                }
                if leaves == .provider { c.provider = .webDAV }
                if leaves == .address { #expect(c.updateWebDAVPassword(SyncHarness.password)) }
                #expect(await c.sync(library: h.library))
                #expect(c.failures == [])
            }
        }
    }

    /// Nor is it forgotten while the folder can't be told from another.
    @Test func whatIsSaidOfAFolderOutlastsAListThatCannotBeRead() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        let c = relaunched(h, trash: trash.take)
        try await almostOver(h, c)
        try await on(101) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            let said = c.failures
            try #require(said.count == 1)
            let list = h.workspace("gone").appendingPathComponent(".lamp/sync-files.json")
            let before = try? Data(contentsOf: list)
            try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{".utf8).write(to: list)
            #expect(await c.sync(library: h.library))
            #expect(c.failures == said)
            if let before { try before.write(to: list) } else { try FileManager.default.removeItem(at: list) }
            #expect(await c.sync(library: h.library))
            #expect(c.failures == said)
            try FileManager.default.removeItem(at: h.workspace("gone"))
            #expect(await c.sync(library: h.library))
            #expect(c.failures == [])
        }
    }

    /// Nor by a day that ends with nothing tried, for a source that was asked
    /// back since.
    @Test func whatIsSaidOfAFolderOutlastsADayThatTriesNothing() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        let c = relaunched(h, trash: trash.take)
        try await almostOver(h, c)
        try await on(101) { #expect(await c.syncRemoteChangesIfAny(library: h.library)) }
        let said = c.failures
        try #require(said.count == 1)
        let list = h.workspace("gone").appendingPathComponent(".lamp/sync-files.json")
        var fields: [String: Any] = [:]
        if let data = try? Data(contentsOf: list) {
            fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        fields["acts"] = ["Context/away.txt": "wanted"]
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: fields).write(to: list)
        trash.refuses = false
        try await on(102) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(trash.tried.count == 1 && FileManager.default.fileExists(atPath: h.workspace("gone").path))
            #expect(c.failures == said)
        }
        try FileManager.default.removeItem(at: list)
        try await on(103) {
            #expect(await c.syncRemoteChangesIfAny(library: h.library))
            #expect(trash.tried.count == 2 && c.failures == [])
        }
    }

    /// The day's check is done with, so no later pass would say it.
    @Test func aFolderThatCouldNotGoIsSaidThoughThePassFails() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let trash = FakeTrash()
        defer { trash.remove() }
        trash.refuses = true
        struct Offline: Error {}
        let c = relaunched(h, trash: { folder in
            h.server.onRequest { _ in throw Offline() }
            try trash.take(folder)
        })
        try await almostOver(h, c)
        let said = "Lamp couldn’t move the files of “A quiet morning” to the Trash. The disk is full. Nothing was removed."
        try await on(101) {
            #expect(await c.sync(library: h.library) == false)
            #expect(trash.tried.count == 1 && c.errorMessage != nil && c.failures == [said])
            h.server.onRequest { _ in }
            #expect(await c.sync(library: h.library))
            #expect(trash.tried.count == 1 && c.failures == [said])
        }
    }

    /// Trying a server counts as using it, even when it can't be reached.
    @Test func aServerThatCannotBeReachedIsInUse() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await on(100) { try #require(await h.controller.sync(library: h.library)) }
        let account = SyncAccount.identity(username: SyncHarness.username, password: SyncHarness.password)
        try change(h, "UPDATE workspace_servers SET idle_days = 40 WHERE source = ? AND account = ?", [SyncHarness.source, account])
        struct Offline: Error {}
        h.server.onRequest { _ in throw Offline() }
        try await on(101) { #expect(await !h.controller.sync(library: h.library)) }
        let database = try DatabaseQueue(path: h.root.appendingPathComponent("UserData.sqlite").path)
        defer { try? database.close() }
        let pair: StatementArguments = [SyncHarness.source, account]
        let idle = try await database.read { db in
            try Int64.fetchOne(db, sql: "SELECT idle_days FROM workspace_servers WHERE source = ? AND account = ?", arguments: pair)
        }
        #expect(idle == 0)
    }
}

extension DeletedWritingFoldersTests {
    @Test func whatIsSaidOfAFolderThatStayed() {
        #expect(Report.failure(of: .init(title: "Morning", reason: "The disk is full."))
            == "Lamp couldn’t move the files of “Morning” to the Trash. The disk is full. Nothing was removed.")
        #expect(Report.failure(of: .init(title: nil, reason: "You don’t have permission"))
            == "Lamp couldn’t move the files of a deleted writing to the Trash. You don’t have permission. Nothing was removed.")
    }

    /// Each waits for the count of its sources, and the second can come while
    /// the first is on screen.
    @Test func theWritingAskedAboutIsTheOneDeleted() {
        func writing(_ id: String) -> LampDevotional {
            .init(id: id, moduleID: LampPersonalModule.writing.id, moduleName: "Writing", title: id, content: "")
        }
        var pending = DevotionalsView.PendingDeletion()
        pending.ask(about: writing("first"), files: .init(clearsUp: true, sourcesAway: 1))
        pending.ask(about: writing("second"), files: .init(clearsUp: true, sourcesAway: 2))
        #expect(pending.writing?.id == "first" && pending.files.sourcesAway == 1)
        pending = .init()
        pending.ask(about: writing("second"), files: .init())
        #expect(pending.writing?.id == "second")
    }

    @Test func theWarningSaysWhereTheFilesGo() {
        let trashed = "Its sources, chats and saved versions stay for 30 days. Then this Mac moves them to the Trash."
        let stay = "Its sources, chats and saved versions stay on this Mac"
        for (clearsUp, away, end) in [
            (true, nil, trashed + " Some of its sources may be only on the server. Those stay there."),
            (false, nil, stay + ". Some of its sources may be only on the server. Those stay there."),
            (true, 0, trashed),
            (false, 0, stay + "."),
            (true, 1, trashed + " 1 of its sources is only on the server. That stays there."),
            (true, 3, trashed + " 3 of its sources are only on the server. Those stay there."),
            (false, 1, stay + ", but for 1 source that is only on the server. That stays there."),
            (false, 3, stay + ", but for 3 sources that are only on the server. Those stay there."),
        ] as [(Bool, Int?, String)] {
            let text = DevotionalsView.deletionWarning(decks: [], files: .init(clearsUp: clearsUp, sourcesAway: away))
            #expect(text.hasSuffix("never modified.\n\n" + end))
            #expect(!text.localizedCaseInsensitiveContains("devotional"))
        }
    }

    /// Each way to delete asks first what is only on the server.
    @Test func everyDeletionLooksAtTheFilesBeforeItAsks() throws {
        let view = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/DevotionalsAndQuizzesView.swift"), encoding: .utf8)
        #expect(view.components(separatedBy: "pendingDeletion.ask(about: devotional,").count == 2)
        #expect(view.components(separatedBy: " askToDelete(devotional)\n").count == 4)
    }

    private final class Disk: FileManager, @unchecked Sendable {
        let problem: CocoaError.Code?
        private(set) var trashed: [URL] = []
        init(_ problem: CocoaError.Code? = nil) { self.problem = problem }

        override func url(
            for directory: SearchPathDirectory, in domain: SearchPathDomainMask, appropriateFor url: URL?, create: Bool
        ) throws -> URL {
            #expect(directory == .trashDirectory && domain == .userDomainMask && create)
            if let problem { throw CocoaError(problem) }
            return try #require(url)
        }

        override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
            trashed.append(url)
        }
    }

    @Test func aDiskWithNoTrashIsAskedForNone() throws {
        let folder = URL(fileURLWithPath: "/nowhere/a", isDirectory: true)
        let without = Disk(.featureUnsupported), locked = Disk(.fileWriteVolumeReadOnly), with = Disk()
        let error = #expect(throws: CocoaError.self) { try LibrarySyncController.moveToTrash(folder, files: without) }
        #expect((error as NSError?)?.localizedFailureReason == "Its disk has no Trash." && without.trashed == [])
        let other = #expect(throws: CocoaError.self) { try LibrarySyncController.moveToTrash(folder, files: locked) }
        #expect(other?.code == .fileWriteVolumeReadOnly && locked.trashed == [])
        try LibrarySyncController.moveToTrash(folder, files: with)
        #expect(with.trashed == [folder])
    }

    @Test func onlyASyncOfWritingFilesClearsUp() throws {
        let trash = FakeTrash()
        defer { trash.remove() }
        let h = try SyncHarness(trash: trash.take)
        defer { h.tearDown() }
        let c = try #require(h.controller)
        #expect(c.movesDeletedWritingsToTheTrash)
        c.syncsWorkspaceFiles = false
        #expect(!c.movesDeletedWritingsToTheTrash)
        c.syncsWorkspaceFiles = true
        c.provider = .off
        #expect(!c.movesDeletedWritingsToTheTrash)
        let without = try SyncHarness()
        defer { without.tearDown() }
        #expect(!without.controller.movesDeletedWritingsToTheTrash)
    }

    /// No test can have the app's own objects, or put anything in the Trash.
    @Test func theAppAloneHasTheRealTrash() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMac/App")
        let app = try String(contentsOf: sources.appendingPathComponent("LampBibleMacApp.swift"), encoding: .utf8)
        #expect(app.contains("trash: LibrarySyncController.systemTrash)"))
        let controller = try String(contentsOf: sources.appendingPathComponent("LibrarySyncController.swift"), encoding: .utf8)
        #expect(controller.contains("systemTrash: LampSyncWorkspaceGate.Trash = { try moveToTrash($0) }"))
        #expect(controller.contains("trash: LampSyncWorkspaceGate.Trash? = nil"))
    }
}
