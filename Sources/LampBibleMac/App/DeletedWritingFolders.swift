import LampCore
import LampModuleKit
import SwiftUI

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
        return unnamed ? nil : ids
    }
}

struct DeletedWritingFolders {
    typealias Inventory = LampSyncWorkspaceInventory
    typealias Gate = LampSyncWorkspaceGate

    let checked: Date
    let deleted: [Inventory.Folder]
    let unrecorded: [Inventory.Folder]
    /// Deleted, but not as far as this server goes: it never had the writing
    /// from this Mac, or another server gave the deletion.
    let setAside: [Inventory.Folder]
    let problems: [String]
    let days: [String: Int64]
    private let earliest: [String: Date]
    private let elsewhere: [String: String]

    let retryAfterPass: Bool
    private let untitled: [String: String]

    var isVisible: Bool { !deleted.isEmpty || !unrecorded.isEmpty || !setAside.isEmpty || !problems.isEmpty }
    /// Also once every count is over: only a check made that day can say that
    /// a folder could go, and an owner can have come back since the last.
    var needsDailyCheck: Bool { !problems.isEmpty || retryAfterPass || !deleted.isEmpty }

    init(checked: Date, inventory: Inventory.Report, gate: Gate.Result?,
         inStep: [String] = [], names: [LampExactID: String] = [:], source: String? = nil) {
        self.checked = checked
        // The longest deleted first, which is about the order they could go in.
        func inOrder(_ folders: [Inventory.Folder]) -> [Inventory.Folder] {
            folders.sorted { one, other in
                let (first, second) = (one.deletedAt ?? .distantPast, other.deletedAt ?? .distantPast)
                return first == second ? one.name < other.name : first < second
            }
        }
        deleted = inOrder(inventory.folders.filter { $0.kind == .leftover })
        unrecorded = inventory.folders.filter { $0.kind == .unrecorded && $0.deletedAt == nil }
        setAside = inOrder(inventory.folders.filter { $0.kind == .unrecorded && $0.deletedAt != nil })
        days = gate?.days ?? [:]
        earliest = gate?.earliest ?? [:]
        elsewhere = (gate?.waitingElsewhere ?? [:]).mapValues { servers in
            // Two accounts at one address are one place to a person.
            var seen = Set<String>()
            return servers.map { Self.name(of: $0, from: source) }.filter { seen.insert($0).inserted }
                .formatted(.list(type: .and))
        }
        let keys = (deleted + setAside + unrecorded).filter { $0.title == nil }.map(\.name).sorted()
        untitled = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, "Writing folder \($0.offset + 1)") })

        let titles = Dictionary(inventory.folders.compactMap { folder in folder.title.map { (folder.name, $0) } }) { one, _ in one }
        let unknown = inventory.folders.contains { $0.kind == .unknown }
        var messages = inventory.gaps.compactMap { gap -> String? in
            switch gap {
            case .installs, .moduleList:
                guard unknown else { return nil }
            default: break
            }
            return Self.problem(gap, names: names)
        }
        // Files the pass brought down, or found already the same as the server's.
        let matched = Set(inStep.map(LampExactID.init))
        var resolved = false
        var seenPaths = Set<LampExactID>()
        // The inventory sees the end of the pass. The count saw its start.
        // Without a leftover, keep only trouble that could conceal one.
        for gap in gate?.gaps ?? [] {
            if deleted.isEmpty {
                switch gap {
                case .workspaces, .userDatabase, .writings, .moves, .localLedger, .ambiguous, .folder: break
                default: continue
                }
            }
            switch gap {
            case .noDeletionsYet, .noRecordsYet:
                // The pass can publish what the gather couldn't have read yet.
                resolved = true
                continue
            case .revision(let path), .missingModule(let path):
                let key = LampExactID(path)
                guard seenPaths.insert(key).inserted else { continue }
                if matched.contains(key) {
                    resolved = true
                    continue
                }
            default: break
            }
            if let message = Self.problem(gap, names: names, titles: titles) { messages.append(message) }
        }
        if gate == nil && !deleted.isEmpty { messages.append("Lamp couldn’t check the day counts.") }
        var seen = Set<String>()
        problems = messages.filter { seen.insert($0).inserted }
        retryAfterPass = resolved && problems.isEmpty
    }

    func title(_ folder: Inventory.Folder) -> String {
        folder.title ?? untitled[folder.name] ?? "Writing folder"
    }

    private static func module(_ path: String, _ names: [LampExactID: String]) -> String {
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return names[LampExactID(stem)] ?? stem
    }

    private static func installed(_ path: String, _ names: [LampExactID: String]) -> String {
        let key = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return names[LampExactID(key)].map { "“\($0)”" } ?? "an installed module"
    }

    static func progress(_ count: Int64?, incomplete: Bool = false) -> String {
        guard let count else {
            return incomplete ? "The day count is unavailable." : "The count hasn’t started."
        }
        // The first midnight can follow the first check by less than a second.
        let whole = max(1, min(31, count)) - 1
        return "\(whole) of 30 days counted."
    }

    /// A server as a person knows it: its address, or the folder it is.
    static func name(of server: Gate.Server, from source: String?) -> String {
        let parts = server.source.split(separator: ":", maxSplits: 1).map(String.init)
        let place = parts.count == 2 ? parts[1] : server.source
        let name = parts.first == "folder"
            ? "the folder “\((place as NSString).lastPathComponent)”"
            : URL(string: place)?.host(percentEncoded: false) ?? "another server"
        return source.map { LampExactID.same($0, server.source) } == true ? "another account on \(name)" : name
    }

    static func date(_ date: Date) -> String { date.formatted(date: .long, time: .omitted) }

    /// How far a deleted writing's folder is, and what still keeps it.
    func status(_ folder: Inventory.Folder) -> [String] {
        var line = Self.progress(days[folder.name], incomplete: !problems.isEmpty)
        let servers = elsewhere[folder.name]
        if let earliest = earliest[folder.name] {
            line += " It could go on \(Self.date(earliest)) at the earliest."
        } else if servers == nil, days[folder.name] == 31 {
            line += " Nothing is removed yet."
        }
        guard let servers else { return [line] }
        // Days counted, not a date, and a pass that failed counts as use.
        return [line, "Kept for now. This Mac has also used \(servers) for sync recently, "
            + "and this folder’s 30 days there aren’t over."]
    }

    /// The sources only the server has, by name while there are few.
    static func serverOnly(_ folder: Inventory.Folder) -> String? {
        guard !folder.serverOnly.isEmpty else { return nil }
        var names = Array(folder.serverOnly.prefix(5))
        let more = folder.serverOnly.count - names.count
        if more > 0 { names.append("\(more) more") }
        return "Only on the server: " + names.formatted(.list(type: .and))
    }

    static func lines(_ folder: Inventory.Folder) -> [String] {
        var lines: [String] = []
        if let local = summary(folder.disk) { lines.append("On this Mac: \(local)") }
        if let remote = summary(folder.manifest) { lines.append("On the server: \(remote)") }
        return lines.isEmpty ? ["This folder is empty."] : lines
    }

    static func summary(_ contents: Inventory.Contents) -> String? {
        let counts = [contents.sources, contents.chats, contents.versions, contents.topLevel, contents.other]
        var bytes: Int64 = 0
        var unknown = false
        for count in counts {
            if count.missingSizes > 0 || count.bytes > Int64.max - bytes { unknown = true }
            else { bytes += count.bytes }
        }
        func number(_ n: Int, _ word: String) -> String { "\(n) \(word)" + (n == 1 ? "" : "s") }
        let knownSize = bytes == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let size = unknown ? "Size unknown." : knownSize + "."
        let items = [(contents.sources.files, "source"), (contents.chats.files, "chat"),
                     (contents.versions.files, "saved version"),
                     (contents.topLevel.files + contents.other.files, "other file")]
            .filter { $0.0 > 0 }.map { number($0.0, $0.1) }
        guard !items.isEmpty else { return nil }
        return items.joined(separator: ", ") + ". " + size
    }

    static func problem(_ gap: Inventory.Report.Gap, names: [LampExactID: String] = [:]) -> String {
        var seen = Set<String>()
        return switch gap {
        case .deletions: "Lamp couldn’t read the server’s record of deleted writings."
        case .workspaces: "Lamp couldn’t list the writing folders on this Mac."
        case .writings: "Lamp couldn’t read this Mac’s writings, deletions or pending moves."
        case .moduleList: "Lamp couldn’t list the installed modules."
        case .installs(let paths):
            paths.map { "Lamp couldn’t read \(installed($0, names))." }
                .filter { seen.insert($0).inserted }
                .joined(separator: " ")
        // None has a title to show, and its name on disk says nothing to a person.
        case .folders(let names):
            "Lamp couldn’t read or identify \(names.count == 1 ? "a writing folder" : "\(names.count) writing folders")."
        }
    }

    /// `titles` are those of the folders that could be read, by folder name.
    static func problem(_ gap: Gate.Gap, names: [LampExactID: String] = [:], titles: [String: String] = [:]) -> String? {
        func folder(_ name: String) -> String { titles[name].map { "the folder of “\($0)”" } ?? "a writing folder" }
        return switch gap {
        case .account: "Lamp couldn’t identify the sync account."
        case .lock: "The library was busy. Lamp couldn’t check which writings are in use."
        case .userDatabase: "Lamp couldn’t read this Mac’s library."
        case .deletions: problem(Inventory.Report.Gap.deletions)
        case .holds: "Lamp couldn’t tell which writings are in use on this Mac."
        case .clock: "Check the date and time on this Mac."
        case .records: "Lamp couldn’t read the list of synced files."
        case .workspaces: problem(Inventory.Report.Gap.workspaces)
        case .databases: "Lamp couldn’t list the installed databases."
        case .archives: "Lamp couldn’t list the saved module files."
        case .writings: "Lamp couldn’t read the writings on this Mac."
        case .moves: "Lamp couldn’t read the list of writings being moved."
        case .localLedger: "Lamp couldn’t read this Mac’s record of deleted writings."
        case .database(let name): "Lamp couldn’t read \(installed(name, names))."
        case .archive(let name): "Lamp couldn’t verify the saved copy of \(installed(name, names))."
        case .revision(let name), .missingModule(let name):
            "This Mac doesn’t have the server’s version of “\(module(name, names))” yet."
        case .noDeletionsYet, .noRecordsYet: nil
        case .ambiguous(let name): "More than one writing matches \(folder(name))."
        case .folder(let name): "Lamp couldn’t read \(folder(name))."
        case .unrecorded: nil
        }
    }
}

struct DeletedWritingSection: View {
    let report: DeletedWritingFolders

    var body: some View {
        if report.isVisible {
            Section("Writing folders") {
                Text("Lamp keeps the sources, chats and saved versions of a deleted writing. Nothing is removed yet. These figures are from the last check, on \(report.checked.formatted(date: .long, time: .shortened)).")
                    .foregroundStyle(.secondary)
                if !report.problems.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The check couldn’t finish.").fontWeight(.medium)
                        ForEach(report.problems, id: \.self) { Text(verbatim: $0) }
                    }
                    .accessibilityElement(children: .combine)
                }
                if !report.deleted.isEmpty {
                    Text("Deleted writings").font(.headline)
                    rows(report.deleted)
                }
                if !report.setAside.isEmpty {
                    Text("These writings were deleted, but the deletion doesn’t count at this server, so Lamp leaves their folders alone.")
                    rows(report.setAside)
                }
                if !report.unrecorded.isEmpty {
                    Text("Lamp has no record of a deletion for these folders. It leaves them alone.")
                    rows(report.unrecorded)
                }
            }
        }
    }

    private func rows(_ folders: [LampSyncWorkspaceInventory.Folder]) -> some View {
        ForEach(folders, id: \.name) { folder in
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: report.title(folder)).fontWeight(.medium)
                if let date = folder.deletedAt { Text("Deleted on \(DeletedWritingFolders.date(date))") }
                ForEach(DeletedWritingFolders.lines(folder), id: \.self) { Text(verbatim: $0) }
                if let names = DeletedWritingFolders.serverOnly(folder) { Text(verbatim: names) }
                if folder.kind == .leftover {
                    ForEach(report.status(folder), id: \.self) { Text(verbatim: $0).foregroundStyle(.secondary) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}
