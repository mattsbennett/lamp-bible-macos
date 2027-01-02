import AppKit
import CryptoKit
import LocalAuthentication
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import Security
import os

extension Notification.Name {
    /// A sync pass brought back a reading position or a bookmark this Mac did
    /// not have. Sent only when the join actually changed something, so a
    /// reader is not reloaded by every pass.
    static let lampBookReadingStateChanged = Notification.Name("lampBookReadingStateChanged")
    /// A sync pass over the library it names has ended, however it went: any
    /// can have written notes and highlights by then.
    static let lampSyncPassEnded = Notification.Name("lampSyncPassEnded")
}

@MainActor
final class LibrarySyncController: ObservableObject {
    enum Provider: String, CaseIterable, Identifiable {
        case off
        case folder
        case webDAV

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .off: "Off"
            case .folder: "iCloud Drive or Folder"
            case .webDAV: "WebDAV"
            }
        }
    }

    @Published private(set) var isSyncing = false
    @Published private(set) var statusMessage: String?
    /// The paths the last pass took in from the server, installed or
    /// merged, as its status line names them; empty until a pass reports.
    /// What core's editable-install checks ask a pass for.
    private(set) var tookInLastPass: [String] = []
    @Published private(set) var errorMessage: String?
    /// Each button keeps the exact copies behind its previews, even during a refresh.
    struct Conflict: Identifiable {
        let preview: LampSyncConflict
        let copies: LampSyncConflictCopies
        var id: LampExactID { LampExactID(preview.id) }
    }

    @Published private(set) var conflicts: [Conflict] = []
    private static let staleConflict = "The copies changed, so your choice wasn’t applied."
    /// Set when the server still holds an archive: this library can move to
    /// the per-file layout, or — if only another device ever synced here —
    /// be joined. Offered rather than done, because a Mac that joins
    /// republishes its whole library into whatever it joined.
    @Published private(set) var moveOffer: LampSyncMoveOffer?

    /// Files this Mac holds that the server's listing did not find, by their
    /// path in the library, with why (`LampSyncFilePlan.missing`).
    ///
    /// A report, never an action. Absence is not a deletion: a server can
    /// answer a listing from a stale view, and iCloud refills a folder file
    /// by file while its manifest already names everything. So these are
    /// marked and the reader decides, and a module leaves the set as soon as
    /// a pass finds its file again.
    /// Kept by path rather than by module ID. `remoteModuleID(of:)` gives the
    /// ID the *server* knows a file by, which is not the one this Mac uses:
    /// a personal module's path holds the adapter's rewritten ID, and a
    /// highlight module's the per-set ID this Mac mints. Keyed on those, a
    /// mark could land on a module that happens to share an ID with another's
    /// remote name — telling a reader their intact module is gone. A caller
    /// asks for the path it would publish a module to, and gets an answer
    /// about that module or none.
    @Published private(set) var missingFiles: [String: LampSyncFilePlan.Missing] = [:]

    // Shared by every library window. Reading the queue never counts as
    // seeing it. A launch read must not put back a notice just dismissed.
    @Published private(set) var rescueNotice: LampRescueNotice?
    private var noticeRead = 0

    func readRescueNotices(library: LampLibrary) async {
        noticeRead &+= 1
        let read = noticeRead
        do {
            let next = try await library.pendingRescueNotices().first
            guard read == noticeRead, next != rescueNotice else { return }
            rescueNotice = next
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissRescueNotice(id: UUID, library: LampLibrary) async {
        guard rescueNotice?.id == id else { return }
        do {
            try await library.acknowledgeRescueNotice(id: id)
            await readRescueNotices(library: library)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The presentations sync kept another file beside that nobody has been
    /// told of yet, for the library the windows show. Kept on this Mac until
    /// dismissed, since the next pass finds nothing left to say of them.
    @Published private(set) var keptPresentations: [LampSyncLibraryPass.KeptDeck] = []
    nonisolated static let keptPresentationsKey = "sync.keptPresentations"

    func readKeptPresentations(library: LampLibrary) {
        show(LampKeptPresentations(stored: defaults.data(forKey: Self.keptPresentationsKey)), of: library)
    }

    private func remember(_ kept: [LampSyncLibraryPass.KeptDeck], library: LampLibrary) {
        guard !kept.isEmpty else { return }
        var held = LampKeptPresentations(stored: defaults.data(forKey: Self.keptPresentationsKey))
        held.add(kept, inLibraryAt: library.rootURL)
        defaults.set(held.stored, forKey: Self.keptPresentationsKey)
        show(held, of: library)
    }

    /// Dismisses what was on screen. One a pass has added since stays.
    func dismissKeptPresentations(_ shown: [LampSyncLibraryPass.KeptDeck], library: LampLibrary) {
        var held = LampKeptPresentations(stored: defaults.data(forKey: Self.keptPresentationsKey))
        held.dismiss(shown, inLibraryAt: library.rootURL)
        defaults.set(held.stored, forKey: Self.keptPresentationsKey)
        show(held, of: library)
    }

    private func show(_ held: LampKeptPresentations, of library: LampLibrary) {
        let waiting = held.waiting(inLibraryAt: library.rootURL)
        if waiting != keptPresentations { keptPresentations = waiting }
    }

    @Published private(set) var modulesLeftReadOnly: [LampExactID: String] = [:]
    @Published private(set) var adoptionError: String?
    @Published private(set) var madeEditableIDs: [String]
    nonisolated static let noticeKey = "modules.madeEditableIDsOnThisMac"

    // Resolve the notice against the same snapshot as the shelf, including
    // renames and removals made on another device.
    func madeEditable(in modules: [LampEditableModule]) -> [String] {
        guard !madeEditableIDs.isEmpty else { return [] }
        let names = Dictionary(uniqueKeysWithValues: modules.map { (LampExactID($0.id), $0.name) })
        return madeEditableIDs.compactMap { names[LampExactID($0)] }
    }

    func dismissMadeEditable() {
        madeEditableIDs = []
        defaults.removeObject(forKey: Self.noticeKey)
    }

    private func rememberAdoption(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var seen = Set(madeEditableIDs.map(LampExactID.init))
        let additions = ids.filter { seen.insert(LampExactID($0)).inserted }
        if !additions.isEmpty {
            madeEditableIDs += additions
            defaults.set(madeEditableIDs, forKey: Self.noticeKey)
        }
        libraryChanges &+= 1
    }

    static func wording(_ reason: LampLibrary.EditableModuleAdoption.Reason) -> String {
        switch reason {
        case .readOnly: "the file is marked read-only"
        case .repeatedVerse: "two notes on one verse"
        case .idRefused: "its identifier is already in use"
        case .unreadable: "couldn't be read"
        }
    }

    // A pass omits module names, and can throw after committing a conversion.
    // Keep the names and distinguish a new conversion from retrying cleanup
    // of an already editable module whose installed file was left behind.
    private struct AdoptionSnapshot {
        var names: [LampExactID: String] = [:]
        var held: Set<LampExactID> = []

        init(_ library: LampLibrary) async {
            for file in (try? await library.installedModuleFiles()) ?? []
            where file.module.kind == .notes || file.module.kind == .devotional {
                names[LampExactID(file.module.id)] = file.module.name
            }
            if !names.isEmpty {
                held = Set(((try? await library.editableModules()) ?? []).map { LampExactID($0.id) })
            }
        }
    }

    private func recoverAdoption(_ before: AdoptionSnapshot, library: LampLibrary) async {
        guard !before.names.isEmpty, let modules = try? await library.editableModules() else { return }
        rememberAdoption(modules.compactMap {
            let id = LampExactID($0.id)
            return before.names[id] != nil && !before.held.contains(id) ? $0.id : nil
        })
    }

    private func recordAdoption(
        _ adoption: [(
            id: String, kind: LampModuleKind, verdict: LampLibrary.EditableModuleAdoption,
            skipped: [LampItemHeldElsewhere]
        )],
        before: AdoptionSnapshot
    ) -> [String] {
        if adoptionError != nil { adoptionError = nil }
        var ids: [String] = []
        var names: [String] = []
        var reasons: [LampExactID: String] = [:]
        var left: [String] = []
        for item in adoption {
            let id = LampExactID(item.id)
            let name = before.names[id] ?? item.id
            if item.verdict.madeEditable {
                guard !before.held.contains(id) else { continue }
                ids.append(item.id)
                if let first = item.skipped.first {
                    let count = item.skipped.count
                    let sameHolder = item.skipped.allSatisfy {
                        LampExactID.same($0.holder.moduleID, first.holder.moduleID)
                    }
                    let whereHeld = sameHolder ? first.holder.moduleName : "other modules"
                    let what = count == 1 ? "1 item stays" : "\(count) items stay"
                    names.append("\(name) (\(what) in \(whereHeld))")
                } else {
                    names.append(name)
                }
            } else if case .leftInstalled(let reason) = item.verdict {
                let text = Self.wording(reason)
                reasons[id] = text
                if reason != .readOnly { left.append("\(name) (\(text))") }
            }
        }
        if modulesLeftReadOnly != reasons { modulesLeftReadOnly = reasons }
        rememberAdoption(ids)
        var parts: [String] = []
        if !names.isEmpty { parts.append("made editable: " + names.joined(separator: ", ")) }
        if !left.isEmpty { parts.append("left read-only: " + left.joined(separator: ", ")) }
        return parts
    }

    // Keep an install out of the gap between a pass reading the module
    // names and core gathering them. Otherwise the pass can convert a
    // new file under the previous file's name before Install gets it back.
    func installAsking(
        from url: URL, answering answer: LampModuleReplacementQuestion? = nil, library: LampLibrary,
        onWait: (() -> Void)? = nil
    ) async throws -> LampModuleInstallOutcome {
        guard await Self.mayNeedAdoption(url) else {
            return try await library.installAsking(from: url, answering: answer)
        }
        await beginInstall(onWait: onWait)
        defer { releasePassGate() }
        return try await library.installAsking(from: url, answering: answer)
    }

    /// Installs a download of `offer` between passes, unless one is held by
    /// then or `begin`, asked last, says no. A pass under way may be bringing
    /// one of its own, which would go in beside this one or over it.
    func installReporting(
        from url: URL, unlessHeld offer: LampOfferedModule, library: LampLibrary, begin: () -> Bool
    ) async throws -> LampModuleInstallation? {
        await beginInstall()
        defer { releasePassGate() }
        guard begin() else { return nil }
        return try await library.installReporting(from: url, unlessHeld: offer)
    }

    /// Installs a dictionary's downloaded edition with pictures between
    /// passes, unless the reader has a copy of their own by then or `begin`,
    /// asked last, says no.
    func installReporting(
        pictureEdition: LampPictureEdition, from url: URL, library: LampLibrary, begin: () -> Bool
    ) async throws -> LampModuleInstallation? {
        await beginInstall()
        defer { releasePassGate() }
        guard begin() else { return nil }
        return try await library.installReporting(pictureEdition: pictureEdition, from: url)
    }

    /// Returns once no pass is running, or the task is cancelled.
    func passEnded() async {
        while isPassRunning, !Task.isCancelled {
            await withTaskCancellationHandler {
                await waitForPass()
            } onCancel: {
                Task { @MainActor in self.wakePassWaiters() }
            }
        }
    }

    // A .lamp is a compressed SQLite database. Peek at its schema off
    // the main actor, without inflating a whole Bible or reading its text.
    // Unknown layouts take the safe path. Core validates the staged copy.
    private nonisolated static func mayNeedAdoption(_ url: URL) async -> Bool {
        let scope = LampSecurityScope(url)
        defer { scope.end() }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return true }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let bytes = try? file.read(upToCount: 65536) else { return true }
        let start = LampZlib.decompressedStart(of: bytes, upTo: 65536)
        // sqlite_schema stores type, name and tbl_name consecutively.
        // Match the table record so a mention in a verse is insufficient.
        func hasTable(_ name: String) -> Bool {
            start.range(of: Data(("table" + name + name).utf8)) != nil
        }
        if hasTable("note_entries") || hasTable("devotional_entries") { return true }
        let legacy = ["translations", "series_meta", "highlight_sets"]
        if legacy.contains(where: hasTable) { return false }
        return !LampModuleKind.allCases.contains { kind in
            kind != .notes && kind != .devotional &&
                LampModuleCompiledSchema.tables(for: kind).contains { hasTable($0.table) }
        }
    }

    private func beginInstall(onWait: (() -> Void)? = nil) async {
        while isPassRunning {
            onWait?()
            await waitForPass()
        }
        passGate = true
        installingOutsidePass = true
    }

    @discardableResult
    func makeInstalledModulesEditable(library: LampLibrary) async -> Bool {
        await beginInstall()
        defer { releasePassGate() }
        let before = await AdoptionSnapshot(library)
        let changes = libraryChanges
        do {
            let candidates = try await library.makeInstalledModulesEditable()
            _ = recordAdoption(candidates.map { ($0.module.id, $0.module.kind, $0.verdict, $0.skipped) }, before: before)
        } catch {
            await recoverAdoption(before, library: library)
            adoptionError = "Couldn’t make installed modules editable. \(error.localizedDescription)"
        }
        return libraryChanges != changes
    }

    private var installingOutsidePass = false
    private var passWaiters: [CheckedContinuation<Void, Never>] = []

    private func waitForPass() async {
        await withCheckedContinuation { passWaiters.append($0) }
    }

    private func releasePassGate() {
        installingOutsidePass = false
        passGate = false
        wakePassWaiters()
    }

    /// Each looks again at what it waits for, and waits on if it must.
    private func wakePassWaiters() {
        let waiters = passWaiters
        passWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Whether the last pass reached the library at all.
    ///
    /// The third state, and the one that keeps the mark honest: a pass that
    /// threw has no outcome, so nothing can be said about what is on the
    /// server. The set from the last pass that did reach it stays, because a
    /// module missing an hour ago is still worth showing — but it is
    /// described as unchecked rather than as gone.
    @Published private(set) var reachedLibrary = true

    /// Where each book was left and what is bookmarked in it: this Mac's own
    /// record rather than the library's, and the one part of a pass that a
    /// reader writes to while the pass is running.
    private let readingState = LampBookReadingStateStore()

    /// Told when a pass has changed files here, which decks may be among.
    var decksMayHaveChanged: @MainActor () -> Void = { SlideStudioInbox.shared.lookAgain() }

    /// The revision of the archive the move offer was judged from.
    ///
    /// The revision, not the archive: an archive holds every file's bytes, so
    /// keeping one to offer a move with would pin a whole library — on this
    /// user's, better than half a gigabyte — resident until the app quit. The
    /// move reads it again when it is actually pressed.
    ///
    /// This Mac does not import an archive: the move publishes this Mac's own
    /// library, and keeps the archive it replaces on the server beside it
    /// (`keepOldLibrary`). The revision makes a move refuse if the archive
    /// has changed since the offer was judged, so what it keeps is what was
    /// offered.
    private var judgedArchiveRevision: String??

    private let defaults: UserDefaults
    private let fileManager: FileManager
    private let automaticSync = LampSyncOnce()
    /// Where the WebDAV password is kept: the keychain, in the app.
    private let passwords: SyncPasswords
    /// How a WebDAV store is made, for a pass, an offload's read-back and a
    /// Move alike.
    private let makeWebDAVStore: (URL, LampWebDAVCredentials?) -> any LampSyncRemoteStore
    /// How a sync folder's store is made, for the same.
    private let makeFolderStore: (URL) -> any LampSyncRemoteStore

    /// Puts a deleted writing's folder in the Trash. Without one the folder
    /// stays.
    private let trash: LampSyncWorkspaceGate.Trash?

    nonisolated static let systemTrash: LampSyncWorkspaceGate.Trash = { try moveToTrash($0) }

    /// To the Trash of the disk the folder is on. Apple doesn't say what
    /// `trashItem` does on a disk without one, so it isn't asked there. A disk
    /// nothing was ever thrown away on has its Trash made, as `trashItem` would:
    /// without `create` it answers like one that can't have any.
    nonisolated static func moveToTrash(_ folder: URL, files: FileManager = .default) throws {
        do {
            _ = try files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        } catch let error as CocoaError where error.code == .featureUnsupported {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedFailureReasonErrorKey: "Its disk has no Trash."])
        }
        try files.trashItem(at: folder, resultingItemURL: nil)
    }

    /// `passwords` has no default, so nothing can reach the keychain by
    /// leaving it out: the app passes `.keychain`, a test its own. Nothing
    /// reaches the Trash by leaving out `trash` either: the app passes
    /// `systemTrash`.
    init(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        passwords: SyncPasswords,
        makeWebDAVStore: @escaping (URL, LampWebDAVCredentials?) -> any LampSyncRemoteStore = {
            LampWebDAVClient(baseURL: $0, credentials: $1)
        },
        makeFolderStore: @escaping (URL) -> any LampSyncRemoteStore = { LampSyncDirectoryStore(root: $0) },
        trash: LampSyncWorkspaceGate.Trash? = nil
    ) {
        self.trash = trash
        self.defaults = defaults
        madeEditableIDs = defaults.stringArray(forKey: Self.noticeKey) ?? []
        self.fileManager = fileManager
        self.passwords = passwords
        self.makeWebDAVStore = makeWebDAVStore
        self.makeFolderStore = makeFolderStore
        // Once, before anything can change the address.
        if defaults.object(forKey: Self.unnamedPasswordServerKey) == nil {
            defaults.set(
                LampSyncAccount.server(at: defaults.string(forKey: "sync.webdav.endpoint") ?? "") ?? "",
                forKey: Self.unnamedPasswordServerKey)
        }
        // Decided once, here: on for a library this Mac has synced before.
        _ = WorkspaceFilesSync.resolve(
            in: defaults, hasCompletedAPass: defaults.object(forKey: "sync.lastCompleted") != nil
        )
    }

    /// Whether this Mac syncs its writings' sources, agent chats, revision
    /// history and custom skills (`WorkspaceFilesSync`, `decisions/0024`).
    /// Turning it off is refused while sources are only on the server — they
    /// would be stranded there with nothing here asking for them back.
    var syncsWorkspaceFiles: Bool {
        get { defaults.bool(forKey: WorkspaceFilesSync.key) }
        set {
            guard newValue != syncsWorkspaceFiles else { return }
            guard newValue || !destinationIsLocked else {
                errorMessage = destinationLockNotice ?? """
                    Some sources are only on the server. Download them before \
                    turning off workspace sync, or they'd be left there.
                    """
                objectWillChange.send()
                return
            }
            forgetUnmovedFolders()
            defaults.set(newValue, forKey: WorkspaceFilesSync.key)
            objectWillChange.send()
        }
    }

    /// Whether the days a deleted writing's folder waits are counted here at
    /// all: a pass counts them, and only while it syncs these files.
    var movesDeletedWritingsToTheTrash: Bool { trash != nil && provider != .off && syncsWorkspaceFiles }

    /// Publish known members and completeness together. Until the first
    /// refresh, a saved lock alone cannot tell us why it is held.
    @Published private(set) var serverSourceInventory: LampWorkspaceSources.ServerSourceInventory?

    /// Settings offers Download All only for sources without an unreadable local copy.
    var sourcesOnlyOnTheServer: [String] {
        guard let inventory = serverSourceInventory else { return [] }
        return inventory.members.filter { !inventory.unreadableMembers.contains($0) }
    }

    @Published private var removalQueueReadFailed = false

    /// Settings lists known downloads separately, even when some records could not be read.
    var destinationLockNotice: String? {
        guard destinationIsLocked else { return nil }
        guard let inventory = serverSourceInventory else { return "The sync destination is locked." }
        var notices = inventory.unreadableMembers.sorted().map { member in
            "Blocked — \(member)\nLamp can't read this file; restore access or move it aside."
        }
        if inventory.unrepresentableCount > 0 {
            notices.append("Lamp can't identify a source in a writing's offload record, so the sync destination stays locked.")
        }
        if inventory.hasReadFailure {
            notices.append("Lamp couldn't read every offload record, so the sync destination stays locked.")
        }
        if removalQueueReadFailed {
            notices.append("Lamp couldn't read its list of removals, so the sync destination stays locked.")
        }
        if !notices.isEmpty { return notices.joined(separator: "\n") }
        guard inventory.members.isEmpty else { return nil }
        if isOffloading { return "The sync destination is locked while Lamp offloads sources." }
        return """
            A source removal is still waiting to reach the current sync \
            server. Let it sync before changing where Lamp syncs.
            """
    }

    /// The server this Mac's offloads went to, while any are outstanding.
    ///
    /// The lock on where sync points (owner's decision, `decisions/0021`) is
    /// *this*, not the inventory above. It is written before the first unlink, so
    /// it holds from the moment a copy is about to go rather than from the
    /// next time the list is read; and it names the server, rather than
    /// inferring one from records that are only memories of past uploads.
    /// It is released when nothing is only on the server and no removal of a
    /// source is still queued for it — a removal sent after a switch would go
    /// to the wrong server.
    ///
    /// And it names the account as well as the server (`OffloadLock`): a pass
    /// at the same address as anyone else is refused before it starts.
    private var offloadLock: OffloadLock? {
        get {
            if let data = defaults.data(forKey: Self.offloadLockKey),
               let lock = try? JSONDecoder().decode(OffloadLock.self, from: data) {
                return lock
            }
            // Written by a build that kept the address alone.
            return defaults.string(forKey: "sync.offloadsHeldBy")
                .map { OffloadLock(source: $0, account: nil) }
        }
        set {
            defaults.removeObject(forKey: "sync.offloadsHeldBy")
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.offloadLockKey)
            } else {
                defaults.removeObject(forKey: Self.offloadLockKey)
            }
            objectWillChange.send()
        }
    }

    private static let offloadLockKey = "sync.offloadLock"

    /// The server sync is locked to, by its address.
    private var offloadsHeldBy: String? { offloadLock?.source }

    /// Whether where sync points is locked to one server.
    var destinationIsLocked: Bool { offloadLock != nil }

    /// Whether these credentials reach the locked server as the account the
    /// lock names — re-entering a lost password, say.
    private func isTheLockedAccount(username: String, password: String) -> Bool {
        guard let lock = offloadLock, let account = lock.account else { return false }
        return currentSource == lock.source
            && SyncAccount.identity(username: username, password: password) == account
    }

    /// Engages the lock before an offload deletes anything.
    private func willOffload(to server: OffloadServer) {
        offloadsBegun &+= 1
        if offloadLock == nil {
            offloadLock = OffloadLock(source: server.source, account: server.account)
        }
    }

    /// So a look at what is only on the server can tell it is out of date.
    private var offloadsBegun = 0

    /// Runs once the queue of removals has been read, for a test to act there.
    @TaskLocal static var afterReadingRemovals: (@MainActor @Sendable () async -> Void)?

    func refreshSourcesOnlyOnTheServer(library: LampLibrary) async {
        let root = library.rootURL, begun = offloadsBegun
        let inventory = await LampWorkspaceSync.sourcesOnlyOnTheServer(inLibraryAt: root)
        if !inventory.isComplete {
            Self.log.error("Could not identify every source held only on the server")
        }
        serverSourceInventory = inventory
        // A queue that can't be read may hold a source's removal, so it keeps the lock.
        let removalsQueued: Bool
        do {
            // Read with no lock too, to say so where it can't be. One waiting
            // only for another server would hold the lock for good.
            let waiting = try await library.removalsWaiting(
                at: offloadLock?.source ?? "", account: offloadLock?.account, fileManager: fileManager
            )
            removalsQueued = offloadLock != nil && waiting.keys.contains {
                LampWorkspaceSync.namesAsource($0) && LampSyncFolderLayout.kind(of: $0) != nil
            }
            if removalQueueReadFailed { removalQueueReadFailed = false }
        } catch {
            Self.log.error("Could not read the queue of removals: \(error.localizedDescription, privacy: .public)")
            removalsQueued = true
            if !removalQueueReadFailed { removalQueueReadFailed = true }
        }
        await Self.afterReadingRemovals?()
        if inventory.isConfirmedEmpty, !removalsQueued, !isOffloading {
            // Offloads can have begun and ended since the look, whose answer
            // is not of them. Theirs ends with a look of its own.
            if offloadLock != nil, offloadsBegun == begun { offloadLock = nil }
        } else if offloadLock == nil, inventory.hasOutstandingActs,
                  let destination = currentSource ?? (endpoint.isEmpty ? nil : source(for: .webDAV)) {
            // Off keeps the WebDAV address. Use it only to recover a missing
            // lock. The next pass there fills in the account.
            offloadLock = OffloadLock(source: destination, account: nil)
        }
    }

    /// Asks for every offloaded source back and starts a pass: the way out of
    /// the lock.
    func downloadEverySourceOnTheServer(library: LampLibrary) async {
        await LampWorkspaceSync.askForEverySourceOnTheServer(inLibraryAt: library.rootURL)
        await refreshSourcesOnlyOnTheServer(library: library)
        _ = await syncAsked(library: library)
    }

    /// Asks for the sync after which a requested offload is carried out.
    ///
    /// A source not yet on the server goes up in that sync — but the
    /// listing Download plans from was taken before the upload, so it is
    /// not offloadable until a pass lists it. One more pass is allowed for
    /// that, once per press; nothing local changes after it, so nothing else
    /// would start one.
    func syncForOffload(library: LampLibrary, workspace: URL) async {
        offloadRefusals[workspace.standardizedFileURL.path] = nil
        offloadFollowUp = true
        _ = await syncAsked(library: library)
    }

    private var offloadFollowUp = false

    /// Why a requested offload could not happen, by the workspace that asked
    /// (its standardized path), for that writing's pane alone.
    @Published private(set) var offloadRefusals: [String: String] = [:]

    /// A pass the reader asked for by pressing something — Download, Try
    /// Again, Download All. Not subject to the automatic-sync setting, which
    /// governs passes Lamp starts by itself: a press is not one of those.
    func syncAsked(library: LampLibrary) async -> Bool {
        guard provider != .off else { return false }
        return await sync(library: library)
    }

    /// Whether sync may be pointed at `destination` now. Refusals say why.
    private func mayPointSync(at destination: String?) -> Bool {
        let allowed = LampWorkspaceSync.mayPointSync(at: destination, heldBy: offloadsHeldBy)
        if !allowed { sayWhyTheDestinationIsLocked() }
        return allowed
    }

    private func sayWhyTheDestinationIsLocked() {
        let count = sourcesOnlyOnTheServer.count
        errorMessage = destinationLockNotice ?? """
            \(count == 1 ? "A source is" : "\(count) sources are") only on the \
            current sync server. Download \(count == 1 ? "it" : "them") before \
            changing where Lamp syncs, or \(count == 1 ? "it" : "they") would be \
            left behind.
            """
    }

    /// The server a provider would sync with, from what is remembered for it.
    private func source(for provider: Provider) -> String? {
        switch provider {
        case .webDAV: URL(string: endpoint).map(LampSyncFileRecords.webDAVSource)
        case .folder: (try? resolveFolderURL()).map(LampSyncFileRecords.folderSource)
        case .off: nil
        }
    }

    var provider: Provider {
        get { Provider(rawValue: defaults.string(forKey: "sync.provider") ?? "off") ?? .off }
        set {
            guard newValue == provider || mayPointSync(at: source(for: newValue)) else {
                objectWillChange.send()
                return
            }
            // Choosing a folder sets this again, for a folder that may be another.
            if newValue != provider || newValue == .folder { forgetDestination() }
            defaults.set(newValue.rawValue, forKey: "sync.provider")
            objectWillChange.send()
        }
    }

    var folderName: String? {
        guard let url = try? resolveFolderURL() else { return nil }
        return url.lastPathComponent
    }

    var endpoint: String {
        get { defaults.string(forKey: "sync.webdav.endpoint") ?? "" }
        set {
            let source = URL(string: newValue).map(LampSyncFileRecords.webDAVSource)
            // Nowhere is allowed only for turning sync off, which keeps the address.
            guard newValue == endpoint || (source != nil || !destinationIsLocked) && mayPointSync(at: source) else {
                if source == nil { sayWhyTheDestinationIsLocked() }
                objectWillChange.send()
                return
            }
            if !LampExactID.same(newValue, endpoint) { forgetDestination() }
            defaults.set(newValue, forKey: "sync.webdav.endpoint")
        }
    }

    /// The server a password kept by an earlier version is for, since its
    /// keychain item doesn't say: the one sync pointed at when this version
    /// was first opened, "" where that was none or the details have been
    /// forgotten since. A password saved since names its own.
    private static let unnamedPasswordServerKey = "sync.webdav.unnamedPasswordServer"

    /// Whether a kept password that names `server` is for the one at `address`.
    private func isPassword(for server: String?, theOneAt address: String) -> Bool {
        guard let here = LampSyncAccount.server(at: address) else { return false }
        return (server ?? defaults.string(forKey: Self.unnamedPasswordServerKey)) == here
    }

    /// The password to send to the server sync points at, "" for none, and
    /// what every connection is made with. One typed for another server is
    /// asked for again. With no username there is nobody to ask it of, and
    /// Settings shows none set, so the server is reached without signing in.
    ///
    /// `address` is the one the connection is made to, read before this: the
    /// keychain can take a while, and another copy of Lamp can change the
    /// address meanwhile.
    private func passwordToSend(to address: String, as username: String) throws -> String {
        let kept = try passwords.read()
        guard !kept.password.isEmpty, !isPassword(for: kept.server, theOneAt: address) else { return kept.password }
        guard username.isEmpty else {
            throw LibrarySyncError.passwordIsForAnotherServer(URL(string: address)?.host() ?? address)
        }
        return ""
    }

    /// Where sync points on WebDAV and what to sign in with, all of one moment.
    private func webDAVConnection() throws -> (url: URL, account: String, credentials: LampWebDAVCredentials?) {
        let address = endpoint, username = username
        guard let url = URL(string: address), LampSyncAccount.server(at: address) != nil else {
            throw LibrarySyncError.invalidWebDAVURL
        }
        // Unreadable is not none: see `withConnection`.
        let password = try passwordToSend(to: address, as: username)
        let account = SyncAccount.identity(username: username, password: password)
        return (url, account, account.isEmpty ? nil : LampWebDAVCredentials(username: username, password: password))
    }

    /// The same, for comparing accounts: "" where it can't be read or is
    /// another server's.
    private var keptPasswordForThisServer: String {
        guard let kept = passwords.peek(), isPassword(for: kept.server, theOneAt: endpoint) else { return "" }
        return kept.password
    }

    /// What the empty password field says of the address and username shown
    /// above it: dots for a password that will be used, and that one is
    /// needed where the kept one is another server's.
    var passwordPrompt: String {
        switch storedPassword {
        case .notSet: return "Not set"
        case .kept(let server) where !isPassword(for: server, theOneAt: typedEndpoint ?? endpoint):
            return (typedUsername ?? username).isEmpty ? "Not set" : "Needed for this server"
        case .kept, nil: return "••••••••"
        }
    }

    var username: String {
        get { defaults.string(forKey: "sync.webdav.username") ?? "" }
        set {
            // Another account on the same address can be another set of
            // files, and the sources were offloaded to this one's. Setting
            // back the account the lock names is always allowed: that is how
            // a reader restores access, not a switch.
            guard newValue == username || !destinationIsLocked
                    || isTheLockedAccount(username: newValue, password: keptPasswordForThisServer)
            else {
                sayWhyTheDestinationIsLocked()
                objectWillChange.send()
                return
            }
            if !LampExactID.same(newValue, username) { forgetDestination() }
            defaults.set(newValue, forKey: "sync.webdav.username")
        }
    }

    /// The address and username being typed in Settings, nil when there is
    /// nothing typed, and the password, empty when there is none. No pass,
    /// probe or check uses them until they are done with: part of an address
    /// can be a valid one, and a pass to it would fill the wrong folder.
    @Published var typedEndpoint: String?
    @Published var typedUsername: String?
    @Published var typedPassword = "" {
        didSet { if typedPassword != oldValue { passwordNotKeptFor = nil } }
    }
    /// The server the password still in its field was to be saved for when
    /// the keychain refused it. It isn't saved for another after that.
    private var passwordNotKeptFor: String?

    /// Points sync at what was typed, once the reader has left the fields.
    /// A typed password holds the rest back until it is saved, since the one
    /// stored is another account's.
    func useTypedDetails() {
        if typedPassword.isEmpty { putTypedDetailsInPlace() }
    }

    /// Both at once, so nothing goes to a new address as the last one's account.
    /// False where either was refused, with why in `errorMessage`. What was typed
    /// goes even so: a locked destination's fields can't be edited.
    @discardableResult
    private func putTypedDetailsInPlace() -> Bool {
        let (address, account) = (typedEndpoint, typedUsername)
        if address != nil { typedEndpoint = nil }
        if account != nil { typedUsername = nil }
        if let address { endpoint = address }
        if let account { username = account }
        let isAddressKept = LampExactID.same(address ?? endpoint, endpoint)
        // An account taken after it clears what was said of the address.
        if !isAddressKept { sayWhyTheDestinationIsLocked() }
        return isAddressKept && LampExactID.same(account ?? username, username)
    }

    /// Saves a typed password with the details beside it, or uses those alone
    /// where none was typed. False where they were refused, with sync pointed
    /// where it was. A password that couldn't be saved is still there, with
    /// what was typed beside it.
    @discardableResult
    func saveTypedDetails() -> Bool {
        if typedPassword.isEmpty {
            return putTypedDetailsInPlace()
        }
        guard updateWebDAVPassword(typedPassword) else { return false }
        typedPassword = ""
        return true
    }

    /// Saves what was typed as its fields go, and forgets what can't be saved.
    func finishTypedDetails() {
        if !saveTypedDetails() { forgetTypedDetails() }
    }

    private func forgetTypedDetails() {
        typedEndpoint = nil
        typedUsername = nil
        typedPassword = ""
    }

    /// Whether anything is remembered about how to reach a sync server.
    var hasRememberedDetails: Bool {
        !endpoint.isEmpty
            || !username.isEmpty
            || defaults.data(forKey: "sync.folderBookmark") != nil
            || passwords.peek() != nil
    }

    /// Forgets how to reach the server: the folder, the WebDAV address and
    /// username, and the password in the keychain.
    ///
    /// Turning sync off stops syncing and keeps all of that, on purpose, so it
    /// can be turned back on without typing it again. But someone who means to
    /// disconnect — a shared Mac, a server they have stopped using — wants it
    /// gone, and Off was the only control there was. The library itself is left
    /// alone: this forgets the way to the server, not anything that was synced.
    func forgetSyncDetails() {
        // Forgetting the way to the server is forgetting the way to the only
        // copy of anything offloaded to it.
        guard !destinationIsLocked else {
            sayWhyTheDestinationIsLocked()
            return
        }
        forgetTypedDetails()
        provider = .off
        defaults.removeObject(forKey: "sync.webdav.endpoint")
        defaults.removeObject(forKey: "sync.webdav.username")
        defaults.removeObject(forKey: "sync.folderBookmark")
        do {
            try passwords.set("", nil)
            // Forgotten too, so another copy the keychain may hold has no server.
            defaults.set("", forKey: Self.unnamedPasswordServerKey)
            passwordWasStored(.notSet)
            errorMessage = nil
        } catch {
            errorMessage = LampSyncErrorText.sentence(for: error)
        }
        objectWillChange.send()
    }

    /// Whether a WebDAV password is kept, for Settings to say; nil until the
    /// keychain answers, or when it will not. Only a plain no reads "Not set".
    var passwordIsStored: Bool? { storedPassword.map { $0 != .notSet } }
    @Published private var storedPassword: SyncPasswords.Stored?
    /// Counts what changes that answer — a save, a newer ask — so an answer
    /// that arrives after one of them is dropped (Codex review).
    private var passwordAsks = 0

    /// Asks the keychain, off the main actor.
    func askWhetherPasswordIsStored() async {
        passwordAsks += 1
        let ask = passwordAsks, passwords = passwords
        let stored = await Task.detached(priority: .userInitiated) { passwords.stored() }.value
        guard ask == passwordAsks else { return }
        storedPassword = stored
    }

    private func passwordWasStored(_ stored: SyncPasswords.Stored) {
        passwordAsks += 1
        storedPassword = stored
    }

    /// Keeps the password, then puts the address and account typed beside it
    /// in place. The password is first, so that one that can't be kept leaves
    /// sync where it was. Nothing here waits, so no pass can start between
    /// the two, and a pass reads all three together.
    func updateWebDAVPassword(_ password: String) -> Bool {
        let address = typedEndpoint ?? endpoint, account = typedUsername ?? username
        // A password names its server, so one is kept only beside an address
        // that has one.
        let server = LampSyncAccount.server(at: address)
        guard password.isEmpty || server != nil else {
            errorMessage = LampSyncErrorText.sentence(for: LibrarySyncError.invalidWebDAVURL)
            return false
        }
        // Refused for one server, it isn't taken for another. Said, and not
        // gone on without, since it was in its field.
        if let server, let passwordNotKeptFor, password == typedPassword, passwordNotKeptFor != server {
            typedPassword = ""
            errorMessage = LampSyncErrorText.sentence(
                for: LibrarySyncError.passwordIsForAnotherServer(URL(string: address)?.host() ?? address))
            return false
        }
        // A first password with no username turns anonymous requests into
        // signed-in ones, and clearing the last one turns them back: another
        // account, as far as the offloads are concerned. A new password for
        // the same account is not.
        let current = keptPasswordForThisServer
        let identity = SyncAccount.identity(username: account, password: password)
        let place = URL(string: address).map(LampSyncFileRecords.webDAVSource)
        if let lock = offloadLock {
            guard LampExactID.same(address, endpoint) || place == lock.source,
                  identity == SyncAccount.identity(username: username, password: current)
                    || (provider == .webDAV && place == lock.source && identity == lock.account)
            else {
                sayWhyTheDestinationIsLocked()
                return false
            }
        }
        do {
            try passwords.set(password, server)
            if account.isEmpty && password.isEmpty != current.isEmpty { forgetDestination() }
            putTypedDetailsInPlace()
            passwordWasStored(password.isEmpty ? .notSet : .kept(server: server))
            errorMessage = nil
            statusMessage = "WebDAV password saved."
            return true
        } catch {
            print("[LibrarySync] move failed: \(error)")
            errorMessage = LampSyncErrorText.sentence(for: error)
            if password == typedPassword { passwordNotKeptFor = server }
            return false
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Lamp Bible Sync Folder"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard mayPointSync(at: LampSyncFileRecords.folderSource(url)) else { return }
        do {
            let bookmark = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(bookmark, forKey: "sync.folderBookmark")
            provider = .folder
            errorMessage = nil
            objectWillChange.send()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var checkedOfflineAtLaunch = false

    /// Offline, says whether this launch made anything editable.
    /// Syncs once per launch, if sync is on, and says whether this call ran a
    /// pass — finished or not, since a pass that failed partway may still
    /// have brought something in. A window that waited on another's pass,
    /// or found it done, ran none.
    @discardableResult
    func syncAutomaticallyIfNeeded(library: LampLibrary) async -> Bool {
        guard defaults.bool(forKey: "sync.automatic"), provider != .off else {
            guard !checkedOfflineAtLaunch else { return false }
            checkedOfflineAtLaunch = true
            return await makeInstalledModulesEditable(library: library)
        }
        guard !isSyncing else { return false }
        var ranPass = false
        do {
            try await automaticSync.run {
                ranPass = true
                guard await self.sync(library: library) else {
                    throw AutomaticSyncError.failed
                }
            }
        } catch {
            // Keep the gate open; sync(library:) reports operational errors.
        }
        return ranPass
    }

    /// Sync this library.
    ///
    /// One pass. The archive pass needed a second attempt when another device
    /// published inside its window, because it read the whole library at the
    /// start and wrote it at the end — minutes apart, and everything built in
    /// between was stale if anybody else wrote. A per-file pass has no such
    /// window: each file carries its own condition, and the one shared object
    /// is the settings bundle, whose `update` re-reads and re-applies on its
    /// own. So a race is handled where it happens rather than by starting
    /// over.
    @discardableResult
    func sync(library: LampLibrary) async -> Bool {
        await startPass(library: library, because: .asked)
    }

    /// What a pass is started for.
    private enum PassReason {
        /// Asked for, by a press or by a change seen on the server.
        case asked
        /// Work done on this Mac since the last pass.
        case localWork
        /// What the last pass left, now that the server answers.
        case owed
        /// The same, though the probe couldn't say whether the server answers.
        case owedUnprobed
    }

    private func startPass(library: LampLibrary, because reason: PassReason) async -> Bool {
        // A hand install has no follow-up pass to drain a request.
        // A manual sync with automatic sync off would otherwise be lost.
        while installingOutsidePass { await waitForPass() }
        // Another pass is running. `runSyncPass` would refuse this one and
        // answer false, which reads exactly like a pass that failed — and the
        // lines below would then throw away the observation the running pass
        // has just written. Ask for a pass after it instead. Checked with no
        // suspension before the call, so it is the same answer the guard
        // inside will give.
        //
        // Nor while the offloads after the last pass are being carried out:
        // they act on that pass's look at the server, and a new pass starting
        // under them could see a source gone that they are about to delete.
        guard !isSyncing, !passGate else {
            LampSyncRequest.wantAPass()
            return false
        }
        // Taken with no suspension since the check above, and held through
        // the pass, the promotion of its look at the server, reconciliation
        // and the offloads: `runSyncPass` clears `isSyncing` before its last
        // await, and a second pass starting in that gap would gather a newer
        // view while this one deleted on the older.
        passGate = true
        // Read as the pass starts, and counted as published only if it
        // finishes: a call refused above has carried nothing.
        let work = await localWork(library: library)
        // Read with no suspension before the pass reads its settings.
        let destination = self.destination
        // A pass Lamp starts by itself after a failure leaves the error up
        // until it knows better, so trying again doesn't make it blink.
        let finished = await passAndItsAftermath(
            library: library, keepsError: reason != .asked && owedPass != nil
        )
        settle(work, finished: finished, retrying: reason == .owed, destination: destination)
        releasePassGate()
        // An ask made while this pass ran — a Download pressed after the
        // gather had already looked — is answered now, whether or not this
        // pass finished: a poll that only the reader window runs may not be
        // running. Once, so a failing server is not asked again for ever.
        if LampSyncRequest.takePending() {
            return await sync(library: library)
        }
        return finished
    }

    /// A pass still to be made: the last one failed, or finished without
    /// carrying everything.
    private struct OwedPass {
        /// What this Mac had to publish as the last pass started.
        let work: LocalWork?
        /// Whether that pass failed outright, rather than finishing with a
        /// file or a deletion it couldn't carry.
        let failed: Bool
        /// How many passes in a row the server has failed after answering the
        /// probe.
        let failedRetries: Int
        let destination: Int
        let at: Date
    }

    private var owedPass: OwedPass?
    /// Whether the last pass to finish left something for another.
    private var passOwesAnother = false
    /// How long after a failure the same server is tried again, doubled each
    /// time it fails again, up to `LampSyncFilePlan.probeRetryInterval`.
    private static let retrySpacing: TimeInterval = LampSyncFilePlan.firstRetryInterval

    /// Records what a pass came to. Its work counts as published only once
    /// it has finished. Until a pass carries everything, one is owed.
    private func settle(_ work: LocalWork?, finished: Bool, retrying: Bool = false, destination: Int) {
        // Pointed elsewhere while the pass ran: it carried nothing there.
        if finished, destination != self.destination { return }
        if finished { lastPublishedWork = work }
        guard !finished || passOwesAnother else {
            owedPass = nil
            return
        }
        // Another server's failures say nothing about this one.
        var failedRetries = owedPass.map { $0.destination == destination ? $0.failedRetries : 0 } ?? 0
        if retrying { failedRetries += 1 }
        // A pass that finished reached the server, so trying again waits.
        if finished { failedRetries = max(failedRetries, 1) }
        owedPass = OwedPass(
            work: work, failed: !finished, failedRetries: failedRetries,
            destination: destination, at: checkTime()
        )
    }

    /// Whether to make the owed pass, now that the server has answered
    /// `probe`. The first try after a failure is at once, since the server
    /// may only have been away.
    private func isDue(_ owed: OwedPass, answering probe: BundleProbe) -> Bool {
        guard owed.destination == destination else { return true }
        // Only a Move, here or on another device, lets a pass by.
        if moveOffer != nil, case .revision(let revision) = probe,
           judgedArchiveRevision == .some(revision) { return false }
        guard owed.failedRetries > 0 else { return true }
        let spacing = Self.retrySpacing * pow(2, Double(owed.failedRetries - 1))
        return hasPassed(min(spacing, LampSyncFilePlan.probeRetryInterval), since: owed.at)
    }

    /// Whether `interval` has gone by since `date`, on the one clock every
    /// wait between passes and probes is measured by.
    ///
    /// A clock set back reads as the time having passed, rather than holding
    /// everything until it catches up.
    private func hasPassed(_ interval: TimeInterval, since date: Date) -> Bool {
        let elapsed = checkTime().timeIntervalSince(date)
        return elapsed < 0 || elapsed >= interval
    }

    /// Held from the start of a pass until its offloads are done. While it
    /// is, no other pass or move starts.
    private var passGate = false
    /// The last move's look for offloads waiting, and the pass it runs for
    /// them (`move`): a test waits on it, not on a clock.
    private(set) var passAfterMove: Task<Void, Never>?

    // Only this device needs the next probe. Never persist the names in the report.
    var checkTime: () -> Date = { Date() }
    var passLog: LampSyncLog = LibrarySyncController.coreLog
    /// What to say of each deleted writing's folder that couldn't go to the
    /// Trash, by its name. Said until the next day's check tries again, or the
    /// folder is no leftover here.
    private var unmovedFolders: [String: String] = [:]
    /// What Settings says of the writings waiting to sync, as the last pass to
    /// finish here found them. Empty after a relaunch until a pass finishes.
    @Published private(set) var waitingWritings: [String] = []
    /// What Settings says of changes here that wait for another device's copy
    /// to arrive (core's `lateCopies`), as the last pass to finish found them.
    @Published private(set) var lateCopies: String?
    /// What the last finished pass couldn't do, the newest first. A refusal
    /// that stands from pass to pass says the same each time, and would
    /// otherwise keep what has just gone wrong off the status line.
    @Published private(set) var failures: [String] = []

    /// `now` in the order the status line says them: what `before` didn't
    /// have, then what stands from it.
    static func newestFirst(_ now: [String], after before: [String]) -> [String] {
        now.filter { !before.contains($0) } + before.filter(now.contains)
    }

    /// The first two, and how many more there are. One that another follows
    /// loses its full stop.
    static func summary(of failures: [String]) -> String {
        var said = Array(failures.prefix(2))
        if failures.count > 2 { said.append("and \(failures.count - 2) more") }
        for index in said.indices.dropLast() where said[index].hasSuffix(".") { said[index].removeLast() }
        return said.joined(separator: "; ")
    }
    private var destinationGeneration = 0

    /// Which destination sync points at, counted up as it is pointed
    /// elsewhere: another folder, address or account.
    private var destination = 0

    /// What now asks something of the server for the pass, the Move or the
    /// offloads, to stop as sync is pointed elsewhere.
    private var stopSending: (() -> Void)?

    /// Runs `work` while sync points at `destination`, and cancels it as it is
    /// pointed elsewhere. The control that does so waits for nothing: what is
    /// already under way is let go in its own time, and until then the gate
    /// keeps the next pass out.
    ///
    /// Everything that holds the gate asks the server through here: outside
    /// it, one that never answers would hold sync up wherever it points next.
    private func sending<T>(to destination: Int, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try checkStillPointed(at: destination)
        let running = Task { @MainActor in UncheckedResult(value: try await work()) }
        stopSending = { running.cancel() }
        defer { stopSending = nil }
        return try await withTaskCancellationHandler {
            try await running.value.value
        } onCancel: {
            running.cancel()
        }
    }

    /// Made and read on the main actor.
    private struct UncheckedResult<T>: @unchecked Sendable { let value: T }

    private func checkStillPointed(at destination: Int) throws {
        guard destination == self.destination else { throw CancellationError() }
    }

    /// Forgets what was learnt of the destination sync pointed at, and stops
    /// what is going there. Its library waiting for the Move says nothing of
    /// the next one's, and what was sent there is still to be sent here.
    private func forgetDestination() {
        destination &+= 1
        stopSending?()
        statusMessage = nil
        errorMessage = nil
        reachedLibrary = true
        missingFiles = [:]
        lastPublishedWork = nil
        heldMerges = [:]
        moveOffer = nil
        judgedArchiveRevision = nil
        conflictActedOnAt = .distantPast
        waitingWritings = []
        lateCopies = nil
        failures = []
        // It says them too, and how the last pass there went.
        if !isSyncing { statusMessage = nil }
        forgetUnmovedFolders()
    }

    private func forgetUnmovedFolders() {
        destinationGeneration &+= 1
        unmovedFolders = [:]
    }

    private func attemptKey(_ source: String, _ account: String) -> String {
        let pair = Data("\(source.utf8.count):\(source)\(account)".utf8)
        return "sync.local.writingCheck." + Data(SHA256.hash(data: pair)).base64EncodedString()
    }

    private var checkDay: Int64 { Int64(checkTime().timeIntervalSince1970) / 86_400 }

    private func markAttempt(_ key: String, day: Int64) {
        if (defaults.object(forKey: key) as? NSNumber)?.int64Value != day {
            defaults.set(day, forKey: key)
        }
    }

    /// The workspace setting as the running pass started: switched part way
    /// through, a pass would gather one way and plan the other.
    private var syncsWorkspaceFilesThisPass = true

    /// Has the next probe take a fresh mark to measure from, once the server
    /// has had time to settle after a pass.
    private func quietTheRemoteCheck() {
        passesEnded &+= 1
        lastSeenBundleRevision = nil
        lastPassFinishedAt = checkTime()
    }

    private func passAndItsAftermath(library: LampLibrary, keepsError: Bool) async -> Bool {
        let finished = await runSyncPass(library: library, keepsError: keepsError)
        quietTheRemoteCheck()
        lastObservation = finished ? pendingObservation : nil
        pendingObservation = nil
        if finished {
            await reconcileOffloadsWithTheServer(library: library)
            await carryOutOffloads(library: library)
            await sayWhatCameBack(library: library)
        }
        await refreshSourcesOnlyOnTheServer(library: library)
        return finished
    }

    /// Whether a pass is running, from its start to the end of its offloads —
    /// what a caller waiting for a pass to finish has to wait on. `isSyncing`
    /// clears before the offloads, and a sync asked for then is queued rather
    /// than run, so waiting on it alone returns before the pass it queued.
    var isPassRunning: Bool { isSyncing || passGate }


    /// Whether the offloads after a pass are being carried out. While they
    /// are, no pass starts and the lock on where sync points is not released.
    @Published private(set) var isOffloading = false

    /// Carries out every offload, right after a pass has finished and before
    /// another can start: what the reader asked for, then what the
    /// inactivity setting picks.
    ///
    /// **The one place a source is deleted to save space** (owner's decision,
    /// `decisions/0021`). The Offload button used to delete at once, at any
    /// moment, and so could overlap a pass, a change of server, or a refresh
    /// of the lock on one — three review rounds found those overlaps one at a
    /// time. Here there is one moment: the look at the server is the one this
    /// pass has just taken, no other pass is running, and the lock is
    /// written down before anything goes and not released until after.
    ///
    /// Each offload reads the server's copy back through a store made the
    /// way the pass's was — same address, same credentials — and goes only
    /// where it is the local bytes (`decisions/0022`).
    ///
    /// **WebDAV only.** A sync folder is on this Mac's disk — iCloud Drive's
    /// included — so deleting a source here frees nothing while the synced
    /// copy sits beside it; iCloud's own storage optimisation is what frees
    /// that, and reading the copy back would download what it had evicted.
    /// A folder also has no identity Lamp controls, and locking to one cost
    /// three review rounds (owner's decision, `decisions/0022`).
    private func carryOutOffloads(library: LampLibrary) async {
        // And only while this Mac syncs its sources at all: off, the server's
        // copies are not this Mac's to rely on (`decisions/0024`).
        guard provider == .webDAV, syncsWorkspaceFilesThisPass, syncsWorkspaceFiles else {
            await withdrawRequestsOffAWebDAVServer(library: library)
            return
        }
        guard let observation = offloadObservation() else { return }
        let destination = self.destination
        isOffloading = true
        defer { isOffloading = false }
        // One allowance for the whole run, requested and swept alike.
        offloadReadBudget = WorkspaceContextFileStore.readBackPerRun
        do {
            try await sending(to: destination) { try await self.withConnection { connection in
                // The connection is made again from the settings; it must be
                // the one the look was at.
                guard connection.source == observation.source,
                      connection.account == observation.account else { return }
                let store = UncheckedStore(store: connection.store)
                let server = OffloadServer(
                    source: connection.source, account: connection.account,
                    fetch: { path, destination in
                        // The whole body, streamed to disk: what Download does.
                        try await store.store.read(path: path, into: destination) != nil
                    }
                )
                await self.offloadRequestedSources(library: library, observation: observation, server: server)
                await self.offloadInactiveSources(library: library, observation: observation, server: server)
            } }
        } catch {
            Self.log.error("Offloads skipped: the server could not be reached as the pass reached it: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Under a sync folder nothing is offloaded, so a request made under
    /// WebDAV that is still waiting is withdrawn and said, rather than left
    /// promising a sync that will never carry it out.
    ///
    /// Only while offloads are not allowed: the reader may turn workspace
    /// sync back on while this runs, and a request queued after that is
    /// theirs to keep. And a cancellation that could not be saved is said as
    /// such — that request still stands.
    func withdrawRequestsOffAWebDAVServer(library: LampLibrary) async {
        var mayOffload: Bool { provider == .webDAV && syncsWorkspaceFiles }
        // Why, taken with each cancellation, as the settings stood when it
        // acted: a provider switched part way gives the reason it had then.
        var why = ""
        for (workspace, requested) in await LampWorkspaceSync.requestedOffloads(inLibraryAt: library.rootURL) {
            var withdrawn: [String] = []
            var stuck: [String] = []
            for path in requested {
                // Stop cancelling once offloads are allowed again — but say
                // what was already done below, rather than leave a request
                // gone unannounced.
                guard !mayOffload else { break }
                why = provider == .webDAV
                    ? "sources go back to the server only while workspace sync is on"
                    : "sources go back only to a WebDAV server"
                do {
                    try await WorkspaceContextFileStore.cancelOffload(relativePath: path, in: workspace)
                    withdrawn.append(path)
                } catch {
                    stuck.append(path)
                }
            }
            let key = workspace.standardizedFileURL.path
            if let first = stuck.first {
                let message = stuck.count == 1
                    ? "“\(first)” is still waiting to go back to the server: Lamp couldn't withdraw the request. Press Keep Here on it."
                    : "\(stuck.count) sources are still waiting to go back to the server: Lamp couldn't withdraw the requests. Press Keep Here on them."
                offloadRefusals[key] = message
                errorMessage = message
            } else if let first = withdrawn.first {
                offloadRefusals[key] = withdrawn.count == 1
                    ? "“\(first)” stays on this Mac: \(why)."
                    : "\(withdrawn.count) sources stay on this Mac: \(why)."
            }
            if mayOffload { return }
        }
    }

    /// What this run of offloads may still read back from the server.
    private var offloadReadBudget: Int64 = 0

    /// What came back from the server not as it left, said once.
    private func sayWhatCameBack(library: LampLibrary) async {
        let notices = await LampWorkspaceSync.takeReturnNotices(inLibraryAt: library.rootURL)
        var lines: [String] = []
        if let first = notices.changed.first {
            lines.append(notices.changed.count == 1
                ? "“\(first)” came back from the server changed: it isn't the copy that left this Mac."
                : "\(notices.changed.count) sources came back from the server changed: they aren't the copies that left this Mac.")
        }
        if let first = notices.unmarked.first {
            lines.append(notices.unmarked.count == 1
                ? "“\(first)” came back without its “downloaded from the internet” mark, which macOS wouldn't let Lamp put back."
                : "\(notices.unmarked.count) sources came back without their “downloaded from the internet” mark, which macOS wouldn't let Lamp put back.")
        }
        // Both, when both: each was cleared as it was read.
        if !lines.isEmpty { errorMessage = lines.joined(separator: " ") }
    }

    /// The sources the reader asked to go back to the server.
    ///
    /// Asked for, so none of the sweep's own reasons to wait — the setting,
    /// the hour between sweeps, the writing's dates, an open editor — apply:
    /// the reader is the one at that editor, pressing the button. Every
    /// safety check does. A request that could succeed later stays; one that
    /// never can is dropped and said.
    private func offloadRequestedSources(
        library: LampLibrary, observation: ServerObservation, server: OffloadServer
    ) async {
        let root = library.rootURL
        let destination = self.destination
        var offloaded = 0
        var waitsForAListing = false
        var hadRequests = false
        defer {
            if waitsForAListing {
                offloadFollowUp = false
                LampSyncRequest.wantAPass()
            } else if hadRequests {
                // Spent on the pass it was for, used or not.
                offloadFollowUp = false
            }
        }
        for (workspace, requested) in await LampWorkspaceSync.requestedOffloads(inLibraryAt: root) {
            hadRequests = true
            willOffload(to: server)
            var refused: [String] = []
            var differs: [String] = []
            var unlisted: [String] = []
            do {
                let result = try await WorkspaceContextFileStore.offloadSources(
                    requested, in: workspace, libraryRootURL: root, observation: observation,
                    server: server, onlyWhileRequested: true, readBudget: offloadReadBudget,
                    while: { @Sendable [weak self] in
                        await MainActor.run {
                            guard let self else { return false }
                            return self.isStillTheLook(observation)
                                && !KeptAgentChats.isBusy(in: workspace)
                        }
                    }
                )
                offloaded += result.offloaded.count
                offloadReadBudget -= result.read
                for (path, reason) in result.skipped {
                    if reason == .withdrawn {
                        // Keep Here won; there is nothing to put back.
                        continue
                    }
                    if reason == .serverCopyDiffers || reason == .couldNotReadTheServer {
                        differs.append(path)
                    }
                    if reason == .notOnTheServer { unlisted.append(path) }
                    if reason.isLasting {
                        try? await WorkspaceContextFileStore.cancelOffload(
                            relativePath: path, in: workspace
                        )
                        refused.append(path)
                    }
                    // Anything else is left as it is: untouched, or put back by
                    // the batch itself before it let go. Re-queueing here,
                    // afterwards, would undo a Keep Here pressed meanwhile.
                    Self.log.info("A requested offload was left: \(reason.rawValue, privacy: .public)")
                }
            } catch {
                Self.log.error("A requested offload failed: \(error.localizedDescription, privacy: .public)")
            }
            // Stopped by being pointed elsewhere: the server just left said
            // nothing of what wasn't asked, and nothing is said of it now.
            guard destination == self.destination else { return }
            // Said in the pane that asked — this workspace's — and in Sync
            // settings.
            let key = workspace.standardizedFileURL.path
            if !refused.isEmpty {
                let message = refused.count == 1
                    ? "“\(refused[0])” can't go back to the server, so it stays on this Mac."
                    : "\(refused.count) sources can't go back to the server, so they stay on this Mac."
                errorMessage = message
                offloadRefusals[key] = message
            } else if !unlisted.isEmpty, offloadFollowUp {
                // Probably uploaded by this very pass: one more lists it.
                waitsForAListing = true
            } else if !unlisted.isEmpty {
                offloadRefusals[key] = unlisted.count == 1
                    ? "“\(unlisted[0])” is waiting: the server hasn't listed it yet, so it stays here until a sync shows it there."
                    : "\(unlisted.count) sources are waiting: the server hasn't listed them yet, so they stay here until a sync shows them there."
            } else if !differs.isEmpty {
                // The request stays, for a pass whose read of the server
                // matches; the pane says why nothing has happened yet.
                offloadRefusals[key] = differs.count == 1
                    ? "“\(differs[0])” is waiting: the server's copy didn't match this Mac's when Lamp checked, so it stays here for now."
                    : "\(differs.count) sources are waiting: the server's copies didn't match this Mac's when Lamp checked, so they stay here for now."
            } else {
                offloadRefusals[key] = nil
            }
        }
        if offloaded > 0 {
            statusMessage = offloaded == 1
                ? "1 source put back on the server."
                : "\(offloaded) sources put back on the server."
        }
    }

    /// What the last **finished** pass saw of the server. Nil until one has,
    /// and nil again after one that did not finish: what runs after a pass
    /// must act on a look the server answered, not on the one before last.
    private var lastObservation: ServerObservation?
    /// What the pass now running saw at its gather, promoted to
    /// `lastObservation` only if the pass finishes.
    private var pendingObservation: ServerObservation?

    /// When this Mac last looked for sources to put back on the server.
    private var lastOffloadSweepAt = Date.distantPast
    /// The work is small — one query, a stat or two per workspace, one records
    /// load — but a pass can run every few seconds and there is no reason to
    /// ask that often about a clock measured in months.
    private static let offloadSweepInterval: TimeInterval = 60 * 60

    /// The source this library syncs with, named as the records name it, or
    /// nil where sync is off or not configured.
    private var currentSource: String? {
        switch provider {
        case .webDAV:
            guard let url = URL(string: endpoint) else { return nil }
            return LampSyncFileRecords.webDAVSource(url)
        case .folder:
            guard let folder = try? resolveFolderURL() else { return nil }
            return LampSyncFileRecords.folderSource(folder)
        case .off:
            return nil
        }
    }

    /// What the last finished pass saw, if it was looking at the server this
    /// Mac is configured for **now**, and recently enough to answer for a
    /// button press.
    ///
    /// Turning sync off, or changing folders, makes the last look worthless
    /// however recent it is: Offload would delete against one server while
    /// Download fetched from another.
    func offloadObservation(now: Date = Date()) -> ServerObservation? {
        guard let source = currentSource,
              let observation = lastObservation,
              observation.answers(
                  for: source,
                  account: provider == .webDAV
                      ? (try? passwordToSend(to: endpoint, as: username))
                          .map { SyncAccount.identity(username: username, password: $0) } ?? "\u{0}unreadable"
                      : "",
                  now: now
              )
        else { return nil }
        return observation
    }

    /// Whether `observation` is still the last pass's look, at the server
    /// and account sync points at now — without expiring it. Asked between
    /// and after the read-backs of a run that began with a fresh look: a
    /// large source can take longer to read than a look lives, and the read
    /// is the proof.
    func isStillTheLook(_ observation: ServerObservation) -> Bool {
        // And workspace sync still on: switched off since the run began,
        // nothing more goes (`decisions/0024`).
        guard syncsWorkspaceFiles,
              let last = lastObservation, last.isTheSameLook(as: observation),
              currentSource == observation.source
        else { return false }
        let account = provider == .webDAV
            ? (try? passwordToSend(to: endpoint, as: username)).map { SyncAccount.identity(username: username, password: $0) }
            : ""
        // The keychain can take a while, and a source is removed on this
        // answer, so where sync points is asked again after it.
        return account == observation.account && currentSource == observation.source
    }

    /// Forgets this Mac's offloads of sources the server no longer holds.
    ///
    /// Another device's removal of a source neither Mac is holding reaches
    /// here as a manifest that no longer counts it a member. Nothing else
    /// notices: there is no local file for the plan to delete, so the note
    /// would survive and the pane would keep offering Download for something
    /// that is gone.
    private func reconcileOffloadsWithTheServer(library: LampLibrary) async {
        // Unread is not empty: a pass that never got a manifest must not look
        // like a server that has dropped every source.
        guard let deleted = lastObservation?.deleted else { return }
        guard let observed = lastObservation?.source,
              LampWorkspaceSync.mayReconcileOffloads(withManifestOf: observed, heldBy: offloadsHeldBy)
        else { return }
        let forgotten = await LampWorkspaceSync.forgetActsNoLongerOnTheServer(
            inLibraryAt: library.rootURL, deleted: deleted
        )
        if let members = lastObservation?.members {
            await LampWorkspaceSync.noteSourcesTheServerDoesNotName(
                inLibraryAt: library.rootURL, members: members, deleted: deleted
            )
        }
        if !forgotten.isEmpty {
            Self.log.info("Forgot \(forgotten.count, privacy: .public) offload(s) the server no longer holds")
        }
    }

    /// Puts the sources of writings left alone for long enough back on the
    /// server, keeping the server's copy (`decisions/0020`, `0021`).
    ///
    /// **After a finished pass, not at launch.** Offloading deletes the only
    /// local copy, so it may only touch a file the server is known to hold —
    /// and a confirmed revision is what a pass's bundle update has just
    /// produced. A launch sweep would run against whatever the records said
    /// when the app last quit, and the launch pass would then make the same
    /// work available a second later anyway. With sync off there is no pass,
    /// so no sweep, which is right: there is nowhere for the sources to go.
    @discardableResult
    private func offloadInactiveSources(
        library: LampLibrary, observation: ServerObservation, server: OffloadServer
    ) async -> Int {
        let after = WorkspaceSourceOffload.After.chosen(in: defaults)
        guard after.days != nil else { return 0 }
        let now = Date()
        guard now.timeIntervalSince(lastOffloadSweepAt) > Self.offloadSweepInterval
        else { return 0 }
        lastOffloadSweepAt = now
        let destination = self.destination

        let libraryRoot = library.rootURL
        let writings: [(id: String, modified: Date)]
        do {
            writings = try await library.heldWritingModificationDates()
        } catch {
            Self.log.error("Offload sweep could not read the writings: \(error.localizedDescription, privacy: .public)")
            return 0
        }
        // Read on this actor, where whatever uses a writing registers itself.
        guard let held = WritingActivity.inUse() else { return 0 }
        let workspaces = await WorkspaceSourceOffload.workspaces(
            inLibraryAt: libraryRoot, writings: writings, observation: observation, now: now
        )
        let candidates = WorkspaceSourceOffload.offloadable(
            from: workspaces, after: after, heldBy: held, now: now
        )
        guard !candidates.isEmpty else { return 0 }

        // By folder, which each candidate carries, and never by id: two ids
        // differing only in Unicode form are one key to Swift and two folders
        // on disk, and re-deriving the folder from the id would send one
        // writing's candidates into the other's workspace.
        var byFolder: [String: (writingID: String, folder: URL, paths: [String])] = [:]
        for candidate in candidates {
            guard let folder = candidate.folder else { continue }
            byFolder[folder.path, default: (candidate.writingID, folder, [])].paths
                .append(candidate.relativePath)
        }
        var offloaded = 0
        for (_, group) in byFolder.sorted(by: { $0.key < $1.key }) {
            let writingID = group.writingID
            let relativePaths = group.paths
            let workspaceURL = group.folder
            // Asked again, per workspace, rather than trusted from before the
            // scan. The scan and the batches before this one are awaits, and
            // a reader who opened this writing during them would lose its
            // sources from under an open editor.
            guard WritingActivity.inUse()?.contains(writingID) == false else { continue }
            willOffload(to: server)
            do {
                let result = try await WorkspaceContextFileStore.offloadSources(
                    relativePaths, in: workspaceURL,
                    libraryRootURL: libraryRoot, observation: observation, server: server,
                    readBudget: offloadReadBudget,
                    // Asked again before each file goes, not once before the
                    // batch: hashing a workspace's sources takes long enough
                    // for a reader to open the writing in the middle of it.
                    // And whether this is still the server the look was at:
                    // sync turned off or moved part way through a sweep would
                    // otherwise go on deleting copies Download can no longer
                    // reach.
                    while: { @Sendable [weak self] in
                        await MainActor.run {
                            guard let self else { return false }
                            // An agent turn on this writing — started from
                            // the phone, say, with no editor open — is using
                            // its sources too.
                            // And the setting still the one the candidates
                            // were picked under: set to Never, or longer,
                            // while a read was in flight, nothing more goes.
                            return WritingActivity.inUse()?.contains(writingID) == false
                                && WorkspaceSourceOffload.After.chosen(in: self.defaults) == after
                                && self.isStillTheLook(observation)
                        }
                    }
                )
                offloaded += result.offloaded.count
                offloadReadBudget -= result.read
                for reason in Set(result.skipped.values) {
                    let count = result.skipped.values.filter { $0 == reason }.count
                    Self.log.info("Offload sweep left \(count, privacy: .public) source(s): \(reason.rawValue, privacy: .public)")
                }
            } catch {
                Self.log.error("Offload sweep failed for a workspace: \(error.localizedDescription, privacy: .public)")
            }
        }
        if offloaded > 0 {
            Self.log.info("Offload sweep put \(offloaded, privacy: .public) source(s) back on the server")
            if destination == self.destination {
                statusMessage = offloaded == 1
                    ? "1 source put back on the server."
                    : "\(offloaded) sources put back on the server."
            }
        }
        return offloaded
    }

    /// Everything this Mac has to publish, as one thing that can be compared
    /// with the same answer taken later.
    ///
    /// Three parts, because the answer comes from three places and no one of
    /// them covers the others. Compared as a whole, and only for difference:
    /// see `LampSyncLocalWork` for why none of these numbers may be ordered
    /// against another.
    private struct LocalWork: Equatable {
        /// Notes, writings, highlights, plans followed, readings ticked and
        /// editable modules: core's mark, which every change to one here
        /// changes, an arrival too. Not a time.
        let personal: Int64
        /// Modules installed and removed, decks, workspaces, skills: files,
        /// which no ledger records.
        let files: [String: Int64]
        /// The preferences that travel, as they stand here now.
        let settings: NSDictionary

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.personal == rhs.personal
                && lhs.files == rhs.files
                && lhs.settings.isEqual(rhs.settings)
        }
    }

    /// What this Mac had to publish when the last pass to finish started, so
    /// work done since can be told from what that pass already carried.
    private var lastPublishedWork: LocalWork?

    /// Asked every few seconds, so each part is cheap: one row of the library's
    /// database for what is personal, a handful of stats and a walk of the
    /// decks and workspaces for the files, and a read of thirty-odd defaults
    /// for the preferences. Nothing is opened, read or hashed.
    private func localWork(library: LampLibrary) async -> LocalWork? {
        guard let personal = try? await library.personalChangeStamp() else { return nil }
        let libraryRoot = library.rootURL
        let fileManager = self.fileManager
        let workspaceFiles = syncsWorkspaceFiles
        // Off the main thread, which this controller otherwise holds.
        let files = await Task.detached {
            LampSyncLocalWork.marks(
                inLibraryAt: libraryRoot, includingWorkspaceFiles: workspaceFiles, fileManager: fileManager
            )
        }.value
        var settings: [String: Any] = [:]
        for key in LampPortableSettingsCodec.syncedKeys {
            if let value = defaults.object(forKey: key) { settings[key] = value }
        }
        return LocalWork(personal: personal, files: files, settings: settings as NSDictionary)
    }

    /// Publishes this Mac's work when it has any, without being asked.
    ///
    /// Sync ran at launch and when the Sync button was pressed, and nothing
    /// else — so a reading ticked here sat on this Mac until someone went
    /// looking for that button, while the phone had published the same kind of
    /// change within seconds.
    ///
    /// Everything this Mac publishes is asked about, not only the study
    /// content the ledgers record: a plan deleted, a module installed, a deck
    /// saved, a workspace document written and a setting changed are all work
    /// somebody else should see, and each of them used to wait for the
    /// button. `LocalWork` is the whole question.
    ///
    /// Asked often and does nothing nearly every time: the question is one row,
    /// a few stats and a read of some defaults, and a pass
    /// follows only when the answer has moved. That keeps the status line
    /// still, and keeps a pass from running while a burst of edits is still
    /// arriving.
    ///
    /// A pass that takes in what another device did moves this answer too, so
    /// one quiet pass follows it, and finishes anything the first could only
    /// do in part. That is the cost of recording the answer *before* a pass
    /// rather than after: an edit made while the pass ran would otherwise be
    /// taken as something that pass had already carried, and wait for the
    /// next change to be noticed at all.
    ///
    /// After a pass that failed, what it left waits for the remote check,
    /// which first asks whether the server answers. Only work newer than that
    /// pass starts one from here, and not straight away.
    @discardableResult
    func syncLocalWorkIfAppeared(library: LampLibrary) async -> Bool {
        guard !isPassRunning, defaults.bool(forKey: "sync.automatic"), provider != .off else { return false }
        // A requested download need not change the local work stamp.
        let asked = LampSyncRequest.takePending()
        if !asked {
            guard let work = await localWork(library: library) else { return false }
            // A pass that failed at another destination holds nothing back here.
            if let owed = owedPass, owed.failed, owed.destination == destination {
                guard work != owed.work, hasPassed(Self.retrySpacing, since: owed.at) else { return false }
            } else {
                guard work != lastPublishedWork else { return false }
            }
        }
        // Another window's check can have started a pass for the same work.
        return await passBringsNews(library: library, because: .localWork) { asked || !isPassRunning }
    }

    /// Starts a pass, if `isWanted` still, and answers whether it brought
    /// something to show.
    private func passBringsNews(
        library: LampLibrary, because reason: PassReason, isWanted: () -> Bool
    ) async -> Bool {
        // A queued follow-up can replace the first pass's report.
        let changes = libraryChanges
        // A plan selection or tick can arrive in the settings bundle
        // alone. Core applies it without returning a downloaded path.
        // Only read the ledger for an actual pass, never on an idle poll.
        let plans = try? await library.planProgressLedger()
        guard isWanted() else { return false }
        _ = await startPass(library: library, because: reason)
        if libraryChanges != changes { return true }
        guard let plans, let current = try? await library.planProgressLedger() else { return false }
        return plans != current
    }

    private(set) var libraryChanges: UInt64 = 0
    /// What the last pass merged and couldn't send yet. Each retry merges the
    /// same again, which is no change.
    private var heldMerges: [String: String] = [:]

    /// The bundle's revision when this Mac last looked, or nil when it has
    /// not looked since its own write.
    private var lastSeenBundleRevision: String??
    /// When the last pass finished, so a probe is not made while the server
    /// may still be answering with what it held before the write.
    private var lastPassFinishedAt = Date.distantPast
    /// Passes ended so far, whatever they came to. An answer the remote check
    /// asked for before one ended says nothing of the server after it.
    private var passesEnded = 0
    /// When the listed folders were last compared with this Mac's records.
    private var listingProbedAt = Date.distantPast
    /// The listing a probe last started a pass for. A file this Mac does not
    /// take — or a record a pass leaves as it was — would otherwise read as
    /// work on every probe, and start a pass every two minutes for ever.
    /// The folder probe's work it last started a pass for: not the whole
    /// listing, which this Mac's own uploads move (`probeStartsAPass`).
    private var workActedOn: [String: String?]?
    /// When that work started its pass, so unsettled work is tried again.
    private var workActedOnAt = Date.distantPast
    /// When a conflict in the bundle last started a pass, so one that no pass
    /// settles isn't acted on at every probe.
    private var conflictActedOnAt = Date.distantPast
    /// How long between folder probes, and how long after a pass before the
    /// remote check looks at all. Shortened only by tests.
    var folderProbeSpacing: TimeInterval = 120
    var remoteCheckQuiet: TimeInterval = 15
    /// Every pass's start, finish and failure, kept by the system log rather
    /// than printed: a pass that never finishes left no trace otherwise.
    private nonisolated static let log = Logger(subsystem: "com.neus.Lamp-Bible.macOS", category: "sync")

    /// Core's pass's lines, in this log: the message public, the detail
    /// private.
    nonisolated static let coreLog: LampSyncLog = { level, message, detail in
        let type: OSLogType = switch level {
        case .info: .info
        case .notice: .default
        case .warning: .error
        }
        if let detail {
            log.log(level: type, "\(message, privacy: .public) (\(detail, privacy: .private))")
        } else {
            log.log(level: type, "\(message, privacy: .public)")
        }
    }

    /// The highlight set mapping as an older Mac kept it in its defaults,
    /// which the pass seeds its records from.
    private static let iOSHighlightModuleIDsBySetKey = "sync.webdav.iosHighlightModuleIDsBySet"


    /// The digests this session has taken, for the library it is open on.
    ///
    /// One cache per library root, made the first time a pass asks and kept
    /// for as long as the app runs — and **nil** where the filesystem under
    /// the library does not maintain an identity a digest can be kept
    /// against, which is every pass on a NAS, an SMB share or a memory card.
    /// There the pass reads every file, as it always did. See
    /// `lamp-bible-core/Documentation/decisions/0007` for why the answer
    /// depends on the filesystem at all.
    private var heldDigestCache: (root: URL, device: Int64?, cache: LampSyncDigestCache?)?

    private func digestCache(forLibraryAt root: URL) -> LampSyncDigestCache? {
        // Scoped to the volume that was actually asked about, and asked
        // about once: the trust is a filesystem's, and a library can have
        // another volume mounted inside it — an external disk holding a
        // workspace's context, say — whose files nothing has vouched for.
        //
        // No device, no cache. A library on a filesystem whose identities
        // mean nothing, or one that cannot be read at this moment, is hashed
        // every pass, which is what `0001` required.
        let device = LampSyncIdentityTrust.trustedDevice(ofVolumeAt: root)
        // Kept only while it still describes the volume in front of us. An
        // external library can come back at the same path on a different
        // device, and a cache made for the old one can answer for nothing —
        // so it would rehash everything, every pass, until the app restarted.
        if let held = heldDigestCache, held.root == root, held.device == device {
            return held.cache
        }
        if device == nil {
            Self.log.notice("Library volume keeps no identity to trust; hashing every pass")
        }
        let cache = device.map { LampSyncDigestCache(trustedDevice: $0) }
        heldDigestCache = (root, device, cache)
        return cache
    }

    /// Opens the configured remote, for something smaller than a pass.
    private func withRemoteStore<T>(
        _ body: (any LampSyncRemoteStore) async throws -> T
    ) async throws -> T {
        try await withRemoteStore { store, _ in try await body(store) }
    }

    /// The configured remote, with the source its file records are kept
    /// under (`LampSyncFileRecords`).
    private func withRemoteStore<T>(
        _ body: (any LampSyncRemoteStore, String) async throws -> T
    ) async throws -> T {
        try await withConnection { try await body($0.store, $0.source) }
    }

    /// A way to the configured server: the store, the source its records are
    /// kept under, and who it is reached as (`SyncAccount.identity`).
    private struct Connection {
        let store: any LampSyncRemoteStore
        let source: String
        let account: String
    }

    /// Makes the one connection everything uses — a pass, a probe, an
    /// offload's read-back — so they cannot reach the server in different
    /// ways. A folder's access is held for the body.
    ///
    /// A password that is stored and cannot be read is an error, never no
    /// password: going anonymous instead reached a different library on a
    /// server that serves one to anonymous requests.
    private func withConnection<T>(_ body: (Connection) async throws -> T) async throws -> T {
        switch provider {
        case .off:
            throw LibrarySyncError.providerNotConfigured
        case .folder:
            let folder = try resolveFolderURL()
            let hasScope = folder.startAccessingSecurityScopedResource()
            defer { if hasScope { folder.stopAccessingSecurityScopedResource() } }
            return try await body(Connection(
                store: makeFolderStore(folder),
                source: LampSyncFileRecords.folderSource(folder),
                account: ""
            ))
        case .webDAV:
            let (url, account, credentials) = try webDAVConnection()
            return try await body(Connection(
                store: makeWebDAVStore(url, credentials),
                source: LampSyncFileRecords.webDAVSource(url),
                account: account
            ))
        }
    }

    /// The store, carried into the offload's read-back closure. Used from one
    /// task at a time, as every store here is.
    private struct UncheckedStore: @unchecked Sendable {
        let store: any LampSyncRemoteStore
    }

    /// Whether the module and deck folders hold anything this Mac has not
    /// taken: a file replaced or dropped in by hand on the server, or taken
    /// away, which touches no bundle and so no bundle probe sees. One
    /// Depth:1 listing a folder and no file read, every two minutes.
    /// What a folder probe found: the listing, and whether it is worth a pass.
    private struct FolderProbe: Sendable {
        let work: [String: String?]
    }

    private func listedFoldersHaveWork(library: LampLibrary) async -> Bool {
        guard hasPassed(folderProbeSpacing, since: listingProbedAt) else { return false }
        listingProbedAt = checkTime()
        let root = library.rootURL
        let destination = self.destination
        let reportedMissing = missingFiles
        // A struct rather than an optional listing, because `try?` flattens a
        // nested optional: a probe that threw and a probe that found nothing
        // worth a pass would both arrive as nil, and the first must say the
        // library was not reached while the second must not.
        let probe = try? await withRemoteStore { store, source -> FolderProbe in
            // Read away from the main thread, as the pass reads them.
            let recorded = await Task.detached {
                LampSyncFileRecords.load(fromLibraryAt: root).listedRevisions(in: source)
            }.value
            let listing = try await LampSyncFilePlan.listing(in: store, recorded: recorded)
            // A marked file has to be looked at again even where nothing else
            // moved. One that comes back can come back at exactly the
            // revision this Mac recorded — which no comparison of revisions
            // sees — and one whose folder could not be listed has never been
            // answered at all. Either way the mark would stand for ever.
            let lookAgain = Set(reportedMissing.compactMap { path, why in
                why == .folderNotListed || listing[path] != nil ? path : nil
            })
            return FolderProbe(work: LampSyncFilePlan.probeWork(
                listing: listing, recorded: recorded, lookAgain: lookAgain
            ))
        }
        guard destination == self.destination else { return false }
        guard let probe else {
            // A probe that throws has not reached the library. Marks from an
            // earlier pass must stop being stated as fact: the reader is
            // offered Delete only where Lamp has actually looked.
            reachedLibrary = false
            return false
        }
        guard LampSyncFilePlan.probeStartsAPass(
            work: probe.work, actedOn: workActedOn,
            actedLongAgo: hasPassed(LampSyncFilePlan.probeRetryInterval, since: workActedOnAt)
        ) else { return false }
        workActedOn = probe.work
        workActedOnAt = checkTime()
        Self.log.notice("Listed folders changed outside a pass; syncing")
        return true
    }

    /// What asking for the bundle's revision came to.
    private enum BundleProbe {
        /// The server answered. Nil where it holds no bundle.
        case revision(String?)
        /// iCloud holds versions of the bundle that nobody has merged. It has
        /// no one revision until a pass merges them.
        case conflicted
        /// Nothing answered, so a pass would fail as well.
        case unreachable
        /// Anything else. A pass may still do what the probe can't: a server
        /// can refuse the probe's request and allow a pass its own.
        case failed
    }

    /// Whether a probe's error means the server wasn't reached. Any other can
    /// be the probe's alone: a malformed answer to its HEAD, or a server that
    /// hangs up on one or never answers it.
    private static func saysNothingAnswered(_ error: any Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .dataNotAllowed, .internationalRoamingOff, .callIsActive: true
        default: false
        }
    }

    private func passForTheRemoteCheck(library: LampLibrary, because reason: PassReason) async -> Bool {
        let changes = libraryChanges
        let ran = await startPass(library: library, because: reason)
        return ran || libraryChanges != changes
    }

    /// Takes in another device's work while this one is open.
    ///
    /// The companion to `syncLocalWorkIfAppeared`: that publishes what is made
    /// here, this collects what was made elsewhere. It costs one request with
    /// no body. A change, a pending daily writing check or a pass still owed
    /// can start a pass.
    ///
    /// Nothing is compared for a while after this Mac's own pass. A server can
    /// answer with the revision it held before the write for a short time,
    /// which reads as somebody else's change and would start a pass answering
    /// our own.
    /// Returns whether there may be something new to show: a pass ran, or one
    /// failed after it had already merged highlight sets. One that only tries
    /// again what the last left says so where it brought something.
    @discardableResult
    func syncRemoteChangesIfAny(library: LampLibrary) async -> Bool {
        guard !isPassRunning,
              defaults.bool(forKey: "sync.automatic"),
              provider != .off,
              hasPassed(remoteCheckQuiet, since: lastPassFinishedAt)
        else { return false }
        let generation = destinationGeneration
        let ended = passesEnded
        let probe: BundleProbe
        var key = ""
        do {
            (probe, key) = try await withConnection { connection in
                let key = attemptKey(connection.source, connection.account)
                do {
                    return (.revision(try await connection.store.revision(path: LampSyncFolderLayout.bundlePath)), key)
                } catch LampSyncDirectoryStore.StoreError.unresolvedVersions {
                    return (.conflicted, key)
                }
            }
        } catch {
            probe = Self.saysNothingAnswered(error) ? .unreachable : .failed
        }
        guard !Task.isCancelled, generation == destinationGeneration, ended == passesEnded,
              !isPassRunning, provider != .off,
              defaults.bool(forKey: "sync.automatic") else { return false }
        switch probe {
        // The cheapest check there is, and it could not be made: say so,
        // rather than leaving a mark claiming a file is gone from a
        // library nothing can reach.
        case .unreachable:
            reachedLibrary = false
            return false
        case .failed:
            reachedLibrary = false
            // Tried all the same, at the longest spacing, or a probe that
            // always fails would hold the owed pass for ever.
            // One owed at another destination doesn't make this one wait, and
            // one here waits as long for a Move another device may have made.
            guard let owed = owedPass,
                  owed.destination != destination
                      || hasPassed(LampSyncFilePlan.probeRetryInterval, since: owed.at) else { return false }
            return await passForTheRemoteCheck(library: library, because: .owedUnprobed)
        case .revision, .conflicted:
            break
        }
        if let owed = owedPass {
            if isDue(owed, answering: probe) {
                // The last pass finished and the bundle is as it left it, so
                // this can find just what it did, at every try.
                if !owed.failed, case .revision(let revision) = probe, let seen = lastSeenBundleRevision,
                   LampSyncConditionalWrite.namesSameRevision(revision, seen ?? "") {
                    // Another window's check can have made it meanwhile.
                    return await passBringsNews(library: library, because: .owed) {
                        !isPassRunning && ended == passesEnded && generation == destinationGeneration
                    }
                }
                return await passForTheRemoteCheck(library: library, because: .owed)
            }
            // Whatever else there is to ask for, a pass would fail as the
            // last did.
            guard !owed.failed else { return false }
        }
        guard case .revision(let possibleRevision) = probe else {
            // Another device's work, which only a pass can merge.
            guard hasPassed(LampSyncFilePlan.probeRetryInterval, since: conflictActedOnAt) else { return false }
            conflictActedOnAt = checkTime()
            return await passForTheRemoteCheck(library: library, because: .asked)
        }
        conflictActedOnAt = .distantPast
        guard let revision = possibleRevision else {
            // No bundle where the last pass left one.
            reachedLibrary = false
            return false
        }
        if syncsWorkspaceFiles, moveOffer == nil,
           let attempted = defaults.object(forKey: key) as? NSNumber, attempted.int64Value != checkDay {
            // Reserve before sync suspends. Two windows can probe the same day.
            markAttempt(key, day: checkDay)
            let changes = libraryChanges
            let ran = await sync(library: library)
            return ran || libraryChanges != changes
        }
        guard let seen = lastSeenBundleRevision else {
            // First look since a pass. Take it as the mark to measure from
            // rather than syncing: a pass has just reconciled with this.
            lastSeenBundleRevision = revision
            return false
        }
        let changes = libraryChanges
        guard !LampSyncConditionalWrite.namesSameRevision(revision, seen ?? "") else {
            // The bundle has not moved, but a module file can still have.
            guard await listedFoldersHaveWork(library: library) else { return false }
            let ran = await sync(library: library)
            // A pass that did not run has acted on nothing: the next probe
            // asks again.
            if !ran { workActedOn = nil }
            return ran || libraryChanges != changes
        }
        let ran = await sync(library: library)
        return ran || libraryChanges != changes
    }

    /// Refuses a pass that would reach the server holding the offloads any
    /// other way than they were put there: before it reads a manifest, which
    /// from another library would settle them as gone and lift the lock. A
    /// lock from before the account was kept takes this pass's.
    private func admitPass(at source: String, as account: String) throws {
        guard var lock = offloadLock else { return }
        guard lock.admits(source: source, account: account) else {
            throw LibrarySyncError.offloadsHeldElsewhere
        }
        if lock.account == nil {
            lock.account = account
            offloadLock = lock
        }
    }

    private func runSyncPass(library: LampLibrary, keepsError: Bool) async -> Bool {
        guard !isSyncing else { return false }
        isSyncing = true
        let destination = self.destination
        Self.log.notice("Sync pass started (\(self.provider.rawValue, privacy: .public))")
        let keptError = keepsError ? errorMessage : nil
        if !keepsError { errorMessage = nil }
        statusMessage = "Preparing sync…"
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("lamp-sync-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: workspace) }
            try LampSyncSettingsCommit.recover(
                from: library.rootURL, to: defaults, fileManager: fileManager
            )
            switch provider {
            case .off:
                throw LibrarySyncError.providerNotConfigured

            case .folder:
                let folder = try resolveFolderURL()
                // Held for the store's whole lifetime, which is this pass.
                let hasScope = folder.startAccessingSecurityScopedResource()
                defer { if hasScope { folder.stopAccessingSecurityScopedResource() } }
                try admitPass(at: LampSyncFileRecords.folderSource(folder), as: "")
                try await sync(
                    library: library,
                    store: makeFolderStore(folder),
                    source: LampSyncFileRecords.folderSource(folder),
                    account: "", preferenceSource: "folder:\(folder.standardizedFileURL.path)",
                    workspace: workspace
                )

            case .webDAV:
                // The account this store is built with, read once, here — and
                // what the pass's look at the server is labelled with.
                let (url, account, credentials) = try webDAVConnection()
                try admitPass(at: LampSyncFileRecords.webDAVSource(url), as: account)
                try await sync(
                    library: library,
                    store: makeWebDAVStore(url, credentials),
                    source: LampSyncFileRecords.webDAVSource(url),
                    account: account, preferenceSource: "webdav:\(url.absoluteString)",
                    workspace: workspace
                )
            }
        } catch {
            Self.log.error("Sync pass failed: \(String(describing: error), privacy: .public)")
            // Stopped by being pointed elsewhere, it says nothing of there.
            if destination == self.destination {
                reachedLibrary = false
                errorMessage = LampSyncErrorText.sentence(for: error)
                statusMessage = nil
            }
            isSyncing = false
            await refreshConflicts(library: library)
            return false
        }
        // Only the one it began with: anything said meanwhile stays.
        if let keptError, errorMessage == keptError { errorMessage = nil }
        isSyncing = false
        Self.log.notice("Sync pass finished")
        await refreshConflicts(library: library)
        return true
    }

    /// Re-read what is waiting to be decided. Cheap, and the list changes
    /// underneath the settings pane whenever a run brings a new disagreement
    /// home or the writing behind an old one is deleted.
    func refreshConflicts(library: LampLibrary) async {
        do {
            conflicts = try await library.pendingSyncConflictPairs().map {
                Conflict(preview: $0.conflict, copies: $0.copies)
            }
        } catch {
            if errorMessage == nil { errorMessage = error.localizedDescription }
        }
    }

    /// Keep one version. The kept copy is dated later than both, so the next
    /// run publishes it and the other device stops offering its own.
    func resolve(
        _ conflict: Conflict,
        keeping side: LampSyncConflict.Side,
        library: LampLibrary
    ) async {
        do {
            let id = conflict.preview.id
            let applied: Bool
            switch conflict.copies {
            case .devotional:
                applied = try await library.resolveWritingConflict(
                    id: id, matching: conflict.copies, keeping: side
                ) != nil
            case .note(let here, let there):
                let note = side == .thisDevice ? here : there
                let edit = LampLibrary.VerseNoteEdit(
                    title: note.title, content: note.content, verseReferences: note.verseReferences,
                    footnotes: note.footnotes, mediaJSON: note.mediaJSON
                )
                if edit.isEmpty {
                    applied = try await library.resolveNoteConflictByDeleting(id: id, matching: conflict.copies)
                } else {
                    applied = try await library.resolveNoteConflict(id: id, matching: conflict.copies, saving: edit) != nil
                }
            }
            errorMessage = applied ? nil : Self.staleConflict
        } catch {
            errorMessage = error.localizedDescription
        }
        await refreshConflicts(library: library)
    }

    /// Stop asking, and leave this Mac's copy as it is.
    func dismiss(_ conflict: Conflict, library: LampLibrary) async {
        do {
            let applied = try await library.discardSyncConflict(id: conflict.preview.id, matching: conflict.copies)
            errorMessage = applied ? nil : Self.staleConflict
        } catch {
            errorMessage = error.localizedDescription
        }
        await refreshConflicts(library: library)
    }

    private func resolveFolderURL() throws -> URL {
        guard let data = defaults.data(forKey: "sync.folderBookmark") else {
            throw LibrarySyncError.folderNotConfigured
        }
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        if stale {
            let refreshed = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(refreshed, forKey: "sync.folderBookmark")
        }
        return url
    }

    private func readPreferenceLedger(from directory: URL) throws -> LampSharedPreferenceLedger? {
        let url = directory.appendingPathComponent(LampPortableBackupLayout.sharedPreferencesPath)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try LampSyncPreferenceState.decode(Data(contentsOf: url))
    }

    /// Say which shared preferences the two devices disagree about.
    ///
    /// Not an error: the sync carries everything else, and neither value is
    /// published or overwritten. It stays disputed until the two devices are
    /// given the same value, so it has to be visible or it will sit there.
    private func reportDisputedPreferences(_ merge: LampSharedPreferenceLedger.Merge) {
        guard !merge.disputed.isEmpty else { return }
        let names = merge.disputed.joined(separator: ", ")
        statusMessage = "Left as they are, changed on both devices: \(names)"
        print("[SharedPreferences] disputed, published by neither: \(names)")
    }

    private func mergePreferenceLedger(
        remote: LampSharedPreferenceLedger?,
        source: String,
        targetDefaults: UserDefaults? = nil,
        storedIn domainName: String? = Bundle.main.bundleIdentifier
    ) throws -> LampSharedPreferenceLedger.Merge {
        let targetDefaults = targetDefaults ?? defaults
        let local = try LampSharedPreferenceLedger.explicitValues(
            from: targetDefaults,
            storedIn: domainName
        )
        let merged = try LampSharedPreferenceLedger.merge(
            local: local,
            base: cachedPreferenceLedger(for: source),
            remote: remote
        )
        // A disputed field is left out, so this Mac keeps what its user
        // set rather than having it replaced by the other device's value.
        try merged.applicable.apply(to: targetDefaults)
        return merged
    }

    private static let preferenceLedgerStateKey = "sync.sharedPreferences.bases"

    private func cachedPreferenceLedger(for source: String) -> LampSharedPreferenceLedger? {
        LampSyncPreferenceState.cached(
            for: source, in: defaults, key: Self.preferenceLedgerStateKey
        )
    }

    private func rememberPreferenceLedger(
        _ ledger: LampSharedPreferenceLedger,
        source: String
    ) throws {
        try LampSyncPreferenceState.remember(
            ledger, for: source, in: defaults, key: Self.preferenceLedgerStateKey
        )
    }
}

// MARK: - Design B

extension LibrarySyncController {
    /// Moves this library to the per-file layout, then syncs it.
    ///
    /// Only ever from a deliberate press. The archive the last pass read is
    /// what it plans from, so nothing is downloaded again, and an archive
    /// holding an entry the move cannot place stops it *before* anything is
    /// written — with the paths named, so the reason is legible rather than a
    /// refusal halfway through.
    @discardableResult
    func move(library: LampLibrary) async -> Bool {
        guard let offer = moveOffer, let imported = judgedArchiveRevision,
              !isSyncing, !passGate
        else { return false }
        // A move runs its own pass, not through `sync(library:)`, so the
        // offloads that come after a pass do not run after it. Any the reader
        // has asked for get a pass of their own once the move is done.
        //
        // Only that. A pass asked for while the move ran — turning workspace
        // sync on, say — waits for the next one: chasing it from here met a
        // server that has not yet shown the moved library, and a refusal
        // whose own error it would replace, three review rounds running, for
        // a one-time move (`decisions/0024`).
        defer {
            passAfterMove = Task { [weak self] in
                guard let self,
                      await !LampWorkspaceSync.requestedOffloads(inLibraryAt: library.rootURL).isEmpty
                else { return }
                _ = await self.sync(library: library)
            }
        }
        passGate = true
        isSyncing = true
        errorMessage = nil
        defer {
            isSyncing = false
            releasePassGate()
        }

        let destination = self.destination
        // Set once the library has moved and only its first pass is left.
        var firstPass: (work: LocalWork?, destination: Int)?
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("lamp-move-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: workspace) }

            // Whichever provider this library is on. The folder keeps its
            // security scope for as long as its store is alive, which is
            // until this move and the pass after it have finished.
            let made: any LampSyncRemoteStore
            let source: String
            var account = ""
            let generation = destinationGeneration
            let preferenceSource: String
            var folderScope: URL?
            // On WebDAV the first bundle is written where the archive is, so
            // the archive is kept first. A folder's old tree stays as it is.
            var keepsTheArchive = false
            switch provider {
            case .webDAV:
                let (url, signedInAs, credentials) = try webDAVConnection()
                account = signedInAs
                made = makeWebDAVStore(url, credentials)
                source = LampSyncFileRecords.webDAVSource(url)
                preferenceSource = "webdav:\(url.absoluteString)"
                keepsTheArchive = true
            case .folder:
                let folder = try resolveFolderURL()
                if folder.startAccessingSecurityScopedResource() { folderScope = folder }
                made = makeFolderStore(folder)
                source = LampSyncFileRecords.folderSource(folder)
                preferenceSource = "folder:\(folder.standardizedFileURL.path)"
            case .off:
                throw LibrarySyncError.providerNotConfigured
            }
            defer { folderScope?.stopAccessingSecurityScopedResource() }

            // As every pass is: sync locked to the server sources went to is
            // not moved anywhere else, nor as anyone else.
            try admitPass(at: source, as: account)
            let store = try await sending(to: destination) {
                try await LampSyncLibraryPass.requiringItsFolder(made, at: source, of: library)
            }
            try checkStillPointed(at: destination)

            switch offer {
            case .migrate:
                statusMessage = "Reading the library one more time…"
                let body = keepsTheArchive ? LampSyncScratchFile.url() : nil
                defer { if let body { try? fileManager.removeItem(at: body) } }
                let archive = try await sending(to: destination) {
                    try await self.archiveToMove(from: store, importedRevision: imported, keepingBodyAt: body)
                }
                try checkStillPointed(at: destination)

                // Named before anything is written, so the reason is legible
                // rather than a refusal halfway through.
                let unplaceable = LampSyncLibraryMigration.unplaceableEntries(in: archive)
                guard unplaceable.isEmpty else {
                    errorMessage = "Sync cannot place these, so the library was left as it is: "
                        + unplaceable.prefix(5).joined(separator: ", ")
                    return false
                }

                if let body {
                    statusMessage = "Keeping the old library on the server…"
                    try await sending(to: destination) { try await self.keepOldLibrary(at: body, in: store) }
                }
                try checkStillPointed(at: destination)
                statusMessage = "Moving the library…"
                _ = try await sending(to: destination) {
                    try await LampSyncLibraryMigration.migrate(in: store, imported: archive, revision: imported)
                }
            case .join:
                // Only another device kept this library, and its files are
                // already one per module: the Mac's migration refuses it, as
                // it must. Joining claims the bundle path, carrying the
                // phone's settings into the first bundle, written only over
                // the archive as read; the pass below adopts the files. A
                // library the Mac kept is refused here too, writing nothing.
                statusMessage = "Joining the library…"
                _ = try await sending(to: destination) {
                    try await LampSyncSettingsStore.migratePhoneLibrary(in: store)
                }
            }

            moveOffer = nil
            judgedArchiveRevision = nil
            if destination == self.destination { statusMessage = "Moved. Checking every file once…" }
            let work = await localWork(library: library)
            firstPass = (work, destination)
            try await runBundlePass(
                library: library,
                store: store,
                source: source, account: account, generation: generation, destination: destination,
                preferenceSource: preferenceSource,
                workspace: workspace
            )
            settle(work, finished: true, destination: destination)
            quietTheRemoteCheck()
            return true
        } catch {
            // Moved, and only the pass after it failed. It is owed, once the
            // server has had time to show what the move wrote.
            if let firstPass {
                settle(firstPass.work, finished: false, destination: firstPass.destination)
                quietTheRemoteCheck()
            }
            print("[LibrarySync] move failed: \(error)")
            if destination == self.destination { errorMessage = LampSyncErrorText.sentence(for: error) }
            return false
        }
    }

    /// Reads the library to move, now that someone has asked for it.
    ///
    /// Read rather than remembered, so no archive is held between passes. On
    /// WebDAV it must still be the archive the offer was judged from: one
    /// another device wrote since is not the one the reader was offered, and
    /// the move would keep and replace it unseen. Its bytes are left at
    /// `keepingBodyAt`, for `keepOldLibrary`.
    private func archiveToMove(
        from store: any LampSyncRemoteStore,
        importedRevision: String?,
        keepingBodyAt kept: URL? = nil
    ) async throws -> LampSyncArchive {
        if case .folder = provider {
            // A folder's files are left where they are by the move, so
            // anything added since is adopted by the next pass rather than
            // lost. Nothing to condition on, and nothing at risk.
            return try await LampSyncFolderPublisher.capture(
                from: try resolveFolderURL(), fileManager: fileManager
            )
        }
        let scratch = kept ?? LampSyncScratchFile.url()
        defer { if kept == nil { try? fileManager.removeItem(at: scratch) } }
        // Streamed to disk: the archive is the whole library.
        guard let body = try await store.read(path: LampSyncLayout.archivePath, into: scratch) else {
            throw LibrarySyncError.archiveUnreadable
        }
        guard importedRevision == nil || LampSyncConditionalWrite.namesSameRevision(
            body.revision, importedRevision
        ) else {
            throw LibrarySyncError.libraryMovedOn
        }
        return try LampSyncArchiveRemote.decode(LampSyncRemoteFile(
            data: Data(contentsOf: body.url, options: .alwaysMapped), revision: body.revision
        )).archive
    }

    /// Where the move keeps the archive it replaces: at the root, where no
    /// listing a pass makes looks, named by its bytes so a move run again
    /// keeps one copy.
    static func keptArchivePath(digest: String) -> String {
        "lamp-bible-before-move-\(digest.filter(\.isHexDigit).prefix(16)).lampsync"
    }

    /// Keeps the archive on the server before the first bundle replaces it.
    ///
    /// The move publishes this Mac's library, and core's migration carries
    /// only the settings and ledgers into the bundle: whatever lived only in
    /// the archive — another Mac's work this one never had — would otherwise
    /// go. Kept, not brought across: Lamp imports no archive any more, so it
    /// is there to be recovered from, by hand or by a later importer.
    ///
    /// Written only where absent. A refusal is not proof it is kept: a copy
    /// cut short by an earlier attempt is refused too, and some servers
    /// refuse every conditional write. So what is there is read back, and
    /// the move goes on only when it is these bytes. Anything else stops the
    /// move before anything is replaced.
    private func keepOldLibrary(at body: URL, in store: any LampSyncRemoteStore) async throws {
        let digest = try LampSyncContentRevision.digest(forFileAt: body)
        let path = Self.keptArchivePath(digest: digest)
        do {
            _ = try await store.write(fileAt: body, to: path, condition: .ifAbsent)
        } catch let error where LampSyncConditionalWrite.isRefusal(error) {
            let kept = try await LampSyncScratchFile.with { scratch -> String? in
                guard let copy = try await store.read(path: path, into: scratch) else { return nil }
                return try LampSyncContentRevision.digest(forFileAt: copy.url)
            }
            // Nothing there: a server refusing every conditional write.
            guard let kept else { throw LibrarySyncError.oldLibraryRefused }
            guard kept == digest else { throw LibrarySyncError.oldLibraryNotKept(path) }
            Self.log.info("The old library was already kept on the server")
        }
    }

    /// Syncs a library that has moved to the per-file layout, or says that it
    /// has not.
    ///
    /// A library still in the old shape is no longer synced the old way. It
    /// is reported and offered the move instead, because carrying two sync
    /// designs is what made the differences between them hard to see, and
    /// because a library half in each is the one state nobody can reason
    /// about.
    ///
    /// Reading the layout can write: a library in the last format is moved to
    /// this one by whoever reads it. So the whole of it asks through
    /// `sending`, of a folder that has to be there if it ever was.
    private func sync(
        library: LampLibrary,
        store made: any LampSyncRemoteStore,
        source: String,
        account: String,
        preferenceSource: String,
        workspace: URL
    ) async throws {
        let generation = destinationGeneration
        let destination = self.destination
        // Trying counts as using the server, and the next line can already
        // fail to reach it.
        try await library.beganPass(at: source, account: account)
        let store = try await sending(to: destination) {
            try await LampSyncLibraryPass.requiringItsFolder(made, at: source, of: library)
        }
        func layoutIsPerFile() async throws -> Bool {
            if case .perFile = try await LampSyncLibraryLayout.of(store) { true } else { false }
        }
        var hasMoved = try await sending(to: destination) { try await layoutIsPerFile() }
        var judged: (offer: LampSyncMoveOffer, revision: String?)?
        if !hasMoved {
            // Still the old shape. Whose library it is is decided once per
            // archive, not on every pass, and one HEAD says whether it is
            // still the one decided on. Decided again when it is not —
            // another server, or another device's archive where the judged
            // one was — and always where nothing is there, a folder's tree,
            // whose judging is a listing. Otherwise an offer refused there
            // stayed on offer for ever.
            let revision = try await sending(to: destination) {
                (try? await store.revision(path: LampSyncFolderLayout.bundlePath)) ?? nil
            }
            try checkStillPointed(at: destination)
            if moveOffer == nil || revision == nil || judgedArchiveRevision != .some(revision) {
                statusMessage = "Reading the library…"
                // Core's judgement, from the archive's start or the folder's
                // listing, as Join's claim judges it. A folder judged as if
                // its tree were an archive read a phone's notes as the Mac's.
                switch try await sending(to: destination, {
                    try await LampSyncSettingsStore.earlierLibrary(in: store)
                }) {
                case .phone: judged = (.join, revision)
                case .mac: judged = (.migrate, revision)
                // Another device moved the library since the layout was read.
                case nil:
                    hasMoved = try await sending(to: destination) { try await layoutIsPerFile() }
                }
            }
        }
        if hasMoved {
            moveOffer = nil
            judgedArchiveRevision = nil
            try await runBundlePass(
                library: library,
                store: store,
                source: source, account: account, generation: generation, destination: destination,
                preferenceSource: preferenceSource,
                workspace: workspace
            )
            return
        }

        // Not where sync has been pointed elsewhere meanwhile.
        if let judged, destination == self.destination {
            moveOffer = judged.offer
            judgedArchiveRevision = .some(judged.revision)
        }
        throw LibrarySyncError.notMovedYet
    }

    /// Looking up the host can block for seconds when the network is down.
    static func deviceNameForPass(
        lookup: @escaping @Sendable () -> String? = { Host.current().localizedName }
    ) async -> String {
        await Task.detached { lookup() ?? "Mac" }.value
    }

    /// One pass over a library that has moved to the per-file layout.
    private func runBundlePass(
        library: LampLibrary,
        store: any LampSyncRemoteStore,
        source: String,
        account: String,
        generation: Int,
        destination: Int,
        preferenceSource: String,
        workspace: URL
    ) async throws {
        try checkStillPointed(at: destination)
        // Read here, where every pass — an ordinary one, or the one a Move or
        // Join runs — starts: read earlier, a change made before accepting
        // a Move would not reach the pass that followed it.
        syncsWorkspaceFilesThisPass = syncsWorkspaceFiles
        statusMessage = "Syncing…"
        tookInLastPass = []
        let attemptDay = checkDay
        let key = attemptKey(source, account)
        let pending = defaults.object(forKey: key) != nil
        if syncsWorkspaceFilesThisPass && pending { markAttempt(key, day: attemptDay) }
        let root = library.rootURL
        let fileManager = self.fileManager
        let deviceName = await Self.deviceNameForPass()
        let before = await AdoptionSnapshot(library)
        let foldsBefore = await library.highlightSetFoldCount
        // A pass that fails can have written or removed decks by then, and
        // the result of one that doesn't leaves out some it removed. Every
        // file placed, replaced or removed moves their folder's date.
        let decksFolder = LampPresentationDeckStore(rootURL: root).decksDirectoryURL.path
        let decksDate = { (try? fileManager.attributesOfItem(atPath: decksFolder))?[.modificationDate] as? Date }
        let decksBefore = decksDate()
        defer {
            if decksDate() != decksBefore { decksMayHaveChanged() }
            NotificationCenter.default.post(name: .lampSyncPassEnded, object: library)
        }
        let unmovedBefore = Set(unmovedFolders.values)
        await UnrecordedDocumentSaves.shared.retryAll()
        let pass = LampSyncLibraryPass(
            library: library, store: store, source: source, preferenceSource: preferenceSource,
            workspace: workspace, defaults: defaults,
            // The app's own: its settings are kept in its bundle's domain.
            defaultsDomain: Bundle.main.bundleIdentifier,
            readingState: readingState, fileManager: fileManager,
            deviceName: deviceName, syncsWorkspaceFiles: syncsWorkspaceFilesThisPass,
            adoptsEditableModules: true,
            openWritings: { WritingActivity.inUse() }, knownOpenWritings: { WritingActivity.known },
            openNotes: { LampSyncOpenNotes(verses: OpenNoteEditors.verses) },
            workspaceAccount: account, trash: trash,
            digests: digestCache(forLibraryAt: root),
            seedHighlightModuleIDs: defaults.dictionary(forKey: Self.iOSHighlightModuleIDsBySetKey) as? [String: String] ?? [:],
            log: passLog,
            // A record of an upload lost to a quit reads, next pass, as
            // someone else's copy, so quitting waits for the records.
            holdWhileSavingRecords: .init(
                begin: { LampPendingWrites.shared.beginLasting() },
                end: { LampPendingWrites.shared.endLasting() }
            ),
            afterRemovingDecks: {
                LampPresentationDeckSync.pruneAssetsAfterRemovingDecks(in: root, fileManager: fileManager)
            },
            checkedWorkspaces: { [weak self] gate in
                guard let self, gate.finishedTheDay, generation == destinationGeneration else { return }
                // A day can end with nothing tried, and says nothing then of
                // a folder that is still in its place.
                unmovedFolders.merge(gate.unmoved.mapValues(DeletedWritingFolders.failure)) { _, now in now }
                for folder in gate.moved { unmovedFolders[folder] = nil }
            },
            observe: { [weak self] in self?.pendingObservation = ServerObservation($0, account: account) }
        )
        let result: LampSyncLibraryPass.Result
        do {
            result = try await sending(to: destination) { try await pass.run() }
        } catch {
            await recoverAdoption(before, library: library)
            // Folds and rescues can commit before a later transfer fails.
            if await library.highlightSetFoldCount != foldsBefore { libraryChanges &+= 1 }
            await readRescueNotices(library: library)
            // Nothing tries a folder again that day, so no later pass says it.
            let unmoved = unmovedFolders.sorted { $0.key < $1.key }.map(\.value)
            let now = Self.newestFirst(failures.filter { !unmovedBefore.contains($0) } + unmoved, after: failures)
            if now != failures { failures = now }
            throw error
        }
        remember(result.keptDecks, library: library)
        passOwesAnother = result.needsAnotherPass
        // Cancellation after commit returns no inventory. Keep the last
        // complete check, including across a cancelled retry.
        if syncsWorkspaceFilesThisPass, let inventory = result.workspaceInventory {
            let report = DeletedWritingFolders(
                inventory: inventory, gate: result.workspaceGate,
                inStep: result.broughtDown + result.outcome.alreadyInStep
            )
            // Keep the grant separate from the pending attempt. Even a
            // download without a revision, repeated on every pass, can
            // reopen the day only once, including across a relaunch.
            let reopened = key + ".reopened"
            if !report.needsDailyCheck {
                if pending { defaults.removeObject(forKey: key) }
            } else if report.retryAfterPass,
                      (defaults.object(forKey: reopened) as? NSNumber)?.int64Value != attemptDay {
                markAttempt(reopened, day: attemptDay)
                markAttempt(key, day: -1)
            } else {
                markAttempt(key, day: attemptDay)
            }
            if generation == destinationGeneration {
                unmovedFolders = unmovedFolders.filter { report.mayBeLeft($0.key) }
            }
        }
        if !result.rescued.isEmpty { await readRescueNotices(library: library) }
        if let merge = result.preferences, destination == self.destination {
            reportDisputedPreferences(merge)
        }
        // What the other device knew about where its books were left. Taken
        // from the bundle as written rather than by reading it back, and
        // joined rather than replacing, so a book read on both since the last
        // pass keeps the later of the two positions and the union of the
        // bookmarks.
        if let written = result.outcome.written?.bundle,
           let incoming = LampSyncBundleLedgers.bookReading(in: written),
           readingState.merge(incoming) {
            // A bookmark set or cleared elsewhere has to appear in a book
            // that is open now; a position is read when a book next opens.
            NotificationCenter.default.post(name: .lampBookReadingStateChanged, object: nil)
        }
        // Read only to ask whether a pass has ever finished, so it is written
        // once: written at every pass, it woke every view in the app that
        // reads a setting, the writing editor among them, as each pass
        // following an autosave ended (see `LampSyncBundleSettings.remember`).
        if defaults.object(forKey: "sync.lastCompleted") == nil {
            defaults.set(Date(), forKey: "sync.lastCompleted")
        }
        let isStillPointed = destination == self.destination
        if isStillPointed {
            missingFiles = result.outcome.missing
            reachedLibrary = true
            waitingWritings = LampWritingPictureFault.waitingLines(result.heldWritings)
            lateCopies = result.lateCopies
        }
        report(result, before: before, saying: isStillPointed)
    }


    /// What the pass did, in one line, and what it could not do.
    ///
    /// A gap is not a failure: the pass carried everything else, and saying
    /// nothing would leave someone believing a file is on the server when it
    /// is not. Where sync has been pointed elsewhere since, only what changed
    /// in this library is taken in, and nothing is said of the server.
    private func report(_ result: LampSyncLibraryPass.Result, before: AdoptionSnapshot, saying: Bool) {
        let outcome = result.outcome
        let gaps = result.gaps
        let skippedHighlightSets = result.skippedHighlightSets
        let skippedItems = result.skippedItems
        // Named, not just counted. "sent 1" cannot be chased: working out
        // afterwards which file it was has cost real time more than once,
        // and the outcome has carried the paths all along.
        func listed(_ paths: [String], _ verb: String) -> String {
            let names = paths.prefix(3).map { LampPath.components($0).last ?? $0 }
            let rest = paths.count - names.count
            return "\(verb) \(paths.count): \(names.joined(separator: ", "))"
                + (rest > 0 ? " and \(rest) more" : "")
        }

        var parts = ["Synced \(Date().formatted(date: .abbreviated, time: .shortened))"]
        let down = result.broughtDown
        tookInLastPass = down
        let folds = result.foldedHighlightSets
        let bringsMore = outcome.heldMerges.contains { heldMerges[$0.key] != $0.value }
        if saying { heldMerges = outcome.heldMerges }
        if !down.isEmpty || bringsMore || !outcome.deletedLocally.isEmpty || !folds.isEmpty
            || !result.removed.isEmpty || !result.removedByFailedPasses.isEmpty {
            // A fold brings nothing down, but it retires a set ID the
            // reader holds and needs to remove a mark. Nor does an item
            // deleted on another device, which an open screen still shows.
            libraryChanges &+= 1
        }
        if !folds.isEmpty {
            parts.append("merged \(folds.count) duplicate highlight \(folds.count == 1 ? "set" : "sets")")
        }
        parts += recordAdoption(result.adoption, before: before)
        if !skippedItems.isEmpty {
            let titles = skippedItems.map { $0.title.isEmpty ? "Untitled" : $0.title }
            parts.append("skipped \(titles.count) held by another module: " + titles.joined(separator: ", "))
        }
        if !down.isEmpty {
            parts.append(listed(down.sorted(), "brought down"))
        }
        if !outcome.uploaded.isEmpty {
            parts.append(listed(outcome.uploaded.sorted(), "sent"))
        }
        // Deleting something of theirs is the last thing a pass should do
        // quietly. Without this a pass that removed a highlight set reads
        // exactly like one that did nothing — which is also what made the
        // first paired test of it inconclusive.
        if !outcome.deletedLocally.isEmpty {
            parts.append(listed(outcome.deletedLocally.sorted(), "deleted here"))
        }
        if !gaps.isEmpty {
            parts.append(
                "\(gaps.count) not sent: \(gaps.prefix(3).map(\.path).joined(separator: ", "))"
            )
        }
        if !skippedHighlightSets.isEmpty {
            parts.append(
                "waiting on the server for: \(skippedHighlightSets.joined(separator: ", "))"
            )
        }
        // A folder that couldn't go to the Trash isn't tried again until
        // tomorrow, so it is no failure of the pass, and starts no other.
        if saying {
            let unmoved = unmovedFolders.sorted { $0.key < $1.key }.map(\.value)
            let failures = Self.newestFirst(outcome.failures + unmoved, after: failures)
            if failures != self.failures { self.failures = failures }
            if !failures.isEmpty { parts.append(Self.summary(of: failures)) }
            statusMessage = parts.joined(separator: " — ")
        }
        // Said in the log rather than the status line: it is a fault in the
        // app, not something the reader did or can mend, and it means this
        // pass fetched a file it had fetched before. The phone did it to
        // every reading plan for months without a word anywhere.
        // (`LampSyncUnclaimedInstalls`.)
        //
        // Through `Self.log` and not `print`, for the reason the logger's own
        // comment gives: an installed app launched from Finder has nowhere
        // for stdout to go, so these two reports — the only warning anything
        // gives for this fault — reached nobody. Two days of the unified log
        // held not one of them while a library was fetching 43 revision
        // members again on every pass.
        //
        // The count and the folders are public and the paths are not: a
        // member's path carries names the reader chose — a context file is
        // titled whatever the book is called — and the unified log is what a
        // sysdiagnose collects and a person sends on. The count is what says
        // whether this is happening and whether it stopped, which is all the
        // two-pass check needs.
        if !outcome.fetchedAgain.isEmpty {
            let count = outcome.fetchedAgain.count
            let folders = LampSyncDiagnostics.folders(named: outcome.fetchedAgain)
            let paths = outcome.fetchedAgain.sorted().joined(separator: ", ")
            Self.log.warning(
                """
                Fetched again, so something here holds these without saying so: \
                \(count, privacy: .public) under \(folders, privacy: .public) \
                — \(paths, privacy: .private)
                """
            )
        }
        // The same fault from the other end, and the end somebody notices:
        // a thing deleted on another device that this one will not delete,
        // because as far as the plan can tell it has nothing to delete.
        if !outcome.deletionsNotCarriedOut.isEmpty {
            let count = outcome.deletionsNotCarriedOut.count
            let folders = LampSyncDiagnostics.folders(named: outcome.deletionsNotCarriedOut)
            let paths = outcome.deletionsNotCarriedOut.sorted().joined(separator: ", ")
            Self.log.warning(
                """
                Deleted elsewhere but not here, so something here holds these \
                without saying so: \(count, privacy: .public) under \
                \(folders, privacy: .public) — \(paths, privacy: .private)
                """
            )
        }
    }
}


private extension LampSyncContentKind {
    var kind: LampModuleKind {
        switch self {
        case .translations: .translation
        case .dictionaries: .dictionary
        case .commentaries: .commentary
        case .books: .book
        case .devotionals: .devotional
        case .notes: .notes
        case .plans: .plan
        case .highlights: .highlights
        case .quizzes: .quiz
        }
    }
}

private struct IOSWebDAVImportCandidate {
    let filename: String
    let remotePath: String
    let moduleID: String
    let data: Data
    let syncIdentity: String
    let isJSON: Bool
    let superseded: Bool
    let remoteSetID: String?
}

private struct IOSWebDAVExportFile {
    let remotePath: String
    let data: Data
    let condition: LampSyncWriteCondition

    func baseRevision() throws -> String? {
        switch condition {
        case .ifAbsent: nil
        case .ifRevision(let revision): revision
        case .unconditional: throw LibrarySyncError.missingRemoteRevision(remotePath)
        }
    }
}

private struct IOSWebDAVExportBatch {
    let files: [IOSWebDAVExportFile]
    let highlightModuleIDsBySet: [String: String]
}

private struct IOSWebDAVImportSummary {
    var studyEntries = 0
    var devotionals = 0
    var modules = 0
    var failures: [String] = []
    var writeConditions: [String: LampSyncWriteCondition] = [:]
    var highlightModuleIDsBySet: [String: String]?

    var personalItemCount: Int { studyEntries + devotionals }
    var downloadedCount: Int { personalItemCount + modules }

    mutating func merge(_ other: IOSWebDAVImportSummary) {
        studyEntries += other.studyEntries
        devotionals += other.devotionals
        modules += other.modules
        failures.append(contentsOf: other.failures)
        writeConditions.merge(other.writeConditions) { _, newer in newer }
        if let mapping = other.highlightModuleIDsBySet {
            highlightModuleIDsBySet = mapping
        }
    }

    func writeCondition(for path: String) throws -> LampSyncWriteCondition {
        let condition = writeConditions[path] ?? .ifAbsent
        guard condition != .unconditional else {
            throw LibrarySyncError.missingRemoteRevision(path)
        }
        return condition
    }
}

private enum AutomaticSyncError: Error {
    case failed
}


/// The WebDAV password, as the controller reaches it.
///
/// The keychain in the app. A test hands in its own, so no test reaches the
/// owner's stored password — and `LibrarySyncController.init` takes this with
/// no default, so leaving it out does not compile.
struct SyncPasswords: Sendable {
    /// A password and the server it was typed for (`LampSyncAccount.server(at:)`), kept and
    /// read together so that neither can be mistaken for another's. Nil for
    /// one kept before Lamp noted servers.
    struct Kept: Equatable, Sendable {
        var password: String
        var server: String?
    }

    enum Stored: Equatable, Sendable {
        case notSet
        case kept(server: String?)
    }

    /// The stored password, "" where none is, throwing where one may be stored
    /// and could not be read.
    var read: @Sendable () throws -> Kept
    /// The stored password, nil where none is or it could not be read.
    var peek: @Sendable () -> Kept?
    /// Stores a password for a server, both or neither; "" removes it.
    var set: @Sendable (String, String?) throws -> Void
    /// Whether one is stored and for which server, asked without reading it:
    /// `notSet` only when there is none, nil when the keychain will not say.
    /// Call it away from the main actor.
    var stored: @Sendable () -> Stored?

    static let keychain = SyncPasswords(
        read: { try SyncSecretStore.readPassword() },
        peek: { SyncSecretStore.password },
        set: { try SyncSecretStore.setPassword($0, for: $1) },
        stored: { SyncSecretStore.stored }
    )
}

private enum SyncSecretStore {
    private static let service = "com.neus.Lamp-Bible.macOS.sync"
    private static let account = "webdav-password"

    /// Whether the item is there, asked of its attributes alone and with
    /// no prompt allowed: a settings pane opening must neither ask for the
    /// keychain nor wait on one. Reading the password itself could do both,
    /// and a refused read looked the same as no password (Codex review).
    /// Nil when the keychain will not say, locked or refused.
    static var stored: SyncPasswords.Stored? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess: return .kept(server: server(of: result))
        case errSecItemNotFound: return .notSet
        default: return nil
        }
    }

    /// The server the item names. Kept in the item, so that a password and
    /// whose it is are written in one step.
    private static func server(of item: CFTypeRef?) -> String? {
        ((item as? [String: Any])?[kSecAttrGeneric as String] as? Data)
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func kept(_ item: CFTypeRef?) -> SyncPasswords.Kept? {
        guard let data = (item as? [String: Any])?[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8) else { return nil }
        return SyncPasswords.Kept(password: password, server: server(of: item))
    }

    static var password: SyncPasswords.Kept? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return kept(result)
    }

    /// The stored password, "" where none is stored, and an error where one
    /// may be stored but could not be read — a locked keychain, a denied
    /// prompt. `password` answers nil for both.
    static func readPassword() throws -> SyncPasswords.Kept {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return SyncPasswords.Kept(password: "", server: nil) }
        guard status == errSecSuccess, let kept = kept(result)
        else { throw LibrarySyncError.passwordNotRead(status) }
        return kept
    }

    static func setPassword(_ password: String, for server: String?) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard !password.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw LibrarySyncError.passwordNotRemoved(status)
            }
            return
        }
        // In place, so that the last password stays where the new one can't be stored.
        let value = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrGeneric as String: Data((server ?? "").utf8),
        ]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil)
        }
        // Not `providerNotConfigured`, which told someone who had just chosen a
        // provider and typed their password to go and choose a provider.
        guard status == errSecSuccess else {
            throw LibrarySyncError.passwordNotStored(status)
        }
    }
}
