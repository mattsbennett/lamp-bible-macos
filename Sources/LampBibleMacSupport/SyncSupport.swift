import Foundation
import LampCore
import LampModuleKit

/// Preserve the support module's public archive name while the codec lives in core.
public typealias LampSyncArchive = LampModuleKit.LampSyncArchive

/// The presentations sync kept another file beside on this Mac: those the
/// person has yet to be told of, and those they have dismissed. A pass that
/// stops part way settles the same one again, and it isn't said twice.
public struct LampKeptPresentations: Codable, Equatable, Sendable {
    private struct Item: Codable, Equatable, Sendable {
        let library: String
        let deck: LampSyncLibraryPass.KeptDeck
        var dismissed = false

        func isSame(_ library: String, _ other: LampSyncLibraryPass.KeptDeck) -> Bool {
            LampExactID.same(self.library, library) && LampExactID.same(deck.path, other.path)
                && LampExactID.same(deck.keptAs, other.keptAs) && deck.digest == other.digest
        }
    }

    private var items: [Item] = []

    /// What was stored, or nothing where it can't be read.
    public init(stored: Data?) {
        if let stored, let held = try? JSONDecoder().decode(Self.self, from: stored) { self = held }
    }

    public var stored: Data? { try? JSONEncoder().encode(self) }

    private static func key(_ root: URL) -> String { root.standardizedFileURL.path }

    public func waiting(inLibraryAt root: URL) -> [LampSyncLibraryPass.KeptDeck] {
        items.filter { !$0.dismissed && LampExactID.same($0.library, Self.key(root)) }.map(\.deck)
    }

    public mutating func add(_ kept: [LampSyncLibraryPass.KeptDeck], inLibraryAt root: URL) {
        let library = Self.key(root), folder = LampPresentationDeckStore(rootURL: root).decksDirectoryURL
        // A dismissed one is remembered for as long as its file is there.
        items.removeAll {
            $0.dismissed && LampExactID.same($0.library, library)
                && !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.deck.keptAs).path)
        }
        for deck in kept where !items.contains(where: { $0.isSame(library, deck) }) {
            items.append(Item(library: library, deck: deck))
        }
    }

    public mutating func dismiss(_ shown: [LampSyncLibraryPass.KeptDeck], inLibraryAt root: URL) {
        let library = Self.key(root)
        for index in items.indices where shown.contains(where: { items[index].isSame(library, $0) }) {
            items[index].dismissed = true
        }
    }

    /// What happened to these, a sentence or two for each way it can. It
    /// stays up until it's dismissed, so it says what Lamp did and nothing of
    /// what the library holds now.
    public static func message(_ kept: [LampSyncLibraryPass.KeptDeck]) -> String {
        // A deck kept more than once is one deck, by the name it had last.
        var names: [LampExactID: String] = [:]
        for deck in kept { names[LampExactID(deck.path)] = deck.name }
        func part(
            _ reasons: Set<LampSyncLibraryPass.KeptDeck.Reason>, one: (LampSyncLibraryPass.KeptDeck) -> String,
            oneAgain: String, several: String
        ) -> String? {
            let these = kept.filter { reasons.contains($0.reason) }
            guard let first = these.first else { return nil }
            var seen: Set<LampExactID> = []
            let decks = these.map { LampExactID($0.path) }.filter { seen.insert($0).inserted }
            let named = listed(decks.map { "“\(names[$0] ?? first.name)”" })
            guard decks.count == 1 else { return "The presentations \(named) \(several)" }
            return "The presentation \(named) " + (these.count == 1 ? one(first) : oneAgain)
        }
        return [
            part([.savedLaterHere, .sentLaterThere], one: {
                "was changed on this Mac and on another device. " + ($0.reason == .savedLaterHere
                    ? "This Mac’s version was saved later, so Lamp kept it in your library and put the other in a file beside it."
                    : "The other device’s version was sent later, so Lamp put it in your library and kept this Mac’s in a file beside it.")
            }, oneAgain: "was changed on this Mac and on another device more than once. Each time, Lamp kept the later version "
                + "in your library and put the other in a file beside it.",
            several: "were changed on this Mac and on another device. Lamp kept the later version of each in your library "
                + "and put the others in files beside them."),
            part([.undated], one: { _ in
                "was different on the server, and Lamp couldn’t tell which version was saved last. It put the server’s "
                    + "in your library and kept this Mac’s in a file beside it."
            }, oneAgain: "was different on the server more than once, and Lamp couldn’t tell which version was saved last. "
                + "Each time, it put the server’s in your library and kept this Mac’s in a file beside it.",
            several: "were different on the server, and Lamp couldn’t tell which versions were saved last. It put the server’s "
                + "in your library and kept this Mac’s in files beside them."),
            part([.damaged], one: { _ in
                "had a damaged file on this Mac, so Lamp brought back the server’s copy and kept the damaged file beside it."
            }, oneAgain: "had a damaged file on this Mac more than once. Each time, Lamp brought back the server’s copy and kept "
                + "the damaged file beside it.",
            several: "had damaged files on this Mac, so Lamp brought back the server’s copies and kept the damaged files beside them.")
        ].compactMap { $0 }.joined(separator: " ")
    }

    /// Where the files were put, naming each one.
    public static func files(_ kept: [LampSyncLibraryPass.KeptDeck]) -> String {
        "Kept in the \(LampPresentationDeckStore.directoryName) folder of your library: "
            + kept.map(\.keptAs).formatted(.list(type: .and))
    }

    private static func listed(_ names: [String]) -> String {
        (names.prefix(3) + (names.count > 3 ? ["\(names.count - 3) more"] : [])).formatted(.list(type: .and))
    }
}

/// What a sync pass may say about itself in a log anybody can read.
public enum LampSyncDiagnostics {
    /// The folders a set of member paths falls under, for a line that says
    /// where a fault is without naming the reader's own files.
    ///
    /// Only the layout's own folder names are ever said, and a second
    /// component only where the layout fixes it. Everything else is the first
    /// component alone.
    ///
    /// Two reviewer findings, in order. Taking the first two components of
    /// the whole path named the reader's file: a path two deep is a folder
    /// and a filename, so a review at `WritingReview/<id>__<document>.json`
    /// gave up the document's name. Taking two components of the *directory*
    /// part fixed that one and not the next: a book's picture lives at
    /// `BookMedia/<module-id>/…`, and a module id carries words from the
    /// book's title, so a shared diagnostic still said which books the reader
    /// has. The only safe rule is to say nothing a reader or a publisher
    /// named, so the second component is kept for the layout's own folders
    /// and dropped everywhere else.
    public static func folders(named paths: some Sequence<String>) -> String {
        /// The layout's own second components — names the app chose, not the
        /// reader. `Workspaces/` holds several kinds and which one is the
        /// diagnosis, so these are worth telling apart.
        let fixedSecondComponents: Set<String> = [
            "Workspaces/Writing", "Workspaces/Devotionals", "Workspaces/Presentations",
            "Workspaces/Skills", "Workspaces/Conversations",
        ]
        var folders: Set<String> = []
        for path in paths {
            let parts = LampPath.components(path)
            guard let first = parts.first, parts.count > 1 else {
                folders.insert("(the library's own folder)")
                continue
            }
            let directory = parts.dropLast()
            let twoDeep = directory.prefix(2).joined(separator: "/")
            folders.insert(fixedSecondComponents.contains(twoDeep) ? twoDeep : first)
        }
        return folders.sorted().joined(separator: ", ")
    }
}

public typealias WorkspaceFileLedger = LampWorkspaceFileLedger
public typealias WorkspaceSourceAct = LampWorkspaceSourceAct

/// The Mac's existing query names forward to the shared workspace queries.
extension LampWorkspaceSync {
    public static func claimableRevisionMembers(
        among members: some Collection<String>,
        heldAsFiles: Set<String>
    ) -> Set<String> {
        LampWorkspaceSources.claimableRevisionMembers(among: members, heldAsFiles: heldAsFiles)
    }

    @WritingWorkspaceFiles
    public static func sourceAttachmentTimes(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> [String: Int64] {
        LampWorkspaceSources.sourceAttachmentTimes(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    static func isHere(
        _ relativePath: String, inContextOf workspace: URL, fileManager: FileManager = .default
    ) -> Bool {
        LampWorkspaceSources.isHere(relativePath, inContextOf: workspace, fileManager: fileManager)
    }

    static func reachesWithoutALink(_ relativePath: String, under context: URL) -> Bool {
        LampWorkspaceSources.reachesWithoutALink(relativePath, under: context)
    }

    @WritingWorkspaceFiles
    public static func sourcesNotHere(
        in workspace: URL, fileManager: FileManager = .default
    ) -> [String: WorkspaceSourceAct] {
        LampWorkspaceSources.sourcesNotHere(in: workspace, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func requestedOffloads(
        inLibraryAt libraryRoot: URL, fileManager: FileManager = .default
    ) -> [(workspace: URL, paths: [String])] {
        LampWorkspaceSources.requestedOffloads(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func leavingSourceNames(
        in workspace: URL, fileManager: FileManager = .default
    ) -> [String] {
        LampWorkspaceSources.leavingSourceNames(in: workspace, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func offloadedSourceNames(in workspace: URL) -> [String] {
        LampWorkspaceSources.offloadedSourceNames(in: workspace)
    }

    @WritingWorkspaceFiles
    public static func takeReturnNotices(
        inLibraryAt libraryRoot: URL, fileManager: FileManager = .default
    ) -> (changed: [String], unmarked: [String]) {
        LampWorkspaceSources.takeReturnNotices(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @WritingWorkspaceFiles
    public static func awaitedSourceNames(in workspace: URL) -> [String] {
        LampWorkspaceSources.awaitedSourceNames(in: workspace)
    }

    @discardableResult
    @WritingWorkspaceFiles
    public static func forgetActsNoLongerOnTheServer(
        inLibraryAt libraryRoot: URL,
        deleted: Set<String>,
        fileManager: FileManager = .default
    ) -> [String] {
        LampWorkspaceSources.forgetActsNoLongerOnTheServer(
            inLibraryAt: libraryRoot, deleted: deleted, fileManager: fileManager
        )
    }

    static func destinationIsObstructed(_ relativePath: String, inContextOf workspace: URL) -> Bool {
        LampWorkspaceSources.destinationIsObstructed(relativePath, inContextOf: workspace)
    }

    @WritingWorkspaceFiles
    public static func noteSourcesTheServerDoesNotName(
        inLibraryAt libraryRoot: URL,
        members: Set<String>,
        deleted: Set<String>,
        fileManager: FileManager = .default
    ) {
        LampWorkspaceSources.noteSourcesTheServerDoesNotName(
            inLibraryAt: libraryRoot, members: members, deleted: deleted, fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    static func unaccountedSourceNames(in workspace: URL) -> Set<String> {
        LampWorkspaceSources.unaccountedSourceNames(in: workspace)
    }

    @WritingWorkspaceFiles
    public static func sourcesOnlyOnTheServer(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> LampWorkspaceSources.ServerSourceInventory {
        LampWorkspaceSources.sourcesOnlyOnTheServer(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    @discardableResult
    @WritingWorkspaceFiles
    public static func askForEverySourceOnTheServer(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Int {
        LampWorkspaceSources.askForEverySourceOnTheServer(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    public static func mayPointSync(at destination: String?, heldBy: String?) -> Bool {
        LampWorkspaceSources.mayPointSync(at: destination, heldBy: heldBy)
    }

    public static func mayReconcileOffloads(
        withManifestOf observed: String, heldBy: String?
    ) -> Bool {
        LampWorkspaceSources.mayReconcileOffloads(withManifestOf: observed, heldBy: heldBy)
    }

    @WritingWorkspaceFiles
    public static func offloadedSources(
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Set<String> {
        LampWorkspaceSources.offloadedSources(inLibraryAt: libraryRoot, fileManager: fileManager)
    }

    public static func namesAsource(_ path: String) -> Bool {
        LampWorkspaceSources.namesAsource(path)
    }

    @WritingWorkspaceFiles
    public static func revisionMembersHeldWithoutAFile(
        members: some Collection<String>,
        heldAsFiles: Set<String>,
        inLibraryAt libraryRoot: URL,
        fileManager: FileManager = .default
    ) -> Set<String> {
        LampWorkspaceSources.revisionMembersHeldWithoutAFile(
            members: members, heldAsFiles: heldAsFiles, inLibraryAt: libraryRoot, fileManager: fileManager
        )
    }
}

public struct LampWebDAVCredentials: Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public struct LampWebDAVClient: Sendable, LampSyncRemoteStore {
    public let baseURL: URL
    public let credentials: LampWebDAVCredentials?
    private let storage: LampWebDAVStorage

    public init(
        baseURL: URL,
        credentials: LampWebDAVCredentials? = nil,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.storage = LampWebDAVStorage(
            baseURL: baseURL,
            credentials: credentials.map {
                .init(username: $0.username, password: $0.password)
            },
            session: session
        )
    }

    public func download(filename: String) async throws -> Data? {
        try validateFilename(filename)
        return try await mapped { try await storage.download(filename) }
    }

    public func download(relativePath: String) async throws -> Data? {
        try await mapped { try await storage.download(relativePath) }
    }

    public func read(path: String) async throws -> LampSyncRemoteFile? {
        try await mapped { try await storage.read(path: path) }
    }

    /// Forwarded, or the protocol's default fetches the whole body: an
    /// offload's read-back asks for no more than the copy it expects.
    public func readPrefix(path: String, count: Int) async throws -> LampSyncRemoteFile? {
        try await mapped { try await storage.readPrefix(path: path, count: count) }
    }

    public func list(directory: String) async throws -> [LampSyncRemoteEntry]? {
        try await mapped { try await storage.list(directory: directory) }
    }

    public func revision(path: String) async throws -> String? {
        try await mapped { try await storage.revision(path: path) }
    }

    public func write(
        _ data: Data,
        to path: String,
        condition: LampSyncWriteCondition
    ) async throws -> String? {
        try await mapped { try await storage.write(data, to: path, condition: condition) }
    }

    /// The streaming counterparts, forwarded so the Mac streams too. Without
    /// them the protocol's defaults hold the whole body in memory, and the
    /// archive is the whole library.
    public func read(path: String, into url: URL) async throws -> LampSyncDownloadedFile? {
        try await mapped { try await storage.read(path: path, into: url) }
    }

    public func write(
        fileAt url: URL,
        to path: String,
        condition: LampSyncWriteCondition
    ) async throws -> String? {
        try await mapped { try await storage.write(fileAt: url, to: path, condition: condition) }
    }

    /// Forwarded rather than left to the protocol's default, which throws
    /// `deleteUnsupported`: a store that cannot delete never reaps a
    /// tombstoned file, so the bytes would stay on the server for good.
    public func delete(path: String, condition: LampSyncWriteCondition) async throws {
        try await mapped { try await storage.delete(path: path, condition: condition) }
    }

    public func upload(_ data: Data, filename: String) async throws {
        try validateFilename(filename)
        try await mapped { try await storage.upload(data, to: filename) }
    }

    public func upload(_ data: Data, relativePath: String) async throws {
        try await mapped { try await storage.upload(data, to: relativePath) }
    }

    public func createDirectory(_ directory: String) async throws {
        let path = directory.unicodeScalars.last == "/" ? directory : directory + "/"
        try await mapped { try await storage.createDirectory(path) }
    }

    public func listModuleFilenames(directory: String) async throws -> [String] {
        let items = try await LampSyncModuleFolder.list(in: self, directory: directory)
        var seen = Set<String>()
        return items.compactMap { seen.insert($0.name).inserted ? $0.name : nil }
    }

    public func makeRequest(method: String, filename: String) throws -> URLRequest {
        try validateFilename(filename)
        do {
            return try storage.makeRequest(method: method, path: filename)
        } catch LampWebDAVStorage.StorageError.invalidPath {
            throw LampSyncError.unsafeArchivePath
        }
    }

    private func validateFilename(_ filename: String) throws {
        guard !filename.unicodeScalars.contains("/"), !filename.contains("..") else {
            throw LampSyncError.unsafeArchivePath
        }
    }

    private func mapped<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch LampWebDAVStorage.StorageError.invalidPath {
            throw LampSyncError.unsafeArchivePath
        } catch LampWebDAVStorage.StorageError.invalidResponse,
                LampWebDAVStorage.StorageError.invalidXML {
            throw LampSyncError.invalidResponse
        } catch LampWebDAVStorage.StorageError.preconditionFailed {
            throw LampSyncError.remoteChanged
        } catch LampWebDAVStorage.StorageError.httpStatus(let code) {
            throw LampSyncError.httpStatus(code)
        }
    }
}

/// Compatibility adapters are shared with iOS through LampModuleKit.
public typealias LampWebDAVPersonalArchiveKind = LampModuleKit.LampWebDAVPersonalArchiveKind
public typealias LampWebDAVPersonalArchiveAdapter = LampModuleKit.LampWebDAVPersonalArchiveAdapter

/// What the Sync pane says above the list of decisions waiting.
///
/// Counted by kind rather than lumped together: "2 notes" tells someone where
/// to look in a way "2 items" does not.
public enum SyncConflictSummary {
    public static func text(for conflicts: [LampSyncConflict]) -> String {
        guard !conflicts.isEmpty else { return "" }
        let notes = conflicts.filter { $0.kind == .note }.count
        let writings = conflicts.count - notes
        var phrases: [String] = []
        if writings > 0 { phrases.append(writings == 1 ? "one writing" : "\(writings) writings") }
        if notes > 0 { phrases.append(notes == 1 ? "one note" : "\(notes) notes") }
        let subject = phrases.joined(separator: " and ")
        let capitalised = subject.prefix(1).uppercased() + subject.dropFirst()
        let verb = conflicts.count == 1 ? "was" : "were"
        let kept = conflicts.count == 1
            ? "Your copy is the one being kept"
            : "Your copies are the ones being kept"
        return "\(capitalised) \(verb) changed on two devices at the same moment, "
            + "so sync cannot tell which came later. \(kept) until you choose."
    }
}

/// The document bodies a sync pass has installed in a workspace, by digest.
///
    /// A pass this Mac has been asked for that its own work would not start.
    ///
    /// The automatic pass runs when something a pass *carries* has changed —
    /// `LampSyncLocalWork.marks` reads the workspaces' files, and deliberately
    /// not the bookkeeping beside them, so that a pass writing its own ledger
    /// does not wake the next one. Asking for an offloaded source back writes
    /// only that bookkeeping: no file changes, so nothing would notice, and
    /// on an idle library Download waited for some unrelated edit before the
    /// file came home.
    ///
    /// So the ask is recorded here, and picked up by whichever comes first:
    /// the pane asking the controller directly, the reader window's poll, or
    /// the end of a pass that was already running when it was made.
    @MainActor
    public enum LampSyncRequest {
        private static var isPending = false

        /// Ask for a pass. Costs nothing if one is already wanted.
        public static func wantAPass() { isPending = true }

        /// Whether a pass was asked for, clearing the ask.
        public static func takePending() -> Bool {
            defer { isPending = false }
            return isPending
        }
    }
