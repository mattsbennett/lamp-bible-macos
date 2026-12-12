import Foundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// Which of a writing's documents the editor shows as tabs, where it lands
/// when one closes, and what its open menu lists
/// (`lamp-bible-core/Documentation/WritingTabsPlan.md`). Apart from the view
/// so a test can run it.
///
/// A tab is `nil` for Main Prose, the writing itself, and a document's id
/// otherwise, as the editor's selection names them.
///
/// A closed tab is hidden, not dropped: its document is still looked at with
/// the rest of the workspace, so what an assistant writes into it is still
/// recorded for an undo of the turn, still marked for review, and still
/// saved. Only the rank leaves it out.
enum WritingWorkspaceTabs {
    /// Only paths survive the editor. Within it the tab keeps its opening
    /// identity, including while closed or awaiting a page's last report.
    static func closedPaths(
        _ closed: Set<String>, in documents: [DevotionalWorkspaceEditorDocument]
    ) -> Set<String> {
        guard !closed.isEmpty else { return [] }
        var paths = closed
        for document in documents where document.id != document.relativePath && closed.contains(document.id) {
            paths.remove(document.id)
            paths.insert(document.relativePath)
        }
        return paths
    }

    /// A document as the rank decides about it.
    struct Document: Equatable {
        let id: String
        /// Unsaved, in conflict with its file, or holding an error: shown
        /// even when closed, since its tab is where that is said and
        /// answered, and a closed tab would hide work not yet on disk.
        let needsShowing: Bool
    }

    /// The tabs to draw, in order: Main Prose first, then the documents in
    /// the order given. The tab in front is always shown.
    static func shown(
        documents: [Document],
        closed: Set<String>,
        proseIsClosed: Bool,
        selected: String?
    ) -> [String?] {
        let prose: [String?] = proseIsClosed && selected != nil ? [] : [nil]
        return prose + documents
            .filter { !closed.contains($0.id) || $0.needsShowing || $0.id == selected }
            .map(\.id)
    }

    /// Whether `tab` can be closed from its tab: only while another is
    /// shown. The last one is not closed from the rank — ⌘W on it closes
    /// the window — so the editor never shows nothing.
    static func canClose(_ tab: String?, shown: [String?]) -> Bool {
        shown.count > 1 && shown.contains(tab)
    }

    /// Where the editor lands when `tab` goes: the tab to its right, else
    /// the one to its left. Nil when there is no other, `.some(nil)` for
    /// Main Prose.
    static func landing(afterClosing tab: String?, shown: [String?]) -> String?? {
        guard let index = shown.firstIndex(of: tab) else { return nil }
        if index + 1 < shown.count { return .some(shown[index + 1]) }
        if index > 0 { return .some(shown[index - 1]) }
        return nil
    }

    /// A row of the open menu.
    struct MenuRow: Equatable, Identifiable {
        let tab: String?
        let title: String
        /// Shown as a tab now.
        let isShown: Bool
        /// Changed on disk since its tab was closed, by an assistant or a
        /// sync pass, in this editor's time.
        let changedWhileClosed: Bool

        var id: String { tab ?? "" }
    }

    /// Main Prose, then every document, closed ones included, by the names
    /// their tabs have.
    static func menuRows(
        documents: [String],
        titles: [String: String],
        shown: [String?],
        changedWhileClosed: Set<String?>
    ) -> [MenuRow] {
        ([nil] + documents.map(Optional.some)).map { tab in
            MenuRow(
                tab: tab,
                title: tab.map { titles[$0] ?? WorkspaceDocumentTitle.formatted($0) } ?? "Main Prose",
                isShown: shown.contains(tab),
                changedWhileClosed: !shown.contains(tab) && changedWhileClosed.contains(tab)
            )
        }
    }
}

/// The companion tabs closed in each writing, remembered on this Mac only.
/// Main Prose is not among them: a writing always opens on its prose.
///
/// Kept as the editor's other view settings are, in the defaults, not in the
/// workspace: a tab is how this Mac shows a file, not part of the writing,
/// and the workspace's files are the library's to sync.
struct WritingClosedTabs {
    static let key = "writing.editor.closedTabs"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func closed(inWriting writingID: String) -> Set<String> {
        let all = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        return Set(all[writingID] ?? [])
    }

    func setClosed(_ closed: Set<String>, inWriting writingID: String) {
        var all = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        let sorted = closed.sorted()
        guard all[writingID] ?? [] != sorted else { return }
        all[writingID] = sorted.isEmpty ? nil : sorted
        defaults.set(all, forKey: Self.key)
    }
}

/// What a writer's own deletion of a document puts in its history, in order.
/// The document is saved first, so the file holds the writer's words and
/// goes as it is.
///
/// The writer's, never a turn's, so an undo of the turn running meanwhile is
/// not refused over it — except what the file had come to hold without the
/// editor seeing it, which is whoever wrote it, as a save records it.
enum WorkspaceDocumentDeletion {
    struct Step: Equatable {
        let kind: DevotionalAgentRevisionKind
        let before: String
        let after: String
        /// Under the turn running, if there is one: a change the file took
        /// that the editor never saw.
        let isTheTurns: Bool
    }

    static func revisions(persisted: String, onDisk: String) -> [Step] {
        var steps: [Step] = []
        if onDisk != persisted {
            steps.append(Step(kind: .agentEdit, before: persisted, after: onDisk, isTheTurns: true))
        }
        if !onDisk.isEmpty {
            steps.append(Step(kind: .userEdit, before: onDisk, after: "", isTheTurns: false))
        }
        return steps
    }
}

/// Match an entire listing before deciding which documents appeared or
/// disappeared. A hand-opened file uses the same rule for a single entry.
struct WorkspaceListing {
    typealias Document = DevotionalWorkspaceEditorDocument
    let documents: [Document]
    let files: [(index: Int, snapshot: WorkspaceTextFileSnapshot)]
    let omitted: [Int]
    private let workspace: URL
    private var renames: [(from: String, to: String)] = []

    init(
        _ snapshots: [WorkspaceTextFileSnapshot], in workspace: URL, holding open: [Document],
        byHand: Bool = false, ignoring: Set<String> = []
    ) {
        self.workspace = workspace
        var seen = Set<String>()
        let candidates = snapshots.compactMap { snapshot -> (path: String, file: WorkspaceTextFileSnapshot)? in
            guard let path = LampPath.relativePath(of: snapshot.url, under: workspace),
                  !ignoring.contains(path), seen.insert(path).inserted else { return nil }
            return (path, snapshot)
        }
        let matches = Self.matches(open.map(\.url), to: candidates.map(\.file.url), in: workspace)
        var found = Set(matches.values)
        let reserved = Dictionary(uniqueKeysWithValues: open.indices.map { (open[$0].id, $0) })
        var next = open
        var entries: [(Int, WorkspaceTextFileSnapshot)] = []
        for (offset, candidate) in candidates.enumerated() {
            let (path, snapshot) = candidate
            if let index = matches[offset] {
                if next[index].relativePath != path {
                    renames.append((next[index].relativePath, path))
                    next[index].url = snapshot.url
                    next[index].relativePath = path
                }
                entries.append((index, snapshot))
            } else if let owner = reserved[path] {
                // An ambiguous rename back must neither reuse a live page's
                // identity nor declare its file gone. Retry on the next look.
                found.insert(owner)
            } else {
                entries.append((next.count, snapshot))
                next.append(Document(
                    url: snapshot.url, relativePath: path, text: snapshot.contents,
                    persistedText: snapshot.contents, isHandOpened: byHand
                ))
            }
        }
        documents = next
        files = entries
        omitted = open.indices.filter { !found.contains($0) }
    }

    /// History files keep the path at the time of the edit. On reopening
    /// require the same proof as a live rename for every older spelling.
    static func history(for path: String, in workspace: URL) async throws -> [DevotionalAgentRevision] {
        let writer = await WorkspaceHistoryWriter.writer(in: workspace)
        await writer.wait()
        let aliases = await writer.aliases(of: path)
        let history = DevotionalAgentRevisionHistory.shared
        guard path != DevotionalAgentRevisionStore.primaryDocumentPath else {
            return try await history.revisions(in: workspace)
        }
        let current = workspace.appendingPathComponent(path, isDirectory: false)
        let revisions = try await history.revisions(in: workspace, documentPath: path) { previous in
            if aliases.contains(previous) { return true }
            guard previous.caseInsensitiveCompare(path) == .orderedSame else { return false }
            let old = workspace.appendingPathComponent(previous, isDirectory: false)
            return matches([old], to: [current], in: workspace)[0] == 0
        }
        for name in Set(revisions.map(\.resolvedDocumentPath)) where name != path {
            await writer.remember(name, as: path)
        }
        return revisions
    }

    /// Reserve the move before the look queues new marks or a save carries
    /// them. The rename stands even while the page is being read.
    @MainActor
    func reconcileReviews(
        writingID: String, store: LampWritingReviewStore, obligations: WritingReviewObligations? = nil
    ) {
        for (from, to) in renames {
            WorkspaceHistoryWriter.writer(in: workspace).remember(from, as: to)
            guard LampWritingWorkspaceLayout.isDocumentName(from),
                  LampWritingWorkspaceLayout.isDocumentName(to) else { continue }
            let old = from.precomposedStringWithCanonicalMapping
            let new = to.precomposedStringWithCanonicalMapping
            obligations?.rename(old, to: new, writingID: writingID)
            let texts = WritingReviewTexts.shared
            let previous = WritingReviewKey(writingID: writingID, document: old)
            let current = WritingReviewKey(writingID: writingID, document: new)
            for text in texts.known(for: previous) { texts.remember(text, for: current) }
            texts.forget(previous)
            WritingReviewWork.shared.run {
                guard let source = try? store.snapshot(writingID: writingID, document: old),
                      source.modified != nil, source.review.writingID == writingID,
                      source.review.document == old else { return }
                let moved = try? store.update(writingID: writingID, document: new) { held in
                    // Usually these names address the same record. Retain
                    // any changes made since the snapshot under its lock.
                    if held.document == old {
                        var moved = held
                        moved.document = new
                        return moved
                    }
                    // Escaped or hashed names may address separate files.
                    return held.merged(with: source.review)
                }
                if moved != nil { try? store.removeIfUnchanged(source.review) }
            }
        }
    }

    /// Candidate index to open index. Exact paths have first claim. A fold
    /// narrows the search only, and ambiguity on either side rules it out.
    static func matches(
        _ open: [URL], to candidates: [URL], in workspace: URL,
        ignoresCase: (URL) -> Bool = WritingImportWorkspaceState.volumeIgnoresCase,
        identity: (URL) throws -> LampFileIdentity = LampFileIdentity.init(regularFileAt:)
    ) -> [Int: Int] {
        guard !open.isEmpty, !candidates.isEmpty else { return [:] }
        var paths: [String: Int] = [:]
        for i in open.indices { paths[open[i].standardizedFileURL.path] = i }
        var result: [Int: Int] = [:]
        for i in candidates.indices { result[i] = paths[candidates[i].standardizedFileURL.path] }
        guard result.count < open.count, result.count < candidates.count else { return result }

        func key(_ url: URL) -> String {
            let name = url.lastPathComponent.folding(options: .caseInsensitive, locale: nil)
            return url.standardizedFileURL.deletingLastPathComponent().path + "/" + name
        }
        let found = Set(result.values)
        let omitted = Dictionary(grouping: open.indices.filter { !found.contains($0) }) { key(open[$0]) }
        let added = Dictionary(grouping: candidates.indices.filter { result[$0] == nil }) { key(candidates[$0]) }
        for (folded, indices) in added {
            guard indices.count == 1, let previous = omitted[folded], previous.count == 1 else { continue }
            let old = open[previous[0]]
            let new = candidates[indices[0]]
            guard (try? LampWritingDocumentStore.openedFileIsPresent(at: old, in: workspace)) == true,
                  (try? LampWritingDocumentStore.openedFileIsPresent(at: new, in: workspace)) == true,
                  ignoresCase(new.deletingLastPathComponent()),
                  let before = try? identity(old),
                  let after = try? identity(new),
                  before.place == after.place else { continue }
            result[indices[0]] = previous[0]
        }
        return result
    }
}
