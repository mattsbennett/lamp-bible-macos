import Foundation
import LampModuleKit
import Testing

@testable import LampBibleMacSupport

/// The rule for putting a writing's sources back on the server once the
/// writing has been left alone.
///
/// Stated without a file system on purpose. The sweep that will call this runs
/// unattended and deletes the only local copy of a file, so the rule deciding
/// *which* files is the part worth pinning sentence by sentence; reading the
/// dates off disk and carrying the answer out are tested separately.
struct WorkspaceSourceOffloadTests {
    private typealias Workspace = WorkspaceSourceOffload.Workspace
    private typealias Candidate = WorkspaceSourceOffload.Candidate

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func idle(
        _ writingID: String,
        days: Double,
        sources: [String],
        onTheServer: Set<String>? = nil
    ) -> Workspace {
        Workspace(
            writingID: writingID,
            lastActivity: now.addingTimeInterval(-days * 24 * 60 * 60),
            sources: sources,
            onTheServer: onTheServer ?? Set(sources)
        )
    }

    @Test func nothingIsOffloadedWhenTheSettingIsNever() {
        let workspaces = [Self.idle("a", days: 365, sources: ["big.pdf", "notes/other.pdf"])]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .never, heldBy: [], now: Self.now
            ).isEmpty,
            """
            Never has to mean never. It is the default, so a reader who has not \
            chosen must not find their sources gone.
            """
        )
    }

    @Test func anOpenWritingIsNeverOffloaded() {
        let workspaces = [Self.idle("a", days: 4_000, sources: ["big.pdf"])]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .oneMonth, heldBy: ["a"], now: Self.now
            ).isEmpty,
            """
            An open editor is a writing being worked on now, whatever its saved \
            date says, and its agent pane is inside it — so a chat or a Terminal \
            turn mid-flight is held by the same check.
            """
        )
    }

    @Test func aWritingWhoseActivityIsUnknownIsKept() {
        let workspaces = [
            Workspace(
                writingID: "a", lastActivity: nil,
                sources: ["big.pdf"], onTheServer: ["big.pdf"]
            )
        ]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .oneMonth, heldBy: [], now: Self.now
            ).isEmpty,
            """
            The answer to not knowing is to keep. Keeping a source too long \
            costs disk; taking one too early costs a fetch the reader did not ask \
            for, and may cost it on a connection they do not have.
            """
        )
    }

    @Test func aSourceTheServerHasNotTakenIsLeftWhileItsNeighboursGo() {
        let workspaces = [
            Self.idle(
                "a", days: 200,
                sources: ["taken.pdf", "pending.pdf"],
                onTheServer: ["taken.pdf"]
            )
        ]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .oneMonth, heldBy: [], now: Self.now
            ) == [Candidate(writingID: "a", relativePath: "taken.pdf")],
            """
            Offloading deletes the only local copy, so a source the server has \
            not confirmed would simply be gone. One pending file must not hold \
            back the rest of the workspace either.
            """
        )
    }

    @Test func inactivityIsStrictlyLongerThanTheSetting() {
        let exactly = Workspace(
            writingID: "a",
            lastActivity: Self.now.addingTimeInterval(-30 * 24 * 60 * 60),
            sources: ["big.pdf"], onTheServer: ["big.pdf"]
        )
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: [exactly], after: .oneMonth, heldBy: [], now: Self.now
            ).isEmpty,
            "A writing left alone for exactly a month has not yet passed “after one month”."
        )

        let aSecondMore = Workspace(
            writingID: "a",
            lastActivity: Self.now.addingTimeInterval(-30 * 24 * 60 * 60 - 1),
            sources: ["big.pdf"], onTheServer: ["big.pdf"]
        )
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: [aSecondMore], after: .oneMonth, heldBy: [], now: Self.now
            ) == [Candidate(writingID: "a", relativePath: "big.pdf")]
        )
    }

    @Test func candidatesComeBackInOneOrder() {
        let workspaces = [
            Self.idle("b", days: 200, sources: ["second.pdf", "first.pdf"]),
            Self.idle("a", days: 200, sources: ["only.pdf"]),
        ]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .oneMonth, heldBy: [], now: Self.now
            ) == [
                Candidate(writingID: "a", relativePath: "only.pdf"),
                Candidate(writingID: "b", relativePath: "first.pdf"),
                Candidate(writingID: "b", relativePath: "second.pdf"),
            ],
            """
            One order, so a batch that fails half way through fails the same way \
            twice — and so a reader watching the space come back sees the same \
            work each time rather than a shuffle.
            """
        )
    }

    @Test func aWorkspaceWithNoSourcesContributesNothing() {
        let workspaces = [
            Self.idle("a", days: 400, sources: []),
            Self.idle("b", days: 400, sources: ["big.pdf"]),
        ]
        #expect(
            WorkspaceSourceOffload.offloadable(
                from: workspaces, after: .oneMonth, heldBy: [], now: Self.now
            ) == [Candidate(writingID: "b", relativePath: "big.pdf")],
            "A workspace whose sources have all gone already is simply done, not an error."
        )
    }

    /// The setting is this Mac's own, and has to survive a build that has
    /// never heard of what was saved.
    @Test func anUnknownChoiceReadsAsNever() {
        let defaults = UserDefaults(suiteName: "WorkspaceSourceOffloadTests.unknown")!
        defaults.removePersistentDomain(forName: "WorkspaceSourceOffloadTests.unknown")
        #expect(WorkspaceSourceOffload.After.chosen(in: defaults) == .never)

        defaults.set("everyFortnight", forKey: WorkspaceSourceOffload.After.settingKey)
        #expect(
            WorkspaceSourceOffload.After.chosen(in: defaults) == .never,
            """
            A newer build's choice read by an older one must fall back to the \
            setting that does nothing, not to the first case in the list.
            """
        )

        defaults.set("sixMonths", forKey: WorkspaceSourceOffload.After.settingKey)
        #expect(WorkspaceSourceOffload.After.chosen(in: defaults) == .sixMonths)
        defaults.removePersistentDomain(forName: "WorkspaceSourceOffloadTests.unknown")
    }

    /// Changing the stored spelling orphans every Mac's saved choice, and
    /// adding this key to the synced settings would push one Mac's disk
    /// policy onto another.
    /// A look at the server goes stale, and belongs to one server.
    ///
    /// The pane's Offload has no pass behind it, so it acts on the last
    /// one's look. While sync is on a pass runs every few minutes and the
    /// lifetime is never reached; it bites where it should — sync turned
    /// off, or a Mac that synced once days ago. And a look at one server
    /// answers for no other: Offload would otherwise delete against the old
    /// folder while Download fetched from the new.
    @Test func alookAtTheServerIsOnlyGoodForSoLongAndForOneServer() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let observation = ServerObservation(
            source: "webdav:example", members: ["a"], at: at
        )
        #expect(observation.answers(for: "webdav:example", now: at))
        #expect(
            !observation.answers(
                for: "webdav:example", now: at.addingTimeInterval(ServerObservation.lifetime)
            ),
            "a quarter of an hour on, it is a memory again rather than a look"
        )
        #expect(
            !observation.answers(for: "folder:/Volumes/Other", now: at),
            "and it never answered for a server it did not look at"
        )
    }

    @Test func eachOffloadedPathIsSplitOncePerRefresh() {
        let folders = (0..<40).map {
            WorkspaceSourceOffload.DiskEntry(name: "notes\($0)", isDirectory: true, byteCount: nil)
        }
        var splits = 0
        let rows = WorkspaceSourceOffload.rows(
            onDisk: folders, notHere: ["notes1/\u{FF9E}map.pdf": .offloaded, "notes2": .wanted],
            leaving: [], obstructed: [], unreadable: [], unaccounted: [],
            firstComponent: { path in
                splits += 1
                return LampPath.components(path).first
            }
        )
        #expect(splits == 2)
        #expect(rows.filter { $0.state == .folder(holdsSourcesNotHere: true) }.count == 2)
    }

    /// The Context list is a table over two inputs — what the reader did,
    /// and what is on disk — and nothing else. Every row state, enumerated.
    @Test(arguments: ["inside.pdf", "\u{FF9E}inside.pdf", "\u{1F3FB}inside.pdf"])
    func everyRowComesFromWhatWasDoneAndWhatIsHere(_ child: String) {
        typealias Entry = WorkspaceSourceOffload.DiskEntry
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [
                Entry(name: "here.pdf", isDirectory: false, byteCount: 10),
                Entry(name: "empty", isDirectory: true, byteCount: nil),
                Entry(name: "notes", isDirectory: true, byteCount: nil),
                // An act on a file that is here says nothing: the file is.
                Entry(name: "back again.pdf", isDirectory: false, byteCount: 20),
            ],
            notHere: [
                "away.pdf": .offloaded,
                "coming.pdf": .wanted,
                "notes/" + child: .offloaded,
            ]
        )
        #expect(rows == [
            SourceRow(relativePath: "away.pdf", state: .onTheServer),
            SourceRow(relativePath: "back again.pdf", state: .here, byteCount: 20),
            SourceRow(relativePath: "coming.pdf", state: .comingBack),
            SourceRow(relativePath: "empty", state: .folder(holdsSourcesNotHere: false)),
            SourceRow(relativePath: "here.pdf", state: .here, byteCount: 10),
            SourceRow(relativePath: "notes", state: .folder(holdsSourcesNotHere: true)),
            SourceRow(relativePath: "notes/" + child, state: .onTheServer),
        ])
        #expect(
            rows.filter(\.removalWaitsForDownload).map(\.relativePath)
                == ["away.pdf", "coming.pdf", "notes", "notes/" + child],
            """
            Remove asks first exactly where it would delete something with no \
            copy on this Mac — including a folder that looks empty but holds \
            sources only on the server.
            """
        )
    }

    /// A name macOS hands back decomposed is the same source as the ledger's
    /// composed key, not a second row.
    @Test func adecomposedNameIsOneRow() {
        let composed = "Grégoire.pdf"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        // Equal as Swift strings, which compare by canonical equivalence —
        // but not as the bytes a file system or a server path holds.
        #expect(Array(composed.unicodeScalars) != Array(decomposed.unicodeScalars))
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [.init(name: decomposed, isDirectory: false, byteCount: 1)],
            notHere: [composed: .offloaded]
        )
        #expect(rows.count == 1, "drawn once, as itself, not again as “On the server”")
        #expect(rows.first?.state == .here)
    }

    /// A link at an offloaded path is not the source being here.
    ///
    /// The withholding already said so; the row did not, and hid Download
    /// while telling the agent the source was local.
    @Test func alinkAtAnOffloadedPathLeavesItOnTheServer() {
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [.init(name: "history.pdf", isDirectory: false, byteCount: 0, isRegularFile: false)],
            notHere: ["history.pdf": .offloaded]
        )
        #expect(rows == [SourceRow(relativePath: "history.pdf", state: .onTheServer)])
    }

    /// A look at the server taken as one account answers for no other, even
    /// at the same address: another account can be another set of files.
    @Test func alookAnswersOnlyForTheAccountThatTookIt() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let observation = ServerObservation(
            source: "webdav:example", account: "alice", members: [], at: at
        )
        #expect(observation.answers(for: "webdav:example", account: "alice", now: at))
        #expect(!observation.answers(for: "webdav:example", account: "bob", now: at))
    }

    /// The leaving state draws as a file here, going after the next sync —
    /// not as gone, and not as removable without a copy here.
    @Test func arequestedOffloadIsAfileStillHere() {
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [.init(name: "history.pdf", isDirectory: false, byteCount: 3)],
            notHere: [:],
            leaving: ["history.pdf"]
        )
        #expect(rows == [SourceRow(relativePath: "history.pdf", state: .leaving, byteCount: 3)])
        #expect(rows.first?.isHere == true)
        #expect(rows.first?.removalWaitsForDownload == false)
    }

    @Test func theSettingIsThisMacsOwn() {
        #expect(WorkspaceSourceOffload.After.settingKey == "writing.sources.offloadAfter")
        #expect(
            !LampPortableSettingsCodec.syncedKeys.contains(
                WorkspaceSourceOffload.After.settingKey
            ),
            """
            A desktop with room to spare should not inherit a laptop's policy. \
            The reader's chat retention is per-Mac for the same reason.
            """
        )
    }
}

/// Reading the policy's inputs off a real workspace.
///
/// The clock is the part worth proving against files rather than in the
/// abstract: the obvious answer — the newest modification date in the
/// workspace tree — is wrong in a way that only shows up on disk, because the
/// act of offloading writes into the very tree it reads.
struct WorkspaceSourceOffloadGatheringTests {
    private static let writingID = "personal-devotionals:A1B2C3"

    private struct Fixture {
        let library: URL
        let workspace: URL
        let context: URL
    }

    private static func makeWorkspace() throws -> Fixture {
        let library = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("offload-gather-\(UUID().uuidString)", isDirectory: true)
        let folder = LampWritingWorkspaceLayout.directoryName(for: writingID)
        let workspace = library
            .appendingPathComponent("AgentWorkspaces", isDirectory: true)
            .appendingPathComponent("Writing", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
        let context = workspace.appendingPathComponent("context", isDirectory: true)
        try FileManager.default.createDirectory(
            at: context, withIntermediateDirectories: true
        )
        return Fixture(library: library, workspace: workspace, context: context)
    }

    private static func write(
        _ text: String, to url: URL, modified: Date
    ) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: modified], ofItemAtPath: url.path
        )
    }

    /// Records `names` as having been here since long ago: synced by an
    /// earlier pass, and present since the epoch.
    private static func settle(_ names: [String], in workspace: URL) async throws {
        var ledger = await WorkspaceFileLedger.load(in: workspace)
        var synced = ledger.synced ?? [:]
        for name in names {
            let key = WorkspaceFileLedger.contextKey(name)
            synced[key] = 0
            ledger.arrivedAt[key] = 0
        }
        ledger.synced = synced
        try await ledger.save(in: workspace)
    }

    /// A workspace holding one recorded source, gathered against a given
    /// listing. `seen` is the revision the pass's listing showed for that
    /// source, or nil for a listing that did not show it at all.
    private static func gathered(
        recorded: String, seen: String?
    ) async throws -> WorkspaceSourceOffload.Workspace {
        let fixture = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }
        try write("%PDF", to: fixture.context.appendingPathComponent("big.pdf"), modified: Date())

        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: fixture.workspace.lastPathComponent, relativePath: "big.pdf"
        )
        let source = "webdav:example"
        var records = LampSyncFileRecords()
        records.recordUpload(path, in: source, digest: "d", revision: recorded)
        records.confirmRecorded([path: recorded], in: source)
        try records.save(toLibraryAt: fixture.library)

        // Present for a long time, as the sources the sweep is for are: with
        // no history a source counts as new here, is never a candidate, and
        // every "is not offloaded" below would pass for the wrong reason.
        try await Self.settle(["big.pdf"], in: fixture.workspace)

        let workspaces = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: fixture.library,
            writings: [(writingID, Date())],
            observation: ServerObservation(
                source: source,
                members: [path]
            )
        )
        return workspaces[0]
    }

    @Test func theWritingsOwnDateAndItsDocumentsAndItsChatAllCount() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }

        let saved = Date(timeIntervalSince1970: 1_700_000_000)
        let outlineDate = saved.addingTimeInterval(3_600)

        try Self.write(
            "# Outline", to: fixture.workspace.appendingPathComponent("outline.md"),
            modified: outlineDate
        )

        let fromDocuments = await WorkspaceSourceOffload.lastActivity(
            ofWorkspaceAt: fixture.workspace, writingSaved: saved
        )
        #expect(
            fromDocuments == outlineDate,
            """
            An outline edit does not move the writing's saved date, so the \
            documents have to be read too, or a writing worked on all week \
            through its notes would read as idle.
            """
        )

        let spokenAt = outlineDate.addingTimeInterval(3_600)
        let turn = UUID()
        let said = "What did Irenaeus say about this?"
        let transcript = AgentChatTranscript(
            conversationID: UUID(), sessionID: "s", sessionInstallID: "i",
            messages: [
                AgentChatTranscript.Message(role: .user, text: said, date: spokenAt)
            ],
            events: [
                AgentChatTranscript.Event(
                    turn: turn, date: spokenAt,
                    kind: AgentChatTranscript.Event.said, role: .user, text: said
                )
            ]
        )
        try AgentChatTranscriptStore.save(
            transcript, providerID: "claude", in: fixture.workspace
        )

        let withChat = await WorkspaceSourceOffload.lastActivity(
            ofWorkspaceAt: fixture.workspace, writingSaved: saved
        )
        #expect(
            withChat == spokenAt,
            """
            Research that never touched the draft is still work on this \
            writing, and a message is dated by the reader's act.
            """
        )
    }

    /// The trap the clock is built to avoid.
    @Test func writingTheLedgerDoesNotLookLikeActivity() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }

        let saved = Date(timeIntervalSince1970: 1_700_000_000)
        try Self.write(
            "# Outline", to: fixture.workspace.appendingPathComponent("outline.md"),
            modified: saved
        )
        let before = await WorkspaceSourceOffload.lastActivity(
            ofWorkspaceAt: fixture.workspace, writingSaved: saved
        )

        // What an offload does: note it in the ledger, which lands inside the
        // workspace under `.lamp/`.
        var ledger = await WorkspaceFileLedger.load(in: fixture.workspace)
        await ledger.noteOffloaded(WorkspaceFileLedger.contextKey("big.pdf"))
        try await ledger.save(in: fixture.workspace)

        let after = await WorkspaceSourceOffload.lastActivity(
            ofWorkspaceAt: fixture.workspace, writingSaved: saved
        )
        #expect(
            after == before,
            """
            If the clock were the newest modification date in the workspace \
            tree, the offload would refresh the very date that triggered it and \
            the sweep could never run twice. The ledger, the transcripts' own \
            file dates, a sync pass and an opening of the pane all write in \
            here; none of them may read as the reader working.
            """
        )
    }

    @Test func aSourceOnDiskIsFoundAndAnOffloadedOneIsNot() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }

        try Self.write(
            "%PDF", to: fixture.context.appendingPathComponent("here.pdf"),
            modified: Date()
        )
        let nested = fixture.context.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Self.write(
            "%PDF", to: nested.appendingPathComponent("deeper.pdf"), modified: Date()
        )

        try Self.write(
            "%PDF", to: fixture.context.appendingPathComponent("a-first.pdf"),
            modified: Date()
        )

        let found = await WorkspaceSourceOffload.contextRelativePaths(in: fixture.workspace)
        #expect(
            found == ["a-first.pdf", "here.pdf", "notes/deeper.pdf"],
            """
            Paths are relative to the context directory, which is what a member \
            path and a ledger key are built from, and nested sources count.
            """
        )

        try FileManager.default.removeItem(
            at: fixture.context.appendingPathComponent("here.pdf")
        )
        let afterOffload = await WorkspaceSourceOffload.contextRelativePaths(
            in: fixture.workspace
        )
        #expect(
            afterOffload == ["a-first.pdf", "notes/deeper.pdf"],
            "An offloaded source has no file, so it is simply not a candidate again."
        )
    }

    @Test func asourceTheListingAgreesWithMayGo() async throws {
        let fixture = try await Self.gathered(recorded: "\"r1\"", seen: "\"r1\"")
        #expect(fixture.onTheServer == ["big.pdf"])
    }

    /// A source that has just arrived is left alone, however it came.
    ///
    /// None of the writing's activity clocks moves when a source is attached
    /// — no draft is saved, nothing is said, no document changes. So a PDF
    /// attached to a six-month-old writing, in preparation for working on
    /// it, was uploaded on the next pass, listed on the one after, and
    /// offloaded by the sweep after that. No review round found it; the
    /// grace moving onto arrival closed it, which is how the rule was known
    /// to be the right one.
    @Test func asourceAttachedToAnOldWritingIsNotTakenStraightBack() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }
        try Self.write("%PDF", to: fixture.context.appendingPathComponent("old.pdf"), modified: Date())
        try Self.write("%PDF", to: fixture.context.appendingPathComponent("new.pdf"), modified: Date())

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var ledger = await WorkspaceFileLedger.load(in: fixture.workspace)
        ledger.synced = [
            WorkspaceFileLedger.contextKey("old.pdf"): 0,
            WorkspaceFileLedger.contextKey("new.pdf"): 0,
        ]
        ledger.arrivedAt[WorkspaceFileLedger.contextKey("old.pdf")] = 0
        // Attached yesterday.
        ledger.arrivedAt[WorkspaceFileLedger.contextKey("new.pdf")] =
            WorkspaceFileLedger.milliseconds(now.addingTimeInterval(-24 * 60 * 60))
        try await ledger.save(in: fixture.workspace)

        let workspaces = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: fixture.library,
            writings: [(Self.writingID, Date(timeIntervalSince1970: 0))],
            observation: ServerObservation(source: "webdav:example", members: []),
            now: now
        )
        #expect(
            workspaces.first?.sources == ["old.pdf"],
            "the one here for years is a candidate; the one attached yesterday is not"
        )
    }

    /// A source not yet seen by any pass is new here too: it has landed, and
    /// the gather that would stamp when has not run.
    @Test func asourceNoPassHasRecordedIsNewHere() async throws {
        let ledger = WorkspaceFileLedger()
        #expect(
            ledger.isNewHere(
                WorkspaceFileLedger.contextKey("just landed.pdf"),
                now: Date(), grace: WorkspaceSourceOffload.arrivalGrace
            ),
            """
            Otherwise the sweep straight after the pass that installed a \
            download could take the file that pass had just brought.
            """
        )
    }

    /// The listing is not enough once the server has stopped counting the
    /// source: another device may have removed and reaped it after the
    /// gather looked.
    @Test func asourceTheClosingManifestDropsIsNotOffloaded() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }
        try Self.write("%PDF", to: fixture.context.appendingPathComponent("big.pdf"), modified: Date())
        let path = try LampWritingWorkspaceLayout.contextPath(
            folder: fixture.workspace.lastPathComponent, relativePath: "big.pdf"
        )
        var records = LampSyncFileRecords()
        records.recordUpload(path, in: "webdav:example", digest: "d", revision: "\"r1\"")
        records.confirmRecorded([path: "\"r1\""], in: "webdav:example")
        try records.save(toLibraryAt: fixture.library)
        try await Self.settle(["big.pdf"], in: fixture.workspace)

        let workspaces = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: fixture.library,
            writings: [(Self.writingID, Date())],
            observation: ServerObservation(
                source: "webdav:example", members: []
            )
        )
        #expect(workspaces.first?.onTheServer.isEmpty == true)
    }

    /// Two writings whose ids differ only in Unicode form are two
    /// workspaces, each judged by its own date and offloaded in its own
    /// folder. Swift calls the ids one string; the folders are named from the
    /// bytes, and re-deriving a folder from an id sent one writing's
    /// candidates into the other's.
    @Test func idsThatDifferOnlyInUnicodeFormAreTwoWorkspaces() async throws {
        let composed = "personal-devotionals:\u{00E9}"
        let decomposed = "personal-devotionals:e\u{0301}"
        #expect(composed == decomposed)
        let library = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("offload-bytes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        var folders: [URL] = []
        for id in [composed, decomposed] {
            let folder = library
                .appendingPathComponent("AgentWorkspaces/Writing", isDirectory: true)
                .appendingPathComponent(LampWritingWorkspaceLayout.directoryName(for: id), isDirectory: true)
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("context"), withIntermediateDirectories: true
            )
            folders.append(folder)
        }
        #expect(folders[0] != folders[1], "two folders")

        let old = Date(timeIntervalSince1970: 0)
        let recent = Date()
        let workspaces = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: library,
            writings: [(composed, old), (decomposed, recent)],
            observation: ServerObservation(source: "webdav:example", members: [])
        )
        #expect(workspaces.count == 2)
        for workspace in workspaces {
            // By folder name: the gatherer's paths are under /private/var and
            // these under /var, the same place spelled two ways.
            let expected = workspace.folder?.lastPathComponent == folders[0].lastPathComponent
                ? old : recent
            #expect(
                workspace.lastActivity == expected,
                "each folder carries its own writing's date"
            )
        }
    }

    /// Anonymous requests and signed-in ones are different accounts, even
    /// signed in with no username.
    /// The lock admits a pass only at its server and as its account; a lock
    /// from before the account was kept admits any account there, once.
    @Test func theLockAdmitsOnlyItsServerAndAccount() {
        let lock = OffloadLock(source: "webdav:a", account: "user:anna")
        #expect(lock.admits(source: "webdav:a", account: "user:anna"))
        #expect(!lock.admits(source: "webdav:a", account: "user:ben"))
        #expect(!lock.admits(source: "webdav:a", account: ""), "anonymous is another account")
        #expect(!lock.admits(source: "webdav:b", account: "user:anna"))
        let old = OffloadLock(source: "webdav:a", account: nil)
        #expect(old.admits(source: "webdav:a", account: "user:ben"))
        #expect(!old.admits(source: "webdav:b", account: "user:ben"))
    }

    /// A source hidden by a folder at its own path is drawn, beside the
    /// folder, as waiting for the folder to move: no download can land, and
    /// a row that only offered Download would never work.
    @Test func asourceHiddenByAfolderIsDrawnBesideIt() {
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [.init(name: "history.pdf", isDirectory: true, byteCount: nil)],
            notHere: ["history.pdf": .offloaded]
        )
        #expect(rows.map(\.state) == [.folder(holdsSourcesNotHere: true), .blockedByAFolder])
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(rows.filter { !$0.removalWaitsForDownload }.isEmpty)
    }

    /// A source away from this Mac that the manifest no longer names is
    /// drawn as no longer on the server — not as a Download that could
    /// never work, and not dropped on absence alone.
    @Test func asourceTheManifestNoLongerNamesIsDrawnAsGone() {
        let rows = WorkspaceSourceOffload.rows(
            onDisk: [],
            notHere: ["gone.pdf": .offloaded, "kept.pdf": .offloaded],
            unaccounted: ["gone.pdf"]
        )
        #expect(rows.map(\.state) == [.noLongerOnTheServer, .onTheServer])
        #expect(rows[0].removalWaitsForDownload, "Remove, which would delete, is not how it goes")

        // Beside a folder at its own path, still with its own row.
        let beside = WorkspaceSourceOffload.rows(
            onDisk: [.init(name: "gone.pdf", isDirectory: true, byteCount: nil)],
            notHere: ["gone.pdf": .offloaded],
            unaccounted: ["gone.pdf"]
        )
        #expect(beside.map(\.state) == [.folder(holdsSourcesNotHere: true), .noLongerOnTheServer])
        #expect(Set(beside.map(\.id)).count == 2)
    }

    @Test func anonymousIsNotAnEmptyUsername() {
        #expect(SyncAccount.identity(username: "", password: "") == "")
        #expect(SyncAccount.identity(username: "", password: "secret") != "")
        #expect(SyncAccount.identity(username: "anna", password: "a")
            == SyncAccount.identity(username: "anna", password: "b"))
        #expect(SyncAccount.identity(username: "anna", password: "")
            != SyncAccount.identity(username: "ben", password: ""))
    }

    @Test func aWorkspaceWhoseWritingIsGoneIsSkipped() async throws {
        let fixture = try Self.makeWorkspace()
        defer { try? FileManager.default.removeItem(at: fixture.library) }
        try Self.write(
            "%PDF", to: fixture.context.appendingPathComponent("big.pdf"), modified: Date()
        )

        try await Self.settle(["big.pdf"], in: fixture.workspace)
        let known = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: fixture.library,
            writings: [(Self.writingID, Date())],
            observation: ServerObservation(source: "webdav:example", members: [])
        )
        #expect(known.count == 1)
        #expect(known.first?.sources == ["big.pdf"])
        #expect(
            known.first?.onTheServer.isEmpty == true,
            "No record, so nothing is known to be on the server, so nothing may go."
        )

        let orphaned = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: fixture.library,
            writings: [("personal-devotionals:SOMETHING-ELSE", Date())],
            observation: ServerObservation(source: "webdav:example", members: [])
        )
        #expect(
            orphaned.isEmpty,
            """
            A workspace outlives its writing — deleting a writing leaves the \
            folder — and sweeping an orphan is housekeeping of a different kind.
            """
        )
    }
}
