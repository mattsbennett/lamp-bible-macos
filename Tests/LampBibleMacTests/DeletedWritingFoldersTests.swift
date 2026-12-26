import AppKit
import Combine
import SwiftUI
import Testing
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
@testable import LampBibleMac

extension LibrarySyncControllerPassTests {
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
        #expect(WritingActivity.$testUnnamedChat.withValue(nil) { WritingActivity.inUse() } == nil)
        WritingActivity.identify(unknown, as: "unknown-at-read")
        #expect(WritingActivity.inUse()?.contains("unknown-at-read") == true)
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
        let folder = h.workspace("gone").lastPathComponent
        try await LampLibrary.$fixedMilliseconds.withValue(100 * 86_400_000) {
            if existing {
                try await h.library.savePersonalDevotional(LampDevotional(
                    id: "old", moduleID: LampPersonalModule.writing.id, moduleName: "My Writing",
                    title: "Earlier", content: "Before"))
            }
            try await deletedFolders(h, ids: ["gone"])
            try #require(await c.sync(library: h.library))
            try #require(c.writingFolders?.days[folder] == 0)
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
            let report = try #require(c.writingFolders)
            #expect(report.days[folder] == 0)
            #expect(c.tookInLastPass.contains(path) == !fails)
            if fails {
                #expect(report.problems == ["This Mac doesn’t have the server’s version of “My Writing” yet."])
                let reason = transfer == .offline ? URLError(.networkConnectionLost).localizedDescription
                    : LampLibraryError.decompressionFailed.localizedDescription
                #expect(c.statusMessage?.contains("\(path): \(reason)") == true)
            } else {
                #expect(report.problems.isEmpty)
            }
            #expect(await c.syncRemoteChangesIfAny(library: h.library) == !fails)
            #expect(c.writingFolders?.days[folder] == (fails ? 0 : 1))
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
        let report = try #require(h.controller.writingFolders)
        #expect(report.problems.isEmpty)
        #expect(report.days[h.workspace("free").lastPathComponent] == 0)
        for id in ids.dropLast() {
            #expect(report.days[h.workspace(id).lastPathComponent] == nil, "Counted \(id)")
        }
    }

    private func relaunched(
        _ h: SyncHarness, files: FileManager = .default, server: FakeWebDAVServer? = nil
    ) -> LibrarySyncController {
        let store = server ?? h.server
        let c = LibrarySyncController(defaults: h.defaults, fileManager: files, passwords: h.passwords.seam,
            makeWebDAVStore: { store.store(at: $0, credentials: $1) })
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
            c.endpoint = address
            try #require(await c.sync(library: h.library))
            let first = try #require(c.writingFolders)
            #expect(first.problems.isEmpty && first.days.isEmpty)
            let next = relaunched(h, server: server)
            next.checkTime = c.checkTime
            #expect(await next.syncRemoteChangesIfAny(library: h.library))
            #expect(next.writingFolders?.days[h.workspace("gone").lastPathComponent] == 0)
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
        let report = try #require(c.writingFolders)
        #expect(report.problems.isEmpty && report.days.isEmpty)
        #expect(await c.syncRemoteChangesIfAny(library: h.library))
        #expect(c.writingFolders?.days[h.workspace("gone").lastPathComponent] == 0)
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
                    try #require(c.writingFolders?.retryAfterPass == true)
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
            let report = try #require(c.writingFolders)
            #expect(report.problems.contains("Lamp couldn’t tell which writings are in use on this Mac."))
            #expect(report.days.isEmpty)
            await probes(0, "closed")
            c.endpoint = SyncHarness.endpoint
            c.username = SyncHarness.username
            #expect(c.writingFolders != nil)
            c.username = "second"
            #expect(c.writingFolders == nil)
            try #require(await c.sync(library: h.library))
        }
        await LampLibrary.$fixedMilliseconds.withValue(101 * 86_400_000) {
            c = relaunched(h)
            #expect(c.writingFolders == nil)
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
        await LampLibrary.$fixedMilliseconds.withValue(101 * 86_400_000) {
            #expect(await controller.syncRemoteChangesIfAny(library: h.library))
            #expect(controller.writingFolders?.days[h.workspace("gone").lastPathComponent] == 1)
        }
    }

    @Test func deletedWritingChangeDuringLayoutCheck() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        let calls = Counter()
        h.server.onRequest { _ in
            guard calls.next() == 1 else { return }
            await MainActor.run { h.controller.username = "other" }
        }
        try #require(await h.controller.sync(library: h.library))
        #expect(h.controller.username == "other")
        #expect(h.controller.writingFolders == nil)
    }

    @Test func deletedWritingReportKeepsNamesOutOfPassLog() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        try Data("# PrivateTitle".utf8).write(to: h.workspace("gone").appendingPathComponent("draft.md"))
        try await h.attach("PrivateSource.pdf", "test", to: "gone")
        let totals = Counter()
        h.controller.passLog = { _, message, detail in
            if message.hasPrefix("Writing workspaces owned") { _ = totals.next() }
            let text = message + (detail ?? "")
            #expect(!text.contains("PrivateTitle"))
            #expect(!text.contains("PrivateSource"))
        }
        try #require(await h.controller.sync(library: h.library))
        #expect(totals.next() == 2)
        let row = try #require(h.controller.writingFolders?.deleted.first)
        #expect(row.title == "PrivateTitle" && row.disk.sources.files == 1)
    }

    @Test func deletedWritingAccountsCountApart() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        func count(_ day: Int64, _ user: String) async throws -> Int64? {
            h.controller.username = user
            return try await LampLibrary.$fixedMilliseconds.withValue(day * 86_400_000) {
                try #require(await h.controller.sync(library: h.library))
                return h.controller.writingFolders?.days[h.workspace("gone").lastPathComponent]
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
    let date = Date(timeIntervalSince1970: 1_797_955_200)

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

    @Test func quietRowsAndNames() {
        func folder(_ id: String, _ title: String?, _ kind: Inventory.Kind = .leftover) -> Inventory.Folder {
            .init(name: id, kind: kind, title: title, disk: .init(), manifest: .init(), serverOnly: [], offloaded: [])
        }
        let rows = [folder("a", "Morning"), folder("c", nil), folder("b", nil, .unrecorded), folder("d", nil)]
        let inventory = Inventory.Report(folders: rows, gaps: [])
        let report = Report(checked: date, inventory: inventory, gate: .init())
        #expect(report.title(rows[0]) == "Morning")
        #expect(report.title(rows[1]) == "Writing folder 2")
        #expect(report.title(rows[2]) == "Writing folder 1")
        #expect(report.title(rows[3]) == "Writing folder 3")
        let reordered = Report(checked: date, inventory: .init(folders: rows.reversed(), gaps: []), gate: .init())
        #expect(reordered.title(rows[1]) == report.title(rows[1]))
        #expect(reordered.title(rows[3]) == report.title(rows[3]))
        #expect(Report.lines(rows[0]) == ["This folder is empty."])
        let path = "Writing/Notes.lamp"
        let problems = Gate.Result(gaps: [.missingModule(path), .revision(path)])
        let missing = Report(checked: date, inventory: inventory, gate: problems)
        #expect(missing.problems == ["This Mac doesn’t have the server’s version of “Notes” yet."])
        #expect(!missing.retryAfterPass)
        let known = Report(checked: date, inventory: inventory, gate: problems, names: [LampExactID("Notes"): "Field notes"])
        #expect(known.problems == ["This Mac doesn’t have the server’s version of “Field notes” yet."])
        let arrived = Report(checked: date, inventory: inventory, gate: problems, inStep: [path])
        #expect(arrived.problems.isEmpty && arrived.retryAfterPass)
        let mixed = Report(checked: date, inventory: inventory, gate: .init(gaps: [.holds, .revision(path)]),
                           inStep: [path])
        #expect(mixed.problems.count == 1 && !mixed.retryAfterPass)
        let unrelated = Report(checked: date, inventory: inventory, gate: problems, inStep: ["Writing/Other.lamp"])
        #expect(!unrelated.retryAfterPass && !unrelated.problems.isEmpty)
    }

    @Test func daysAndVisibility() {
        for (day, whole) in [(0, 0), (1, 0), (30, 29), (31, 30)] {
            #expect(Report.progress(Int64(day)) == "\(whole) of 30 days counted.")
        }
        #expect(Report.progress(nil) == "The count hasn’t started.")
        #expect(Report.progress(nil, incomplete: true) == "The day count is unavailable.")
        let empty = Report(checked: date, inventory: .init(folders: [], gaps: []), gate: .init())
        #expect(!empty.isVisible)
        #expect(!empty.needsDailyCheck)
    }

    @Test func everyGapNamesTheProblem() {
        let checks: [(Gate.Gap, String)] = [
            (.account, "sync account"), (.lock, "library was busy"), (.userDatabase, "Mac’s library"),
            (.deletions, "server’s record"), (.holds, "in use"),
            (.clock, "date and time"), (.records, "synced files"), (.workspaces, "writing folders"),
            (.databases, "installed databases"), (.archives, "saved module files"),
            (.writings, "writings on this Mac"), (.moves, "being moved"), (.localLedger, "Mac’s record"),
            (.database("A"), "read an installed module"), (.archive("B"), "saved copy of an installed module"),
            (.revision("C"), "server’s version of “C”"), (.missingModule("D"), "server’s version of “D”"),
            (.ambiguous("e-1f"), "one writing matches a writing folder."), (.folder("f-2e"), "read a writing folder.")
        ]
        for (gap, phrase) in checks { #expect(Report.problem(gap)?.contains(phrase) == true) }
        #expect(Report.problem(Gate.Gap.unrecorded("G")) == nil)
        let gaps: [(Inventory.Report.Gap, String)] = [
            (.deletions, "server’s record"), (.workspaces, "writing folders"), (.writings, "pending moves"),
            (.moduleList, "installed modules"), (.installs(["A", "B"]), "read an installed module"),
            (.folders(["x-3d"]), "identify a writing folder."), (.folders(["x-3d", "y-4c"]), "identify 2 writing folders.")
        ]
        for (gap, phrase) in gaps { #expect(Report.problem(gap).contains(phrase)) }
        // One that has a title goes by it.
        let titled = Report(checked: date, inventory: .init(folders: [folder("f-2e", "Living hope")], gaps: []),
                            gate: .init(gaps: [.folder("f-2e"), .ambiguous("f-2e")]))
        #expect(titled.problems == ["Lamp couldn’t read the folder of “Living hope”.",
                                    "More than one writing matches the folder of “Living hope”."])
    }
}

extension DeletedWritingFoldersTests {
    @Test func contentsNamesAndSizes() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        var manifest = LampSyncLibraryManifest()
        var deletions = LampPersonalDeletionLedger()
        for (index, title) in ["The road to Emmaus", "A quiet morning", ""].enumerated() {
            let id = "entry-\(index)"
            let folder = h.workspace(id)
            deletions.recordDeletion(.devotional, id, at: 90_000)
            if title.isEmpty {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                continue
            }
            for (path, value) in [
                ("draft.md", title), ("context/study.pdf", "Study notes"),
                (".lamp/native-chat-gpt.json", "{}"), (".lamp/revisions/v.json", "{}")
            ] {
                let file = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(value.utf8).write(to: file)
            }
            if index == 0 {
                let path = "Workspaces/Writing/\(folder.lastPathComponent)/Context/Map.pdf"
                manifest = try manifest.recordingWrite(path, revision: "v", replacing: nil, at: 100_000)
            }
        }
        func read() async throws -> Inventory.Report {
            try await h.library.workspaceInventory.report(
                library: h.library, source: SyncHarness.source, manifest: manifest, fileManager: .default
            )
        }
        let stray = Report(checked: date, inventory: try await read(), gate: .init(gaps: [.unrecorded("other")]))
        #expect(stray.unrecorded.count == 3 && stray.isVisible && !stray.needsDailyCheck)
        try await h.library.mergePersonalDeletionLedger(deletions)
        let contents = try await read()
        let days = Dictionary(uniqueKeysWithValues: [Int64(1), 16, 31].enumerated().map {
            (h.workspace("entry-\($0.offset)").lastPathComponent, $0.element)
        })
        let list = Report(checked: date, inventory: contents, gate: .init(days: days))
        try #require(list.deleted.count == 3)
        #expect(list.needsDailyCheck)
        // Only the check of a day can say that a folder could go that day.
        let finished = Report(checked: date, inventory: contents, gate: .init(days: days.mapValues { _ in 31 }))
        #expect(finished.isVisible && finished.needsDailyCheck)
        #expect(Report(checked: date, inventory: contents, gate: .init()).needsDailyCheck)
        let first = try #require(list.deleted.first)
        #expect(first.title == "The road to Emmaus")
        #expect(first.serverOnly == ["Map.pdf"])
        #expect(Report.summary(first.disk)?.hasPrefix("1 source, 1 chat, 1 saved version, 1 other file.") == true)
        #expect(Report.summary(first.manifest) == "1 source. Size unknown.")
        let trouble = Gate.Result(gaps: [.database("Studies.sqlite"), .missingModule("Writing/Notes.lamp")])
        let gap = Report(checked: date, inventory: .init(folders: [first], gaps: []), gate: trouble,
                         names: [LampExactID("Studies"): "Studies"])
        #expect(Report.lines(list.deleted[1]).count == 1)
        #expect(Report.lines(list.deleted[2]) == ["This folder is empty."])
        #expect(gap.isVisible && gap.needsDailyCheck)
        await confirmation(expectedCount: 2) { called in
            let log: LampSyncLog = { _, text, detail in
                called()
                #expect(detail == nil)
                for word in ["Studies", "Notes.lamp", "Emmaus", "Map.pdf", "entry-"] {
                    #expect(!text.contains(word))
                }
            }
            contents.logTotals(log)
            trouble.logTotals(log)
        }
        if let path = ProcessInfo.processInfo.environment["LAMP_WRITING_CAPTURES"] {
            let held = try await self.contents()
            let samples = [("list", list), ("incomplete", gap), ("unrecorded", stray), ("few", sample(few: true, holding: held)),
                           ("many", sample(few: false, holding: held)), ("none", Report(checked: date, inventory: .init(folders: [], gaps: []), gate: .init()))]
            for (name, report) in samples {
                if let only = ProcessInfo.processInfo.environment["LAMP_WRITING_CAPTURE_ONLY"], name != only { continue }
                try capture(report, name: name, at: URL(fileURLWithPath: path, isDirectory: true))
            }
        }
    }

    /// What three folders hold, read as a pass reads them.
    private func contents() async throws -> [Inventory.Contents] {
        let h = try SyncHarness()
        defer { h.tearDown() }
        for (id, sources, versions) in [("one", 3, 6), ("two", 14, 41), ("three", 1, 1)] {
            let files = (1...sources).map { ("context/\($0).pdf", 640_000 * $0) } + [(".lamp/native-chat-gpt.json", 48_000)]
                + (1...versions).map { (".lamp/revisions/\($0).json", 9_000) }
            for (path, size) in files {
                let file = h.workspace(id).appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(count: size).write(to: file)
            }
        }
        let found = try await h.library.workspaceInventory.report(
            library: h.library, source: SyncHarness.source, manifest: .init(), fileManager: .default).folders
        return ["one", "two", "three"].compactMap { id in
            found.first { $0.name == h.workspace(id).lastPathComponent }?.disk
        }
    }

    private func folder(
        _ name: String, _ title: String?, _ kind: Inventory.Kind = .leftover, deleted: Date? = nil,
        holding contents: Inventory.Contents = .init(), serverOnly: [String] = []
    ) -> Inventory.Folder {
        .init(name: name, kind: kind, title: title, disk: contents, manifest: contents, serverOnly: serverOnly,
              offloaded: [], deletedAt: deleted)
    }

    /// Every kind of row there is, or as many as a long-used library can have.
    private func sample(few: Bool, holding contents: [Inventory.Contents] = [.init(), .init(), .init()]) -> Report {
        func ago(_ days: Double) -> Date { date.addingTimeInterval(-days * 86_400) }
        var folders = [
            folder("a", "The road to Emmaus", deleted: ago(41), holding: contents[0]),
            folder("bb", "A quiet morning", deleted: ago(33), holding: contents[1]),
            folder("ccc", "Living hope", deleted: ago(12), holding: contents[0], serverOnly: ["Map.pdf", "Commentary notes.pdf"]),
            folder("dddd", nil, deleted: ago(1), holding: contents[2]),
            folder("eeeee", "Psalm 23", .unrecorded, deleted: ago(200), holding: contents[2]),
            folder("ffffff", "An older draft", .unrecorded, holding: contents[1]),
        ]
        var days: [String: Int64] = ["a": 31, "bb": 31, "ccc": 13, "dddd": 1]
        var earliest = ["ccc": ago(-18), "dddd": ago(-30)]
        if !few {
            for n in 1...24 {
                let name = "more-\(n)"
                folders.append(folder(name, "Study \(n)", deleted: ago(Double(n)), holding: contents[n % 3]))
                (days[name], earliest[name]) = (Int64(n), ago(Double(n - 31)))
            }
        }
        let there = Gate.Server(source: "webdav:https://home.example.org/dav/Lamp", account: "user:a")
        return Report(checked: date, inventory: .init(folders: folders, gaps: []),
                      gate: .init(days: days, waitingElsewhere: ["bb": [there]], earliest: earliest))
    }

    @Test func eachDeletedFolderSaysWhereItIs() throws {
        let report = sample(few: true)
        #expect(report.deleted.map(\.name) == ["a", "bb", "ccc", "dddd"], "The longest deleted first")
        #expect(report.setAside.map(\.name) == ["eeeee"] && report.unrecorded.map(\.name) == ["ffffff"])
        let said = report.deleted.map(report.status)
        #expect(said[0] == ["30 of 30 days counted. Nothing is removed yet."])
        #expect(said[1] == ["30 of 30 days counted.", "Kept for now. This Mac has also used home.example.org "
            + "for sync recently, and this folder’s 30 days there aren’t over."])
        #expect(said[2] == ["12 of 30 days counted. It could go on \(Report.date(date.addingTimeInterval(18 * 86_400))) at the earliest."])
        #expect(Report.serverOnly(report.deleted[2]) == "Only on the server: Map.pdf and Commentary notes.pdf")
        #expect(Report.serverOnly(report.deleted[0]) == nil)
        let long = folder("long", nil, serverOnly: (1...8).map { "\($0).pdf" })
        #expect(Report.serverOnly(long)?.hasSuffix("and 3 more") == true)
        // One set aside alone still shows, and asks for no daily check.
        let alone = Report(checked: date, inventory: .init(folders: report.setAside, gaps: []), gate: .init())
        #expect(alone.isVisible && !alone.needsDailyCheck)
    }

    @Test func serversAreNamedAsAPersonKnowsThem() {
        func name(_ source: String, from here: String? = nil) -> String {
            Report.name(of: .init(source: source, account: "user:a"), from: here)
        }
        #expect(name("webdav:https://home.example.org:5006/dav/Lamp") == "home.example.org")
        #expect(name("webdav:https://home.example.org/", from: "webdav:https://home.example.org/") == "another account on home.example.org")
        #expect(name("folder:/Volumes/Study/Lamp Sync", from: "webdav:https://home.example.org/") == "the folder “Lamp Sync”")
        #expect(name("webdav:") == "another server")
        // Reached with and without an account, it is one place.
        let one = folder("one", "Living hope")
        let there = ["", "user:a"].map { Gate.Server(source: "webdav:https://home.example.org/", account: $0) }
        let report = Report(checked: date, inventory: .init(folders: [one], gaps: []),
                            gate: .init(days: ["one": 31], waitingElsewhere: ["one": there]))
        #expect(report.status(one).last?.contains("has also used home.example.org for sync") == true)
    }

    private func capture(_ report: Report, name: String, at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let dark = scheme == .dark
            let form = Form { DeletedWritingSection(report: report) }
                .formStyle(.grouped).environment(\.colorScheme, scheme)
                .frame(width: 640, height: ["incomplete": 460, "few": 1_180, "many": 4_300, "none": 160][name] ?? 640)
            let host = NSHostingView(rootView: form)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: host.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent(name + (dark ? "-dark.png" : "-light.png")))
        }
    }
}

extension DeletedWritingFoldersTests {
    @Test func installProblemsOnlyWhenTheyCanHideAFolder() {
        let key = String(repeating: "a", count: 64)
        let file = key + ".sqlite"
        func report(_ kind: Inventory.Kind, names: [LampExactID: String] = [:]) -> Report {
            let folder = Inventory.Folder(name: "folder", kind: kind, title: nil, disk: .init(), manifest: .init(),
                                          serverOnly: [], offloaded: [])
            return Report(checked: date, inventory: .init(folders: [folder], gaps: [.installs([file]), .moduleList]),
                          gate: .init(gaps: [.database(file)]), names: names)
        }
        let quiet = report(.owned)
        #expect(!quiet.isVisible && !quiet.needsDailyCheck)
        let hidden = report(.unknown)
        #expect(hidden.isVisible && hidden.needsDailyCheck)
        #expect(hidden.problems == ["Lamp couldn’t read an installed module.", "Lamp couldn’t list the installed modules."])
        let names = [LampExactID(key): "Field notes"]
        #expect(report(.unknown, names: names).problems.first == "Lamp couldn’t read “Field notes”.")
        #expect(Report.problem(Gate.Gap.database(file)) == "Lamp couldn’t read an installed module.")
        #expect(Report.problem(Gate.Gap.archive(key + ".lamp")) == "Lamp couldn’t verify the saved copy of an installed module.")
        #expect(Report.problem(Gate.Gap.database(file), names: names) == "Lamp couldn’t read “Field notes”.")
        #expect(Report.problem(Gate.Gap.archive(key + ".lamp"), names: names) == "Lamp couldn’t verify the saved copy of “Field notes”.")
    }

    @Test func irrelevantCountGapsStayQuiet() {
        let inventory = Inventory.Report(folders: [], gaps: [])
        let gate = Gate.Result(gaps: [.holds, .revision("Writing/a.lamp"), .missingModule("Writing/a.lamp"),
                                      .database("a.sqlite"), .records], days: ["absent": 4])
        let quiet = Report(checked: date, inventory: inventory, gate: gate)
        #expect(!quiet.isVisible && !quiet.needsDailyCheck)
        for problem in [Gate.Gap.workspaces, .userDatabase, .localLedger, .writings, .moves] {
            let hidden = Report(checked: date, inventory: inventory, gate: .init(gaps: [problem]))
            #expect(hidden.isVisible && hidden.needsDailyCheck)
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
        #expect(c.writingFolders == nil)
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
        try #require(h.controller.writingFolders?.needsDailyCheck == true)
        try FileManager.default.removeItem(at: h.workspace("gone"))
        try #require(await h.controller.sync(library: h.library))
        #expect(h.controller.writingFolders == nil)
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
            let folder = h.workspace("gone").lastPathComponent
            try #require(c.writingFolders?.days[folder] == 0)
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
            #expect(c.writingFolders?.days[folder] == 0)
        }
    }

    enum DestinationEdit: CaseIterable { case provider, address, writingFiles, anonymousPassword }

    @Test(arguments: DestinationEdit.allCases)
    func deletedWritingForgetReport(change: DestinationEdit) async throws {
        let h = try SyncHarness(username: "", password: nil)
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        let c = try #require(h.controller)
        try #require(c.writingFolders != nil)
        switch change {
        case .provider: c.provider = .off
        case .address: c.endpoint = "https://elsewhere.invalid/"
        case .writingFiles: c.syncsWorkspaceFiles = false
        case .anonymousPassword: try #require(c.updateWebDAVPassword(SyncHarness.password))
        }
        #expect(c.writingFolders == nil)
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
               keys == [.isRegularFileKey], visits.next() == 2 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    @Test func deletedWritingCancellationKeepsLastCheck() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["gone"])
        let files = CancelInventory()
        let c = relaunched(h, files: files)
        c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        try #require(await c.sync(library: h.library))
        let first = try #require(c.writingFolders)
        c.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
        let cancelled = Task {
            let committed = await c.sync(library: h.library)
            return committed && Task.isCancelled
        }
        try #require(await cancelled.value)
        #expect(c.writingFolders?.checked == first.checked)
        #expect(c.writingFolders?.deleted == first.deleted)
        #expect(c.writingFolders?.problems.isEmpty == true)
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
        let ran = await h.controller.sync(library: h.library)
        last.release()
        await waiting.value
        try #require(ran)
        // Held through the pass, it is in use, and nobody's leftover.
        let folder = h.workspace(id).lastPathComponent
        #expect(h.controller.writingFolders?.days[folder] == nil)
        #expect(h.controller.writingFolders?.deleted.contains { $0.name == folder } != true)
        try #require(await h.controller.sync(library: h.library))
        let report = try #require(h.controller.writingFolders)
        #expect(report.deleted.map(\.name) == [folder])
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
        let report = try #require(h.controller.writingFolders)
        #expect(report.days[h.workspace("idle").lastPathComponent] == 0)
        for id in ["reply", "approval", "remote"] {
            #expect(report.days[h.workspace(id).lastPathComponent] == nil, "Counted \(id)")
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
