import Foundation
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
///
/// The writer's, never a turn's, so an undo of the turn running meanwhile is
/// not refused over it — except what the file had come to hold without the
/// editor seeing it, which is whoever wrote it, as a save records it. Their
/// unsaved words go in before the removal, or they would be in no file and
/// no history.
enum WorkspaceDocumentDeletion {
    struct Step: Equatable {
        let kind: DevotionalAgentRevisionKind
        let before: String
        let after: String
        /// Under the turn running, if there is one: a change the file took
        /// that the editor never saw.
        let isTheTurns: Bool
    }

    static func revisions(persisted: String, onDisk: String?, text: String) -> [Step] {
        let disk = onDisk ?? persisted
        var steps: [Step] = []
        if disk != persisted {
            steps.append(Step(kind: .agentEdit, before: persisted, after: disk, isTheTurns: true))
        }
        if text != disk {
            steps.append(Step(kind: .userEdit, before: disk, after: text, isTheTurns: false))
        }
        if !text.isEmpty {
            steps.append(Step(kind: .userEdit, before: text, after: "", isTheTurns: false))
        }
        return steps
    }
}
