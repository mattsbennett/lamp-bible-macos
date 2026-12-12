import Foundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// A slow reader can fall arbitrarily many installations behind. Keep a
/// small window in memory and spill older pairs to private temporary files.
/// Only the producer spills, after unlocking. No consumer waits on the
/// document lock while reading the pair.
final class WorkspaceBodies: @unchecked Sendable {
    static let residentLimit = 8
    var isResident: Bool { lock.withLock { pair != nil } }

    struct Pair: Codable {
        let before: Data?
        let after: Data?
    }

    private let lock = NSLock()
    private var pair: Pair?
    private var file: URL?

    init(_ before: Data?, _ after: Data?) {
        pair = Pair(before: before, after: after)
    }

    func spill() throws {
        // Each pair has a single producer. A concurrent reader can still
        // use the resident copy while the temporary file is being written.
        guard let pair = lock.withLock({ pair }) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PropertyListEncoder().encode(pair).write(to: url, options: .withoutOverwriting)
        lock.withLock {
            file = url
            self.pair = nil
        }
    }

    func read() throws -> Pair {
        try lock.withLock {
            if let pair { return pair }
            guard let file else { throw CocoaError(.fileReadUnknown) }
            return try PropertyListDecoder().decode(Pair.self, from: Data(contentsOf: file))
        }
    }

    deinit {
        if let file { try? FileManager.default.removeItem(at: file) }
    }
}

/// A subscription begins before the opening read. Each editor retains its
/// own outstanding changes, even while another editor finishes leaving.
final class WorkspaceDocumentsTakenIn: @unchecked Sendable {
    struct Change {
        let id: UUID
        let url: URL
        let generation: UInt64
        let source: LampDocumentPublication.Source
        let bodies: WorkspaceBodies
        let duringOpening: Bool
    }

    private let lock = NSLock()
    private var pending: [Data: [Change]] = [:]
    private var opening = true

    private struct Recent { weak var pair: WorkspaceBodies? }
    private var recent: [Recent] = []
    private var watched = Set<Data>()
    private var subscription: LampDocumentPublication.Subscription?
    private let prefix: Data

    init(in workspace: URL) {
        // Derive the directory from a child route so it goes through
        // the same parent resolution as every publication.
        prefix = LampDocumentPublication.route(workspace.appendingPathComponent("x")).dropLast()
        subscription = LampDocumentPublication.Subscription { [weak self] change in
            self?.receive(change)
        }
    }

    func finishedOpening() {
        lock.withLock { opening = false }
    }

    private func receive(_ change: LampDocumentPublication) -> (@Sendable () -> Void)? {
        guard change.route.starts(with: prefix) else { return nil }
        // Nested context attachments can be very large. Only a hand-opened
        // one has an editor. At the top level also watch for new companions.
        let companion = isCompanion(change.url, route: change.route)
        let older: WorkspaceBodies? = lock.withLock {
            guard companion || watched.contains(change.route) else { return nil }
            let bodies = WorkspaceBodies(change.before.data, change.installed)
            pending[change.route, default: []].append(Change(
                id: change.id, url: change.url, generation: change.generation, source: change.source,
                bodies: bodies, duringOpening: opening
            ))
            recent.append(Recent(pair: bodies))
            return recent.count > WorkspaceBodies.residentLimit ? recent.removeFirst().pair : nil
        }
        guard let older else { return nil }
        // If temporary storage fails keep the originals for this look.
        return { try? older.spill() }
    }

    private func isCompanion(_ url: URL, route: Data) -> Bool {
        !route.dropFirst(prefix.count).contains(UInt8(ascii: "/"))
            && LampWritingWorkspaceLayout.isDocumentName(url.lastPathComponent)
    }

    @discardableResult
    func watch(_ url: URL) -> Data? {
        let route = LampDocumentPublication.route(url)
        guard !isCompanion(url, route: route) else { return nil }
        return lock.withLock { watched.insert(route).inserted ? route : nil }
    }

    func stopWatching(_ route: Data) {
        let removed = lock.withLock {
            watched.remove(route)
            return pending.removeValue(forKey: route)
        }
        withExtendedLifetime(removed) {}
    }

    // Keep receiving while history drains. Once the queue looks empty,
    // detach and let every committed reservation reach it before the last take.
    func takeForExit() async -> [Data: [Change]] {
        if lock.withLock({ pending.isEmpty }) { await subscription?.finish() }
        return lock.withLock {
            let batch = pending
            pending = [:]
            return batch
        }
    }

    // A file may have both arrived and gone between two listings.
    var outstanding: [URL] { lock.withLock { pending.values.compactMap { $0.last?.url } } }

    func changes(at url: URL, after position: UInt64, through generation: UInt64) -> [Change] {
        let route = LampDocumentPublication.route(url)
        let entries = lock.withLock { pending[route] ?? [] }
        return entries.filter { $0.generation > position && $0.generation <= generation }
    }

    func accepted(at url: URL, through generation: UInt64) {
        let route = LampDocumentPublication.route(url)
        // Release temporary files outside the subscription lock.
        let removed = lock.withLock { () -> [Change]? in
            guard let entries = pending[route], let first = entries.first, first.generation <= generation,
                  let last = entries.last else { return nil }
            pending[route] = last.generation <= generation ? nil : entries.filter { $0.generation > generation }
            return entries
        }
        withExtendedLifetime(removed) {}
    }
}

struct PendingWorkspaceRevision: Sendable {
    let kind: DevotionalAgentRevisionKind
    let before: String
    let after: String
    var turnID: UUID?
    var eventID: UUID?

    func record(for path: String, in workspace: URL) async throws {
        try await WorkspaceHistoryStore.record(self, path: path, in: workspace)
    }
}

enum WorkspaceHistoryStore {
    // Local to this workspace, outside the revisions exported by sync.
    // A new writer has no baseline with which to clear an older writer's evidence.
    @WritingWorkspaceFiles
    static func updateRefusals(in workspace: URL, writer: UUID, turns: Set<UUID>) throws {
        let files = FileManager.default
        let directory = workspace.appendingPathComponent(".lamp/unverified-turns")
        guard files.fileExists(atPath: workspace.path) else { throw CocoaError(.fileNoSuchFile) }
        for folder in [directory.deletingLastPathComponent(), directory] {
            if !files.fileExists(atPath: folder.path) {
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw CocoaError(.fileWriteNoPermission) }
        }
        // Reconcile against disk so a partial write can also be retried.
        let suffix = "." + writer.uuidString
        let wanted = Set(turns.map { $0.uuidString + suffix })
        let current = Set(try files.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(suffix) })
        for name in wanted.subtracting(current) {
            try Data().write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        for name in current.subtracting(wanted) {
            try files.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    @WritingWorkspaceFiles
    static func hasRefusal(for turns: [UUID], in workspace: URL) throws -> Bool {
        let directory = workspace.appendingPathComponent(".lamp/unverified-turns")
        let wanted = Set(turns.map(\.uuidString))
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory.path).contains {
                wanted.contains(($0 as NSString).deletingPathExtension)
            }
        } catch CocoaError.fileReadNoSuchFile { return false }
    }

    @WritingWorkspaceFiles
    static func record(_ revision: PendingWorkspaceRevision, path: String, in workspace: URL) throws {
        guard FileManager.default.fileExists(atPath: workspace.path) else { throw CocoaError(.fileNoSuchFile) }
        try DevotionalAgentRevisionStore.record(
            kind: revision.kind, turnID: revision.turnID, documentPath: path,
            before: revision.before, after: revision.after, observedCompanion: true,
            eventID: revision.eventID, in: workspace
        )
    }
}

/// Reserve synchronously. A barrier follows all reservations, including
/// those added while it was waiting. Failure belongs to the affected turn,
/// even after the editor that observed it has closed.
@MainActor
final class WorkspaceHistoryWriter {
    private static var writers: [Data: WorkspaceHistoryWriter] = [:]

    static func writer(in workspace: URL) -> WorkspaceHistoryWriter {
        let route = LampDocumentPublication.route(workspace)
        if let existing = writers[route] { return existing }
        let writer = WorkspaceHistoryWriter(workspace)
        writers[route] = writer
        return writer
    }

    let workspace: URL
    private var last: Task<Void, Error>?
    private var sequence = 0
    private struct Recent { weak var bodies: WorkspaceBodies? }
    private var recent: [Recent] = []
    private let spills = DispatchQueue(label: "Lamp.WorkspaceHistory.spill", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: WorkspaceBodies.residentLimit / 2)
    var spill: @Sendable (WorkspaceBodies) -> Void = { try? $0.spill() }
    private var spellings: [String: Set<String>] = [:]

    func remember(_ old: String, as new: String) {
        let family = (spellings[old] ?? [old]).union(spellings[new] ?? [new])
        for path in family { spellings[path] = family }
    }

    func aliases(of path: String) -> Set<String> { spellings[path] ?? [] }

    enum Obstruction: Hashable {
        case document(UUID, Data)
        case listing(UUID)
    }

    private var failures: [UUID: String] = [:]
    private var retry: [Entry] = []
    private var unreadable: [Obstruction: Set<UUID>] = [:]
    private let writerID = UUID()
    private var marked = Set<UUID>()
    private var pendingMarkers: Task<Void, Never>?
    private var retryMarkers = false
    var beforeWrite: (() async throws -> Void)?
    var waiting: (() -> Void)?

    private init(_ workspace: URL) { self.workspace = workspace }

    // Keep the markers ordered independently of any stalled revision write.
    private func updateMarkers() {
        guard pendingMarkers == nil else { return }
        pendingMarkers = Task {
            defer { pendingMarkers = nil }
            while true {
                let turns = unreadable.values.reduce(into: Set(failures.keys)) { $0.formUnion($1) }
                    .union(retry.compactMap(\.turn))
                guard retryMarkers || turns != marked else { return }
                do {
                    try await WorkspaceHistoryStore.updateRefusals(in: workspace, writer: writerID, turns: turns)
                    marked = turns
                    retryMarkers = false
                } catch {
                    retryMarkers = true
                    return
                }
            }
        }
    }

    func obstruct(_ key: Obstruction, turn: UUID?) {
        if let turn, unreadable[key, default: []].insert(turn).inserted { updateMarkers() }
    }

    func missingBaseline(for turn: UUID?) {
        if let turn {
            failures[turn] = "The workspace could not be read before this turn began."
            updateMarkers()
        }
    }

    func isObstructed(_ key: Obstruction) -> Bool { unreadable[key] != nil }

    func resolved(_ key: Obstruction, changedFile: URL? = nil) {
        let turns = unreadable.removeValue(forKey: key) ?? []
        guard !turns.isEmpty else { return }
        if let changedFile {
            for turn in turns {
                failures[turn] = "The file \(changedFile.lastPathComponent) changed while it could not be read."
            }
        }
        updateMarkers()
    }

    func wait() async {
        retryIfNeeded()
        while last != nil || pendingMarkers != nil {
            if let task = last {
                waiting?()
                _ = await task.result
            }
            await pendingMarkers?.value
        }
    }

    // One attempt per idle poll or barrier, even if storage stays unavailable.
    func retryIfNeeded() {
        if retryMarkers { updateMarkers() }
        if last == nil, !retry.isEmpty { record([]) }
    }

    func refusal(for turns: [UUID]) async -> String? {
        await wait()
        for turn in turns {
            if let error = failures[turn] { return "Couldn’t verify this turn’s history. " + error }
            if retry.contains(where: { $0.turn == turn }) {
                return "Couldn’t verify this turn’s history. Nothing was changed."
            }
            if unreadable.values.contains(where: { $0.contains(turn) }) {
                return "A document from this turn could not be read. Nothing was changed."
            }
        }
        do {
            if try await WorkspaceHistoryStore.hasRefusal(for: turns, in: workspace) {
                return "Couldn’t verify this turn’s history. Nothing was changed."
            }
        } catch { return "Couldn’t verify this turn’s history. " + error.localizedDescription }
        return nil
    }

    @discardableResult
    func reserve(
        entries: [Entry]? = nil, _ work: @escaping () async throws -> Void
    ) -> Task<Void, Error> {
        sequence += 1
        let number = sequence
        let preceding = last
        let task = Task {
            defer { if sequence == number { last = nil } }
            if let preceding {
                waiting?()
                _ = await preceding.result
            }
            do {
                try await beforeWrite?()
            } catch {
                if let entries { try await write(entries, unavailable: error) }
                throw error
            }
            if let entries { try await write(entries) }
            try await work()
        }
        last = task
        return task
    }

    // Only publications can safely retry an attempted write. Later entries
    // for that route wait behind it without attempting their first write.
    private func write(_ entries: [Entry], unavailable: Error? = nil) async throws {
        let pending = retry
        var remaining: [Entry] = []
        var blocked: [Data: Error] = [:]
        var failure: Error?
        for (index, entry) in (pending + entries).enumerated() {
            let route = LampDocumentPublication.route(workspace.appendingPathComponent(entry.path))
            let retrying = index < pending.count
            let deferred = blocked[route] != nil || (retrying && unavailable != nil)
            do {
                if let error = blocked[route] ?? unavailable { throw error }
                try await entry.write(in: workspace)
                if retrying { entry.report?(entry.path, nil) }
            } catch {
                if entry.event != nil || deferred {
                    remaining.append(entry)
                    blocked[route] = error
                } else if let turn = entry.turn {
                    failures[turn] = error.localizedDescription
                }
                entry.report?(entry.path, "Revision history could not be updated. " + error.localizedDescription)
                if !retrying { failure = error }
            }
        }
        retry = remaining
        if failure != nil || !pending.isEmpty { updateMarkers() }
        if let failure { throw failure }
    }

    /// The batch references pairs separately so a backlog of full bodies
    /// need never be decoded together, even on a single long look.
    struct Entry {
        let path: String
        let kind: DevotionalAgentRevisionKind
        let turn: UUID?
        let event: UUID?
        let bodies: WorkspaceBodies
        var report: ((String, String?) -> Void)?

        init(_ revision: PendingWorkspaceRevision, path: String, spilled: WorkspaceBodies? = nil) {
            self.path = path
            kind = revision.kind
            turn = revision.turnID
            event = revision.eventID
            bodies = spilled ?? WorkspaceBodies(Data(revision.before.utf8), Data(revision.after.utf8))
        }

        func write(in workspace: URL) async throws {
            let pair = try bodies.read()
            let revision = PendingWorkspaceRevision(
                kind: kind, before: String(decoding: pair.before ?? Data(), as: UTF8.self),
                after: String(decoding: pair.after ?? Data(), as: UTF8.self), turnID: turn, eventID: event
            )
            try await revision.record(for: path, in: workspace)
        }
    }

    // Count the pairs on their way to disk as well as the recent ones.
    // The spill queue needs neither the main actor nor the workspace owner.
    fileprivate func stage(_ entry: Entry) {
        recent.append(Recent(bodies: entry.bodies))
        guard recent.count > WorkspaceBodies.residentLimit / 2,
              let older = recent.removeFirst().bodies else { return }
        slots.wait()
        spills.async { [slots, spill] in
            spill(older)
            slots.signal()
        }
    }

    @discardableResult
    func record(_ entries: [Entry], staged: Bool = false) -> Task<Void, Error> {
        if !staged { entries.forEach(stage) }
        return reserve(entries: entries) {}
    }
}

/// Disk evidence belongs to the editor, independent of its tab and page
/// state. Nil text here means confirmed absence, never an unsuccessful read.
/// Overlapping editors can each record the same external edit. If a
/// download follows, the second edit can end history after that download.
/// Only installations have shared IDs. Matching words across observers
/// could suppress a later turn's genuine edit under another spelling.
@MainActor
final class WorkspaceObservation {
    struct Position {
        var url: URL
        let text: String?
        let generation: UInt64
    }

    let workspace: URL
    let history: WorkspaceHistoryWriter
    let publications: WorkspaceDocumentsTakenIn
    private var positions: [Data: Position] = [:]
    private var routes: [URL: Data] = [:]
    private var unreadable: [Data: URL] = [:]
    // Only this editor can compare a fresh listing with its own positions.
    private let observerID = UUID()
    fileprivate var listingKey: WorkspaceHistoryWriter.Obstruction { .listing(observerID) }
    var needsListing: Bool { history.isObstructed(listingKey) }
    var outstanding: [URL] { publications.outstanding + Array(unreadable.values) }
    fileprivate(set) var initialized = false
    fileprivate var openingFailed = false
    var review: WritingReviewChanges?
    var report: ((String, String?) -> Void)?

    init(in workspace: URL) {
        self.workspace = workspace
        history = WorkspaceHistoryWriter.writer(in: workspace)
        publications = WorkspaceDocumentsTakenIn(in: workspace)
    }

    func position(at url: URL) -> Position? {
        positions[routes[url] ?? LampDocumentPublication.route(url)]
    }

    func failed(_ url: URL, turn: UUID?) {
        let route = LampDocumentPublication.route(url)
        unreadable[route] = url
        history.obstruct(.document(observerID, route), turn: turn)
    }

    fileprivate func finishedListing(_ listing: WorkspaceListing, read: WorkspaceRead) {
        guard needsListing, read.available, unreadable.isEmpty, read.unreadable.isEmpty,
              listing.files.count + listing.omitted.count == listing.documents.count,
              listing.omitted.allSatisfy({ read.omitted[listing.documents[$0].url] != nil }) else { return }
        history.resolved(listingKey)
    }

    func release(_ url: URL) {
        let route = routes[url] ?? LampDocumentPublication.route(url)
        publications.stopWatching(route)
        positions[route] = nil
        unreadable[route] = nil
        routes = routes.filter { $0.value != route }
    }

    private func advance(_ url: URL, text: String?, generation: UInt64) {
        let route = LampDocumentPublication.route(url)
        routes[url] = route
        positions[route] = Position(url: url, text: text, generation: generation)
        publications.accepted(at: url, through: generation)
    }

    func open(_ file: WorkspaceTextFileSnapshot) {
        open(file.url, text: file.contents, generation: file.generation)
    }

    fileprivate func open(_ url: URL, text: String?, generation: UInt64) {
        publications.watch(url)
        let changes = publications.changes(at: url, after: 0, through: generation)
        guard !changes.isEmpty else {
            advance(url, text: text, generation: generation)
            return
        }
        var batch: [ReviewWork] = []
        collect(
            changes, at: url, route: LampDocumentPublication.route(url),
            path: LampPath.relativePath(of: url, under: workspace)
                ?? WorkspaceTextFileStore.relativePath(of: url, in: workspace),
            read: Position(url: url, text: text, generation: generation),
            turn: nil, opening: true, into: &batch
        )
        mark(batch)
    }

    /// The conditional save returns the locked preimage independently of any
    /// installation made by the writer. A refusal has just the first part.
    func save(
        _ observed: LampDocumentPublication.Observation, publication: LampDocumentPublication?,
        document: DevotionalWorkspaceEditorDocument, turn: UUID?, restoring: Bool = false, answering: Bool = false
    ) {
        let before = observed.data.flatMap(WorkspaceTextFileStore.editableText)
        guard observed.data == nil || before != nil else {
            failed(document.url, turn: turn)
            return
        }
        accept(document, text: before, generation: observed.generation, turn: turn)
        guard let publication, let text = publication.installed.flatMap(WorkspaceTextFileStore.editableText) else { return }
        advance(document.url, text: text, generation: publication.generation)
        if !answering, let path = document.revisionPath, !Self.same(before, text) {
            record([.init(.init(kind: restoring ? .restoration : .userEdit, before: before ?? "", after: text), path: path)])
        }
    }

    func prepareTrash(_ document: DevotionalWorkspaceEditorDocument, turn: UUID?) -> String? {
        do {
            let read = try WorkspaceTextFileStore.observeOpened(at: document.url, in: workspace)
            accept(document, text: read.text, generation: read.generation, turn: turn)
            return read.text
        } catch {
            failed(document.url, turn: turn)
            return nil
        }
    }

    func trashed(
        _ document: DevotionalWorkspaceEditorDocument, publication: LampDocumentPublication, turn: UUID?
    ) async {
        guard let text = publication.before.data.flatMap(WorkspaceTextFileStore.editableText) else {
            failed(document.url, turn: turn)
            return
        }
        // Exit may already have drained the subscription. The move itself
        // proves both the last version and the writer's removal.
        var batch: [ReviewWork] = []
        if (position(at: document.url)?.generation ?? 0) < publication.generation {
            collect(document, text: text, generation: publication.before.generation, turn: turn, into: &batch)
            advance(document.url, text: nil, generation: publication.generation)
        }
        mark(batch, discarding: [document.url.standardizedFileURL.path])
        guard let path = document.revisionPath, !text.isEmpty else { return }
        try? await history.record([.init(.init(kind: .userEdit, before: text, after: ""), path: path)]).value
    }

    nonisolated static func same(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }

    fileprivate struct ReviewWork {
        let path: String
        let entries: [WorkspaceHistoryWriter.Entry]
        let external: [Int]
    }

    var declarationDecoded: () -> Void = {}

    fileprivate func mark(_ batch: [ReviewWork], discarding: Set<String> = []) {
        let paths = discarding.union(batch.map(\.path))
        guard !paths.isEmpty else { return }
        let work = Dictionary(grouping: batch, by: \.path)
        let declarations = AgentDeclaredWrites.take(paths, in: workspace, decoded: declarationDecoded) { path in
            var observed = Set<String>()
            for item in work[path] ?? [] {
                for index in item.external {
                    if let body = try? item.entries[index].bodies.read().after {
                        observed.insert(LampSyncContentRevision.digest(for: body))
                    }
                }
            }
            return observed
        }
        for item in batch {
            mark(item.entries, external: item.external, evidence: declarations[item.path])
        }
    }

    func accept(
        _ document: DevotionalWorkspaceEditorDocument, text: String?, generation: UInt64, turn: UUID?
    ) {
        var batch: [ReviewWork] = []
        collect(document, text: text, generation: generation, turn: turn, into: &batch)
        mark(batch)
    }

    // Use the installations themselves. A later disk read could fail or
    // include a new edit that was never part of this editor's last save.
    func drainForExit(turn: UUID?) async -> Bool {
        let pending = await publications.takeForExit()
        guard !pending.isEmpty else { return false }
        var batch: [ReviewWork] = []
        for (route, changes) in pending {
            guard let last = changes.last else { continue }
            let url = positions[route]?.url ?? last.url
            guard let path = LampPath.relativePath(of: url, under: workspace)
                    ?? WorkspaceTextFileStore.relativePath(of: url, in: workspace) else { continue }
            collect(changes, at: url, route: route, path: path, read: nil, turn: turn, into: &batch)
        }
        mark(batch)
        return true
    }

    fileprivate func collect(
        _ document: DevotionalWorkspaceEditorDocument, text: String?, generation: UInt64, turn: UUID?,
        into batch: inout [ReviewWork]
    ) {
        let url = document.url
        let route = LampDocumentPublication.route(url)
        routes[url] = route
        let start = positions[route] ?? Position(url: url, text: nil, generation: 0)
        guard generation >= start.generation else { return }
        positions[route]?.url = url
        if positions[route] != nil && start.generation == generation && Self.same(start.text, text)
            && unreadable[route] == nil { return }
        let changes = publications.changes(at: url, after: start.generation, through: generation)
        collect(
            changes, at: url, route: route, path: document.revisionPath,
            read: Position(url: url, text: text, generation: generation), turn: turn, into: &batch
        )
    }

    /// Build one chain from actual preimages. A locally published change
    /// already has a writer, but its two ends still delimit external edits.
    private func collect(
        _ changes: [WorkspaceDocumentsTakenIn.Change], at url: URL, route: Data, path: String?,
        read: Position?, turn: UUID?, opening: Bool = false, into batch: inout [ReviewWork]
    ) {
        var previous = positions[route]?.text
        var entries: [WorkspaceHistoryWriter.Entry] = []
        var external: [Int] = []

        func append(
            _ kind: DevotionalAgentRevisionKind, to next: String?, event: UUID? = nil, spilled: WorkspaceBodies? = nil
        ) {
            defer { previous = next }
            guard let path else { return }
            if kind == .agentEdit, next != nil { external.append(entries.count) }
            let revision = PendingWorkspaceRevision(
                kind: kind, before: previous ?? "", after: next ?? "",
                turnID: kind == .agentEdit ? turn : nil, eventID: event
            )
            let entry = WorkspaceHistoryWriter.Entry(revision, path: path, spilled: spilled)
            if spilled == nil { history.stage(entry) }
            entries.append(entry)
        }
        func intervening(_ next: String?) {
            if !Self.same(previous, next) { append(.agentEdit, to: next) }
        }

        do {
            for change in changes {
                let pair = try change.bodies.read()
                // A malformed body is not an absent one. Keep the last
                // readable baseline across a gap in editable versions.
                let before = pair.before.flatMap(WorkspaceTextFileStore.editableText)
                // A removal can miss both the opening watch list and
                // directory scan. Its preimage still starts this route.
                if change.id == changes.first?.id && (opening || (change.duringOpening && positions[route] == nil)) {
                    previous = before
                } else if pair.before == nil || before != nil {
                    intervening(before)
                }
                let installed = pair.after.flatMap(WorkspaceTextFileStore.editableText)
                if pair.after != nil && installed == nil { continue }
                switch change.source {
                case .download, .remoteRemoval, .keptCopy, .imported:
                    // Reuse the producer's spill only when the editor didn't
                    // strip a signature or skip an unreadable preimage.
                    let reuse = !change.bodies.isResident
                        && (pair.before ?? Data()).elementsEqual((previous ?? "").utf8)
                        && (pair.after ?? Data()).elementsEqual((installed ?? "").utf8)
                    let kind: DevotionalAgentRevisionKind = change.source == .imported ? .imported
                        : change.source == .keptCopy ? .keptCopy : .incomingChange
                    append(kind, to: installed, event: change.id, spilled: reuse ? change.bodies : nil)
                case .creation, .localSave, .localRemoval, .trash:
                    previous = installed
                }
            }
            if let read { intervening(read.text) }
        } catch {
            failed(url, turn: turn)
            report?(path ?? url.lastPathComponent, error.localizedDescription)
            return
        }

        // A save or partial look can account for the edit before a full
        // listing succeeds. Its turn during the gap is still uncertain.
        let changed = entries.contains { $0.kind == .agentEdit }
        if changed && needsListing { history.resolved(listingKey, changedFile: url) }
        if read != nil, unreadable.removeValue(forKey: route) != nil {
            history.resolved(.document(observerID, route), changedFile: changed ? url : nil)
        }
        if !entries.isEmpty {
            record(entries, staged: true)
            batch.append(ReviewWork(path: url.standardizedFileURL.path, entries: entries, external: external))
        }
        if let read {
            advance(url, text: read.text, generation: read.generation)
        } else if let last = changes.last {
            positions[route] = Position(url: url, text: previous, generation: last.generation)
        }
    }

    private func record(_ entries: [WorkspaceHistoryWriter.Entry], staged: Bool = false) {
        var entries = entries
        for index in entries.indices { entries[index].report = report }
        history.record(entries, staged: staged)
    }

    private func mark(_ entries: [WorkspaceHistoryWriter.Entry], external: [Int], evidence: AgentDeclaredWrites.Evidence?) {
        guard var review, let path = entries.first?.path, !path.contains("/"),
              LampWritingWorkspaceLayout.isDocumentName(path),
              (try? LampWritingWorkspaceLayout.documentPath(writingID: review.writingID, name: path)) != nil
        else { return }
        review.document = path.precomposedStringWithCanonicalMapping
        var evidence = evidence
        // A matching body wins. A single differing body can describe the
        // assistant's part of a longer edit. Unordered, incompatible reports
        // establish neither a last body nor a turn.
        for index in external {
            let entry = entries[index]
            guard entry.turn != nil || evidence != nil,
                  let pair = try? entry.bodies.read(), let final = pair.after else { continue }
            let supplied: Data
            if evidence == nil || evidence?.takeMatch(final) == true {
                supplied = final
            } else if external.count == 1, evidence?.pathOnly == true {
                supplied = final
            } else if external.count == 1, entries.count == 1, let only = evidence?.onlyBody {
                supplied = only
            } else {
                continue
            }
            let before = String(decoding: pair.before ?? Data(), as: UTF8.self)
            let to = String(decoding: supplied, as: UTF8.self)
            guard !before.utf8.elementsEqual(to.utf8) else { continue }
            review.make([.assistantWrote(from: before, to: to, turnID: entry.turn)])
            if supplied != final {
                let key = WritingReviewKey(writingID: review.writingID, document: review.document)
                WritingReviewTexts.shared.remember(String(decoding: final, as: UTF8.self), for: key)
            }
        }
    }
}

extension WorkspaceObservation {
    func generations(for documents: [DevotionalWorkspaceEditorDocument]) -> [String: UInt64] {
        Dictionary(uniqueKeysWithValues: documents.map { ($0.relativePath, position(at: $0.url)?.generation ?? 0) })
    }
}

extension WritingWorkspaceDocuments {
    @discardableResult
    func observe(in workspace: URL) -> WorkspaceObservation {
        if let observations, observations.workspace == workspace { return observations }
        let observer = WorkspaceObservation(in: workspace)
        var reported: [String: String] = [:]
        observer.report = { [weak self] path, reason in
            guard let self, let index = all.firstIndex(where: { $0.relativePath == path || $0.id == path }) else { return }
            let previous = reported[path]
            reported[path] = reason
            guard all[index].errorMessage == nil || all[index].errorMessage == previous else { return }
            var copy = all
            copy[index].errorMessage = reason
            set(copy)
        }
        observations = observer
        return observer
    }

    func account(
        _ read: WorkspaceRead, in workspace: URL, initialized: Bool, ignoring: Set<String> = [],
        turn: UUID?, reconcile: (WorkspaceListing) -> Void = { _ in }
    ) throws -> WorkspaceListing {
        let observer = observe(in: workspace)
        let files: [WorkspaceTextFileSnapshot]
        do { files = try read.companions.get() }
        catch {
            if initialized { observer.history.obstruct(observer.listingKey, turn: turn) }
            else {
                observer.openingFailed = true
                observer.history.missingBaseline(for: turn)
            }
            throw error
        }
        // The turn's finishing look may be the first success. It cannot
        // tell which companions the turn changed before that baseline.
        if observer.openingFailed {
            observer.history.missingBaseline(for: turn)
            observer.openingFailed = false
        }
        if !observer.initialized { observer.publications.finishedOpening() }
        let listing = WorkspaceListing(
            files + read.reopened, in: workspace, holding: all, ignoring: ignoring
        )
        reconcile(listing)
        observer.initialized = true
        var batch: [WorkspaceObservation.ReviewWork] = []
        defer {
            observer.mark(batch)
            if ignoring.isEmpty { observer.finishedListing(listing, read: read) }
        }
        for url in read.unreadable { observer.failed(url, turn: initialized ? turn : nil) }
        for (index, file) in listing.files {
            if !initialized {
                observer.open(file)
            } else {
                observer.collect(
                    listing.documents[index], text: file.contents, generation: file.generation, turn: turn, into: &batch
                )
            }
        }
        for index in listing.omitted {
            let document = listing.documents[index]
            guard let read = read.omitted[document.url] else { continue }
            observer.collect(document, text: read.text, generation: read.generation, turn: turn, into: &batch)
        }
        if read.omitted.isEmpty { return listing }
        let managed = Set(listing.documents.map { LampDocumentPublication.route($0.url) })
        for (url, value) in read.omitted where !managed.contains(LampDocumentPublication.route(url)) {
            guard value.text == nil, !ignoring.contains(url.lastPathComponent),
                  LampWritingWorkspaceLayout.isDocumentName(url.lastPathComponent) else { continue }
            if !initialized {
                observer.open(url, text: nil, generation: value.generation)
                continue
            }
            let missing = DevotionalWorkspaceEditorDocument(url: url, text: "", persistedText: "")
            observer.collect(missing, text: nil, generation: value.generation, turn: turn, into: &batch)
        }
        return listing
    }

    func waitForPage(_ request: (@escaping () -> Void) -> Void, then look: @escaping () -> Void) {
        guard !waitingForPage else { return }
        waitingForPage = true
        request {
            self.waitingForPage = false
            look()
        }
    }
}

extension WritingWorkspaceDocuments {
    struct Look {
        var documents: [DevotionalWorkspaceEditorDocument]
        let adopted: [(id: String, text: String)]
        let needsPage: Bool
    }

    /// Account for the whole read before asking whether any page must
    /// answer. A deferred tab retains its existing save entitlement.
    func look(
        _ read: WorkspaceRead, in workspace: URL, initialized: Bool = true, ignoring: Set<String> = [],
        turn: UUID?, reconcile: (WorkspaceListing) -> Void = { _ in },
        pageMayHoldTyping: (String) -> Bool
    ) throws -> Look {
        let listing = try account(
            read, in: workspace, initialized: initialized,
            ignoring: ignoring, turn: turn, reconcile: reconcile
        )
        var documents = listing.documents
        var needsPage = false
        var adopted: [(id: String, text: String)] = []
        for (index, snapshot) in listing.files {
            let document = documents[index]
            let id = document.id
            if document.unreadable {
                documents[index].unreadable = false
                documents[index].errorMessage = nil
            }
            if index < all.count {
                let mayHoldTyping = pageMayHoldTyping(id)
                switch WorkspaceDiskChange.of(
                    disk: snapshot.contents,
                    persisted: document.persistedText,
                    text: document.text,
                    pageMayHoldTyping: mayHoldTyping
                ) {
                case .none:
                    // Canonical equality authorizes saving. Keep the actual
                    // spelling for review offsets and the next background hint.
                    documents[index].persistedText = snapshot.contents
                    if document.externalText == snapshot.contents { documents[index].externalText = snapshot.contents }
                    documents[index].wasRemovedExternally = false
                    switch WorkspaceConflictSettling.of(
                        text: document.text,
                        externalText: document.externalText,
                        disk: snapshot.contents,
                        pageMayHoldTyping: mayHoldTyping
                    ) {
                    case .keep:
                        break
                    case .clear:
                        documents[index].externalText = nil
                    case .readPageFirst:
                        needsPage = true
                    }
                case .caughtUp:
                    if document.hasExternalConflict && mayHoldTyping {
                        needsPage = true
                        continue
                    }
                    documents[index].persistedText = snapshot.contents
                    documents[index].externalText = nil
                    documents[index].wasRemovedExternally = false
                    documents[index].errorMessage = nil
                case .conflict:
                    documents[index].externalText = snapshot.contents
                    documents[index].wasRemovedExternally = false
                    documents[index].errorMessage = nil
                case .adopt:
                    adopted.append((id, snapshot.contents))
                    documents[index].text = snapshot.contents
                    documents[index].persistedText = snapshot.contents
                    documents[index].externalText = nil
                    documents[index].wasRemovedExternally = false
                    documents[index].errorMessage = nil
                    let textLength = (snapshot.contents as NSString).length
                    let caret = min(documents[index].selection.location, textLength)
                    documents[index].selection = NSRange(location: caret, length: 0)
                case .readPageFirst:
                    needsPage = true
                }
            }
        }
        for index in listing.omitted {
            let file = documents[index].url
            guard let observation = read.omitted[file], observation.text == nil else {
                if read.unreadable.contains(file) {
                    documents[index].unreadable = true
                    documents[index].errorMessage = "This document could not be read."
                }
                continue
            }
            documents[index].unreadable = false
            documents[index].wasRemovedExternally = true
            documents[index].externalText = nil
            documents[index].errorMessage = nil
        }
        return Look(documents: documents, adopted: adopted, needsPage: needsPage)
    }
}
