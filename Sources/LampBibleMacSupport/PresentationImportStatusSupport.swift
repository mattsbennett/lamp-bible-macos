import Foundation
import LampCore
import LampModuleKit

/// What happened the last time Lamp looked at a workspace's
/// `presentation.lampdeck`, written where the agent that wrote the deck can
/// read it.
///
/// Import runs in the app, and its outcome used to appear only in the agent
/// pane — so an agent had no way to tell whether its deck had been taken, or
/// why it had not. This file is that answer. Lamp owns it; an agent reads it.
public struct LampPresentationImportStatus: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// The deck was decoded, validated, and saved into Slide Studio.
        case imported
        /// The file has not changed since the last import.
        case unchanged
        /// No `presentation.lampdeck` in the workspace.
        case absent
        /// The deck could not be read or did not validate; nothing was saved.
        case failed
    }

    /// How slide identifiers compared with the deck already in the library.
    ///
    /// Rewriting every ID on each generation throws away the link between a
    /// slide and anything the user did to it, so it is worth reporting.
    public struct SlideIdentity: Codable, Equatable, Sendable {
        public var reused: Int
        public var added: Int
        public var removed: Int

        public init(reused: Int, added: Int, removed: Int) {
            self.reused = reused
            self.added = added
            self.removed = removed
        }
    }

    public struct Issue: Codable, Equatable, Sendable {
        public var severity: String
        public var path: String
        public var message: String

        public init(severity: String, path: String, message: String) {
            self.severity = severity
            self.path = path
            self.message = message
        }
    }

    public static let filename = LampAgentDeckFiles.status

    public var formatVersion = 1
    public var outcome: Outcome
    public var checkedAt: Date
    public var message: String
    public var deckID: String?
    public var deckTitle: String?
    public var slideCount: Int?
    public var slideIdentity: SlideIdentity?
    /// Images found beside the deck and copied into the library.
    public var importedAssets: [String]
    /// Images the deck names that are nowhere to be found; these render as
    /// placeholders.
    public var missingAssets: [String]
    /// Everything the validator had to say, warnings included.
    public var issues: [Issue]
    /// How the deck's speaker notes were arrived at, when they follow the
    /// writing rather than being typed on each slide.
    public struct SpeakerNotes: Codable, Equatable, Sendable {
        /// Something the split could not do, and the slide it concerns.
        ///
        /// This was a bare message, which said *what* was wrong — an anchor no
        /// longer in the writing — but not *where*, so an agent had to search
        /// the deck for the phrase the message quoted.
        public struct Problem: Codable, Equatable, Sendable {
            /// The slide this concerns, when it concerns one. A problem with
            /// the deck as a whole has neither identifier nor position.
            public var slideID: String?
            /// Its one-based position in the deck, which is how `--build-deck`
            /// and `--render-deck` number slides.
            public var slide: Int?
            /// The same sentence this has always carried.
            public var message: String

            public init(slideID: String? = nil, slide: Int? = nil, message: String) {
                self.slideID = slideID
                self.slide = slide
                self.message = message
            }

            /// Also reads the bare strings written before problems named their
            /// slide, so an existing workspace's status still decodes — and its
            /// `lastImport` survives rather than being dropped and rebuilt.
            public init(from decoder: Decoder) throws {
                if let message = try? decoder.singleValueContainer().decode(String.self) {
                    self.init(message: message)
                    return
                }
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.init(
                    slideID: try container.decodeIfPresent(String.self, forKey: .slideID),
                    slide: try container.decodeIfPresent(Int.self, forKey: .slide),
                    message: try container.decode(String.self, forKey: .message)
                )
            }
        }

        public var source: String
        /// Slides whose anchor was found and whose notes are current.
        public var resolved: Int
        /// Slides keeping older notes because their anchor is no longer in the
        /// manuscript.
        public var stale: Int
        public var problems: [Problem]
        /// When the writing was last split across the deck.
        ///
        /// A check that finds the deck file unchanged carries the previous
        /// summary forward, so without this there is no telling a summary taken
        /// against the current writing from one taken days ago — which is how a
        /// stale slide went on being reported as resolved.
        public var resolvedAt: Date?

        public init(
            source: String,
            resolved: Int,
            stale: Int,
            problems: [Problem],
            resolvedAt: Date? = nil
        ) {
            self.source = source
            self.resolved = resolved
            self.stale = stale
            self.problems = problems
            self.resolvedAt = resolvedAt
        }
    }

    public var speakerNotes: SpeakerNotes?

    /// How the deck in Slide Studio compares with the one Lamp last wrote
    /// there, when they differ.
    ///
    /// Slide Studio saves straight into the library and never touches
    /// `presentation.lampdeck`, so the two copies part company the moment the
    /// writer edits a slide. An agent that regenerates the artifact from what
    /// it last wrote then throws those edits away on the next import, without
    /// either side noticing. This is where that shows, before the import rather
    /// than after it.
    ///
    /// Absent means the two agree, or that there is nothing to compare yet.
    public var studioEdits: StudioEdits?

    /// What the writer has changed in Slide Studio since the last import.
    ///
    /// Named by slide, because the useful answer to "may I regenerate this
    /// deck?" is rarely yes or no: it is which slides to leave alone.
    public struct StudioEdits: Codable, Equatable, Sendable {
        /// Slides in the library that the import did not put there.
        public var addedSlideIDs: [String]
        /// Slides the import put there and the writer has since deleted.
        public var removedSlideIDs: [String]
        /// Slides in both copies, edited since the import.
        public var changedSlideIDs: [String]
        /// The slides both copies share, in a different order.
        public var reordered: Bool
        /// The deck's title, theme or aspect ratio.
        public var deckSettingsChanged: Bool
        /// When the library's copy was last written.
        public var changedAt: Date?

        public init(
            addedSlideIDs: [String] = [],
            removedSlideIDs: [String] = [],
            changedSlideIDs: [String] = [],
            reordered: Bool = false,
            deckSettingsChanged: Bool = false,
            changedAt: Date? = nil
        ) {
            self.addedSlideIDs = addedSlideIDs
            self.removedSlideIDs = removedSlideIDs
            self.changedSlideIDs = changedSlideIDs
            self.reordered = reordered
            self.deckSettingsChanged = deckSettingsChanged
            self.changedAt = changedAt
        }

        /// Whether the writer has changed nothing, so the copies still agree.
        public var isEmpty: Bool {
            addedSlideIDs.isEmpty && removedSlideIDs.isEmpty && changedSlideIDs.isEmpty
                && !reordered && !deckSettingsChanged
        }
    }

    /// The last time a deck was actually taken, kept through every later check.
    ///
    /// `outcome` describes the most recent look at the artifact, and Lamp looks
    /// several times a second — so within a second of an import the outcome is
    /// `unchanged` again. Without this, the slide identity and asset lists from
    /// the import that just happened were gone before anyone could read them.
    public var lastImport: Completed?

    /// What an import did, detached from whichever check is current.
    public struct Completed: Codable, Equatable, Sendable {
        public var at: Date
        public var deckID: String?
        public var deckTitle: String?
        public var slideCount: Int?
        public var slideIdentity: SlideIdentity?
        public var importedAssets: [String]
        public var missingAssets: [String]
        /// How the notes were arrived at, which is as much a part of the import
        /// as the slide identity.
        public var speakerNotes: SpeakerNotes?

        public init(
            at: Date,
            deckID: String?,
            deckTitle: String?,
            slideCount: Int?,
            slideIdentity: SlideIdentity?,
            importedAssets: [String],
            missingAssets: [String],
            speakerNotes: SpeakerNotes? = nil
        ) {
            self.at = at
            self.deckID = deckID
            self.deckTitle = deckTitle
            self.slideCount = slideCount
            self.slideIdentity = slideIdentity
            self.importedAssets = importedAssets
            self.missingAssets = missingAssets
            self.speakerNotes = speakerNotes
        }
    }

    public init(
        outcome: Outcome,
        checkedAt: Date = Date(),
        message: String,
        deckID: String? = nil,
        deckTitle: String? = nil,
        slideCount: Int? = nil,
        slideIdentity: SlideIdentity? = nil,
        importedAssets: [String] = [],
        missingAssets: [String] = [],
        issues: [Issue] = [],
        lastImport: Completed? = nil,
        speakerNotes: SpeakerNotes? = nil,
        studioEdits: StudioEdits? = nil
    ) {
        self.outcome = outcome
        self.checkedAt = checkedAt
        self.message = message
        self.deckID = deckID
        self.deckTitle = deckTitle
        self.slideCount = slideCount
        self.slideIdentity = slideIdentity
        self.importedAssets = importedAssets
        self.missingAssets = missingAssets
        self.issues = issues
        self.speakerNotes = speakerNotes
        self.studioEdits = studioEdits
        // Built from the fields above, so this must follow them.
        self.lastImport = lastImport
            ?? (outcome == .imported
                ? Completed(
                    at: checkedAt,
                    deckID: deckID,
                    deckTitle: deckTitle,
                    slideCount: slideCount,
                    slideIdentity: slideIdentity,
                    importedAssets: importedAssets,
                    missingAssets: missingAssets,
                    speakerNotes: speakerNotes
                )
                : nil)
    }

    public init(outcome: Outcome, checkedAt: Date = Date(), message: String) {
        self.init(
            outcome: outcome,
            checkedAt: checkedAt,
            message: message,
            deckID: nil
        )
    }
}

public extension LampPresentationImportStatus {
    init(issues: [LampPresentationDeckIssue], outcome: Outcome, message: String) {
        self.init(
            outcome: outcome,
            message: message,
            issues: issues.map {
                Issue(
                    severity: $0.severity == .error ? "error" : "warning",
                    path: $0.path,
                    message: $0.message
                )
            }
        )
    }

    /// Compares a deck about to be saved with the one already in the library.
    static func slideIdentity(
        importing deck: LampPresentationDeck,
        over existing: LampPresentationDeck?
    ) -> SlideIdentity {
        let incoming = Set(deck.slides.map(\.id))
        let previous = Set(existing?.slides.map(\.id) ?? [])
        return SlideIdentity(
            reused: incoming.intersection(previous).count,
            added: incoming.subtracting(previous).count,
            removed: previous.subtracting(incoming).count
        )
    }
}

public extension LampPresentationImportStatus.SpeakerNotes {
    /// The summary of one split of the writing across one deck.
    ///
    /// The import and the save-time refresh both report through this, so the
    /// two cannot describe the same resolution differently.
    init(
        resolution: LampPresentationManuscriptNotes.Resolution,
        deck: LampPresentationDeck,
        resolvedAt: Date = Date()
    ) {
        let positions = Dictionary(
            deck.slides.enumerated().map { ($1.id, $0 + 1) },
            uniquingKeysWith: { first, _ in first }
        )
        let anchored = deck.slides.count { ($0.notesAnchor ?? "").isEmpty == false }
        self.init(
            source: LampPresentationSpeakerNotesSource.manuscript.rawValue,
            resolved: resolution.notesBySlideID.count,
            stale: anchored - resolution.notesBySlideID.count,
            problems: resolution.problems.map { problem in
                Problem(
                    slideID: problem.slideID,
                    slide: problem.slideID.flatMap { positions[$0] },
                    message: problem.message
                )
            },
            resolvedAt: resolvedAt
        )
    }
}

public enum LampPresentationImportStatusStore {
    public static func url(in workspace: URL) -> URL {
        workspace.appendingPathComponent(LampPresentationImportStatus.filename)
    }

    /// Replaces the speaker-notes summary alone, leaving the outcome and the
    /// last import as they were.
    ///
    /// The writing is re-split across a deck on every save, which is not a look
    /// at `presentation.lampdeck`: `outcome` and `checkedAt` must go on
    /// describing the artifact, or an agent would read a save as an import. A
    /// workspace with no status file has never had a deck taken, so there is
    /// nothing to amend and nothing is written.
    ///
    /// Returns whether anything was written, which is what a test can check.
    @discardableResult
    public static func updateSpeakerNotesIfChanged(
        _ speakerNotes: LampPresentationImportStatus.SpeakerNotes,
        in workspace: URL
    ) -> Bool {
        // Read, compared and written under the lock the launch sweep takes,
        // or a status read before the sweep stripped it is written back
        // whole after (record 0110).
        LampWorkspacePushLock.withLock {
            guard var status = read(in: workspace),
                  status.speakerNotes != speakerNotes
            else { return false }
            status.speakerNotes = speakerNotes
            write(status, in: workspace)
            return true
        }
    }

    /// Writes the status only when it says something new.
    ///
    /// Lamp looks at the artifact several times a second, and rewriting an
    /// unchanged answer that often would churn the workspace and tell the agent
    /// nothing. `checkedAt` is ignored in the comparison, since it moves every
    /// time by definition.
    public static func writeIfChanged(
        _ status: LampPresentationImportStatus,
        in workspace: URL
    ) {
        // Read and written under the lock the launch sweep takes, so neither
        // writes over the other's answer (record 0110).
        LampWorkspacePushLock.withLock { writeIfChangedLocked(status, in: workspace) }
    }

    private static func writeIfChangedLocked(
        _ status: LampPresentationImportStatus,
        in workspace: URL
    ) {
        var status = status
        if let existing = read(in: workspace) {
            // A later check must not erase the import it followed.
            if status.lastImport == nil { status.lastImport = existing.lastImport }
            // Nothing changed means the notes are still however they were made.
            if status.speakerNotes == nil { status.speakerNotes = existing.speakerNotes }
            var compared = existing
            compared.checkedAt = status.checkedAt
            guard compared != status else { return }
        }
        write(status, in: workspace)
    }

    /// Writes the status beside the deck it describes. Never throws into the
    /// import path: a status that cannot be written must not stop a deck that
    /// otherwise imported fine.
    public static func write(_ status: LampPresentationImportStatus, in workspace: URL) {
        LampWorkspacePushLock.withLock { writeLocked(status, in: workspace) }
    }

    private static func writeLocked(_ status: LampPresentationImportStatus, in workspace: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(status) else { return }
        try? data.write(to: url(in: workspace), options: [.atomic])
    }

    public static func read(in workspace: URL) -> LampPresentationImportStatus? {
        guard let data = try? Data(contentsOf: url(in: workspace)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LampPresentationImportStatus.self, from: data)
    }
}

/// Takes a writing's deck from its workspace into the library: what the
/// writing's pane runs each time the agent writes `presentation.lampdeck`.
///
/// Two channels reach an agent, and only one of them is this (record 0110):
///
/// - **Push.** What Lamp writes into the workspace unasked, the Studio-edits
///   marker and `presentation-import.json`, carries nothing worked out from a
///   module. It is a function of the agent's own deck, the writing and
///   Studio's edits, so no access policy is consulted and nothing in it goes
///   stale when the policy changes.
/// - **Pull.** A chart's counts and their diagnostics reach an agent only as
///   the answer to a call it made (`build_deck`, `--build-deck`), through
///   `LampAgentLibrary`, under the policy read at that call.
///
/// The library's own deck is the reader's, and keeps every value.
public enum LampWorkspaceDeckImport {
    public struct Outcome: Sendable {
        /// The deck as the library now holds it, its charts worked out from
        /// every translation the reader has.
        public var deck: LampPresentationDeck
        public var destination: URL
        /// What was written to the workspace.
        public var status: LampPresentationImportStatus
        /// What working the charts out from the library said: for the
        /// reader, on screen, and never for a file in the workspace.
        public var libraryChartIssues: [LampPresentationDeckIssue]
        /// What to tell the person of another version that had the deck's
        /// file and is kept beside it: one this Lamp couldn't read, or one
        /// changed while the import was waiting.
        public var notice: String?
    }

    /// Imports `artifact`, the bytes of the workspace's deck. `charts` works
    /// the deck's charts out from the reader's library. Throws where the
    /// deck is refused or cannot be saved; the caller says so.
    ///
    /// Asked again with the same deck, as a poll does until the deck is
    /// marked as taken: one that was saved is not saved again, over whatever
    /// Studio has changed since, and one that failed fails the same way
    /// until something it depends on has changed, a minute has passed, or
    /// `tryAgain(in:)`. The person can have changed the deck here by then, so
    /// a later try keeps any version but the one the first try found.
    public static func run(
        artifact: Data,
        writingID: String,
        workspace: URL,
        manuscript: String,
        store: LampPresentationDeckStore,
        now: Date = Date(),
        charts: (LampPresentationDeck) async -> LampPresentationChartReport
    ) async throws -> Outcome {
        let place = LampDeckImportAttempts.Place(workspace: workspace, library: store.rootURL)
        let given = LampDeckImportAttempts.Given(artifact: artifact, manuscript: manuscript, workspace: workspace)
        var waiting: LampDeckImportAttempts.Failure?
        switch LampDeckImportAttempts.last(in: place) {
        case .saved(let digest, let outcome)? where digest == given.artifact: return outcome
        case .failed(let failure)? where failure.given.artifact == given.artifact:
            guard failure.isOver(given, given.library(store), now) else { throw failure.error }
            waiting = failure
        default: break
        }
        let found: LampPresentationDeck? = waiting.map(\.found) ?? given.deckID.flatMap { try? store.deck(id: $0) }
        do {
            let outcome = try await take(
                artifact: artifact, writingID: writingID, workspace: workspace, manuscript: manuscript,
                store: store, now: now, foundBefore: waiting.map(\.found), charts: charts
            )
            LampDeckImportAttempts.note(.saved(artifact: given.artifact, outcome), in: place)
            return outcome
        } catch let error where !(error is CancellationError) {
            // The library as the attempt left it, its own staging included.
            LampDeckImportAttempts.note(
                .failed(.init(given: given, library: given.library(store), found: found, at: now, error: error)), in: place)
            throw error
        }
    }

    /// Lets a deck that failed be tried once more, as a writing is opened:
    /// what stopped it can be a full disk, which nothing here sees change.
    public static func tryAgain(in workspace: URL) { LampDeckImportAttempts.allowAnother(in: workspace) }

    /// Runs with the pictures in the library and the deck not yet saved, for
    /// a test to act there.
    @TaskLocal static var beforeSaving: @Sendable () throws -> Void = {}

    /// `foundBefore` is what the library had of this deck at the first try,
    /// nil inside where it had none, and nil where this is the first.
    private static func take(
        artifact: Data,
        writingID: String,
        workspace: URL,
        manuscript: String,
        store: LampPresentationDeckStore,
        now: Date,
        foundBefore: LampPresentationDeck??,
        charts: (LampPresentationDeck) async -> LampPresentationChartReport
    ) async throws -> Outcome {
        var imported = try store.decode(artifact)
        imported.source = LampPresentationSource(kind: .writing, id: writingID)

        // Notes that follow the manuscript are derived here, against the
        // writing Lamp already holds, so they are right even when no agent
        // ran the build command.
        var speakerNotes: LampPresentationImportStatus.SpeakerNotes?
        if imported.followsManuscript {
            let resolution = LampPresentationManuscriptNotes.resolve(deck: imported, manuscript: manuscript)
            imported = LampPresentationManuscriptNotes.applying(resolution, to: imported)
            speakerNotes = .init(resolution: resolution, deck: imported)
        }

        // Images arrive in an `Assets` folder beside the deck, because the
        // agent cannot write into the library itself. They wait beside it
        // until the deck is about to be saved.
        let assets = try store.stageAssets(from: workspace, referencedBy: imported)
        defer { assets.discard() }

        // The deck as the agent wrote it, before its charts are worked out:
        // what the status says is the same whatever the library holds. The
        // files are read by path: what is too big or not for every device is
        // said here as validate_deck says it.
        //
        // Less the warnings about values a chart has yet to be given, which
        // the library gives it next: "no values yet" on every chart written
        // as it should be. Those are the warnings the launch sweep takes out
        // of an earlier Lamp's statuses, so what is written here is never
        // rewritten by it; the warnings about the chart as written stay.
        let issues = LampPresentationDeckValidator.validate(
            imported,
            assetExists: { assetPath in
                assets.url(forAssetPath: assetPath).map {
                    FileManager.default.fileExists(atPath: $0.path)
                } ?? false
            },
            videoFacts: { assetPath in
                assets.url(forAssetPath: assetPath).flatMap(LampPresentationVideoFacts.read(at:))
            }
        ).filter {
            !LampPresentationImportStatus.isFromTheLibrary(
                path: $0.path, severity: $0.severity == .error ? "error" : "warning"
            )
        }

        // Charts next, before the deck is saved: an agent writes a chart's
        // source and never its values, so a deck arriving from a workspace
        // has empty bars until the library fills them.
        let worked = await charts(imported)
        // One that can't be marked as taken would be taken again at every
        // launch, over whatever Studio has changed since.
        try checkItCanBeMarked(in: workspace)
        // Nothing names the pictures until the deck is saved.
        let hold = LampPresentationAssetHolds.hold()
        defer { hold.release() }
        let deck = try assets.place(for: worked.deck, holding: hold.hold(names:))
        try beforeSaving()
        let identity = LampPresentationImportStatus.slideIdentity(
            importing: deck,
            over: try? store.deck(id: deck.id)
        )
        let destination = store.deckFileURL(for: deck.id)
        let isReadable = (try? store.deck(id: deck.id)) != nil
        var kept: [String] = []
        if isReadable, foundBefore == nil {
            try store.save(deck)
        } else {
            // One this Lamp can't read is kept, and one changed since the
            // first try.
            kept = try store.save(deck, madeFrom: foundBefore ?? nil)
        }
        // What went into the library, not what came out of the workspace:
        // the two differ by everything Lamp derives, so only this can tell a
        // later edit in Slide Studio from Lamp's own work.
        LampPresentationStudioEdits.recordImported(deck, in: workspace)

        let message = LampPresentationImportStatus.importedMessage(
            title: deck.title,
            destinationName: destination.lastPathComponent,
            advisories: issues.filter { $0.severity == .warning }.count
        )
        let status = LampPresentationImportStatus(
            outcome: .imported,
            checkedAt: now,
            message: message,
            deckID: deck.id,
            deckTitle: deck.title,
            slideCount: deck.slides.count,
            slideIdentity: identity,
            importedAssets: assets.imported,
            missingAssets: assets.missing,
            issues: issues.map {
                .init(
                    severity: $0.severity == .error ? "error" : "warning",
                    path: $0.path,
                    message: $0.message
                )
            },
            speakerNotes: speakerNotes
        )
        LampPresentationImportStatusStore.writeIfChanged(status, in: workspace)
        return Outcome(
            deck: deck,
            destination: destination,
            status: status,
            libraryChartIssues: worked.issues,
            notice: LampPresentationDeckStore.keptNotice(
                of: deck, was: (isReadable
                    ? "was changed while the agent\u{2019}s presentation was waiting to be imported."
                    : "had a file here that this Lamp can\u{2019}t open.")
                    + " The agent\u{2019}s presentation took its place.",
                keptAs: kept
            )
        )
    }

    private static func checkItCanBeMarked(in workspace: URL) throws {
        let marker = workspace.appendingPathComponent(LampAgentDeckFiles.imported), fileManager = FileManager.default
        try fileManager.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        let isLocked = try? fileManager.attributesOfItem(atPath: marker.path)[.immutable] as? Bool
        guard isLocked != true, fileManager.isWritableFile(atPath: marker.deletingLastPathComponent().path) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: marker.path])
        }
    }
}

/// How the last import of each workspace's deck went, in this process.
private enum LampDeckImportAttempts {
    struct Place: Hashable {
        let workspace: String, library: String

        init(workspace: URL, library: URL) {
            (self.workspace, self.library) = (workspace.standardizedFileURL.path, library.standardizedFileURL.path)
        }
    }

    /// What an import works from: the deck and its file, the writing, and
    /// the files the deck names as they were delivered.
    struct Given: Equatable {
        let artifact: String, manuscript: String
        /// The deck's own file: written again with the same words, it is to
        /// be tried again.
        let file: LampFileIdentity?
        let delivered: [String: LampFileIdentity]
        let names: Set<String>
        let deckID: String?

        init(artifact: Data, manuscript: String, workspace: URL) {
            self.artifact = LampSyncContentRevision.digest(for: artifact)
            self.manuscript = LampSyncContentRevision.digest(for: Data(manuscript.utf8))
            file = try? LampFileIdentity(regularFileAt: workspace.appendingPathComponent(LampAgentDeckFiles.deck))
            let deck = try? LampPresentationDeckStore.decodeUnvalidated(artifact)
            names = Set(deck?.slides.flatMap(\.assetPaths).filter(LampPresentationDeckValidator.isSafeAssetPath) ?? [])
            deckID = deck?.id
            delivered = names.reduce(into: [:]) {
                $0[$1] = try? LampFileIdentity(regularFileAt: workspace.appendingPathComponent($1))
            }
        }

        /// The library's files an import can be stopped by: the deck's, those
        /// beside it, and its pictures.
        func library(_ store: LampPresentationDeckStore) -> [String: LampFileIdentity] {
            var found: [String: LampFileIdentity] = [:]
            found["folder"] = try? LampFileIdentity(url: store.decksDirectoryURL)
            found["deck"] = deckID.flatMap { try? LampFileIdentity(url: store.deckFileURL(for: $0)) }
            for name in names { found[name] = store.assetURL(forAssetPath: name).flatMap { try? LampFileIdentity(url: $0) } }
            return found
        }
    }

    /// How long a failure stands with nothing seen to change.
    static let wait: TimeInterval = 60

    struct Failure {
        let given: Given, library: [String: LampFileIdentity]
        /// What the library had of the deck when this was first tried.
        let found: LampPresentationDeck?
        let at: Date
        var anotherIsAsked = false
        let error: any Error

        init(given: Given, library: [String: LampFileIdentity], found: LampPresentationDeck?, at: Date, error: any Error) {
            (self.given, self.library, self.found, self.at, self.error) = (given, library, found, at, error)
        }

        /// Whether the import can be tried again. A clock set back counts
        /// as time passing, or it would hold the import up.
        func isOver(_ now: Given, _ library: [String: LampFileIdentity], _ date: Date) -> Bool {
            anotherIsAsked || now != given || library != self.library || abs(date.timeIntervalSince(at)) >= LampDeckImportAttempts.wait
        }
    }

    enum Attempt {
        case saved(artifact: String, LampWorkspaceDeckImport.Outcome)
        case failed(Failure)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var attempts: [Place: Attempt] = [:]

    static func last(in place: Place) -> Attempt? { lock.withLock { attempts[place] } }
    static func note(_ attempt: Attempt, in place: Place) { lock.withLock { attempts[place] = attempt } }

    static func allowAnother(in workspace: URL) {
        let path = workspace.standardizedFileURL.path
        lock.withLock {
            for (place, attempt) in attempts where place.workspace == path {
                guard case .failed(var failure) = attempt else { continue }
                failure.anotherIsAsked = true
                attempts[place] = .failed(failure)
            }
        }
    }
}

public extension LampPresentationImportStatus {
    /// What an import says it did: the same words from the import and from
    /// the launch sweep's migration of a status an earlier Lamp wrote.
    static func importedMessage(title: String, destinationName: String, advisories: Int) -> String {
        advisories == 0
            ? "Imported \(title) into Slide Studio (\(destinationName))."
            : "Imported \(title) into Slide Studio with \(advisories) "
                + "note\(advisories == 1 ? "" : "s") for the agent."
    }

    /// Whether `issue` is one an earlier Lamp's import took from working the
    /// charts out from the library, or from validating the deck once they
    /// were: a warning about a chart as a whole (`chart`), its source, or its
    /// values. The validator's own warnings about what the agent wrote name a
    /// field of the source (`chart.source.range`), never the source itself.
    static func isFromTheLibrary(_ issue: Issue) -> Bool {
        isFromTheLibrary(path: issue.path, severity: issue.severity)
    }

    static func isFromTheLibrary(path: String, severity: String) -> Bool {
        guard severity == "warning" else { return false }
        return path == "chart" || path.hasSuffix(".chart.source") || path.hasSuffix(".chart.values")
    }

    /// This status as the push channel may hold it (record 0110): an earlier
    /// Lamp wrote its import's chart diagnostics here, worked out from the
    /// library. The import's account of itself stays; those go, and the
    /// message counts what is left. Nil when there is nothing to take out.
    func withoutLibraryDiagnostics(destinationName: String) -> LampPresentationImportStatus? {
        let kept = issues.filter { !Self.isFromTheLibrary($0) }
        guard kept.count != issues.count else { return nil }
        var migrated = self
        migrated.issues = kept
        if outcome == .imported {
            migrated.message = Self.importedMessage(
                title: deckTitle ?? "the deck",
                destinationName: destinationName,
                advisories: kept.filter { $0.severity == "warning" }.count
            )
        }
        return migrated
    }
}
