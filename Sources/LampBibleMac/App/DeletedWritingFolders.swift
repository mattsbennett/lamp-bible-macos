import AppKit
import LampCore
import LampModuleKit

/// Somebody is using these writings' files: an editor is open on one, or on
/// its way out and can still put it back, a document's save is still to be
/// recorded, or other work is under way. Each holds one of these for exactly
/// as long, through suspension, cancellation and overlapping uses of the same
/// writing. It never blocks an editor or a save.
@MainActor
final class WritingActivity {
    private static let active = NSHashTable<WritingActivity>.weakObjects()
    private let ids: [String]
    private let editor: UUID?

    /// `editor` is the claim's token where an editor does this for itself.
    init(_ ids: [String], editor: UUID? = nil) {
        self.ids = ids
        self.editor = editor
        Self.active.add(self)
    }

    // Chat models and Terminal processes outlive their panes. Keep their
    // original IDs, since the folder name contains a one-way hash.
    private static var identified: [String: String] = [:]

    static func identify(_ workspace: URL, as id: String) {
        identified[workspace.lastPathComponent] = id
    }

    #if DEBUG
    /// Whether a chat runs in a folder whose writing isn't known, for this
    /// test alone: tests share a process, and one's would stop every other's
    /// sweeps.
    @TaskLocal static var testUnnamedChat: Bool?
    #endif

    /// Every writing in use on this Mac, for whatever would remove or move a
    /// writing's files, asked as it does. Nil where a chat runs in a folder
    /// whose writing isn't known: it could be any (`LampSyncWritingFiles.InUse`).
    ///
    /// An editor recovering its own writing leaves out what it registered
    /// itself, its assistant's open pane included. A turn, a waiting message
    /// or a Terminal there still counts.
    static func inUse(otherThan own: WritingEditorClaim? = nil) -> Set<String>? {
        let found = uses(otherThan: own)
        return found.unnamed ? nil : found.named
    }

    /// Those that can be named, whatever else is in use. Never an answer to
    /// what isn't: that is `inUse`.
    static var known: Set<String> { uses(otherThan: nil).named }

    private static func uses(otherThan own: WritingEditorClaim?) -> (named: Set<String>, unnamed: Bool) {
        var ids = WritingChatAsked.ids
        ids.formUnion(WritingPaneVisibility.writingIDs)
        ids.formUnion(WritingChatTurns.barredWritingIDs)
        // The temporary array from the weak table can otherwise keep
        // a finished operation alive through the next read on this turn.
        autoreleasepool {
            for use in active.allObjects where own == nil || use.editor != own?.token {
                ids.formUnion(use.ids)
            }
        }
        var unnamed = false
        for folder in KeptAgentChats.busyWritingFolders {
            if let id = identified[folder] { ids.insert(id) } else { unnamed = true }
        }
        #if DEBUG
        unnamed = testUnnamedChat ?? unnamed
        #endif
        return (ids, unnamed)
    }
}

/// What a pass found of the deleted writings' folders, for the next daily
/// check.
struct DeletedWritingFolders {
    typealias Inventory = LampSyncWorkspaceInventory
    typealias Gate = LampSyncWorkspaceGate

    /// Whether another check is needed on a later day. Also once a folder's
    /// days are over: only the check made that day can move it.
    let needsDailyCheck: Bool
    /// Whether the pass itself brought what the check had missed.
    let retryAfterPass: Bool
    /// Those here that a deleted writing left, or may have.
    private let left: Set<String>
    private let isListed: Bool

    init(inventory: Inventory.Report, gate: Gate.Result?, inStep: [String] = []) {
        left = Set(inventory.folders.lazy.filter { $0.isHere && ($0.kind == .leftover || $0.kind == .unknown) }.map(\.name))
        isListed = !inventory.gaps.contains(.workspaces)
        let deleted = inventory.folders.contains { $0.kind == .leftover }
        let unknown = inventory.folders.contains { $0.kind == .unknown }
        // Whether something that couldn't be read may have hidden a folder, or
        // kept its days from being counted.
        var incomplete = inventory.gaps.contains { gap in
            switch gap {
            case .installs, .moduleList: unknown
            default: true
            }
        }
        // Files the pass brought down, or found already the same as the server's.
        let matched = Set(inStep.map(LampExactID.init))
        var resolved = false
        // The inventory sees the end of the pass. The count saw its start.
        // Without a leftover, keep only trouble that could conceal one.
        for gap in gate?.gaps ?? [] {
            if !deleted {
                switch gap {
                case .workspaces, .userDatabase, .writings, .moves, .localLedger, .ambiguous, .folder: break
                default: continue
                }
            }
            switch gap {
            // The pass can publish what the gather couldn't have read yet.
            case .noDeletionsYet, .noRecordsYet: resolved = true
            case .revision(let path), .missingModule(let path):
                if matched.contains(LampExactID(path)) { resolved = true } else { incomplete = true }
            case .unrecorded: break
            default: incomplete = true
            }
        }
        if gate == nil && deleted { incomplete = true }
        retryAfterPass = resolved && !incomplete
        needsDailyCheck = incomplete || retryAfterPass || deleted
    }

    /// Whether the folder can still be one here that a deleted writing left.
    /// Only one that is known to have gone from this Mac, or to be needed
    /// again, can't. What the server has of it says nothing.
    func mayBeLeft(_ folder: String) -> Bool { !isListed || left.contains(folder) }

    /// What to say of a folder that couldn't be moved.
    static func failure(of folder: Gate.Unmoved) -> String {
        failure(title: folder.title, reason: folder.reason)
    }

    private static func failure(title: String?, reason: String) -> String {
        let writing = title.map { "“\($0)”" } ?? "a deleted writing"
        let end = [".", "!", "?"].contains { reason.hasSuffix($0) } ? "" : "."
        return "Lamp couldn’t move the files of \(writing) to the Trash. \(reason)\(end) Nothing was removed."
    }
}
