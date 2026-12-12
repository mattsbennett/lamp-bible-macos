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
    #if DEBUG
    var spillURL: URL? { lock.withLock { file } }
    #endif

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

/// Register a spill before leaving the producer's lock. A turn can finish
/// while the temporary write is still running, even after a resident read.
final class WorkspaceSpills: @unchecked Sendable {
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var failures = 0
    var failureCount: Int { lock.withLock { failures } }

    func reserve(_ work: @escaping @Sendable () throws -> Void) -> @Sendable () -> Void {
        group.enter()
        return { [self] in
            do { try work() }
            catch { lock.withLock { failures += 1 } }
            group.leave()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }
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
    let spills = WorkspaceSpills()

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
        return lock.withLock {
            guard companion || watched.contains(change.route) else { return nil }
            let bodies = WorkspaceBodies(change.before.data, change.installed)
            pending[change.route, default: []].append(Change(
                id: change.id, url: change.url, generation: change.generation, source: change.source,
                bodies: bodies, duringOpening: opening
            ))
            recent.append(Recent(pair: bodies))
            guard recent.count > WorkspaceBodies.residentLimit, let older = recent.removeFirst().pair else { return nil }
            // If temporary storage fails keep the originals for this look.
            return spills.reserve { try older.spill() }
        }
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
    // Only a completed turn earns a record. An interrupted write, an old
    // workspace or another Mac's synced revisions prove nothing here.
    @WritingWorkspaceFiles
    static func verify(_ turn: UUID, in workspace: URL) throws {
        let files = FileManager.default
        let directory = workspace.appendingPathComponent(".lamp/verified-turns")
        guard files.fileExists(atPath: workspace.path) else { throw CocoaError(.fileNoSuchFile) }
        for folder in [directory.deletingLastPathComponent(), directory] {
            if !files.fileExists(atPath: folder.path) {
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw CocoaError(.fileWriteNoPermission) }
        }
        try Data(turn.uuidString.utf8).write(to: directory.appendingPathComponent(turn.uuidString), options: .atomic)
    }

    @WritingWorkspaceFiles
    static func verified(_ turns: [UUID], in workspace: URL) -> Bool {
        let directory = workspace.appendingPathComponent(".lamp/verified-turns")
        let files = FileManager.default
        for folder in [directory.deletingLastPathComponent(), directory] {
            guard (try? files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory
            else { return false }
        }
        return turns.allSatisfy { turn in
            let url = directory.appendingPathComponent(turn.uuidString)
            guard let attributes = try? files.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  attributes[.size] as? Int == turn.uuidString.utf8.count else { return false }
            return (try? Data(contentsOf: url)) == Data(turn.uuidString.utf8)
        }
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
    let stagedSpills = WorkspaceSpills()
    var spill: @Sendable (WorkspaceBodies) throws -> Void = { try $0.spill() }
    private var spellings: [String: Set<String>] = [:]

    func remember(_ old: String, as new: String) {
        let family = (spellings[old] ?? [old]).union(spellings[new] ?? [new])
        for path in family { spellings[path] = family }
    }

    func aliases(of path: String) -> Set<String> { spellings[path] ?? [] }

    private var retry: [Entry] = []
    fileprivate private(set) var failedBatches = 0
    var beforeWrite: (() async throws -> Void)?
    var waiting: (() -> Void)?

    private init(_ workspace: URL) { self.workspace = workspace }

    func wait() async {
        retryIfNeeded()
        while let task = last {
            waiting?()
            _ = await task.result
        }
    }

    // One attempt per idle poll or barrier, even if storage stays unavailable.
    func retryIfNeeded() {
        if last == nil, !retry.isEmpty { record([]) }
    }

    func refusal(for turns: [UUID]) async -> String? {
        await wait()
        guard await WorkspaceHistoryStore.verified(turns, in: workspace) else {
            return "Couldn’t verify this turn’s history. This Mac has no complete record of the other documents it read during the turn. Nothing was changed."
        }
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
            var completed = false
            defer { if !completed { failedBatches += 1 } }
            do {
                try await beforeWrite?()
            } catch {
                if let entries { try await write(entries, unavailable: error) }
                throw error
            }
            if let entries { try await write(entries) }
            try await work()
            completed = true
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
                }
                entry.report?(entry.path, "Revision history could not be updated. " + error.localizedDescription)
                if !retrying { failure = error }
            }
        }
        retry = remaining
        if !remaining.isEmpty && failure == nil { failedBatches += 1 }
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
    fileprivate func stage(_ bodies: WorkspaceBodies) {
        recent.append(Recent(bodies: bodies))
        guard recent.count > WorkspaceBodies.residentLimit / 2,
              let older = recent.removeFirst().bodies else { return }
        slots.wait()
        let write = stagedSpills.reserve { [spill] in try spill(older) }
        spills.async { [slots] in
            write()
            slots.signal()
        }
    }

    @discardableResult
    func record(_ entries: [Entry], staged: Bool = false) -> Task<Void, Error> {
        if !staged { entries.forEach { stage($0.bodies) } }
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
    // A failed spill read leaves the subscription intact. Keep just the
    // attribution and the writer's intent until its publication is replayed.
    private struct Deferred {
        let turn: UUID?
        var writer: DevotionalAgentRevisionKind?
    }
    private var deferred: [UUID: Deferred] = [:]
    var unreadableRoutes: Set<Data> { Set(unreadable.keys) }
    var outstanding: [URL] { publications.outstanding + Array(unreadable.values) }
    fileprivate(set) var initialized = false

    // A route can survive a case-only rename that draft undo cannot reverse.
    private struct ListedFile: Hashable {
        let route: Data
        let spelling: Data
    }

    // The very same subscription must span both authoritative looks.
    // Dropping the candidate is final, even if a later retry repairs history.
    private struct Turn {
        let id: UUID
        let files: Set<ListedFile>
        let batches: Int
        let producerSpills: Int
        let historySpills: Int
    }
    private var candidate: Turn?
    private var atBoundary = false
    private var listed: Set<ListedFile>?
    private var incomplete = false

    func boundary(ending: UUID?, starting: UUID?, look: () throws -> Void) rethrows {
        atBoundary = true
        listed = nil
        incomplete = false
        let previous = candidate
        let batches = history.failedBatches
        let producerSpills = publications.spills.failureCount
        let historySpills = history.stagedSpills.failureCount
        defer {
            atBoundary = false
            listed = nil
        }
        do { try look() }
        catch {
            invalidateTurn()
            throw error
        }
        candidate = nil
        guard let listed, !incomplete, outstanding.isEmpty else { return }
        if let previous, previous.id == ending, previous.files == listed {
            // Join the same queue as the last look. No proof can get ahead
            // of its revisions or survive a failed batch followed by a retry.
            history.reserve { [history, publications, workspace] in
                await publications.spills.wait()
                await history.stagedSpills.wait()
                guard previous.batches == history.failedBatches,
                      previous.producerSpills == publications.spills.failureCount,
                      previous.historySpills == history.stagedSpills.failureCount else { return }
                try await WorkspaceHistoryStore.verify(previous.id, in: workspace)
            }
        }
        if let starting {
            candidate = Turn(id: starting, files: listed, batches: batches,
                             producerSpills: producerSpills, historySpills: historySpills)
        }
    }

    fileprivate func checkContinuity(initialized: Bool, turn: UUID?) {
        if let candidate, !initialized || turn != candidate.id { invalidateTurn() }
    }

    func invalidateTurn() {
        candidate = nil
        incomplete = true
    }

    fileprivate func finishedListing(_ listing: WorkspaceListing, read: WorkspaceRead, count: Int, ignoring: Set<String>) {
        guard read.available, ignoring.isEmpty, !read.hadReadFailure, unreadable.isEmpty, read.unreadable.isEmpty,
              listing.files.count == count,
              listing.files.count + listing.omitted.count == listing.documents.count,
              listing.omitted.allSatisfy({ index in
                  guard let observed = read.omitted[listing.documents[index].url] else { return false }
                  return observed.text == nil
              }) else {
            invalidateTurn()
            return
        }
        if atBoundary {
            listed = Set(listing.files.map { file in
                let url = file.snapshot.url
                return ListedFile(route: LampDocumentPublication.route(url), spelling: Data(url.lastPathComponent.utf8))
            })
        }
    }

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

    func failed(_ url: URL) {
        let route = LampDocumentPublication.route(url)
        unreadable[route] = url
        invalidateTurn()
    }

    func release(_ url: URL) {
        invalidateTurn()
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
        unreadable[route] = nil
        publications.accepted(at: url, through: generation)
    }

    func open(_ file: WorkspaceTextFileSnapshot) {
        var batch: [ReviewWork] = []
        open(file.url, text: file.contents, generation: file.generation, into: &batch)
        mark(batch)
    }

    fileprivate func open(_ url: URL, text: String?, generation: UInt64, into batch: inout [ReviewWork]) {
        publications.watch(url)
        let changes = publications.changes(at: url, after: 0, through: generation)
        guard !changes.isEmpty else {
            advance(url, text: text, generation: generation)
            return
        }
        collect(
            changes, at: url, route: LampDocumentPublication.route(url),
            path: LampPath.relativePath(of: url, under: workspace)
                ?? WorkspaceTextFileStore.relativePath(of: url, in: workspace),
            read: Position(url: url, text: text, generation: generation),
            turn: nil, opening: true, into: &batch
        )
    }

    /// The conditional save returns the locked preimage independently of any
    /// installation made by the writer. A refusal has just the first part.
    func save(
        _ observed: LampDocumentPublication.Observation, publication: LampDocumentPublication?,
        document: DevotionalWorkspaceEditorDocument, turn: UUID?, restoring: Bool = false, answering: Bool = false
    ) {
        let before = observed.data.flatMap(WorkspaceTextFileStore.editableText)
        guard observed.data == nil || before != nil else {
            failed(document.url)
            return
        }
        guard accept(document, text: before, generation: observed.generation, turn: turn) else {
            if let publication {
                deferred[publication.id] = Deferred(turn: turn, writer: answering ? nil : restoring ? .restoration : .userEdit)
            }
            return
        }
        guard let publication, let text = publication.installed.flatMap(WorkspaceTextFileStore.editableText) else { return }
        advance(document.url, text: text, generation: publication.generation)
        if !answering, let path = document.revisionPath, !Self.same(before, text) {
            record([.init(.init(kind: restoring ? .restoration : .userEdit, before: before ?? "", after: text), path: path)])
        }
    }

    func prepareTrash(_ document: DevotionalWorkspaceEditorDocument, turn: UUID?) -> String? {
        do {
            let read = try WorkspaceTextFileStore.observeOpened(at: document.url, in: workspace)
            guard accept(document, text: read.text, generation: read.generation, turn: turn) else { return nil }
            return read.text
        } catch {
            failed(document.url)
            return nil
        }
    }

    func trashed(
        _ document: DevotionalWorkspaceEditorDocument, publication: LampDocumentPublication, turn: UUID?
    ) async {
        guard let text = publication.before.data.flatMap(WorkspaceTextFileStore.editableText) else {
            failed(document.url)
            return
        }
        // Exit may already have drained the subscription. The move itself
        // proves both the last version and the writer's removal.
        var batch: [ReviewWork] = []
        if (position(at: document.url)?.generation ?? 0) < publication.generation {
            guard collect(document, text: text, generation: publication.before.generation, turn: turn, into: &batch) else {
                deferred[publication.id] = Deferred(turn: turn, writer: .userEdit)
                return
            }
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
                    guard let body = try? item.entries[index].bodies.read().after else {
                        invalidateTurn()
                        continue
                    }
                    observed.insert(LampSyncContentRevision.digest(for: body))
                }
            }
            return observed
        }
        for item in batch {
            mark(item.entries, external: item.external, evidence: declarations[item.path])
        }
    }

    @discardableResult
    func accept(
        _ document: DevotionalWorkspaceEditorDocument, text: String?, generation: UInt64, turn: UUID?
    ) -> Bool {
        var batch: [ReviewWork] = []
        guard collect(document, text: text, generation: generation, turn: turn, into: &batch) else { return false }
        mark(batch)
        return true
    }

    // Use the installations themselves. A later disk read could fail or
    // include a new edit that was never part of this editor's last save.
    func drainForExit(turn: UUID?) async -> Bool {
        invalidateTurn()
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

    @discardableResult
    fileprivate func collect(
        _ document: DevotionalWorkspaceEditorDocument, text: String?, generation: UInt64, turn: UUID?,
        into batch: inout [ReviewWork]
    ) -> Bool {
        let url = document.url
        let route = LampDocumentPublication.route(url)
        routes[url] = route
        let start = positions[route] ?? Position(url: url, text: nil, generation: 0)
        guard generation >= start.generation else {
            invalidateTurn()
            return false
        }
        positions[route]?.url = url
        if positions[route] != nil && start.generation == generation && Self.same(start.text, text)
            && unreadable[route] == nil { return true }
        let changes = publications.changes(at: url, after: start.generation, through: generation)
        if positions[route] != nil && generation - start.generation != UInt64(changes.count) { invalidateTurn() }
        return collect(
            changes, at: url, route: route, path: document.revisionPath,
            read: Position(url: url, text: text, generation: generation), turn: turn, into: &batch
        )
    }

    /// Build one chain from actual preimages. A locally published change
    /// already has a writer, but its two ends still delimit external edits.
    @discardableResult
    private func collect(
        _ changes: [WorkspaceDocumentsTakenIn.Change], at url: URL, route: Data, path: String?,
        read: Position?, turn: UUID?, opening: Bool = false, into batch: inout [ReviewWork]
    ) -> Bool {
        var previous = positions[route]?.text
        var attribution = turn
        var entries: [WorkspaceHistoryWriter.Entry] = []
        var external: [Int] = []

        func append(
            _ kind: DevotionalAgentRevisionKind, to next: String?, event: UUID? = nil, spilled: WorkspaceBodies? = nil
        ) {
            defer { previous = next }
            guard let path else {
                invalidateTurn()
                return
            }
            if kind == .agentEdit, let candidate, candidate.id != attribution { invalidateTurn() }
            if kind == .agentEdit, next != nil { external.append(entries.count) }
            let revision = PendingWorkspaceRevision(
                kind: kind, before: previous ?? "", after: next ?? "",
                turnID: kind == .agentEdit ? attribution : nil, eventID: event
            )
            let entry = WorkspaceHistoryWriter.Entry(revision, path: path, spilled: spilled)
            if spilled == nil { history.stage(entry.bodies) }
            entries.append(entry)
        }
        func intervening(_ next: String?) {
            if !Self.same(previous, next) { append(.agentEdit, to: next) }
        }

        do {
            for change in changes {
                attribution = deferred[change.id].map { $0.turn } ?? turn
                let pair = try change.bodies.read()
                // A malformed body is not an absent one. Keep the last
                // readable baseline across a gap in editable versions.
                let before = pair.before.flatMap(WorkspaceTextFileStore.editableText)
                if pair.before != nil && before == nil { invalidateTurn() }
                // A removal can miss both the opening watch list and
                // directory scan. Its preimage still starts this route.
                if change.id == changes.first?.id && (opening || (change.duringOpening && positions[route] == nil)) {
                    previous = before
                } else if pair.before == nil || before != nil {
                    intervening(before)
                }
                let installed = pair.after.flatMap(WorkspaceTextFileStore.editableText)
                if pair.after != nil && installed == nil {
                    invalidateTurn()
                    // Exit can consume this publication without another
                    // readable look. Preserve its preimage as a snapshot.
                    if let before { append(.recoveredTyping, to: before, event: change.id) }
                    continue
                }
                switch change.source {
                case .download, .remoteRemoval, .keptCopy, .imported:
                    // A shared event always starts at its own preimage.
                    // Save an observer's last readable words separately
                    // when the bytes replaced could not be decoded.
                    if pair.before != nil, before == nil, previous != nil {
                        if entries.last?.kind != .recoveredTyping { append(.recoveredTyping, to: previous) }
                        previous = nil
                    }
                    // Reuse the producer's spill only when the editor didn't
                    // strip a signature or skip an unreadable preimage.
                    let reuse = !change.bodies.isResident
                        && (pair.before ?? Data()).elementsEqual((previous ?? "").utf8)
                        && (pair.after ?? Data()).elementsEqual((installed ?? "").utf8)
                    let kind: DevotionalAgentRevisionKind = change.source == .imported ? .imported
                        : change.source == .keptCopy ? .keptCopy : .incomingChange
                    append(kind, to: installed, event: change.id, spilled: reuse ? change.bodies : nil)
                case .creation, .localSave, .localRemoval, .trash:
                    if let kind = deferred[change.id]?.writer, !Self.same(before, installed) {
                        append(kind, to: installed)
                    }
                    previous = installed
                }
            }
            attribution = turn
            if let read { intervening(read.text) }
        } catch {
            for change in changes where deferred[change.id] == nil {
                deferred[change.id] = Deferred(turn: turn)
            }
            failed(url)
            report?(path ?? url.lastPathComponent, error.localizedDescription)
            return false
        }

        if !deferred.isEmpty {
            for change in changes { deferred[change.id] = nil }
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
        return true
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
            guard entry.turn != nil || evidence != nil else { continue }
            guard let pair = try? entry.bodies.read(), let final = pair.after else {
                invalidateTurn()
                continue
            }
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
            guard pair.before != supplied else { continue }
            let key = WritingReviewKey(writingID: review.writingID, document: review.document)
            var bodies = entry.bodies
            if supplied != final {
                bodies = WorkspaceBodies(pair.before, supplied)
                history.stage(bodies)
                WritingReviewTexts.shared.remember(String(decoding: supplied, as: UTF8.self), for: key)
            }
            review.mark(bodies, turn: entry.turn)
            WritingReviewTexts.shared.remember(String(decoding: final, as: UTF8.self), for: key)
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
        observer.checkContinuity(initialized: initialized, turn: turn)
        let files: [WorkspaceTextFileSnapshot]
        do { files = try read.companions.get() }
        catch {
            observer.invalidateTurn()
            throw error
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
            observer.finishedListing(listing, read: read, count: files.count + read.reopened.count, ignoring: ignoring)
        }
        for url in read.unreadable { observer.failed(url) }
        for (index, file) in listing.files {
            if !initialized {
                observer.open(file.url, text: file.contents, generation: file.generation, into: &batch)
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
                observer.open(url, text: nil, generation: value.generation, into: &batch)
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
