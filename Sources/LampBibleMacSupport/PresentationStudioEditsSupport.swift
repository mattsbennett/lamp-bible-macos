import Foundation
import LampCore
import LampModuleKit

/// Tells the writer's edits in Slide Studio apart from Lamp's own changes to a
/// deck, so an agent can be warned before it overwrites them.
///
/// There are three copies of a deck, and until this only two of them were ever
/// compared. `presentation.lampdeck` is the agent's; the library's is Slide
/// Studio's; and `.lamp/presentation-imported.lampdeck` records the artifact
/// Lamp last took, which is how it knows the *agent* has written something new.
/// Nothing watched the library copy, so an editor's work was invisible to the
/// next import that replaced it.
public enum LampPresentationStudioEdits {
    /// A copy of the deck exactly as Lamp last wrote it into the library.
    ///
    /// Deliberately not the workspace artifact. Lamp changes a deck on its way
    /// in — it stamps the source, resolves the speaker notes, rewrites asset
    /// paths — so the artifact and the library copy are never identical, and
    /// comparing against the artifact would report every clean import as an
    /// edit. Comparing against what Lamp *wrote* reports only what someone
    /// else has done since.
    static let filename = "presentation-in-library.lampdeck"

    public static func markerURL(in workspace: URL) -> URL {
        workspace
            .appendingPathComponent(".lamp", isDirectory: true)
            .appendingPathComponent(filename)
    }

    /// Records the deck Lamp has just written into the library, without
    /// anything worked out from a module: the only way Lamp writes this
    /// marker into a workspace (record 0110).
    ///
    /// The marker sits in the agent's workspace, written unasked. What Lamp
    /// pushes there is a function of the agent's own deck, the writing and
    /// Studio's edits; a chart's values, headword and sources reach an agent
    /// only as the answer to a call it made, under the policy of that call.
    public static func recordImported(_ deck: LampPresentationDeck, in workspace: URL) {
        recordWritten(deck.withoutWorkedOutValues, in: workspace)
    }

    /// Rewrites what an earlier Lamp pushed into every workspace, once at
    /// launch, as the push channel may hold it (record 0110): each marker
    /// without its chart values, and each import status without the chart
    /// diagnostics worked out from the library. A workspace never opened
    /// again is just where an agent in a shell would still read them.
    ///
    /// Each workspace is read and rewritten under the lock an import writes
    /// under, so the sweep never puts back a marker or a status an import
    /// replaced between its read and its write. A link anywhere on the way
    /// (`AgentWorkspaces`, a kind of workspace, a workspace, `.lamp`, the
    /// files) is passed by: it could lead into another library's workspace.
    /// `afterReading` is for a test to act between the read and the write.
    public static func sweepMarkers(
        libraryRootURL: URL,
        fileManager: FileManager = .default,
        afterReading: ((URL) -> Void)? = nil
    ) {
        func isPlainFolder(_ url: URL) -> Bool {
            (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        }
        func isNotALink(_ url: URL) -> Bool {
            (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) != .typeSymbolicLink
        }
        func folders(in folder: URL) -> [URL] {
            ((try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter(isPlainFolder)
        }
        let workspaces = libraryRootURL.appendingPathComponent("AgentWorkspaces", isDirectory: true)
        guard isPlainFolder(workspaces) else { return }
        let decks = LampPresentationDeckStore(rootURL: libraryRootURL)
        for kind in folders(in: workspaces) {
            for workspace in folders(in: kind) {
                let lamp = workspace.appendingPathComponent(".lamp", isDirectory: true)
                let statusURL = LampPresentationImportStatusStore.url(in: workspace)
                LampWorkspacePushLock.withLock {
                    if isPlainFolder(lamp), isNotALink(markerURL(in: workspace)),
                       let written = lastWritten(in: workspace) {
                        afterReading?(workspace)
                        let stripped = written.withoutWorkedOutValues
                        if stripped != written { recordWritten(stripped, in: workspace) }
                    }
                    if isNotALink(statusURL),
                       let status = LampPresentationImportStatusStore.read(in: workspace),
                       let migrated = status.withoutLibraryDiagnostics(
                           destinationName: decks.deckFileURL(for: status.deckID ?? "").lastPathComponent
                       ) {
                        LampPresentationImportStatusStore.write(migrated, in: workspace)
                    }
                }
            }
        }
    }

    /// Writes the marker. Internal, so the app can only reach it through
    /// `recordImported` and `sweepMarkers`.
    ///
    /// Never throws into the import path: a marker that cannot be written
    /// costs a warning, and must not stop a deck that otherwise imported.
    static func recordWritten(_ deck: LampPresentationDeck, in workspace: URL) {
        LampWorkspacePushLock.withLock { recordWrittenLocked(deck, in: workspace) }
    }

    private static func recordWrittenLocked(_ deck: LampPresentationDeck, in workspace: URL) {
        let url = markerURL(in: workspace)
        guard let data = try? LampPresentationDeckStore.encodedUnvalidated(deck) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic])
    }

    public static func lastWritten(in workspace: URL) -> LampPresentationDeck? {
        guard let data = try? Data(contentsOf: markerURL(in: workspace)) else { return nil }
        return try? LampPresentationDeckStore.decodeUnvalidated(data)
    }

    /// What the library's copy of `deckID` has that Lamp's last write did not.
    ///
    /// Nil when there is nothing to compare — no marker from a previous
    /// import, or no deck in the library — rather than an empty answer, which
    /// would claim the two agree.
    public static func edits(
        in workspace: URL,
        deckID: String,
        store: LampPresentationDeckStore,
        fileManager: FileManager = .default
    ) -> LampPresentationImportStatus.StudioEdits? {
        guard let written = lastWritten(in: workspace),
              let library = try? store.deck(id: deckID)
        else { return nil }
        let url = store.deckFileURL(for: deckID)
        let changedAt = LampFileModification.date(of: url)
        return compare(library: library, against: written, changedAt: changedAt)
    }

    /// Compares the deck in the library with the one Lamp last wrote there.
    ///
    /// Speaker notes are left out when the deck's notes follow the manuscript.
    /// Lamp derives those from the writing and saves the deck again every time
    /// the writing is saved, so comparing them would report Lamp's own work as
    /// the writer's — and a warning that fires on every prose edit is one an
    /// agent learns to ignore. On a deck whose notes do not follow the
    /// manuscript they are the author's, and are compared like anything else.
    public static func compare(
        library: LampPresentationDeck,
        against written: LampPresentationDeck,
        changedAt: Date? = nil
    ) -> LampPresentationImportStatus.StudioEdits {
        let notesAreDerived = library.followsManuscript || written.followsManuscript
        // A chart's values are Lamp's, worked out from the library, and the
        // marker holds none: the library's own are never an edit.
        let library = library.withoutWorkedOutValues
        let written = written.withoutWorkedOutValues
        func comparable(_ slide: LampPresentationSlide) -> LampPresentationSlide {
            guard notesAreDerived else { return slide }
            var slide = slide
            slide.speakerNotes = ""
            return slide
        }

        // A deck should never hold two slides with one identifier — the
        // validator refuses it — but this reads decks off disk, so it keeps the
        // first rather than trapping on one that slipped through.
        let before = Dictionary(
            written.slides.map { ($0.id, comparable($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        let after = Dictionary(
            library.slides.map { ($0.id, comparable($0)) },
            uniquingKeysWith: { first, _ in first }
        )

        let shared = Set(before.keys).intersection(after.keys)
        var settings = library
        settings.slides = []
        var writtenSettings = written
        writtenSettings.slides = []

        return .init(
            addedSlideIDs: library.slides.map(\.id).filter { before[$0] == nil },
            removedSlideIDs: written.slides.map(\.id).filter { after[$0] == nil },
            changedSlideIDs: library.slides.map(\.id)
                .filter { shared.contains($0) && before[$0] != after[$0] },
            reordered: written.slides.map(\.id).filter(shared.contains)
                != library.slides.map(\.id).filter(shared.contains),
            deckSettingsChanged: settings != writtenSettings,
            changedAt: changedAt
        )
    }

    /// Enough of the library deck's file to tell whether it is worth reading
    /// again. The workspace is looked at several times a second and decoding a
    /// deck with its notes in it is not cheap, so the file is only read when
    /// this has moved.
    public struct Stamp: Equatable, Sendable {
        public var size: Int
        public var modifiedAt: Date

        public init(size: Int, modifiedAt: Date) {
            self.size = size
            self.modifiedAt = modifiedAt
        }
    }

    public static func stamp(
        deckID: String,
        store: LampPresentationDeckStore
    ) -> Stamp? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: store.deckFileURL(for: deckID).path)
        guard let size = (attributes?[.size] as? NSNumber)?.intValue, let modified = attributes?[.modificationDate] as? Date
        else { return nil }
        return Stamp(size: size, modifiedAt: modified)
    }
}

/// One lock for what Lamp pushes into a workspace within this process: an
/// import's marker and status, and the launch sweep's rewrite of both
/// (record 0110). Recursive, as a status write is made inside its own
/// compare.
public enum LampWorkspacePushLock {
    private static let lock = NSRecursiveLock()

    public static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
