import AppKit
import Combine
import SwiftUI
import Testing
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
@testable import LampBibleMac

extension LibrarySyncControllerPassTests {
    private func deletedFolders(_ h: SyncHarness, ids: [String]) async throws {
        var ledger = LampPersonalDeletionLedger()
        for id in ids {
            ledger.recordDeletion(.devotional, id, at: 90_000)
            let folder = h.workspace(id).appendingPathComponent(".lamp")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("sync-files.json"))
        }
        try await h.library.mergePersonalDeletionLedger(ledger)
        // Publish the deletion history and create this Mac’s file records.
        // The first pass on a new server cannot yet read either.
        try #require(await h.controller.sync(library: h.library))
    }

    @Test func deletedWritingReadsHoldsWhenAsked() throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let unknown = h.workspace("unknown-at-read")
        let reader = WritingActivity.reader()
        KeptAgentChats.beginTurn(in: unknown)
        defer { KeptAgentChats.endTurn(in: unknown) }
        #expect(reader() == nil)
        let during = WritingActivity.reader()
        WritingActivity.identify(unknown, as: "unknown-at-read")
        #expect(during()?.contains("unknown-at-read") == true)
    }

    @Test(arguments: [false, true], [false, true])
    func deletedWritingDownload(fails: Bool, existing: Bool) async throws {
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
            let gets = Counter()
            h.server.onRequest { request in
                guard request.path == path, request.method == .get || request.method == .streamedGet else { return }
                _ = gets.next()
                if fails { throw URLError(.networkConnectionLost) }
            }
            try #require(await c.syncRemoteChangesIfAny(library: h.library))
            try #require(gets.next() > 1)
            let report = try #require(c.writingFolders)
            #expect(report.days[folder] == 0)
            #expect(c.tookInLastPass.contains(path) == !fails)
            if fails {
                #expect(report.problems == ["Lamp couldn’t download “My Writing”. Check your connection and try syncing again."])
                #expect(c.statusMessage?.contains(path) == false)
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
        let watch = WritingChatTurns.watch(writingID: "watch")
        WritingChatTurns.bar(["bar"])
        WritingChatAsked.ids.insert("notice")
        WritingPaneVisibility.register(PaneVisibility(), writingID: "pane", token: "held")
        for id in ["preparing", "queue", "terminal"] { WritingActivity.identify(h.workspace(id), as: id) }
        KeptAgentChats.beginTurn(in: h.workspace("preparing"))
        let terminal = UUID()
        AgentTerminalHolds.shared.begin(terminal, in: h.workspace("terminal"))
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
        let reader = WritingActivity.reader()
        WritingChatTurns.bar(["late"])
        #expect(reader()?.contains("late") == true)
        try #require(await h.controller.sync(library: h.library))
        let report = try #require(h.controller.writingFolders)
        #expect(report.problems.isEmpty)
        #expect(report.days[h.workspace("free").lastPathComponent] == 0)
        for id in ids.dropLast() {
            #expect(report.days[h.workspace(id).lastPathComponent] == nil, "Counted \(id)")
        }
    }

    @Test func deletedWritingDailyAttempt() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        try await deletedFolders(h, ids: ["free"])
        let unknown = h.workspace("unidentified")
        KeptAgentChats.beginTurn(in: unknown)
        defer { KeptAgentChats.endTurn(in: unknown) }
        func controller() -> LibrarySyncController {
            let c = LibrarySyncController(defaults: h.defaults, passwords: h.passwords.seam,
                makeWebDAVStore: { h.server.store(at: $0, credentials: $1) })
            c.remoteCheckQuiet = -1
            c.checkTime = { Date(timeIntervalSince1970: Double(LampLibrary.nowMilliseconds()) / 1000) }
            return c
        }
        h.defaults.set(true, forKey: "sync.automatic")
        var c = controller()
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
            c = controller()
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
            c = controller()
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

    // Exercise the registration itself through the real pass above. Check
    // the call sites too, without opening a window or pairing a phone.
    @Test func registersWorkThatCanOutliveAnEditor() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library")
        let calls = [
            ("AgentRemoteHost", "init(chat:", "activity = WritingActivity([id])"),
            ("AgentRemoteHost", "func startChat(", "newChat.writingID.map { WritingActivity"),
            ("AgentRemoteHost", "func model(for chat:", "WritingActivity.identify(workspace, as: id)"),
            ("DevotionalAgentWorkspaceView", "func prepareWorkspace(", "WritingActivity.identify(workspace, as: devotionalID)"),
            ("DevotionalAgentWorkspaceView", "func addContextFiles(_ urls:", "WritingActivity([devotionalID])"),
            ("DevotionalEditorView", "static func open(", "id.map { WritingActivity"),
            ("DevotionalEditorView", "func saveNow(", "WritingActivity([identifier])"),
            ("DevotionalEditorView", "func saveEditsAsCopy(", "WritingActivity([originalID, copyID])"),
            ("DevotionalsAndQuizzesView", "func choose(_ chosen:", "openingWriting = chosen.map"),
            ("LibraryModel", "func applyWritingImport(", "WritingActivity(pending.plan.items"),
            ("LibraryModel", "func startWriting(", "WritingActivity([id])"),
            ("LibraryModel", "func saveHeldWriting(", "WritingActivity([devotional.id])"),
            ("LibraryModel", "func savingPersonalDevotional(", "WritingActivity([devotional.id])"),
            ("NativeAgentChatView", "static var busyWritingFolders:", "model.isRunning"),
            ("NativeAgentChatView", "static var busyWritingFolders:", "!model.pendingApprovals.isEmpty")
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
        let failed = Report(checked: date, inventory: inventory, gate: problems,
                            failures: [path + ": offline", "Other: error"])
        #expect(failed.problems == ["Lamp couldn’t download “Notes”. Check your connection and try syncing again."])
        #expect(failed.reportedFailures == [path + ": offline"] && !failed.retryAfterDownload)
        let missing = Report(checked: date, inventory: inventory, gate: problems)
        #expect(missing.problems == ["Lamp couldn’t find a local copy of “Notes”."])
        #expect(!missing.retryAfterDownload)
        let known = Report(checked: date, inventory: inventory, gate: problems, names: [LampExactID("Notes"): "Field notes"])
        #expect(known.problems == ["Lamp couldn’t find a local copy of “Field notes”."])
        let arrived = Report(checked: date, inventory: inventory, gate: problems, broughtDown: [path])
        #expect(arrived.problems.isEmpty && arrived.retryAfterDownload)
        let mixed = Report(checked: date, inventory: inventory, gate: .init(gaps: [.holds, .revision(path)]),
                           broughtDown: [path])
        #expect(mixed.problems.count == 1 && !mixed.retryAfterDownload)
        let unrelated = Report(checked: date, inventory: inventory, gate: problems, broughtDown: ["Writing/Other.lamp"])
        #expect(!unrelated.retryAfterDownload && !unrelated.problems.isEmpty)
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
        let interrupted = Report(checked: date, inventory: nil, gate: nil)
        #expect(interrupted.isVisible && interrupted.needsDailyCheck)
        #expect(interrupted.problems.count == 1)
    }

    @Test func everyGapNamesTheProblem() {
        let checks: [(Gate.Gap, String)] = [
            (.account, "sync account"), (.lock, "library was busy"), (.userDatabase, "Mac’s library"),
            (.deletions, "server’s record"), (.holds, "in use"), (.openWritings, "are open"),
            (.clock, "date and time"), (.records, "synced files"), (.workspaces, "writing folders"),
            (.databases, "installed databases"), (.archives, "saved module files"),
            (.writings, "writings on this Mac"), (.moves, "being moved"), (.localLedger, "Mac’s record"),
            (.database("A"), "database “A”"), (.archive("B"), "saved module “B”"),
            (.revision("C"), "“C” matches"), (.missingModule("D"), "local copy of “D”"),
            (.ambiguous("E"), "one writing matches the folder “E”"), (.folder("F"), "read the folder “F”")
        ]
        for (gap, phrase) in checks { #expect(Report.problem(gap)?.contains(phrase) == true) }
        #expect(Report.problem(Gate.Gap.unrecorded("G")) == nil)
        let gaps: [(Inventory.Report.Gap, String)] = [
            (.deletions, "server’s record"), (.workspaces, "writing folders"), (.writings, "pending moves"),
            (.moduleList, "installed modules"), (.installs(["A", "B"]), "installed files: A, B"),
            (.folders(["X", "Y"]), "folders: X, Y")
        ]
        for (gap, phrase) in gaps { #expect(Report.problem(gap).contains(phrase)) }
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
        let finished = Report(checked: date, inventory: contents, gate: .init(days: days.mapValues { _ in 31 }))
        #expect(finished.isVisible && !finished.needsDailyCheck)
        #expect(Report(checked: date, inventory: contents, gate: .init()).needsDailyCheck)
        let first = try #require(list.deleted.first)
        #expect(first.title == "The road to Emmaus")
        #expect(first.serverOnly == ["Map.pdf"])
        #expect(Report.summary(first.disk)?.hasPrefix("1 source, 1 chat, 1 saved version, 1 other file.") == true)
        #expect(Report.summary(first.manifest) == "1 source. Size unknown.")
        let trouble = Gate.Result(gaps: [.database("Studies.sqlite"), .missingModule("Writing/Notes.lamp")])
        let gap = Report(checked: date, inventory: .init(folders: [first], gaps: []), gate: trouble)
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
            for (name, report) in [("list", list), ("incomplete", gap), ("unrecorded", stray)] {
                try capture(report, name: name, at: URL(fileURLWithPath: path, isDirectory: true))
            }
        }
    }

    private func capture(_ report: Report, name: String, at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let dark = scheme == .dark
            let form = Form { DeletedWritingSection(report: report) }
                .formStyle(.grouped).environment(\.colorScheme, scheme)
                .frame(width: 640, height: name == "incomplete" ? 390 : 560)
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
    @Test func deletedWritingNoFoldersNoDailyPass() async throws {
        let h = try SyncHarness()
        defer { h.tearDown() }
        let c = try #require(h.controller)
        c.remoteCheckQuiet = -1
        h.defaults.set(true, forKey: "sync.automatic")
        let unknown = h.workspace("busy-without-id")
        KeptAgentChats.beginTurn(in: unknown)
        defer { KeptAgentChats.endTurn(in: unknown) }
        c.checkTime = { Date(timeIntervalSince1970: 100 * 86_400) }
        try #require(await c.sync(library: h.library))
        #expect(c.writingFolders == nil)
        c.checkTime = { Date(timeIntervalSince1970: 101 * 86_400) }
        #expect(await c.syncRemoteChangesIfAny(library: h.library) == false)
    }

}
