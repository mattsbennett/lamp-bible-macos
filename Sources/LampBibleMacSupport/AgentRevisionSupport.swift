import CryptoKit
import Foundation
import LampModuleKit

public enum DevotionalAgentRevisionKind: String, Codable, Sendable {
    case agentEdit
    case userEdit
    case restoration
}

/// A durable, reversible transition made through the devotional agent workspace.
/// Both sides are retained so restoring an older version never destroys the
/// version that was current immediately before the restore.
public struct DevotionalAgentRevision: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let kind: DevotionalAgentRevisionKind
    public let providerName: String?
    /// Missing in revision records created before multi-file history. Those
    /// records are interpreted as revisions of the primary `draft.md` document.
    public let documentPath: String?
    public let beforeMarkdown: String
    public let afterMarkdown: String
    /// For a revision that stands for a merged run of changes, the time of the
    /// last of them. Missing on a single change, whose time is `createdAt`.
    public let updatedAt: Date?
    /// For a merged revision, the ids of every recorded change it replaced.
    ///
    /// Sync merges revision folders by union, so an original removed here comes
    /// back from any Mac that still has it. This list is what lets it be
    /// recognised as already accounted for and dropped again.
    public let replacedRevisionIDs: [UUID]?
    /// The chat turn this change was made during, where it was the agent's
    /// doing. Missing on anything the person typed, on records made before
    /// turns were known, and on a merge of changes from more than one turn
    /// — which cannot happen, since a run of changes is never merged
    /// across turns.
    ///
    /// Marked rather than worked out from the times. Agent edits minutes
    /// apart are merged into one record, so a merged run's `before` can
    /// be from before the turn began: a window cannot say what a turn
    /// changed once the history has been tidied.
    public let turnID: UUID?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        kind: DevotionalAgentRevisionKind,
        providerName: String? = nil,
        documentPath: String? = nil,
        beforeMarkdown: String,
        afterMarkdown: String,
        updatedAt: Date? = nil,
        replacedRevisionIDs: [UUID]? = nil,
        turnID: UUID? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.providerName = providerName
        self.documentPath = documentPath
        self.beforeMarkdown = beforeMarkdown
        self.afterMarkdown = afterMarkdown
        self.updatedAt = updatedAt
        self.replacedRevisionIDs = replacedRevisionIDs
        self.turnID = turnID
    }

    public var resolvedDocumentPath: String {
        documentPath ?? DevotionalAgentRevisionStore.primaryDocumentPath
    }

    /// When the version this revision produced came into being.
    public var effectiveDate: Date {
        updatedAt ?? createdAt
    }

    /// The recorded changes this revision accounts for: itself, or everything it
    /// was merged from.
    public var coveredRevisionIDs: Set<UUID> {
        replacedRevisionIDs.map(Set.init) ?? [id]
    }

    /// A merged run that ends where it began — text typed and then removed —
    /// changes nothing worth showing. It is still stored, because its list of
    /// replaced ids keeps the originals from being imported back.
    public var isNoOp: Bool {
        beforeMarkdown == afterMarkdown
    }
}

/// Collapses revision history into the units a writer thinks in.
///
/// Autosave records a revision every few seconds while someone types, which left
/// one workspace holding 1,535 revisions — every one a full copy of the
/// document, twice over — for two days of editing. Runs of consecutive changes
/// of the same kind are merged into one revision spanning the run, more coarsely
/// the older they get:
///
/// - within the last day, a pause of more than five minutes ends a run;
/// - within the last thirty days, a pause of more than an hour;
/// - beyond that, a pause of more than a day.
///
/// Agent edits always use the five-minute rule, so each agent turn stays its own
/// revision however old it is; undoing a particular turn is the reason agent
/// history exists. Restorations are never merged — each is a deliberate act.
///
/// Only *contiguous* changes merge: the later one must start exactly where the
/// earlier one finished. Merging is then exact — the result restores to the run's
/// first `before` and its last `after`, and loses only the intermediate states.
public enum DevotionalAgentRevisionCompactor {
    public struct Tier: Equatable, Sendable {
        /// Revisions younger than this use `gap`.
        public var maximumAge: TimeInterval
        /// The longest pause that still continues a run.
        public var gap: TimeInterval

        public init(maximumAge: TimeInterval, gap: TimeInterval) {
            self.maximumAge = maximumAge
            self.gap = gap
        }
    }

    public struct Policy: Equatable, Sendable {
        public var tiers: [Tier]
        /// The gap for anything older than every tier.
        public var oldestGap: TimeInterval
        public var agentEditGap: TimeInterval

        public init(tiers: [Tier], oldestGap: TimeInterval, agentEditGap: TimeInterval) {
            self.tiers = tiers
            self.oldestGap = oldestGap
            self.agentEditGap = agentEditGap
        }

        private static let minute: TimeInterval = 60
        private static let hour: TimeInterval = 3_600
        private static let day: TimeInterval = 86_400

        public static let standard = Policy(
            tiers: [
                Tier(maximumAge: day, gap: 5 * minute),
                Tier(maximumAge: 30 * day, gap: hour),
            ],
            oldestGap: day,
            agentEditGap: 5 * minute
        )

        func allowedGap(for kind: DevotionalAgentRevisionKind, age: TimeInterval) -> TimeInterval {
            if kind == .agentEdit { return agentEditGap }
            return tiers.first { age < $0.maximumAge }?.gap ?? oldestGap
        }
    }

    public static func compact(
        _ revisions: [DevotionalAgentRevision],
        now: Date,
        policy: Policy = .standard
    ) -> [DevotionalAgentRevision] {
        let current = removingReplaced(revisions)
        var compacted: [DevotionalAgentRevision] = []
        for documentRevisions in Dictionary(grouping: current, by: \.resolvedDocumentPath).values {
            var run: DevotionalAgentRevision?
            for revision in documentRevisions.sorted(by: chronologically) {
                guard let open = run else {
                    run = revision
                    continue
                }
                if canMerge(open, revision, now: now, policy: policy) {
                    run = merge(open, revision)
                } else {
                    compacted.append(open)
                    run = revision
                }
            }
            if let run { compacted.append(run) }
        }
        return compacted.sorted(by: chronologically)
    }

    /// Drops every revision another revision already accounts for.
    ///
    /// A revision is redundant when its covered changes are a strict subset of
    /// another's — an original that came back through sync, or an earlier merge
    /// of a run that has since grown. Two revisions covering exactly the same
    /// changes are the same merge made twice; one is kept, chosen the same way on
    /// every Mac so the history converges.
    public static func removingReplaced(
        _ revisions: [DevotionalAgentRevision]
    ) -> [DevotionalAgentRevision] {
        // A Lamp that does not know about turns merges across them, and the
        // merge it writes says nothing about which turn its changes
        // belonged to. Taken as the replacement it claims to be, it would
        // drop originals that do say — losing, for good, the one thing that
        // lets a turn be undone. So where every original is still here and
        // at least one of them knows its turn, the coarser record is the
        // one that goes. Nothing is lost: the originals cover the same
        // changes, end to end.
        //
        // What covers a change need not be the change's own file. This Mac
        // may itself have merged the originals already, so `a` and `b` are
        // gone and a tagged merge of them stands in their place; asking for
        // the records by id would find nothing and let the legacy merge
        // take both. Coverage is asked of whatever survives.
        //
        // **Only of what is not itself up for demotion.** Legacy merges
        // that overlap — `a+b`, `a+b+c`, `c+d` — can each find one of the
        // others holding what it needs, so all three go together and a
        // version that was in none of the survivors is gone for good.
        // Nothing may be justified by a record that the same pass might
        // remove, which is also what makes one pass enough.
        let coverage = revisions.map(\.coveredRevisionIDs)
        var holders: [UUID: [Int]] = [:]
        for (index, covered) in coverage.enumerated() {
            for identifier in covered { holders[identifier, default: []].append(index) }
        }

        let candidates = Set(revisions.indices.filter { index in
            revisions[index].turnID == nil
                && revisions[index].replacedRevisionIDs?.isEmpty == false
        })
        let demoted = Set(candidates.filter { index in
            guard let replaced = revisions[index].replacedRevisionIDs else { return false }
            var knowsATurn = false
            for identifier in replaced where identifier != revisions[index].id {
                let keeping = holders[identifier, default: []]
                    .filter { $0 != index && !candidates.contains($0) }
                guard !keeping.isEmpty else { return false }
                // Every holder is asked, not the first one found: which
                // record a directory happens to list first must not decide
                // whether a turn keeps its name.
                if keeping.contains(where: { revisions[$0].turnID != nil }) { knowsATurn = true }
            }
            return knowsATurn
        })

        return revisions.indices.compactMap { index in
            guard !demoted.contains(index) else { return nil }
            let covered = coverage[index]
            // Anything that covers all of this revision's changes also covers
            // whichever one is probed, so only those holders can replace it.
            guard let probe = covered.first else { return revisions[index] }
            let isReplaced = holders[probe, default: []].contains { other in
                guard other != index, !demoted.contains(other),
                      covered.isSubset(of: coverage[other]) else { return false }
                if coverage[other].count != covered.count { return true }
                // The same changes recorded twice. The record that knows
                // which turn made them is the one to keep — that is the
                // whole reason one was written over the other.
                if (revisions[other].turnID != nil) != (revisions[index].turnID != nil) {
                    return revisions[other].turnID != nil
                }
                return (revisions[other].id.uuidString, other)
                    < (revisions[index].id.uuidString, index)
            }
            return isReplaced ? nil : revisions[index]
        }
    }

    static func canMerge(
        _ earlier: DevotionalAgentRevision,
        _ later: DevotionalAgentRevision,
        now: Date,
        policy: Policy
    ) -> Bool {
        guard earlier.kind == later.kind,
              earlier.kind != .restoration,
              earlier.providerName == later.providerName,
              // Never across turns. Merged, a run would hold the state
              // before the *earlier* turn, and undoing the later one would
              // put the draft back further than it was asked to.
              earlier.turnID == later.turnID,
              later.beforeMarkdown == earlier.afterMarkdown
        else { return false }
        let gap = later.createdAt.timeIntervalSince(earlier.effectiveDate)
        guard gap >= 0 else { return false }
        let age = now.timeIntervalSince(later.effectiveDate)
        return gap <= policy.allowedGap(for: later.kind, age: age)
    }

    static func merge(
        _ earlier: DevotionalAgentRevision,
        _ later: DevotionalAgentRevision
    ) -> DevotionalAgentRevision {
        let replaced = earlier.coveredRevisionIDs
            .union(later.coveredRevisionIDs)
            .sorted { $0.uuidString < $1.uuidString }
        return DevotionalAgentRevision(
            id: mergedID(for: replaced),
            createdAt: earlier.createdAt,
            kind: earlier.kind,
            providerName: earlier.providerName,
            documentPath: earlier.documentPath ?? later.documentPath,
            beforeMarkdown: earlier.beforeMarkdown,
            afterMarkdown: later.afterMarkdown,
            updatedAt: later.effectiveDate,
            replacedRevisionIDs: replaced,
            // The same on both, or they would not have been merged.
            turnID: earlier.turnID
        )
    }

    /// Derived from the merged changes rather than random, so two Macs that
    /// compact the same history write the same file instead of two copies of it.
    static func mergedID(for replaced: [UUID]) -> UUID {
        let digest = SHA256.hash(data: Data(replaced.map(\.uuidString).joined(separator: "\n").utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func chronologically(
        _ lhs: DevotionalAgentRevision,
        _ rhs: DevotionalAgentRevision
    ) -> Bool {
        (lhs.createdAt, lhs.effectiveDate, lhs.id.uuidString)
            < (rhs.createdAt, rhs.effectiveDate, rhs.id.uuidString)
    }
}

/// The revision store, off the main actor and one call at a time.
///
/// Every read and every record walks the whole revision folder, and a workspace
/// holding a few days of writing holds megabytes of JSON — each record keeps a
/// full copy of the document on either side of the change. That is not work for
/// the thread delivering keystrokes, but autosave ran it there, so pausing to
/// think cost the writer a stall when they started typing again.
///
/// An actor rather than a task for each call. The work is serial whichever way it
/// is scheduled — the store takes a lock — and queueing here is cheaper than
/// parking cooperative threads on that lock. It also keeps records in the order
/// the editor made them, which is what lets consecutive edits merge into one run.
public actor DevotionalAgentRevisionHistory {
    public static let shared = DevotionalAgentRevisionHistory()

    private init() {}

    public func revisions(
        in workspace: URL,
        documentPath: String = DevotionalAgentRevisionStore.primaryDocumentPath
    ) throws -> [DevotionalAgentRevision] {
        try DevotionalAgentRevisionStore.revisions(in: workspace, documentPath: documentPath)
    }

    @discardableResult
    public func record(
        kind: DevotionalAgentRevisionKind,
        providerName: String? = nil,
        turnID: UUID? = nil,
        documentPath: String = DevotionalAgentRevisionStore.primaryDocumentPath,
        before beforeMarkdown: String,
        after afterMarkdown: String,
        continuingLatest: Bool = false,
        in workspace: URL
    ) throws -> DevotionalAgentRevision? {
        try DevotionalAgentRevisionStore.record(
            kind: kind,
            providerName: providerName,
            turnID: turnID,
            documentPath: documentPath,
            before: beforeMarkdown,
            after: afterMarkdown,
            continuingLatest: continuingLatest,
            in: workspace
        )
    }

    public func compact(in workspace: URL) throws {
        try DevotionalAgentRevisionStore.compact(in: workspace)
    }

    public func lastSyncedDraft(in workspace: URL) throws -> String? {
        try DevotionalAgentRevisionStore.lastSyncedDraft(in: workspace)
    }

    public func markSynced(_ markdown: String, in workspace: URL) throws {
        try DevotionalAgentRevisionStore.markSynced(markdown, in: workspace)
    }
}

public enum DevotionalAgentRevisionStore {
    public static let primaryDocumentPath = "draft.md"

    private struct SyncState: Codable {
        let version: Int
        let markdown: String
    }

    private struct StoredRevision {
        let url: URL
        let revision: DevotionalAgentRevision
    }

    private static let metadataDirectoryName = ".lamp"
    private static let revisionsDirectoryName = "revisions"
    private static let syncStateFilename = "draft-sync.json"
    private static let retiredRevisionsFilename = "retired-revisions.json"
    /// Recording and compacting both rewrite the revision folder. Compaction of a
    /// large backlog runs in the background when a workspace opens, so an
    /// autosave arriving meanwhile waits for it rather than racing it. Recursive,
    /// because recording compacts.
    private static let mutationLock = NSRecursiveLock()

    /// The history to show for one document, newest first.
    public static func revisions(
        in workspace: URL,
        documentPath: String = primaryDocumentPath
    ) throws -> [DevotionalAgentRevision] {
        currentRevisions(
            try storedRevisions(in: workspace).map(\.revision),
            documentPath: documentPath
        )
    }

    /// What the agent changed during one turn of a chat, by document,
    /// oldest first.
    ///
    /// By the mark each change carries, not by when it happened. Agent
    /// edits minutes apart are merged into one record, so a merged run's
    /// `before` can be from before the turn began — a time window cannot
    /// say what a turn changed once the history has been tidied. A test
    /// found that, after I had designed it the other way on the grounds
    /// that it needed nothing added to a synced format.
    ///
    /// Only the agent's own edits. Something the person typed while the
    /// reply was arriving is theirs, and undoing the turn must not take it
    /// away.
    public static func agentEdits(
        in workspace: URL, forTurn turn: UUID
    ) throws -> [String: [DevotionalAgentRevision]] {
        try agentEdits(in: workspace, forTurns: [turn] as [UUID])
    }

    /// What the agent did in any of these turns, by document.
    ///
    /// Several turns, because undoing one takes everything after it with
    /// it: what followed it followed *from* it. Asking only about the turn
    /// the reader named would put the draft back to before it and leave
    /// the later turns' work in place, having just removed the questions
    /// that account for it.
    /// `turns` is **in the order the conversation holds them**, and that
    /// is the order used — not the order the clocks say.
    ///
    /// Two Macs' clocks disagree, and a turn asked on one can carry an
    /// earlier time than the turn it followed on the other. Sorted by
    /// time, the run's baseline could be taken from the later turn, so
    /// undoing both would put the draft back only as far as the middle of
    /// them and leave the first turn's change in the writing. The
    /// conversation knows what followed what; a wall clock does not.
    public static func agentEdits(
        in workspace: URL, forTurns turns: [UUID]
    ) throws -> [String: [DevotionalAgentRevision]] {
        var order: [UUID: Int] = [:]
        for (rank, turn) in turns.enumerated() where order[turn] == nil { order[turn] = rank }
        let all = DevotionalAgentRevisionCompactor
            .removingReplaced(try storedRevisions(in: workspace).map(\.revision))
            .filter { $0.kind == .agentEdit && !$0.isNoOp && $0.turnID.map(order.keys.contains) == true }
            .sorted {
                (order[$0.turnID!] ?? .max, $0.createdAt, $0.id.uuidString)
                    < (order[$1.turnID!] ?? .max, $1.createdAt, $1.id.uuidString)
            }
        return Dictionary(grouping: all, by: \.resolvedDocumentPath)
    }

    /// What each document said before these turns changed it: the `before`
    /// of the **first** thing the agent did to it in the earliest of them.
    public static func stateBefore(
        turns: [UUID], in workspace: URL
    ) throws -> [String: String] {
        try agentEdits(in: workspace, forTurns: turns)
            .compactMapValues { $0.first?.beforeMarkdown }
    }

    public static func stateBefore(
        turn: UUID, in workspace: URL
    ) throws -> [String: String] {
        try stateBefore(turns: [turn] as [UUID], in: workspace)
    }

    /// What `revisions` answers, from history that has already been read.
    private static func currentRevisions(
        _ revisions: [DevotionalAgentRevision],
        documentPath: String
    ) -> [DevotionalAgentRevision] {
        DevotionalAgentRevisionCompactor
            .removingReplaced(revisions)
            .filter { $0.resolvedDocumentPath == documentPath && !$0.isNoOp }
            .sorted {
                ($0.effectiveDate, $0.createdAt, $0.id.uuidString)
                    > ($1.effectiveDate, $1.createdAt, $1.id.uuidString)
            }
    }

    /// How the revision folder stands. Opaque on purpose: it is only ever
    /// compared with another reading of the same folder.
    public struct HistoryToken: Equatable, Sendable {
        let count: Int
        let newest: Date?
    }

    /// The revision folder's own identity (`LampFileIdentity`: device,
    /// inode, size, and the modification and change times to the
    /// nanosecond), or nil where there is none: one `stat`, cheap enough for
    /// the main thread at every pass of a poll.
    ///
    /// It moves whenever the history can have: every writer of the folder
    /// adds, replaces or removes a whole file (`write` and sync's merge
    /// write atomically, by a rename into the folder; compaction and sync's
    /// deletions remove), and each of those moves the folder's own times. No
    /// writer edits a revision file in place, which would leave them where
    /// they were.
    public static func historyFolderIdentity(in workspace: URL) -> LampFileIdentity? {
        try? LampFileIdentity(url: revisionsDirectory(in: workspace))
    }

    /// Stands in for the whole history when deciding whether to read it again.
    ///
    /// Reading the history decodes every file in the folder; this only lists it,
    /// which is some two orders of magnitude cheaper and safe to do on the main
    /// thread. A revision file is written once and never edited, so a new count
    /// or a newer file is the only way the history can have moved — including
    /// when sync merges another Mac's folder in, or a compaction rewrites this
    /// one.
    public static func historyToken(in workspace: URL) -> HistoryToken {
        let directory = revisionsDirectory(in: workspace)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return HistoryToken(count: 0, newest: nil) }
        let files = urls.filter { $0.pathExtension == "json" }
        let newest = files.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
        return HistoryToken(count: files.count, newest: newest)
    }

    @discardableResult
    public static func record(
        kind: DevotionalAgentRevisionKind,
        providerName: String? = nil,
        turnID: UUID? = nil,
        documentPath: String = primaryDocumentPath,
        before beforeMarkdown: String,
        after afterMarkdown: String,
        /// Set when `before` is the caller's own last-saved copy rather than the
        /// state the history ends at — an autosave, where an agent edit may have
        /// landed in between. See the rebase below.
        continuingLatest: Bool = false,
        in workspace: URL,
        createdAt: Date = Date()
    ) throws -> DevotionalAgentRevision? {
        guard beforeMarkdown != afterMarkdown else { return nil }
        mutationLock.lock()
        defer { mutationLock.unlock() }

        // One read of the folder answers everything below it. The duplicate check
        // read it, compaction read it again, and an autosave read it once more
        // before calling in — megabytes of JSON three times over, for one save.
        let stored = try storedRevisions(in: workspace)
        let latest = currentRevisions(stored.map(\.revision), documentPath: documentPath).first

        // File notifications and polling can report the same atomic replacement
        // more than once. A change that lands on the state the latest revision
        // already ended at adds nothing — and once runs are merged, the latest
        // revision's `before` is the start of its run rather than this change's.
        // A caller continuing from its own copy discounts the kind as well: an
        // agent import or an explicit restore already wrote this transition under
        // its own.
        // A restoration is never one of those. It is a deliberate act with
        // the live document in hand, so its `before` is what is really
        // there — and skipping it meant restoring the same version twice,
        // with typing in between, wrote over that typing and recorded
        // nothing to find it in. Two restores in a row to the version
        // already showing are stopped by the guard above instead.
        // A record that knows its turn is not a duplicate of one that does
        // not. Two panes on a workspace both notice what the agent wrote,
        // and whichever gets there first is the one that stands — so a pane
        // that opened mid-run, with no turn to mark it with, could settle
        // the only record of that change and leave the turn with nothing to
        // undo. The tagged record is written instead, replacing the
        // untagged one it is otherwise identical to, so the history still
        // holds one record of the change and that one says whose it was.
        if let latest, latest.afterMarkdown == afterMarkdown,
           continuingLatest || (latest.kind == kind && kind != .restoration) {
            guard !continuingLatest, kind == .agentEdit, turnID != nil,
                  latest.turnID == nil, latest.beforeMarkdown == beforeMarkdown
            else { return nil }
            return try replace(
                latest, with: turnID, before: beforeMarkdown, after: afterMarkdown,
                kind: kind, providerName: providerName, documentPath: documentPath,
                stored: stored, in: workspace, createdAt: createdAt
            )
        }

        // The writer kept typing from a copy an agent change has since replaced.
        // Recording from where the history now ends keeps the agent's result as
        // the step before this one, so it stays something to restore to.
        let base: String
        if continuingLatest, let latest,
           latest.beforeMarkdown == beforeMarkdown,
           latest.afterMarkdown != beforeMarkdown {
            base = latest.afterMarkdown
        } else {
            base = beforeMarkdown
        }
        guard base != afterMarkdown else { return nil }

        let revision = DevotionalAgentRevision(
            createdAt: createdAt,
            kind: kind,
            providerName: providerName,
            documentPath: documentPath,
            beforeMarkdown: base,
            afterMarkdown: afterMarkdown,
            turnID: turnID
        )
        let url = try write(revision, in: workspace)
        // Measured from the change itself, which is the newest thing in the
        // history; the run it extends is judged by the most recent tier.
        try compact(
            stored + [StoredRevision(url: url, revision: revision)],
            in: workspace,
            now: createdAt
        )
        return revision
    }

    /// Writes a record of a change already recorded without its turn, as
    /// the replacement of that record rather than beside it.
    ///
    /// The same machinery a merge uses: naming what it replaces is what
    /// lets the older record be dropped here and dropped again wherever
    /// sync brings it back from.
    private static func replace(
        _ latest: DevotionalAgentRevision,
        with turnID: UUID?,
        before beforeMarkdown: String,
        after afterMarkdown: String,
        kind: DevotionalAgentRevisionKind,
        providerName: String?,
        documentPath: String,
        stored: [StoredRevision],
        in workspace: URL,
        createdAt: Date
    ) throws -> DevotionalAgentRevision {
        let replaced = latest.coveredRevisionIDs
            .union([latest.id])
            .sorted { $0.uuidString < $1.uuidString }
        let revision = DevotionalAgentRevision(
            // The turn is part of the name. Two Macs can each claim the
            // same untagged record for a different turn of their own, and
            // named by the replaced ids alone those two claims are one
            // filename holding two different owners — which file sync
            // settles by picking a body. Named apart, both records arrive,
            // cover the same change, and the rule that decides between
            // equal coverage decides it the same way on both.
            id: DevotionalAgentRevisionCompactor.mergedID(
                for: replaced + (turnID.map { [$0] } ?? [])
            ),
            createdAt: latest.createdAt,
            kind: kind,
            providerName: providerName ?? latest.providerName,
            documentPath: documentPath,
            beforeMarkdown: beforeMarkdown,
            afterMarkdown: afterMarkdown,
            updatedAt: latest.effectiveDate,
            replacedRevisionIDs: replaced,
            turnID: turnID
        )
        let url = try write(revision, in: workspace)
        try compact(
            stored + [StoredRevision(url: url, revision: revision)],
            in: workspace,
            now: createdAt
        )
        return revision
    }

    /// Merges this workspace's stored history according to `policy`, writing the
    /// merged revisions and removing the files they replace.
    ///
    /// Files that cannot be decoded are left exactly as they are: history this
    /// version cannot read is not history it is entitled to discard.
    public static func compact(
        in workspace: URL,
        now: Date = Date(),
        policy: DevotionalAgentRevisionCompactor.Policy = .standard
    ) throws {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        try compact(try storedRevisions(in: workspace), in: workspace, now: now, policy: policy)
    }

    /// `compact(in:now:policy:)` over history the caller has already read, under
    /// the mutation lock it already holds.
    private static func compact(
        _ stored: [StoredRevision],
        in workspace: URL,
        now: Date,
        policy: DevotionalAgentRevisionCompactor.Policy = .standard
    ) throws {
        guard stored.count > 1 else { return }

        let compacted = DevotionalAgentRevisionCompactor.compact(
            stored.map(\.revision),
            now: now,
            policy: policy
        )
        let storedIDs = Set(stored.map(\.revision.id))
        let keptIDs = Set(compacted.map(\.id))
        guard keptIDs != storedIDs || compacted.count != stored.count else { return }

        // Every replacement is on disk before anything it replaces is removed, so
        // an interruption leaves extra history rather than missing history.
        for revision in compacted where !storedIDs.contains(revision.id) {
            try write(revision, in: workspace)
        }

        // What is about to be deleted is deleted *on purpose*, and only this
        // code knows that. Written down before the delete, so a pass can
        // claim the published copy rather than fetching it back for ever
        // (`lamp-bible-core/Documentation/decisions/0017`).
        //
        // One exception, decided here because here is where everything is
        // decoded: anything a surviving *demotable* merge covers.
        //
        // `removingReplaced` drops an untagged merge in favour of the records
        // that name the turn, and it needs a holder for **every** id that
        // merge covers — only one of them has to know a turn. So withholding
        // just the tagged ones is not enough: an untagged original the merge
        // covers is equally required, and retiring it would keep the
        // demotion from ever completing while the tagged one was fetched and
        // discarded for ever. A reviewer found that; the first version of
        // this test only asked about the deleted revision's own turn.
        //
        // Only an agent's merge, though. `canMerge` refuses two revisions of
        // different kinds and nothing the person typed carries a turn, so a
        // `.userEdit` merge can never be demoted and nothing needs holding
        // back for it.
        // Everything compaction deletes is retired. No exception, and the
        // reason is worth keeping: an earlier version held back whatever a
        // surviving untagged merge might one day want for a demotion, and it
        // was wrong four times over because it was trying to read a fact
        // about the *server* out of this folder.
        //
        // `compact` begins with `removingReplaced`, so a demotion that could
        // fire here already has: if every original of an untagged merge were
        // present, the merge would be gone and the originals kept. Originals
        // are deleted under an untagged merge only when one of them is
        // already missing here — and whether the missing one ever arrives is
        // not something any local predicate can see. Withholding was not
        // patient waiting either: a withheld revision is fetched, written and
        // deleted again on every pass, for ever, which is the loop this list
        // exists to stop.
        //
        // What that costs is in `0017`: where this Mac compacted an untagged
        // merge before every original had arrived, that merge may keep a
        // turn's changes under no turn's name — and where the merge spans two
        // changes, the state between them becomes unreachable here while
        // another Mac can still restore to it. An earlier draft of `0017`
        // claimed no version of the text was ever lost; that was wrong.
        // `removingReplaced` still prefers the originals whenever all of them
        // are present, and the un-retirement below is what gives it the
        // chance to.
        // **Un-retirement, and what must stay with it.** A record that knows
        // its turn, being dropped under an untagged merge: that merge is what
        // `removingReplaced` would demote in its favour if the originals it
        // covers were all here, and some are missing only because an earlier
        // pass retired them. Those come off the list.
        //
        // And the tagged record itself is **not** retired. Freeing the
        // originals alone was useless: the demotion needs a holder that knows
        // a turn, so retiring the very record that supplies it meant the next
        // pass got the originals, still could not demote, deleted and retired
        // them again — and with two such records arriving on separate passes
        // the downloads alternate for ever. A reviewer found that; it is the
        // whole reason this is one step and not two.
        //
        // This is not the demotion exception coming back. That guessed, at
        // retirement time, about a file whose existence it could not know;
        // this acts on an *arrival*, on files the list itself proves were
        // published from here. Benign when it cannot help: a server that no
        // longer has one lists nothing, so nothing is fetched and nothing
        // loops.
        let untaggedMerges = compacted.filter {
            keptIDs.contains($0.id) && $0.turnID == nil && $0.kind == .agentEdit
                && $0.replacedRevisionIDs?.isEmpty == false
        }
        var wantedBack: Set<UUID> = []
        var keepFetchable: Set<UUID> = []
        if !untaggedMerges.isEmpty {
            for entry in stored
            where !keptIDs.contains(entry.revision.id) && entry.revision.turnID != nil {
                for merge in untaggedMerges
                where entry.revision.coveredRevisionIDs.isSubset(of: merge.coveredRevisionIDs) {
                    wantedBack.formUnion(merge.coveredRevisionIDs)
                    keepFetchable.insert(entry.revision.id)
                }
            }
        }

        let retiring = stored.filter {
            !keptIDs.contains($0.revision.id) && !keepFetchable.contains($0.revision.id)
        }
        if !wantedBack.isEmpty { try? unretire(wantedBack, in: workspace) }

        // Best effort, deliberately. `prepareLibraryForSync` compacts every
        // workspace before importing anything, so a throw here would stop
        // unrelated documents syncing over a bookkeeping file. A retirement
        // that does not get written costs one download and is written next
        // time; a blocked import costs the pass.
        try? retire(
            retiring.map {
                RetiredRevision(id: $0.revision.id, publishedName: $0.url.lastPathComponent)
            },
            in: workspace
        )

        var removed = Set<URL>()
        for entry in retiring {
            forgetDecodedHistory(in: workspace)
            try FileManager.default.removeItem(at: entry.url)
            removed.insert(entry.url)
        }
        // The same revision stored under two names keeps only one of them.
        //
        // The id is retired here as well, although the revision itself stays:
        // what is published under the name just deleted now has no file, and
        // nothing else would ever say why. Retiring an id that is still on
        // disk under its other name costs nothing, because the claim is only
        // consulted for a member with no local file — and the kept name has
        // one (`decisions/0017`).
        var seen = Set<UUID>()
        for entry in stored.sorted(by: { $0.url.lastPathComponent < $1.url.lastPathComponent })
        where !removed.contains(entry.url) && !seen.insert(entry.revision.id).inserted {
            forgetDecodedHistory(in: workspace)
            try? retire(
                [RetiredRevision(id: entry.revision.id, publishedName: entry.url.lastPathComponent)],
                in: workspace
            )
            try FileManager.default.removeItem(at: entry.url)
        }
    }

    /// A revision this workspace removed on purpose: the name it was
    /// published under, and the id it had.
    ///
    /// Both, written from one source so they cannot disagree. The **name** is
    /// what a claim matches, because a manifest member has no other identity
    /// and the store itself calls a revision file anything ending `.json` —
    /// a matcher that parsed a convention out of the name broke on the
    /// convention's own second shape (`<uuid>.json`, no stamp) and would
    /// break on a third. The **id** is what a retirement is reconsidered by:
    /// a legacy untagged merge arriving later names the ids it covers, and
    /// the original it wants back has no file here, so only this line can say
    /// which published name that id had.
    ///
    /// `lamp-bible-core/Documentation/decisions/0017`. The distinction the
    /// list exists for: a sync record says *installed here once*, and what a
    /// claim needs is *removed here deliberately*. Only the code that did the
    /// removing can say the second, so `compact` writes it as it goes.
    ///
    /// **Advisory, always.** A failure to write or read it costs one more
    /// download of what it would have claimed, and never a compaction, never
    /// history. Every hardening of it has to keep that true.
    public struct RetiredRevision: Equatable, Sendable {
        public let id: UUID
        public let publishedName: String
    }

    /// Two published names are the same name if they fold to the same thing.
    ///
    /// The same expression the pass folds paths with: NFC, then lower case.
    /// Identical rather than merely similar — two spellings of one rule is
    /// how the deck validators came apart. Safe because `decisions/0013`
    /// makes the pass refuse two server members differing only in case, so a
    /// folded match is never choosing between two of them; and true, because
    /// a case-shifted listing of an immutable file this Mac uploaded names
    /// the same bytes.
    static func foldedName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Whether the list at `url` is a plain file this store may use.
    ///
    /// A symbolic link is refused, for reading and for writing. `FileHandle`
    /// follows one, so a link left at `.lamp/retired-revisions.json` had
    /// compaction appending retirement entries into whatever it pointed at —
    /// and the write succeeding is exactly why `try?` did not protect the
    /// other file. The same reasoning as `decisions/0010`, one layer down:
    /// this store publishes and keeps only ordinary files.
    private static func isAplainFile(_ url: URL) -> Bool {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = info[.type] as? FileAttributeType
        else { return false }
        return type == .typeRegular
    }

    /// The list's path, but only where `.lamp` is a real directory of this
    /// workspace's own.
    ///
    /// Checking the file and not the folder above it left a hole: a symlink
    /// at `.lamp` is followed, so compaction appended retirements into
    /// *another* workspace's log and a pass then read them as evidence about
    /// the wrong workspace. `attributesOfItem` does not follow a link, so
    /// this sees the link rather than its target.
    private static func retiredRevisionsURL(in workspace: URL) -> URL? {
        let directory = metadataDirectory(in: workspace)
        guard let info = try? FileManager.default.attributesOfItem(atPath: directory.path),
              info[.type] as? FileAttributeType == .typeDirectory
        else { return nil }
        return directory.appendingPathComponent(retiredRevisionsFilename)
    }

    /// Parsed lists, against the file each was parsed from.
    ///
    /// The list only grows, and a pass asks for it once per workspace that
    /// has a member with no file — which, once this is working, is every
    /// pass for every workspace that ever compacted anything. Re-reading and
    /// re-parsing a file that only gets longer, on every pass, under the
    /// owner the editor's writes queue behind, is the shape of cost this
    /// record has twice been told off for. Keyed on size and modification
    /// time, and the list is append-only so either moves whenever it does.
    private static var parsedRetirements: [String: (stamp: String, revisions: [RetiredRevision])] = [:]
    private static var parsedRetirementsOrder: [String] = []

    public static func retiredRevisions(in workspace: URL) -> [RetiredRevision] {
        guard let url = retiredRevisionsURL(in: workspace), isAplainFile(url) else { return [] }

        mutationLock.lock()
        let key = url.standardizedFileURL.path
        // The whole file identity, not a size and a date. A restore can put
        // different contents at the same path with both of those preserved,
        // and the cache then answered with the old names — which is
        // `decisions/0007`'s reasoning for the digest cache, and the same
        // mistake made again here.
        let stamp: String? = (try? LampFileIdentity(url: url)).map {
            "\($0.device)-\($0.inode)-\($0.size)-\($0.modifiedSeconds)."
                + "\($0.modifiedNanoseconds)-\($0.changedSeconds)"
        }
        if let stamp, let remembered = parsedRetirements[key], remembered.stamp == stamp {
            mutationLock.unlock()
            return remembered.revisions
        }
        mutationLock.unlock()

        guard let data = try? Data(contentsOf: url) else { return [] }
        // Split on newline *bytes* and read each line on its own. Decoding
        // the whole file as UTF-8 first meant one bad byte anywhere answered
        // "nothing is retired", after which compaction appended good entries
        // behind the damage and neither old nor new was ever seen again.
        var retired: [RetiredRevision] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let text = String(data: Data(line), encoding: .utf8) else { continue }
            let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0])) else { continue }
            // Percent-decoded, and not trimmed. The store reads any `.json`
            // in the folder, so a published name can hold a space — or a
            // newline, which is this file's own record separator. Trimming
            // read ` run.json` back as `run.json` and would have claimed the
            // wrong member; a newline truncated the name outright.
            let field = String(parts[1])
            guard field.hasSuffix(";"),
                  let name = String(field.dropLast()).removingPercentEncoding,
                  !name.isEmpty
            else { continue }
            retired.append(RetiredRevision(id: id, publishedName: name))
        }

        if let stamp {
            mutationLock.lock()
            if parsedRetirements[key] == nil { parsedRetirementsOrder.append(key) }
            parsedRetirements[key] = (stamp, retired)
            while parsedRetirementsOrder.count > 8, let oldest = parsedRetirementsOrder.first {
                parsedRetirementsOrder.removeFirst()
                parsedRetirements[oldest] = nil
            }
            mutationLock.unlock()
        }
        return retired
    }

    /// **Appended, never rewritten.** One entry a line, because this is on
    /// the autosave path: a decode-sort-rewrite of the whole list under the
    /// store's lock was measured at 44 ms against 3 ms once fifteen thousand
    /// entries had accumulated — latency growing for ever with the file. An
    /// append does not care how long the file is.
    ///
    /// A torn line is skipped by the reader, so that revision is fetched
    /// once and retired again.
    /// Takes ids off the retired list, so a pass fetches them again.
    ///
    /// `0017`'s remedy: a tagged record dropped under an untagged merge is
    /// the one `removingReplaced` could put back, given the originals that
    /// merge covers — and a retirement is what keeps them away. Rewritten
    /// rather than appended, which is the one operation on this file that has
    /// to be: removal cannot be expressed by adding a line. Rare enough that
    /// the append-only hot path is untouched.
    ///
    /// Advisory like everything else here: a failure leaves the entries on
    /// the list, which is where they already were.
    /// `unretire`, for the tests that hold its two edge cases: a name in
    /// another case still suppressing a wanted revision, and a log that
    /// cannot be read being left alone rather than truncated.
    static func unretireForTesting(_ ids: Set<UUID>, in workspace: URL) throws {
        try unretire(ids, in: workspace)
    }

    private static func unretire(_ ids: Set<UUID>, in workspace: URL) throws {
        guard !ids.isEmpty, let url = retiredRevisionsURL(in: workspace),
              isAplainFile(url)
        else { return }
        // A read that *failed* is not an empty list. Rewriting on a failed
        // read replaced the whole log with nothing and sent the workspace's
        // every compacted file down again — advisory means leaving it alone,
        // never truncating it.
        guard (try? Data(contentsOf: url)) != nil else { return }
        let all = retiredRevisions(in: workspace)
        // By folded name as well as by id. A different entry carrying the
        // same published name, in another case or normalisation, would keep
        // that name in `claimableRetiredNames` and go on suppressing the very
        // file this is trying to free.
        let freedNames = Set(all.lazy.filter { ids.contains($0.id) }.map { foldedName($0.publishedName) })
        let kept = all.filter { !ids.contains($0.id) && !freedNames.contains(foldedName($0.publishedName)) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = kept
            .map { entry in
                let encoded = entry.publishedName
                    .addingPercentEncoding(withAllowedCharacters: allowed)
                    ?? entry.publishedName
                return "\(entry.id.uuidString) \(encoded);"
            }
            .sorted()
            .joined(separator: "\n")
        try Data((body.isEmpty ? "" : body + "\n").utf8).write(to: url, options: .atomic)
        mutationLock.lock()
        parsedRetirements[url.standardizedFileURL.path] = nil
        mutationLock.unlock()
    }

    private static func retire(
        _ revisions: some Sequence<RetiredRevision>, in workspace: URL
    ) throws {
        let fresh = Array(revisions)
        guard !fresh.isEmpty else { return }
        let directory = metadataDirectory(in: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let url = retiredRevisionsURL(in: workspace) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        // The name percent-encoded, so it round-trips whatever it holds: a
        // space would be read as the end of the field and a newline as the
        // end of the record.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = fresh
            .map { entry in
                let encoded = entry.publishedName
                    .addingPercentEncoding(withAllowedCharacters: allowed)
                    ?? entry.publishedName
                // Ended with a sentinel, so a torn append is skipped
                // rather than read as a shorter name: an append of
                // `draft.json.backup.json` cut short left `draft.json`,
                // which is a different file that really exists.
                return "\(entry.id.uuidString) \(encoded);"
            }
            .sorted()
            .joined(separator: "\n") + "\n"
        // For *updating*, not writing: the check below reads the last byte,
        // and a write-only descriptor answers that with EBADF.
        // Whether *anything* is at the path, a link included. Asked with
        // `attributesOfItem`, which does not follow one: `fileExists` does,
        // so a **dangling** link read as nothing there — and then the
        // create-if-missing branch below wrote through it and brought its
        // target into being. A reviewer found that; the first version of this
        // check only ran when the link resolved.
        let present = (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
        if present, !isAplainFile(url) {
            // Something other than a plain file is at the path. Appending
            // would write into whatever it names, and creating would make
            // it. Advisory means losing this batch, never touching that.
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if let handle = try? FileHandle(forUpdating: url) {
            defer { try? handle.close() }
            // Starting on a line of its own: an append interrupted mid-line
            // leaves no trailing newline, and writing onto that would glue a
            // good entry to the fragment.
            let end = try handle.seekToEnd()
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                let last = try handle.read(upToCount: 1)
                try handle.seekToEnd()
                if last != Data("\n".utf8) { try handle.write(contentsOf: Data("\n".utf8)) }
            }
            try handle.write(contentsOf: Data(body.utf8))
        } else if !present {
            try Data(body.utf8).write(to: url, options: .atomic)
        } else {
            // A log that exists and will not open — read-only, most likely.
            // A fresh atomic write here would throw away every retirement
            // before this batch.
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    /// The published names a pass may claim for this workspace, folded.
    ///
    /// `decisions/0017`. Two things have to hold:
    ///
    /// - It is on the retired list, which is the evidence `0016` lacked.
    /// - **Some history here still decodes.** A retirement says the
    ///   replacement was on disk when compaction ran, not that it is now. A
    ///   filename was not enough to check that — the one remaining file can
    ///   be corrupt, and then the server's copies of the retired originals
    ///   are the only ones left. An approximation, knowingly: positive
    ///   evidence would be that *this* revision's replacement is present,
    ///   which with intermediate merges means walking a chain of retirements
    ///   to a live file. Rejected for cost, and recorded as rejected so the
    ///   next reviewer who notices does not reopen it.
    ///
    /// There is no third condition about demotions. One used to be here, and
    /// `0017` records why it went: it was trying to read a fact about the
    /// server out of this folder, and could not.
    public static func claimableRetiredNames(in workspace: URL) -> Set<String> {
        let retired = retiredRevisions(in: workspace)
        guard !retired.isEmpty else { return [] }
        guard let stored = try? storedRevisions(in: workspace), !stored.isEmpty else { return [] }
        return Set(retired.map { foldedName($0.publishedName) })
    }

    public static func lastSyncedDraft(in workspace: URL) throws -> String? {
        let url = metadataDirectory(in: workspace).appendingPathComponent(syncStateFilename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try decoder.decode(SyncState.self, from: Data(contentsOf: url)).markdown
    }

    public static func markSynced(_ markdown: String, in workspace: URL) throws {
        let directory = metadataDirectory(in: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let state = SyncState(version: 1, markdown: markdown)
        try encoder.encode(state).write(
            to: directory.appendingPathComponent(syncStateFilename),
            options: .atomic
        )
    }

    /// Every revision in a workspace's folder, decoded.
    ///
    /// Kept against `historyToken`, which is a listing rather than a read. A
    /// workspace holding a few days of writing holds megabytes of JSON, and
    /// every record — so every autosave of that writing — decoded all of it
    /// to find whether this change was already the latest and then to
    /// compact. A revision file is written once and never edited, so a new
    /// count or a newer file is the only way the folder can have moved,
    /// including when sync merges another Mac's in or a compaction rewrites
    /// this one.
    ///
    /// A few workspaces' worth at a time: a writer has one open, and the
    /// decoded history of every writing they have visited is not worth
    /// holding.
    private static func storedRevisions(in workspace: URL) throws -> [StoredRevision] {
        let directory = revisionsDirectory(in: workspace)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        // The folder's own identity as well as the token: a revision sync
        // replaces keeps its own date, so where that is older than the
        // newest, the count and the newest date stay put, and only the
        // folder says it moved. Taken first, so a change during the read
        // is never held as read.
        let token = HeldToken(folder: historyFolderIdentity(in: workspace), history: historyToken(in: workspace))
        if let held = held(for: workspace, token: token) { return held }
        let decoded = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "json" }
        .compactMap { url -> StoredRevision? in
            guard let data = try? Data(contentsOf: url),
                  let revision = try? decoder.decode(DevotionalAgentRevision.self, from: data)
            else { return nil }
            return StoredRevision(url: url, revision: revision)
        }
        remember(decoded, for: workspace, token: token)
        return decoded
    }

    private static let historyLock = NSLock()
    /// What a decoded history is held against: the folder's identity
    /// (`historyFolderIdentity`) and the history's token.
    private struct HeldToken: Equatable {
        let folder: LampFileIdentity?
        let history: HistoryToken
    }

    private nonisolated(unsafe) static var decodedHistories:
        [String: (token: HeldToken, revisions: [StoredRevision])] = [:]
    private nonisolated(unsafe) static var decodedHistoryOrder: [String] = []

    private static func held(for workspace: URL, token: HeldToken) -> [StoredRevision]? {
        let key = workspace.standardizedFileURL.path
        historyLock.lock()
        defer { historyLock.unlock() }
        guard let entry = decodedHistories[key], entry.token == token else { return nil }
        return entry.revisions
    }

    /// Drops what was decoded for a workspace, for a path that has just
    /// written or rewritten its folder.
    ///
    /// The token cannot be relied on alone. It is a count and the newest
    /// modification date, and a revision arriving from another Mac keeps its
    /// own date (`LampWorkspaceSync.mergeFile`) — so where one of those is
    /// dated in the future, a compaction that replaces a file leaves both the
    /// count and the newest date where they were, and what was decoded before
    /// it would be served again. Found by a Codex review. Every path here
    /// that writes the folder says so, which is cheaper and surer than
    /// trying to make the token see everything.
    private static func forgetDecodedHistory(in workspace: URL) {
        let key = workspace.standardizedFileURL.path
        historyLock.lock()
        defer { historyLock.unlock() }
        decodedHistories[key] = nil
        decodedHistoryOrder.removeAll { $0 == key }
    }

    private static func remember(
        _ revisions: [StoredRevision], for workspace: URL, token: HeldToken
    ) {
        let key = workspace.standardizedFileURL.path
        historyLock.lock()
        defer { historyLock.unlock() }
        decodedHistories[key] = (token, revisions)
        decodedHistoryOrder.removeAll { $0 == key }
        decodedHistoryOrder.append(key)
        while decodedHistoryOrder.count > 4, let oldest = decodedHistoryOrder.first {
            decodedHistoryOrder.removeFirst()
            decodedHistories[oldest] = nil
        }
    }

    @discardableResult
    private static func write(_ revision: DevotionalAgentRevision, in workspace: URL) throws -> URL {
        forgetDecodedHistory(in: workspace)
        let directory = revisionsDirectory(in: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let timestamp = Int64(revision.createdAt.timeIntervalSince1970 * 1_000)
        let url = directory.appendingPathComponent("\(timestamp)-\(revision.id.uuidString).json")
        try encoder.encode(revision).write(to: url, options: .atomic)
        return url
    }

    private static func metadataDirectory(in workspace: URL) -> URL {
        workspace.appendingPathComponent(metadataDirectoryName, isDirectory: true)
    }

    private static func revisionsDirectory(in workspace: URL) -> URL {
        metadataDirectory(in: workspace)
            .appendingPathComponent(revisionsDirectoryName, isDirectory: true)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
