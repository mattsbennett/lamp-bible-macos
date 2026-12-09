import Foundation
import LampCore
import SQLite3
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A deck command reads a translation Lamp ships as the app reads it.
///
/// Building the golden deck, an agent ran `lamp-mcp --build-deck` and
/// `--render-deck` with `--library-root` alone: every quotation of the KJV
/// came back "Could not read KJV", and the Sheol chart counted nothing for
/// the KJV or the BSB, because the bundled translations live in an archive
/// the commands were never told about.
struct DeckBundledTranslationTests {
    /// A library whose only translation, `KJV`, is a bundled one, unpacked
    /// as the app unpacks it, beside the archive it came from.
    private struct Shipped {
        let folder: URL
        var library: URL { folder.appendingPathComponent("Library", isDirectory: true) }
        var archive: URL { folder.appendingPathComponent("bundled_modules.db.zlib") }
    }

    private func shipped() async throws -> Shipped {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-deck-bundled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shipped = Shipped(folder: folder)
        let databaseURL = folder.appendingPathComponent("bundled.sqlite")
        var database: OpaquePointer?
        #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
        let sql = #"""
            CREATE TABLE translations (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, abbreviation TEXT, language TEXT
            );
            CREATE TABLE translation_books (
                id TEXT PRIMARY KEY, translation_id TEXT NOT NULL, book_number INTEGER NOT NULL,
                book_id TEXT NOT NULL, name TEXT NOT NULL, testament TEXT NOT NULL,
                chapter_count INTEGER NOT NULL
            );
            CREATE TABLE translation_verses (
                id INTEGER PRIMARY KEY, translation_id TEXT NOT NULL, ref INTEGER NOT NULL,
                book INTEGER NOT NULL, chapter INTEGER NOT NULL, verse INTEGER NOT NULL,
                text TEXT NOT NULL, paragraph INTEGER DEFAULT 0, annotations_json TEXT
            );
            INSERT INTO translations VALUES ('KJV', 'King James Version', 'KJV', 'en');
            INSERT INTO translation_books VALUES ('KJV:43', 'KJV', 43, 'John', 'John', 'NT', 21);
            INSERT INTO translation_verses VALUES (1, 'KJV', 43001005, 43, 1, 5,
                'And the light shineth in darkness', 1,
                '[{"type":"strongs","start":8,"end":13,"data":{"strongs":"G5457"}}]');
            INSERT INTO translation_verses VALUES (2, 'KJV', 43001006, 43, 1, 6,
                'There was a man sent from God, whose name was John', 0, NULL);
            """#
        #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        try ((try Data(contentsOf: databaseURL)) as NSData).compressed(using: .zlib).write(to: shipped.archive)
        // Unpacked as the app does on first use, so the library on disk holds
        // the bundled translations: what the agents' library held.
        let app = LampLibrary(rootURL: shipped.library, bundledModulesArchiveURL: shipped.archive)
        #expect(try await app.installedModules().map(\.id) == ["KJV"])
        return shipped
    }

    private var quotation: LampPresentationBlock {
        .init(
            kind: .scripture,
            text: "And the light shineth in darkness",
            scriptureReference: .init(translationID: "KJV", bookNumber: 43, chapterNumber: 1, startVerse: 5)
        )
    }

    private var chart: LampPresentationChart {
        .init(source: .init(strongs: "G5457", translationID: "KJV"), by: .book, measure: .occurrences)
    }

    /// The policy Lamp keeps beside the library, as the app writes it.
    private func keep(_ policy: LampAgentAccessPolicy, for shipped: Shipped) throws {
        try LampAgentAccessPolicyFile.encoded(policy, libraryRootURL: shipped.library)
            .write(to: LampAgentAccessPolicyFile.url(libraryRootURL: shipped.library))
    }

    /// The command's library as `lamp-mcp` makes it from `--library-root`
    /// alone, in a helper that ships `shipped.archive`.
    private func command(_ shipped: Shipped, policyURL: URL? = nil) throws -> LampAgentLibrary {
        try LampAgentDeckLibrary.commandLibrary(
            libraryRoot: shipped.library, policyURL: policyURL, shippedArchive: shipped.archive
        )
    }

    /// The notes on each quotation, a slide each: by default the faithful
    /// one and a misremembered one.
    private func render(
        _ shipped: Shipped,
        with library: LampAgentLibrary,
        quoting quotations: [LampPresentationBlock]? = nil
    ) async throws -> String {
        let quotations = quotations ?? [
            quotation,
            .init(
                kind: .scripture,
                text: "The light shines in the darkness",
                scriptureReference: quotation.scriptureReference
            ),
        ]
        let deck = LampPresentationDeck(title: "Light", slides: quotations.map {
            .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "Light"), $0])
        })
        let deckURL = shipped.folder.appendingPathComponent("presentation.lampdeck")
        try JSONEncoder().encode(deck).write(to: deckURL)
        let report = try await LampDeckTools.renderFile(
            deckURL: deckURL,
            outputDirectory: shipped.folder.appendingPathComponent("render", isDirectory: true),
            overviewURL: nil,
            libraryRoot: shipped.library,
            scripture: library,
            manuscriptURL: nil,
            slideNumbers: nil,
            width: 640
        )
        let slides = try #require(
            (try JSONSerialization.jsonObject(with: report) as? [String: Any])?["slides"] as? [[String: Any]]
        )
        // Each slide's notes on the quotation, one line a slide; the rest
        // are about how it was drawn.
        return slides.map {
            ($0["notes"] as? [String] ?? []).filter { $0.contains("KJV") || $0.contains("quotation") }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    private var chartDeck: LampPresentationDeck {
        LampPresentationDeck(title: "Light", slides: [
            .init(layout: .image, blocks: [.init(kind: .chart, chart: chart)]),
        ])
    }

    /// `--render-deck` checks a quotation of a bundled translation: the one
    /// that matches says nothing, and the one that does not is caught.
    @Test func renderDeckReadsABundledTranslation() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(), for: shipped)
        let notes = try await render(shipped, with: try command(shipped))
        #expect(notes == "\nThis quotation does not match KJV as installed. "
            + "Label it a paraphrase, or copy the translation's wording.")
    }

    /// `--build-deck` counts a bundled translation.
    @Test func buildDeckCountsABundledTranslation() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(), for: shipped)
        let report = await LampAgentDeckLibrary.charts(from: try command(shipped))(chartDeck)
        #expect(report.deck.slides[0].blocks[0].chart?.values?.map(\.value) == [1])
        #expect(report.issues.isEmpty)
    }

    /// The commands read only what Lamp's agent tools may: a policy that
    /// withholds the KJV leaves its chart as it was and its quotations
    /// unchecked, in words that do not say whether it is installed.
    @Test func theCommandsKeepTheAgentAccessPolicy() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(allowedModuleIDs: ["BSB"]), for: shipped)
        let library = try command(shipped)

        let deck = chartDeck
        let report = await LampAgentDeckLibrary.charts(from: library)(deck)
        #expect(report.deck == deck)
        #expect(report.issues.map(\.message)
            == ["KJV is not available to agents, so the chart keeps the values it carries."])

        let withheld = "KJV is not available to agents, so this quotation was not checked."
        #expect(try await render(shipped, with: library) == withheld + "\n" + withheld)

        // Access turned off is refused as plainly.
        try keep(.disabled, for: shipped)
        #expect(await LampAgentDeckLibrary.charts(from: try command(shipped))(chartDeck).issues.map(\.message)
            == ["Lamp did not work out this deck's charts: Lamp module access is disabled in Settings."])
    }

    /// A policy named on the command line is the one kept, and a library
    /// Lamp wrote no policy for is refused rather than read whole.
    @Test func aNamedPolicyWinsAndNoPolicyIsRefused() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        #expect(throws: LampAgentAccessPolicyFile.Unreadable.self) { try command(shipped) }

        try keep(LampAgentAccessPolicy(), for: shipped)
        let named = shipped.folder.appendingPathComponent("named.json")
        try JSONEncoder().encode(LampAgentAccessPolicy.disabled).write(to: named)
        let deck = chartDeck
        let report = await LampAgentDeckLibrary.charts(from: try command(shipped, policyURL: named))(deck)
        #expect(report.deck == deck)
        #expect(report.issues.map(\.message)
            == ["Lamp did not work out this deck's charts: Lamp module access is disabled in Settings."])
    }

    /// The app and its helper find the same archive, in the app's Resources,
    /// and a helper reached through a link still finds its own.
    @Test func theAppAndItsHelperFindOneArchive() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-bundled-locator-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = folder.appendingPathComponent("Lamp Bible.app/Contents", isDirectory: true)
        for part in ["MacOS", "Helpers", "Resources"] {
            try FileManager.default.createDirectory(
                at: contents.appendingPathComponent(part, isDirectory: true), withIntermediateDirectories: true
            )
        }
        let app = contents.appendingPathComponent("MacOS/Lamp Bible")
        let helper = contents.appendingPathComponent("Helpers/lamp-mcp")
        let link = folder.appendingPathComponent("lamp-mcp")
        try Data().write(to: app)
        try Data().write(to: helper)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: helper)
        #expect(LampBundledModules.archiveURL(forExecutable: helper) == nil)

        let archive = contents.appendingPathComponent("Resources/bundled_modules.db.zlib")
        try Data([1]).write(to: archive)
        for executable in [app, helper, link] {
            #expect(LampBundledModules.archiveURL(forExecutable: executable)?.resolvingSymlinksInPath()
                == archive.resolvingSymlinksInPath())
        }
    }

    /// The app's own import of a workspace's deck counts a bundled
    /// translation: what drew the golden deck's Sheol chart as 0 and 0.
    @Test func theAppsImportCountsABundledTranslation() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        let report = await DevotionalAgentWorkspaceView.chartsWorkedOut(
            in: chartDeck, libraryRootURL: shipped.library, bundledModulesArchiveURL: shipped.archive
        )
        #expect(report.deck.slides[0].blocks[0].chart?.values?.map(\.value) == [1])
    }

    /// A reference out of range is said on its slide, not packed into a verse
    /// identifier: one that would spill into the next chapter would check
    /// another passage, and one past `Int` would trap the helper.
    @Test func aReferenceOutOfRangeIsReportedNotChecked() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(), for: shipped)
        func quoting(_ book: Int, _ chapter: Int, _ start: Int, _ end: Int) -> LampPresentationBlock {
            .init(kind: .scripture, text: "There was a man sent from God, whose name was John", scriptureReference: .init(
                translationID: "KJV", bookNumber: book, chapterNumber: chapter, startVerse: start, endVerse: end
            ))
        }
        // John 0:1006 would pack as John 1:6, which this quotation matches.
        let spilling = try await render(shipped, with: try command(shipped), quoting: [quoting(43, 0, 1006, 1006)])
        #expect(spilling == "Book 43, chapter 0, verses 1006-1006 is not a passage Lamp can read, "
            + "so this quotation was not checked.")
        let huge = try await render(shipped, with: try command(shipped), quoting: [
            quoting(Int.max, 1, 1, 1), quoting(Int.min, 1, 1, 1), quoting(0, 1, 1, 1), quoting(-1, 1, 1, 1),
            quoting(43, Int.max, 1, 1), quoting(43, 1, 6, 5),
        ])
        #expect(huge.components(separatedBy: "\n").count == 6)
        #expect(huge.components(separatedBy: "\n").allSatisfy { $0.hasSuffix("is not a passage Lamp can read, so this quotation was not checked.") })
    }

    /// A passage cut short by the policy's verse limit is not compared as if
    /// it were whole.
    @Test func aPassageCutShortIsNotCheckedAsWhole() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(maximumPassageVerses: 1), for: shipped)
        let notes = try await render(shipped, with: try command(shipped), quoting: [
            .init(
                kind: .scripture,
                text: "And the light shineth in darkness. There was a man sent from God, whose name was John",
                scriptureReference: .init(translationID: "KJV", bookNumber: 43, chapterNumber: 1, startVerse: 5, endVerse: 6)
            ),
        ])
        #expect(notes == "This quotation is longer than an agent may read of KJV at once, so it was not checked whole.")
    }

    /// Every file in `folder`, by its path inside it.
    private func files(in folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        let base = folder.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            found[String(url.resolvingSymlinksInPath().path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return found
    }

    /// What Lamp writes into a workspace unasked is pushed, so it carries
    /// nothing worked out from a module (record 0110): one artifact imported
    /// against a library holding the KJV and against an empty one leaves the
    /// two workspaces byte for byte the same, while the library's own deck
    /// keeps its count. A Studio edit after does not read the counts the
    /// marker lacks as an edit.
    @Test func anImportWritesTheSameWorkspaceWhateverTheLibraryHolds() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        let empty = shipped.folder.appendingPathComponent("Empty/Library", isDirectory: true)
        let artifact = try JSONEncoder().encode(LampPresentationDeck(title: "Light", slides: [
            .init(layout: .titleAndBody, blocks: [.init(kind: .title, text: "Light"), .init(kind: .chart, chart: chart)]),
        ]))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        /// A workspace of `library`, holding the status an earlier Lamp wrote
        /// on importing the artifact: its account of the import, and what
        /// the library said of the chart (`chartNote`).
        func legacy(in library: URL, chartNote: String) throws -> URL {
            let workspace = library.appendingPathComponent("AgentWorkspaces/Writing/light", isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try artifact.write(to: workspace.appendingPathComponent("presentation.lampdeck"))
            let id = try LampPresentationDeckStore.decodeUnvalidated(artifact).id
            LampPresentationImportStatusStore.write(LampPresentationImportStatus(
                outcome: .imported, checkedAt: now,
                message: "Imported Light into Slide Studio with 2 notes for the agent.",
                deckID: id, deckTitle: "Light", slideCount: 1,
                issues: [
                    .init(severity: "warning", path: "slides[0].blocks[1].chart.source", message: chartNote),
                    .init(severity: "warning", path: "slides[0].blocks[1].chart.source.range", message: "Name a range Lamp can read."),
                ]
            ), in: workspace)
            return workspace
        }
        let fullWorkspace = try legacy(in: shipped.library, chartNote: "The values no longer match KJV in this library.")
        let bareWorkspace = try legacy(in: empty, chartNote: "This library has no tagged KJV to work out G5457 from.")
        // At launch the sweep takes out what the library said, and keeps
        // the import's account of itself.
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: shipped.library)
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: empty)
        let swept = try #require(LampPresentationImportStatusStore.read(in: fullWorkspace))
        #expect(swept.issues.map(\.path) == ["slides[0].blocks[1].chart.source.range"])
        #expect(swept.deckTitle == "Light" && swept.slideCount == 1 && swept.lastImport != nil)
        #expect(swept.message == "Imported Light into Slide Studio with 1 note for the agent.")
        #expect(try files(in: fullWorkspace) == (try files(in: bareWorkspace)))

        func importing(as name: String, library: URL, archive: URL?) async throws -> (URL, LampWorkspaceDeckImport.Outcome) {
            let workspace = library.appendingPathComponent("AgentWorkspaces/Writing/light", isDirectory: true)
            let outcome = try await LampWorkspaceDeckImport.run(
                artifact: artifact, writingID: "light", workspace: workspace, manuscript: "",
                store: LampPresentationDeckStore(rootURL: library), now: now
            ) { deck in
                await DevotionalAgentWorkspaceView.chartsWorkedOut(
                    in: deck, libraryRootURL: library, bundledModulesArchiveURL: archive
                )
            }
            return (workspace, outcome)
        }
        let (full, counted) = try await importing(as: "full", library: shipped.library, archive: shipped.archive)
        let (bare, uncounted) = try await importing(as: "bare", library: empty, archive: nil)
        #expect(full == fullWorkspace && bare == bareWorkspace)

        #expect(counted.deck.slides[0].blocks[1].chart?.values?.map(\.value) == [1])
        #expect(uncounted.deck.slides[0].blocks[1].chart?.values == nil)
        #expect(!uncounted.libraryChartIssues.isEmpty)
        let written = try files(in: full)
        #expect(Set(written.keys) == [
            "/presentation.lampdeck", "/.lamp/presentation-in-library.lampdeck", "/presentation-import.json",
        ])
        #expect(written == (try files(in: bare)))
        // A chart written as it should be, with no values, is not told it
        // has none: the library gives them next. So the sweep at the next
        // launch finds nothing to take out.
        let status = try #require(LampPresentationImportStatusStore.read(in: full))
        #expect(!status.issues.contains { $0.message.hasPrefix("No values yet") })
        #expect(status.issues.isEmpty, "\(status.issues)")
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: shipped.library)
        #expect(try files(in: full) == written)

        // Slide Studio edits the library's deck; its count stays its own.
        let store = LampPresentationDeckStore(rootURL: shipped.library)
        var edited = counted.deck
        edited.title = "Light, edited"
        _ = try store.save(edited)
        let edits = try #require(LampPresentationStudioEdits.edits(in: full, deckID: edited.id, store: store))
        #expect(edits.changedSlideIDs.isEmpty)
        #expect(edits.deckSettingsChanged)
        #expect(try files(in: full) == written)
    }

    /// A marker an earlier Lamp wrote with the library's counts is rewritten
    /// without them at launch, opened again or not.
    @Test func theLaunchSweepClearsOldMarkers() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        let workspace = shipped.library.appendingPathComponent("AgentWorkspaces/Writing/light", isDirectory: true)
        let counted = await DevotionalAgentWorkspaceView.chartsWorkedOut(
            in: chartDeck, libraryRootURL: shipped.library, bundledModulesArchiveURL: shipped.archive
        ).deck
        LampPresentationStudioEdits.recordWritten(counted, in: workspace)
        #expect(LampPresentationStudioEdits.lastWritten(in: workspace)?.slides[0].blocks[0].chart?.values != nil)
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: shipped.library)
        #expect(LampPresentationStudioEdits.lastWritten(in: workspace) == counted.withoutWorkedOutValues)
    }

    /// The sweep and an import write a workspace's marker under one lock: an
    /// import landing between the sweep's read and its write is never undone
    /// by the sweep putting back the deck it read.
    @Test func theSweepNeverUndoesAnImport() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        let workspace = shipped.library.appendingPathComponent("AgentWorkspaces/Writing/light", isDirectory: true)
        let old = await DevotionalAgentWorkspaceView.chartsWorkedOut(
            in: chartDeck, libraryRootURL: shipped.library, bundledModulesArchiveURL: shipped.archive
        ).deck
        LampPresentationStudioEdits.recordWritten(old, in: workspace)
        var new = old
        new.title = "Light, imported again"
        let importing = DispatchSemaphore(value: 0)
        let imported = DispatchSemaphore(value: 0)
        var importStarted = true
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: shipped.library) { _ in
            Thread {
                importing.signal()
                LampPresentationStudioEdits.recordImported(new, in: workspace)
                imported.signal()
            }.start()
            // Bounded, so a thread that never starts fails the test rather
            // than holding the run.
            importStarted = importing.wait(timeout: .now() + 60) == .success
            // Long enough for an unserialised import to land here.
            _ = imported.wait(timeout: .now() + 0.3)
        }
        #expect(importStarted, "the import never started")
        _ = imported.wait(timeout: .now() + 5)
        #expect(LampPresentationStudioEdits.lastWritten(in: workspace) == new.withoutWorkedOutValues)
    }

    /// A workspace, a kind of workspace or `.lamp` that is a link may lead
    /// into another library: the sweep passes it by.
    @Test func theSweepFollowsNoLink() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        let counted = await DevotionalAgentWorkspaceView.chartsWorkedOut(
            in: chartDeck, libraryRootURL: shipped.library, bundledModulesArchiveURL: shipped.archive
        ).deck
        let elsewhere = shipped.folder.appendingPathComponent("Other/AgentWorkspaces/Writing", isDirectory: true)
        let targets = ["workspace", "kind", "lamp"].map { elsewhere.appendingPathComponent($0, isDirectory: true) }
        for target in targets { LampPresentationStudioEdits.recordWritten(counted, in: target) }
        let workspaces = shipped.library.appendingPathComponent("AgentWorkspaces", isDirectory: true)
        let writing = workspaces.appendingPathComponent("Writing", isDirectory: true)
        let plain = writing.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let links = FileManager.default
        // A workspace that is a link; a kind of workspace that is a link;
        // a workspace whose `.lamp` is a link.
        try links.createSymbolicLink(at: writing.appendingPathComponent("linked"), withDestinationURL: targets[0])
        try links.createSymbolicLink(at: workspaces.appendingPathComponent("Linked"), withDestinationURL: elsewhere)
        try links.createSymbolicLink(
            at: plain.appendingPathComponent(".lamp"), withDestinationURL: targets[2].appendingPathComponent(".lamp")
        )
        LampPresentationStudioEdits.sweepMarkers(libraryRootURL: shipped.library)
        for target in targets {
            #expect(LampPresentationStudioEdits.lastWritten(in: target) == counted, "\(target.lastPathComponent)")
        }
    }

    /// A policy found without being named holds only for the library it was
    /// written for: a second library, or a backup, in the same folder is
    /// refused, as is a file from before policies named their library.
    @Test func anUnnamedPolicyHoldsOnlyForItsLibrary() async throws {
        let shipped = try await shipped()
        defer { try? FileManager.default.removeItem(at: shipped.folder) }
        try keep(LampAgentAccessPolicy(), for: shipped)
        _ = try command(shipped)
        let backup = shipped.folder.appendingPathComponent("Library backup", isDirectory: true)
        #expect(throws: LampAgentAccessPolicyFile.Unbound.self) {
            try LampAgentDeckLibrary.commandLibrary(libraryRoot: backup, shippedArchive: shipped.archive)
        }
        try JSONEncoder().encode(LampAgentAccessPolicy())
            .write(to: LampAgentAccessPolicyFile.url(libraryRootURL: shipped.library))
        #expect(throws: LampAgentAccessPolicyFile.Unbound.self) { try command(shipped) }
    }

    /// Equal policies are equal bytes, whatever order a set gives its IDs,
    /// so an unchanged policy is never written again.
    @Test func equalPoliciesAreEqualBytes() throws {
        let ids = (0..<40).map { "M\($0)" }
        let library = URL(fileURLWithPath: "/tmp/Lamp Bible/Library", isDirectory: true)
        let first = try LampAgentAccessPolicyFile.encoded(.init(allowedModuleIDs: Set(ids)), libraryRootURL: library)
        let second = try LampAgentAccessPolicyFile.encoded(
            .init(allowedModuleIDs: Set(ids.reversed())), libraryRootURL: library
        )
        #expect(first == second)
        let object = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(object["allowedModuleIDs"] as? [String] == ids.sorted())
        #expect(object["library"] as? String == "Library")
    }

    /// The reader is shown which chart a note is about and what it says, in
    /// the pane only.
    @Test func aChartNoteNamesItsSlide() {
        #expect(DevotionalAgentWorkspaceView.chartNoteText(.init(
            severity: .warning, path: "slides[11].blocks[0].chart.source", message: "No tagged KJV."
        )) == "Slide 12 chart: No tagged KJV.")
        #expect(DevotionalAgentWorkspaceView.chartNoteText(.init(
            severity: .warning, path: "chart", message: "Refused."
        )) == "Charts: Refused.")
    }

    /// The policy and the library it was written for come from one read of
    /// the file: read twice, a file replaced in between could pair one
    /// library's policy with another's name.
    @Test func aBoundPolicyIsReadOnce() throws {
        let library = URL(fileURLWithPath: "/tmp/Lamp Bible/Library", isDirectory: true)
        let other = try LampAgentAccessPolicyFile.encoded(
            .init(), libraryRootURL: URL(fileURLWithPath: "/tmp/Lamp Bible/Other", isDirectory: true)
        )
        let ours = try LampAgentAccessPolicyFile.encoded(.disabled, libraryRootURL: library)
        var reads = 0
        #expect(throws: LampAgentAccessPolicyFile.Unbound.self) {
            try LampAgentAccessPolicyFile.readBound(libraryRootURL: library) { _ in
                reads += 1
                return reads == 1 ? other : ours
            }
        }
        #expect(reads == 1)
    }

    /// Updating a status's speaker notes reads it under the lock the launch
    /// sweep holds while it strips one: it never writes back the diagnostics
    /// the sweep has just taken out.
    @Test func aNotesUpdateNeverUndoesTheSweep() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-notes-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let legacy = LampPresentationImportStatus(
            outcome: .imported, message: "Imported Light into Slide Studio with 1 note for the agent.",
            deckID: "light", deckTitle: "Light", slideCount: 1,
            issues: [.init(severity: "warning", path: "slides[0].blocks[0].chart.source", message: "No tagged KJV.")]
        )
        LampPresentationImportStatusStore.write(legacy, in: workspace)
        let swept = try #require(legacy.withoutLibraryDiagnostics(destinationName: "light.lampdeck"))
        let notes = LampPresentationImportStatus.SpeakerNotes(source: "manuscript", resolved: 1, stale: 0, problems: [])

        let holding = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        Thread {
            LampWorkspacePushLock.withLock {
                holding.signal()
                _ = release.wait(timeout: .now() + 2)
                LampPresentationImportStatusStore.write(swept, in: workspace)
            }
        }.start()
        // Bounded, so a lock never taken fails the test rather than holding
        // the run.
        try #require(holding.wait(timeout: .now() + 60) == .success, "the sweep never took the lock")
        Thread {
            _ = LampPresentationImportStatusStore.updateSpeakerNotesIfChanged(notes, in: workspace)
            done.signal()
        }.start()
        // Long enough for an unlocked update to read the status before the
        // sweep's write.
        Thread.sleep(forTimeInterval: 0.2)
        release.signal()
        _ = done.wait(timeout: .now() + 5)
        let status = try #require(LampPresentationImportStatusStore.read(in: workspace))
        #expect(status.issues.isEmpty)
        #expect(status.speakerNotes == notes)
    }
}
