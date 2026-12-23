import Foundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// Keep unsaved words outside the workspace. Only Recovery Copies reads
/// these files, so history compaction, sync and turn undo cannot consume them.
struct WorkspaceRecoveryFiles: Sendable {
    let workspace: URL
    let writingID: String
    let localRoot: URL?
    var writingExists: @MainActor @Sendable (String) -> Bool = { _ in true }

    @MainActor var recoveryDirections: String {
        guard writingExists(writingID) else { return "Choose File › Recovery Copies." }
        return "Choose Recovery Copies from the Workspace menu (folder icon) in the writing’s toolbar."
    }

    // Neither user-supplied string is a filename. Keep even canonically
    // equivalent spellings separate on a normalizing volume.
    private static func key(_ name: String) -> String {
        LampSyncContentRevision.digest(for: Data(name.utf8))
    }

    private struct Copy: Codable {
        let writingID: String
        let revision: DevotionalAgentRevision
    }

    func store(_ revision: DevotionalAgentRevision) async throws -> URL {
        guard let localRoot else { throw CocoaError(.fileNoSuchFile) }
        let folder = localRoot.appendingPathComponent(Self.key(writingID), isDirectory: true)
            .appendingPathComponent(Self.key(revision.resolvedDocumentPath), isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let url = folder.appendingPathComponent(revision.id.uuidString + ".json")
        let data = try JSONEncoder().encode(Copy(writingID: writingID, revision: revision))
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Local copies never compact. Keep only a bounded preview and the
    /// reference needed to read one pair again for Copy Text or Save as New Document.
    struct Entry: Identifiable, Sendable {
        let id: UUID
        let writingID: String
        let resolvedDocumentPath: String
        let effectiveDate: Date
        let preview: String
        let digest: String
        let url: URL?
        private let held: DevotionalAgentRevision?

        fileprivate init(at url: URL) throws {
            let copy = try JSONDecoder().decode(Copy.self, from: Data(contentsOf: url))
            self.init(writingID: copy.writingID, revision: copy.revision, url: url)
        }

        fileprivate init(writingID: String, revision: DevotionalAgentRevision, url: URL? = nil) {
            self.url = url
            held = url == nil ? revision : nil
            id = revision.id
            self.writingID = writingID
            resolvedDocumentPath = revision.resolvedDocumentPath
            effectiveDate = revision.effectiveDate
            preview = String(revision.afterMarkdown.unicodeScalars.prefix(220))
            digest = key(revision.afterMarkdown)
        }

        func load() async throws -> DevotionalAgentRevision {
            if let held { return held }
            guard let url else { throw CocoaError(.fileReadNoSuchFile) }
            let copy = try JSONDecoder().decode(Copy.self, from: Data(contentsOf: url))
            guard copy.revision.id == id, LampExactID.same(copy.writingID, writingID),
                  LampExactID.same(copy.revision.resolvedDocumentPath, resolvedDocumentPath),
                  key(copy.revision.afterMarkdown) == digest else { throw CocoaError(.fileReadCorruptFile) }
            return copy.revision
        }
    }

    func copies(for path: String? = nil, report: @MainActor (String) -> Void) async -> [Entry] {
        guard let localRoot else { return [] }
        return await Self.list(in: localRoot, writingID: writingID, path: path, report: report)
    }

    static func orphanedCopies(
        under root: URL?, existingWritingIDs: [String], report: @MainActor (String) -> Void
    ) async -> [Entry] {
        guard let root else { return [] }
        return await list(in: root, excluding: Set(existingWritingIDs.map(key)), report: report)
    }

    private static func list(
        in root: URL, writingID: String? = nil, path: String? = nil, excluding: Set<String> = [],
        report: @MainActor (String) -> Void
    ) async -> [Entry] {
        func entries(in folder: URL) async -> [URL] {
            do {
                return try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                )
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return []
            } catch {
                await report("Couldn’t list recovery copies in \(folder.lastPathComponent). \(error.localizedDescription)")
                return []
            }
        }

        let writings: [URL]
        if let writingID {
            writings = [root.appendingPathComponent(key(writingID), isDirectory: true)]
        } else {
            writings = await entries(in: root).filter { !excluding.contains($0.lastPathComponent) }
        }
        var copies: [Entry] = []
        for writing in writings {
            let folders: [URL]
            if let path {
                folders = [writing.appendingPathComponent(key(path), isDirectory: true)]
            } else {
                folders = await entries(in: writing)
            }
            for folder in folders {
                for url in await entries(in: folder) where url.pathExtension == "json" {
                    if Task.isCancelled { return [] }
                    do {
                        let entry = try autoreleasepool { try Entry(at: url) }
                        guard key(entry.writingID) == writing.lastPathComponent,
                              key(entry.resolvedDocumentPath) == folder.lastPathComponent,
                              writingID.map({ LampExactID.same($0, entry.writingID) }) ?? true,
                              path.map({ LampExactID.same($0, entry.resolvedDocumentPath) }) ?? true
                        else { continue }
                        copies.append(entry)
                    } catch {
                        await report("Couldn’t read recovery copy \(url.lastPathComponent). \(error.localizedDescription)")
                    }
                }
            }
        }
        return copies.sorted {
            let lhs = $0.resolvedDocumentPath.utf8, rhs = $1.resolvedDocumentPath.utf8
            if !lhs.elementsEqual(rhs) { return lhs.lexicographicallyPrecedes(rhs) }
            return $0.effectiveDate > $1.effectiveDate
        }
    }
}

/// Keep the words until the independent copy lands. After the editor
/// closes, retry only the independent file. The workspace may be gone
/// or belong to a newer edit.
@MainActor
final class WorkspaceRecoveryQueue {
    let writes: LampPendingWrites
    private let beforeRecording: @MainActor () async -> Void
    fileprivate let report: (String) -> Void
    private let registration = UUID()
    private typealias Item = (files: WorkspaceRecoveryFiles, recovery: WorkspaceExit.Recovery)
    private var pending: [UUID: Item] = [:]
    private var lastWrite: Task<Void, Never>?
    private(set) var retrying: Task<Void, Never>?

    init(
        writes: LampPendingWrites, beforeRecording: @escaping @MainActor () async -> Void = {},
        report: @escaping (String) -> Void
    ) {
        self.writes = writes
        self.beforeRecording = beforeRecording
        self.report = report
    }

    private func hold(_ recovery: WorkspaceExit.Recovery, files: WorkspaceRecoveryFiles) {
        if pending.isEmpty {
            writes.register(registration) { [weak self] in self?.retry() }
        }
        pending[recovery.revision.id] = (files, recovery)
    }

    private func remove(_ id: UUID) {
        if pending.removeValue(forKey: id) != nil, pending.isEmpty {
            writes.unregister(registration)
        }
    }

    /// One finite batch per later exit or quit. Idle snapshots have a
    /// registration but never keep quit waiting.
    fileprivate func retry() {
        guard !pending.isEmpty, retrying == nil else { return }
        retrying = enqueue(Array(pending.values), retry: true)
    }

    fileprivate func store(_ recoveries: [WorkspaceExit.Recovery], files: WorkspaceRecoveryFiles) -> Task<Void, Never> {
        enqueue(recoveries.map { (files, $0) }, retry: false)
    }

    /// A page can answer while quit retries the same copy. Reserve each pass
    /// before it starts, then skip copies a preceding pass already saved.
    private func enqueue(_ batch: [Item], retry: Bool) -> Task<Void, Never> {
        writes.beginLasting()
        let previous = lastWrite
        let task = Task {
            defer {
                if retry { retrying = nil }
                writes.endLasting()
            }
            await previous?.value
            for (files, recovery) in batch where recovery.localURL == nil {
                await beforeRecording()
                let revision = recovery.revision
                do {
                    recovery.localURL = try await files.store(revision)
                    remove(revision.id)
                } catch {
                    hold(recovery, files: files)
                    report("Couldn’t keep a local recovery copy of \(revision.resolvedDocumentPath). "
                        + error.localizedDescription + " Lamp is holding a copy in memory. "
                        + "Copy the text from File › Recovery Copies before quitting.")
                }
            }
        }
        lastWrite = task
        return task
    }

    var textForQuit: String? {
        guard !pending.isEmpty else { return nil }
        if pending.count == 1 { return pending.values.first?.recovery.revision.afterMarkdown }
        let ordered = pending.values.sorted { $0.recovery.revision.createdAt < $1.recovery.revision.createdAt }
        return ordered.map { files, recovery in
            let revision = recovery.revision
            return "\(files.writingID) / \(revision.resolvedDocumentPath)\n\n\(revision.afterMarkdown)"
        }.joined(separator: "\n\n")
    }

    /// Include every stranded writing in the library, even if its editor
    /// can't reopen. Take the in-memory copies before awaiting the disk so
    /// a successful retry during the listing cannot hide one.
    func copies(
        for files: WorkspaceRecoveryFiles? = nil, onDisk: () async -> [WorkspaceRecoveryFiles.Entry]
    ) async -> [WorkspaceRecoveryFiles.Entry] {
        let held = pending.values.compactMap { source, recovery -> WorkspaceRecoveryFiles.Entry? in
            if let files, !LampExactID.same(files.writingID, source.writingID) { return nil }
            return .init(writingID: source.writingID, revision: recovery.revision)
        }
        let saved = await onDisk()
        guard !held.isEmpty else { return saved }
        let ids = Set(saved.map(\.id))
        let unresolved = held.filter { !ids.contains($0.id) }.sorted { $0.effectiveDate > $1.effectiveDate }
        return unresolved + saved
    }
}

/// One editor's exit, shared by the window closing and the quit flush.
@MainActor
final class WorkspaceExit {
    private var lastWrite: Task<Void, Never>?
    private var historyFiling: Task<Void, Never>?
    private var departures = 0

    func waitForRecovery() async {
        await lastWrite?.value
        await historyFiling?.value
    }

    fileprivate final class Recovery {
        let revision: DevotionalAgentRevision
        var localURL: URL?

        init(path: String, before: String, after: String) {
            revision = DevotionalAgentRevision(
                kind: .recoveredTyping, documentPath: path, beforeMarkdown: before, afterMarkdown: after
            )
        }
    }
    private var recoveries: [Recovery] = []

    func leave(
        queue: WorkspaceRecoveryQueue, documents: WritingWorkspaceDocuments, files: WorkspaceRecoveryFiles,
        turn: UUID? = nil, keepsOnlyLocally: @escaping () -> Bool = { false }, save: @escaping (String) -> Void,
        saveReported: () -> Void,
        whenPageTextIsIn: (@escaping () -> Void) -> Void,
        saveProse: @escaping () async -> Void,
        finished: @escaping () async -> Void = {}
    ) {
        departures += 1
        queue.retry()
        func saveCompanions() {
            let before = documents.all
            documents.saveDirty(save)
            capture(documents.all, before: before, inHistory: !keepsOnlyLocally(), files: files, queue: queue)
        }
        queue.writes.leave(
            saveReported: {
                saveReported()
                saveCompanions()
            },
            whenPageTextIsIn: { finish in
                whenPageTextIsIn {
                    // Count the words in this answer before yielding the main actor.
                    saveCompanions()
                    finish()
                }
            },
            saveWhatArrived: {
                await saveProse()
                saveCompanions()
                // Reopening and deletion wait on the editor's hold, even
                // when nobody is waiting on the quit counter.
                await self.waitForRecovery()
                let writer = WorkspaceHistoryWriter.writer(in: files.workspace)
                await writer.wait()
                while self.departures == 1, await documents.observations?.drainForExit(turn: turn) == true {
                    await writer.wait()
                }
                self.departures -= 1
                if self.departures == 0 { documents.observations = nil }
                await finished()
            }
        )
    }

    /// The text of documents saved beside a writing deleted here, by path.
    func keepLocally(_ documents: [String: String], files: WorkspaceRecoveryFiles, queue: WorkspaceRecoveryQueue) {
        capture(documents.map { (path: $0.key, before: "", after: $0.value) }, inHistory: false, files: files, queue: queue)
    }

    /// `inHistory` also files each copy in the workspace's history, which
    /// sync carries to other devices. The prose's never are, nor any of a
    /// writing deleted here, whose workspace goes with it.
    func capture(
        _ documents: [DevotionalWorkspaceEditorDocument], before: [DevotionalWorkspaceEditorDocument],
        prose: (before: String, after: String)? = nil, inHistory: Bool = true, files: WorkspaceRecoveryFiles,
        queue: WorkspaceRecoveryQueue
    ) {
        var texts: [(path: String, before: String, after: String)] = []
        if let prose { texts.append((DevotionalAgentRevisionStore.primaryDocumentPath, prose.before, prose.after)) }
        for document in documents where document.isDirty {
            let baseline = document.wasRemovedExternally ? "" : document.externalText ?? document.persistedText
            // The last save can be the first to notice a replacement or removal.
            // Keep the original separately so either copy can recover it too.
            let original = before.first { $0.id == document.id }?.persistedText ?? document.persistedText
            if !baseline.utf8.elementsEqual(original.utf8) {
                texts.append((document.relativePath, baseline, original))
            }
            texts.append((document.relativePath, baseline, document.text))
        }
        capture(texts, inHistory: inHistory, files: files, queue: queue)
    }

    private func capture(
        _ texts: [(path: String, before: String, after: String)], inHistory: Bool,
        files: WorkspaceRecoveryFiles, queue: WorkspaceRecoveryQueue
    ) {
        let writes = queue.writes
        for (path, before, after) in texts {
            guard !recoveries.contains(where: {
                $0.revision.resolvedDocumentPath.utf8.elementsEqual(path.utf8)
                    && $0.revision.beforeMarkdown.utf8.elementsEqual(before.utf8)
                    && $0.revision.afterMarkdown.utf8.elementsEqual(after.utf8)
            }) else { continue }
            let recovery = Recovery(path: path, before: before, after: after)
            recoveries.append(recovery)
            guard inHistory else { continue }

            // File each snapshot once, in capture order. The independent
            // copy and its retries never wait on the history folder.
            let revision = recovery.revision
            writes.beginLasting()
            let record = WorkspaceHistoryWriter.writer(in: files.workspace).reserve {
                try await WorkspaceRecoveryHistory.record(revision, in: files.workspace)
            }
            let previous = historyFiling
            historyFiling = Task {
                await previous?.value
                defer { writes.endLasting() }
                do {
                    try await record.value
                } catch {
                    // History and local storage run independently. If both
                    // failed, the queue already reported how to copy the
                    // words from memory before quitting.
                    await self.lastWrite?.value
                    guard recovery.localURL != nil else { return }
                    queue.report("Couldn’t add recovered typing for \(revision.resolvedDocumentPath) to history. "
                        + error.localizedDescription + " " + files.recoveryDirections)
                }
            }
        }

        let outstanding = recoveries.filter { $0.localURL == nil }
        if !outstanding.isEmpty {
            lastWrite = queue.store(outstanding, files: files)
        }
    }
}

enum WorkspaceRecoveryHistory {
    @WritingWorkspaceFiles
    static func record(_ revision: DevotionalAgentRevision, in workspace: URL) throws {
        // Recording can create parent folders. Never recreate a deleted writing.
        guard FileManager.default.fileExists(atPath: workspace.path) else { return }
        try DevotionalAgentRevisionStore.record(
            kind: revision.kind, documentPath: revision.resolvedDocumentPath,
            before: revision.beforeMarkdown, after: revision.afterMarkdown,
            eventID: revision.id, in: workspace, createdAt: revision.createdAt
        )
    }

    @WritingWorkspaceFiles
    static func saveAsNewDocument(
        _ copy: DevotionalAgentRevision, named name: String, in workspace: URL, savedBy saver: LampDocumentSaver
    ) throws -> WorkspaceNewDocument {
        // The sheet explains this removal before the writer confirms it.
        // The original recovery copy stays byte-for-byte available.
        let text = copy.afterMarkdown.replacingOccurrences(of: "\0", with: "", options: .literal)
        return try WorkspaceTextFileStore.createMarkdownDocument(
            named: name, in: workspace, initialContents: text, savedBy: saver
        )
    }
}
