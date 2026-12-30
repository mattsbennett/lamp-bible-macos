import Combine
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

extension OpenReaderChats {
    /// The chats that went in one delete, all let go of by then.
    static let deleted = PassthroughSubject<Set<UUID>, Never>()
    static let renamed = PassthroughSubject<(UUID, String), Never>()

    /// Notifications and older conversations leave the Reader where it is.
    static func open(
        _ id: UUID, reading: LampAgentRemoteReading?, tabs: inout ReaderTabCollection,
        reader: ReaderWorkspace, pane: StudyPaneState, model: LibraryModel,
        leave: (UUID) -> Void, select: (LibrarySection) -> Void
    ) {
        resume(id, in: &tabs, root: model.library.rootURL, listed: true, leave: leave)
        guard tabs.selectedTab?.chatID == id else { return }
        if let reading, let reference = reading.verse ?? reading.chapter {
            let translation = reading.translationID.flatMap {
                LampTranslationID.held($0, among: model.installedTranslationIDs)
            } ?? reader.selectedTranslationID ?? model.selectedTranslationID
            let parts = LampBibleReferenceFormatter.components(of: reference)
            if let translation {
                reader.openHistoryLocation(ReaderLocation(
                    translationID: translation, bookNumber: parts.book,
                    chapterNumber: parts.chapter, verseReference: reading.verse
                ))
            }
        }
        tabs.updateSelected(location: reader.currentLocation)
        select(.reader)
        pane.column = .chat
        pane.record(in: &tabs)
    }

    static func isDeleting(_ id: String) -> Bool {
        UUID(uuidString: id).map(deleting.contains) == true
    }

    /// Closes the chat pane of every tab on a deleted chat, and has the tabs
    /// forget it.
    static func close(_ gone: Set<UUID>, in tabs: inout ReaderTabCollection, of pool: ReaderTabPool) {
        for tab in tabs.tabs where tab.chatID.map(gone.contains) == true {
            pool.studyPane(for: tab.id)?.closeChat()
        }
        tabs.forgetChats(gone)
    }

    /// The chats a delete left where they were.
    struct NotDeleted {
        fileprivate(set) var busy: Set<UUID> = []
        /// Used after they were chosen.
        fileprivate(set) var used: Set<UUID> = []
        /// Those whose last use couldn't be read.
        fileprivate(set) var unreadable: Set<UUID> = []
        /// Not kept: these had gone already.
        fileprivate(set) var missing: Set<UUID> = []
        /// Why each of the others couldn't be moved.
        fileprivate(set) var failed: [UUID: String] = [:]

        var ids: Set<UUID> { busy.union(used).union(unreadable).union(failed.keys) }
    }

    nonisolated static let moveToTrash: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }

    private enum Outcome {
        case moved, missing, used, unreadable, failed(String)
    }

    /// Moves chats to the Trash, each only as it was when it was chosen: one
    /// whose folder has another date for its last use than its row had is
    /// kept. So is one that is busy, already being deleted, can't be read or
    /// won't move. One that has gone already is passed over. All that go are
    /// let go of and then announced together, so a list of chats is read again
    /// once however many there are.
    ///
    /// No question can come between a chat's check and its move. From
    /// `deleting` on, no turn begins in it, from a pane or a device; one begun
    /// before makes it busy; and nothing is awaited between the two.
    static func delete(
        _ chosen: [ListedReaderChat], root: URL, trash: @Sendable @escaping (URL) throws -> Void = moveToTrash
    ) async -> NotDeleted {
        var left = NotDeleted()
        var going: [UUID: (workspace: URL, lastUse: Date?)] = [:]
        for chat in chosen {
            let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: chat.id)
            if !KeptAgentChats.isBusy(in: workspace), deleting.insert(chat.id).inserted {
                going[chat.id] = (workspace, chat.lastUse)
            } else {
                left.busy.insert(chat.id)
            }
        }
        defer { deleting.subtract(going.keys) }
        let outcomes = await Task.detached { [going] in
            var outcomes: [UUID: Outcome] = [:]
            for (id, chat) in going {
                switch AgentRemoteHost.lastUse(ofReaderChat: id, root: root) {
                case .missing: outcomes[id] = .missing
                case .unreadable: outcomes[id] = .unreadable
                case .at(let date) where date != chat.lastUse: outcomes[id] = .used
                case .at:
                    do {
                        try trash(chat.workspace)
                        outcomes[id] = .moved
                    } catch {
                        outcomes[id] = .failed(error.localizedDescription)
                    }
                }
            }
            return outcomes
        }.value
        var gone: [UUID: URL] = [:]
        for (id, outcome) in outcomes {
            switch outcome {
            case .moved: gone[id] = going[id]?.workspace
            case .missing: left.missing.insert(id)
            case .used: left.used.insert(id)
            case .unreadable: left.unreadable.insert(id)
            case .failed(let reason): left.failed[id] = reason
            }
        }
        for (id, workspace) in gone {
            release(id)
            for provider in AIProviderCLI.allCases {
                KeptAgentChats.release(provider: provider, workspace: workspace)
            }
        }
        if !gone.isEmpty { deleted.send(Set(gone.keys)) }
        return left
    }
}

/// A reader chat, as Chats lists it.
///
/// Selecting and deleting take these and nothing else. A writing's chat lies
/// in one folder with the writing's sources and saved versions, so there is
/// no way to say one there.
struct ListedReaderChat: Identifiable, Equatable, Sendable {
    let id: UUID
    let summary: LampAgentRemoteChatSummary

    init?(_ summary: LampAgentRemoteChatSummary) {
        guard summary.kind == LampAgentRemoteChatSummary.reader, let id = UUID(uuidString: summary.id) else { return nil }
        self.id = id
        self.summary = summary
    }

    var title: String { summary.title }
    var passage: String? { summary.subtitle }
    /// When it was last used, as it was listed: how a chat that is chosen is
    /// told from the same one gone on with since.
    var lastUse: Date? { summary.updatedAt }
}

/// A writing's one chat, whichever providers it was had with, as Chats lists
/// it: by the writing.
struct ListedWritingChat: Equatable, Sendable {
    let writingID: String
    let title: String
    let summary: LampAgentRemoteChatSummary

    /// Whether the writing is the person's own, not an installed module's.
    var isEditable: Bool { summary.acceptsMessages }

    init?(_ summary: LampAgentRemoteChatSummary) {
        guard summary.kind == LampAgentRemoteChatSummary.writing, let writingID = summary.writingID else { return nil }
        self.writingID = writingID
        // The summary's own title is what was first asked.
        title = summary.subtitle ?? summary.title
        self.summary = summary
    }
}

enum ListedChat: Identifiable, Equatable, Sendable {
    case reader(ListedReaderChat)
    case writing(ListedWritingChat)

    /// The two kinds are named apart: a writing may have any id, a reader
    /// chat's included.
    enum ID: Hashable {
        case reader(UUID)
        case writing(LampExactID)
    }

    /// Nil for a kind Chats doesn't list.
    init?(_ summary: LampAgentRemoteChatSummary) {
        if let chat = ListedReaderChat(summary) {
            self = .reader(chat)
        } else if let chat = ListedWritingChat(summary) {
            self = .writing(chat)
        } else {
            return nil
        }
    }

    var id: ID {
        switch self {
        case .reader(let chat): .reader(chat.id)
        case .writing(let chat): .writing(LampExactID(chat.writingID))
        }
    }

    var reader: ListedReaderChat? {
        if case .reader(let chat) = self { chat } else { nil }
    }

    var title: String {
        switch self {
        case .reader(let chat): chat.title
        case .writing(let chat): chat.title
        }
    }

    var summary: LampAgentRemoteChatSummary {
        switch self {
        case .reader(let chat): chat.summary
        case .writing(let chat): chat.summary
        }
    }

    /// Whether a search finds it, by the names its row shows.
    func isFound(by term: String) -> Bool {
        title.localizedStandardContains(term) || reader?.passage?.localizedStandardContains(term) == true
    }
}

/// Which chats are listed.
enum ChatFilter: String, CaseIterable {
    case all, reader, writing

    static let settingKey = "library.chats.filter"

    /// The one last chosen. All where none was, or it isn't one of these.
    static func chosen(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: settingKey).flatMap(Self.init) ?? .all
    }

    var title: String {
        switch self {
        case .all: "All"
        case .reader: "Reader"
        case .writing: "Writing"
        }
    }

    func takes(_ chat: ListedChat) -> Bool {
        switch (self, chat) {
        case (.all, _), (.reader, .reader), (.writing, .writing): true
        case (.reader, .writing), (.writing, .reader): false
        }
    }
}

@MainActor @Observable
final class ChatsList {
    var search = ""
    /// The kinds listed, but for while chats are being selected.
    var filter: ChatFilter {
        didSet { defaults.set(filter.rawValue, forKey: ChatFilter.settingKey) }
    }
    private(set) var chats: [ListedChat]? {
        didSet { forgetChanged() }
    }
    private(set) var revision = 0
    /// The revision `chats` was read at.
    private var loaded: Int?
    /// The chats ticked, those a search hides among them, each with when it was
    /// last used as it was listed then. Nil while chats aren't being selected.
    private var ticked: [UUID: Date?]? {
        didSet { if oldValue == nil, ticked != nil { askedWriting = nil } }
    }
    /// The click on a writing's row that is waiting on the library. Forgotten
    /// as selecting begins, which was asked for later.
    @ObservationIgnored private var askedWriting: UUID?
    private(set) var isDeleting = false
    /// The row a ⇧-click selects from.
    private(set) var lastClicked: UUID?
    /// Chats deleted, and not listed again since. An alert that is up may
    /// still name one.
    private(set) var gone: Set<UUID> = []
    /// Whether the library had read its writings when `chats` was read, and
    /// so whether one that shows no writing chats is right to.
    private var knewWritings = false
    /// What the rows show of the writings, as last read or heard of. Nil
    /// before the first read.
    @ObservationIgnored private var writings: [LampExactID: LampAgentRemoteHosting.Writing]?
    @ObservationIgnored private let defaults: UserDefaults
    private let read: Read

    typealias Read = @Sendable (AgentRemoteHost.ChatSources) -> [LampAgentRemoteChatSummary]

    init(
        defaults: UserDefaults = .standard,
        read: @escaping Read = { AgentRemoteHost.summaries(of: $0).map(\.summary) }
    ) {
        self.defaults = defaults
        self.read = read
        filter = ChatFilter.chosen(in: defaults)
    }

    /// Where a chat was reading, for the Reader to go to. Nil until a chat
    /// that has since gone on is read again: it opens where the Reader is,
    /// not back at the passage before.
    func reading(of chat: ListedReaderChat) -> LampAgentRemoteReading? { isCurrent ? chat.summary.reading : nil }

    /// Whether nothing has happened since `chats` was read that asks for
    /// another read.
    var isCurrent: Bool { loaded == revision }

    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The filter in force: while chats are being selected, only those that
    /// can be are listed.
    var shownFilter: ChatFilter { isSelecting ? .reader : filter }

    var hasReaderChats: Bool { chats?.contains { $0.reader != nil } == true }

    /// The chats shown.
    var matches: [ListedChat]? {
        let term = query, kinds = shownFilter
        return chats?.filter { kinds.takes($0) && (term.isEmpty || $0.isFound(by: term)) }
    }

    /// Of the chats shown, those that can be selected.
    private var readerMatches: [ListedReaderChat] { (matches ?? []).compactMap(\.reader) }

    /// Whether none are shown only because they are still to be read.
    var isWaiting: Bool {
        guard let matches else { return true }
        return matches.isEmpty && !knewWritings && shownFilter != .reader
    }

    /// What there is none of, where not one chat is listed. Nil where there
    /// are chats and the search finds none.
    var missing: ChatFilter? {
        guard let chats, !chats.isEmpty else { return .all }
        return chats.contains(where: shownFilter.takes) ? nil : shownFilter
    }

    func reload() { revision += 1 }

    /// Reads again for a change in one of this library's chats.
    func changed(in workspace: String?, root: URL) {
        let folders = [ReaderChatWorkspaceStore.directory(libraryRootURL: root), LampWritingWorkspace.root(libraryRootURL: root)]
        guard let workspace, folders.contains(where: { workspace.hasPrefix($0.standardizedFileURL.path + "/") }) else { return }
        reload()
    }

    /// Reads again once a writing is made, renamed or deleted, or an installed
    /// one stands in its place. Its words aren't listed, so an autosave, which
    /// publishes every writing, asks for nothing.
    func writingsChanged(_ changed: [LampDevotional]) {
        guard let writings else { return }
        let now = AgentRemoteHost.listed(changed)
        guard now != writings else { return }
        self.writings = now
        reload()
    }

    /// Notes a click on a writing's row, and returns whether it still stands
    /// each time it is asked.
    func askForWriting() -> () -> Bool {
        let mine = UUID()
        askedWriting = mine
        return { self.askedWriting == mine }
    }

    func remove(_ ids: Set<UUID>) {
        gone.formUnion(ids)
        chats?.removeAll { $0.reader.map { ids.contains($0.id) } == true }
        reload()
    }

    /// Asks for the writings only here, and never as a view draws: every
    /// autosave of one publishes them all.
    func load(root: URL, writings: LibraryWritings) async {
        let ticket = revision
        let sources = AgentRemoteHost.ChatSources(root: root, writings: writings.list)
        let knowsWritings = writings.readState != .reading
        self.writings = AgentRemoteHost.listed(writings.list)
        let scan = Task.detached(priority: .userInitiated) { [read] in read(sources).compactMap(ListedChat.init) }
        let rows = await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, revision == ticket else { return }
        chats = rows
        knewWritings = knowsWritings
        loaded = ticket
        // Any delete since would have asked for another read, so one listed
        // here is back from the Trash.
        gone.subtract(rows.compactMap { $0.reader?.id })
    }

    func rename(_ id: UUID, to title: String, root: URL) async throws {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: id)
        let name = try await Task.detached { try ReaderChatWorkspaceStore.rename(in: workspace, to: title) }.value
        OpenReaderChats.renamed.send((id, name))
    }
}

/// Selecting reader chats, and deleting those selected.
extension ChatsList {
    typealias Age = ReaderChatWorkspaceStore.Retention

    /// The ages Settings offers to keep chats for.
    static let ages = Age.allCases.filter { $0.days != nil }

    var isSelecting: Bool { ticked != nil }

    var selection: Set<UUID>? { ticked.map { Set($0.keys) } }

    /// What is both selected and shown, which is all that counts and all that
    /// Delete takes.
    var selected: [ListedReaderChat] { readerMatches.filter(isSelected) }

    func isSelected(_ chat: ListedReaderChat) -> Bool { ticked?.keys.contains(chat.id) == true }

    func startSelecting() {
        if ticked == nil { ticked = [:] }
    }

    func endSelecting() {
        ticked = nil
        lastClicked = nil
    }

    /// Takes a click on a reader chat's row, and says whether it opens the
    /// chat: a plain one does, unless chats are being selected.
    func click(_ id: UUID, holding modifiers: NSEvent.ModifierFlags) -> Bool {
        if modifiers.contains(.shift) {
            selectThrough(id)
        } else if isSelecting || modifiers.contains(.command) {
            toggle(id)
        } else {
            lastClicked = id
            return true
        }
        return false
    }

    func toggle(_ id: UUID) {
        if ticked?.keys.contains(id) == true {
            ticked?.removeValue(forKey: id)
        } else {
            tick(readers.filter { $0.id == id })
        }
        lastClicked = id
    }

    /// Adds the rows from the last one clicked to this one, or this one alone
    /// where that row isn't shown.
    private func selectThrough(_ id: UUID) {
        let rows = readerMatches
        guard let end = rows.firstIndex(where: { $0.id == id }) else { return }
        let start = lastClicked.flatMap { last in rows.firstIndex { $0.id == last } } ?? end
        tick(rows[min(start, end)...max(start, end)])
        lastClicked = id
    }

    /// Adds every reader chat shown, and keeps those a search hides.
    func selectAll() { tick(readerMatches) }

    func selectNone() { ticked = [:] }

    /// The one way a chat is ticked: as it is listed now.
    private func tick(_ chats: some Sequence<ListedReaderChat>) {
        ticked = (ticked ?? [:]).merging(chats.map { ($0.id, $0.lastUse) }) { _, now in now }
    }

    /// The reader chats shown that were last active longer ago than `age`.
    /// One with no date never is.
    func chats(olderThan age: Age, now: Date) -> [ListedReaderChat] {
        readerMatches.filter { $0.summary.updatedAt.map { age.isOver(since: $0, now: now) } == true }
    }

    /// Selects the chats older than `age` in place of any selected. Not while
    /// the list waits to be read again: a chat gone on with since would go by
    /// its old date.
    func select(olderThan age: Age, now: Date) {
        guard isCurrent else { return }
        ticked = [:]
        tick(chats(olderThan: age, now: now))
    }

    /// What Delete on a row asks about: all that is selected if the row is
    /// part of it, and that chat alone if not.
    func deletion(from chat: ListedReaderChat) -> ChatDeletion {
        ChatDeletion(chats: isSelected(chat) ? selected : [chat])
    }

    /// Whether all of the chats a question is about have been deleted, which
    /// leaves nothing to answer.
    func areGone(_ chats: [ListedReaderChat]) -> Bool { gone.isSuperset(of: chats.map(\.id)) }

    enum Deletion: Equatable {
        case done
        /// Some stayed.
        case left(ChatFailure)
        /// Nothing was tried: another delete is under way, and will say how it went.
        case refused
    }

    /// Deletes what an alert asked about, whatever the list has come to show
    /// since. One delete at a time.
    func delete(
        _ asked: ChatDeletion, root: URL, trash: @Sendable @escaping (URL) throws -> Void = OpenReaderChats.moveToTrash
    ) async -> Deletion {
        guard !isDeleting else { return .refused }
        isDeleting = true
        defer { isDeleting = false }
        let chosen = asked.chats.filter { !gone.contains($0.id) }
        let ids = Set(chosen.map(\.id))
        let tookSelected = selection?.isDisjoint(with: ids) == false
        let left = await OpenReaderChats.delete(chosen, root: root, trash: trash)
        // One used since is no longer the chat that was chosen.
        let settled = ids.subtracting(left.ids).union(left.used)
        if tookSelected, let ticked {
            let rest = ticked.filter { !settled.contains($0.key) }
            if rest.isEmpty { endSelecting() } else { self.ticked = rest }
        }
        // Nothing has told the list of these.
        if !left.used.isEmpty || !left.missing.isEmpty { reload() }
        return ChatFailure(left).map(Deletion.left) ?? .done
    }

    private var readers: [ListedReaderChat] { (chats ?? []).compactMap(\.reader) }

    /// Unticks each chat that has left the list or been used since it was
    /// ticked.
    private func forgetChanged() {
        guard let ticked, chats != nil else { return }
        let readers = readers
        let listed = Dictionary(readers.map { ($0.id, $0.lastUse) }) { first, _ in first }
        let same = ticked.filter { listed[$0.key] == .some($0.value) }
        if readers.isEmpty { endSelecting() } else if same.count != ticked.count { self.ticked = same }
    }
}

/// Opens the writing of a chat chosen in Chats, once the library has been
/// asked whether it still holds it: an editor sent to one it doesn't would
/// start an empty new one.
@MainActor
final class ListedWritingOpening {
    /// The choice waiting on the library, until something else is asked for.
    private var asked: UUID?

    /// Something else was asked for, and comes first.
    func forget() { asked = nil }

    /// - Parameters:
    ///   - isWanted: whether Chats is still where the person is.
    ///   - show: shows the writing, as any route to one does.
    /// - Returns: false where the writing has gone, or the library couldn't
    ///   say. An installed copy of the person's own writing isn't it.
    func open(
        _ chat: ListedWritingChat, in model: LibraryModel, isWanted: () -> Bool, show: (WritingDestination) -> Void
    ) async -> Bool {
        let mine = UUID()
        asked = mine
        // An installed module's writing isn't the library's to ask about.
        if chat.isEditable {
            guard await model.listsOwnWriting(chat.writingID) else { return false }
        }
        // As the list stands after that wait.
        let row = model.devotionals.first { $0.isEditable == chat.isEditable && LampExactID.same($0.id, chat.writingID) }
        guard let row else { return false }
        guard asked == mine, isWanted() else { return true }
        asked = nil
        show(WritingDestination(
            id: LampExactID(row.id), module: LampExactID(row.moduleID), showsAssistant: row.isEditable
        ))
        return true
    }
}

/// The chats an alert asks about, fixed as it opens, each as it was chosen.
struct ChatDeletion {
    let chats: [ListedReaderChat]

    var title: String { chats.count == 1 ? "Delete Chat?" : "Delete \(chats.count) Chats?" }
    var message: String {
        chats.count == 1 ? "“\(chats[0].title)” will move to the Trash." : "They will move to the Trash."
    }

    /// A button that asks this.
    static func command(_ count: Int) -> String {
        switch count {
        case 0: "Delete Chats…"
        case 1: "Delete 1 Chat…"
        default: "Delete \(count) Chats…"
        }
    }
}

struct ChatFailure: Equatable {
    let title: String
    let message: String

    init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    /// How many chats stayed, and why. Nil where all went.
    init?(_ left: OpenReaderChats.NotDeleted) {
        let count = left.ids.count
        guard count > 0 else { return nil }
        var reasons: [String] = []
        switch left.busy.count {
        case 0: break
        case 1: reasons.append("1 chat is busy. Wait for it to finish before deleting it.")
        case let busy: reasons.append("\(busy) chats are busy. Wait for them to finish before deleting them.")
        }
        switch left.used.count {
        case 0: break
        case 1: reasons.append("1 chat was kept, because it was used after you chose it.")
        case let used: reasons.append("\(used) chats were kept, because they were used after you chose them.")
        }
        switch left.unreadable.count {
        case 0: break
        case 1: reasons.append("1 chat was kept, because Lamp couldn’t read when it was last used.")
        case let unread: reasons.append("\(unread) chats were kept, because Lamp couldn’t read when they were last used.")
        }
        // Each reason names its own chat's folder, so one stands for them all.
        if let reason = left.failed.values.min() {
            let failed = left.failed.count
            reasons.append("\(failed) \(failed == 1 ? "chat" : "chats") couldn’t move to the Trash. \(reason)")
        }
        title = "Couldn’t Delete \(count) \(count == 1 ? "Chat" : "Chats")"
        message = reasons.joined(separator: "\n\n")
    }
}

struct ChatsView: View {
    let root: URL
    let writings: LibraryWritings
    let open: (UUID, LampAgentRemoteReading?) -> Void
    let openWriting: ChatsContent.OpenWriting
    var heldKeys = ChatsContent.eventKeys

    var body: some View {
        // Another library's chats are a list of their own, with nothing
        // selected or asked about in the one before.
        ChatsPage(root: root, writings: writings, open: open, openWriting: openWriting, heldKeys: heldKeys)
            .id(root)
            .placeChrome {
                $0.navigationTitle(LampLibraryPlace.chats.displayName)
                    // The place's own words are the iPhone's, which lists reader chats alone.
                    .navigationSubtitle("Reader and writing chats")
            }
    }
}

struct ChatsPage: View {
    let root: URL
    let writings: LibraryWritings
    let open: (UUID, LampAgentRemoteReading?) -> Void
    let openWriting: ChatsContent.OpenWriting
    let heldKeys: () -> NSEvent.ModifierFlags
    @State var list = ChatsList()

    var body: some View {
        ChatsContent(list: list, root: root, open: open, openWriting: openWriting, heldKeys: heldKeys)
            .placeTask(id: list.revision) { await list.load(root: root, writings: writings) }
            .onReceive(OpenReaderChats.deleted) { list.remove($0) }
            .onReceive(OpenReaderChats.renamed) { _ in list.reload() }
            .onReceive(writings.changes) { list.writingsChanged($0) }
            .onChange(of: writings.readState) { list.reload() }
            .onReceive(Self.changes) { list.changed(in: $0, root: root) }
    }

    /// The workspace of each chat a person changes, whose reply ends or whose
    /// model is chosen.
    private static let changes = Publishers.Merge3(
        NotificationCenter.default.publisher(for: .lampChatTurnFinished)
            .map { ($0.object as? AgentChatTurnEnd)?.workspace.standardizedFileURL.path },
        NotificationCenter.default.publisher(for: .lampChatConversationChanged)
            .map { ($0.object as? URL)?.standardizedFileURL.path },
        NotificationCenter.default.publisher(for: AgentChatChoicesStore.saved).map { $0.object as? String }
    ).receive(on: DispatchQueue.main)
}

struct ChatsContent: View {
    @Bindable var list: ChatsList
    let root: URL
    let open: (UUID, LampAgentRemoteReading?) -> Void
    let openWriting: OpenWriting
    /// The keys held as a row is clicked.
    var heldKeys = eventKeys
    @State private var renaming: ListedReaderChat?
    @State private var title = ""
    @State private var deletion: ChatDeletion?
    @State private var failure: ChatFailure?

    /// Opens a chat's writing, if that is still wanted once the library has
    /// been asked for it. False where the writing has gone.
    typealias OpenWriting = @MainActor (_ chat: ListedWritingChat, _ isWanted: () -> Bool) async -> Bool

    static let eventKeys: () -> NSEvent.ModifierFlags = { keys(of: NSApp.currentEvent) }

    /// The keys held at a click. None for any other event: the application's
    /// last one may be a key pressed long before a press that isn't a click,
    /// VoiceOver's for one.
    static func keys(of event: NSEvent?) -> NSEvent.ModifierFlags {
        switch event?.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: event?.modifierFlags ?? []
        default: []
        }
    }

    var body: some View {
        let selected = list.isSelecting ? list.selected.count : 0
        VStack(spacing: 0) {
            ChatsHeader {
                search
                LampSegmentedPicker(
                    "Chats shown",
                    selection: Binding(get: { list.shownFilter }, set: { list.filter = $0 }),
                    items: ChatFilter.allCases.map { .init(id: $0, title: $0.title) }
                )
                .disabled(list.isSelecting)
                if list.hasReaderChats { selectButton }
            }
            .padding(.vertical, 18)
            Divider()
            if list.isWaiting {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let rows = list.matches, !rows.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { chat in
                                VStack(spacing: 0) {
                                    switch chat {
                                    case .reader(let reader): row(reader, selected: selected)
                                    case .writing(let writing): row(writing)
                                    }
                                    Divider()
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    // Another kind starts at its newest.
                    .id(list.filter)
                    // The writing chats above the row that was clicked go as
                    // selecting starts, which moves it up, out of view.
                    .onChange(of: list.isSelecting) {
                        guard let clicked = list.lastClicked, list.selection?.contains(clicked) == true else { return }
                        scroll.scrollTo(ListedChat.ID.reader(clicked))
                    }
                }
            } else {
                nothing.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Under the list, so that no row moves as it comes and goes.
            if list.isSelecting {
                Divider()
                ChatSelectionBar(list: list, count: selected) { deletion = ChatDeletion(chats: list.selected) }
            }
        }
        .onChange(of: list.gone) {
            if let chat = renaming, list.areGone([chat]) { renaming = nil }
            if let asked = deletion, list.areGone(asked.chats) { deletion = nil }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .alert("Rename Chat", isPresented: shown($renaming), presenting: renaming) { chat in
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(chat, to: title) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(deletion?.title ?? "Delete Chats?", isPresented: shown($deletion), presenting: deletion) { asked in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task {
                    if case .left(let why) = await list.delete(asked, root: root) { failure = why }
                }
            }
        } message: { Text($0.message) }
        .alert(failure?.title ?? "Couldn’t Change Chat", isPresented: shown($failure), presenting: failure) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
    }

    @ViewBuilder private var nothing: some View {
        switch list.missing {
        case nil:
            ContentUnavailableView.search(text: list.query)
        case .all:
            ContentUnavailableView(
                "No Chats", systemImage: LampLibraryPlace.chats.systemImage,
                description: Text("Ask about a passage with Chat in Reader, or about a writing with its Assistant.")
            )
        case .reader:
            ContentUnavailableView(
                "No Reader Chats", systemImage: LampLibraryPlace.reader.systemImage,
                description: Text("Ask about a passage with Chat in Reader.")
            )
        case .writing:
            ContentUnavailableView(
                "No Writing Chats", systemImage: LampLibraryPlace.writing.systemImage,
                description: Text("Ask about a writing with its Assistant.")
            )
        }
    }

    /// A writing's chat only opens: what else can be done with one is done
    /// in the writing.
    private func row(_ chat: ListedWritingChat) -> some View {
        Button { open(chat) } label: { ChatRow(chat: .writing(chat), query: list.query, isSelected: nil) }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the writing")
            .contextMenu {
                Button("Open Writing", systemImage: LampLibraryPlace.writing.systemImage) { open(chat) }
            }
    }

    /// A row whose writing has gone is read away.
    private func open(_ chat: ListedWritingChat) {
        let isWanted = list.askForWriting()
        Task {
            if await !openWriting(chat, isWanted) { list.reload() }
        }
    }

    private func row(_ chat: ListedReaderChat, selected: Int) -> some View {
        let isSelected = list.isSelected(chat)
        return Button {
            if list.click(chat.id, holding: heldKeys()) { open(chat.id, list.reading(of: chat)) }
        } label: {
            ChatRow(chat: .reader(chat), query: list.query, isSelected: list.isSelecting ? isSelected : nil)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(list.isSelecting ? (isSelected ? "Deselects this chat" : "Selects this chat") : "")
        .contextMenu {
            Button("Rename…", systemImage: "pencil") {
                title = chat.title
                renaming = chat
            }
            Button(isSelected ? "Deselect" : "Select", systemImage: isSelected ? "circle" : "checkmark.circle") {
                list.toggle(chat.id)
            }
            Button(isSelected && selected > 1 ? ChatDeletion.command(selected) : "Delete…",
                   systemImage: "trash", role: .destructive) { deletion = list.deletion(from: chat) }
                .disabled(list.isDeleting)
        }
    }

    @ViewBuilder private var selectButton: some View {
        if list.isSelecting {
            Button("Done") { list.endSelecting() }
                .buttonStyle(.lampSecondary)
                .keyboardShortcut(.cancelAction)
        } else {
            Button("Select") { list.startSelecting() }
                .buttonStyle(.lampSecondary)
                .help("Select reader chats to delete")
        }
    }

    private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func rename(_ chat: ListedReaderChat, to name: String) {
        Task {
            do { try await list.rename(chat.id, to: name, root: root) }
            catch { failure = ChatFailure(title: "Couldn’t Change Chat", message: error.localizedDescription) }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.lampSecondaryText)
            TextField("Search by title or passage", text: $list.search).textFieldStyle(.plain)
            if !list.search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { list.search = "" }
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        // As tall as what is beside it.
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

/// The search field, the kinds and Select on one line. Where that would cut
/// the words in the search field, the kinds go on a line of their own.
private struct ChatsHeader: Layout {
    private static let spacing: CGFloat = 10
    /// What the search field's words take, with its symbol and its margins.
    private static let searchWidth: CGFloat = 220

    private struct Lines {
        var isOne: Bool
        /// The width the search field shares its line with, and that line's height.
        var beside: CGFloat
        var height: CGFloat
        var filter: CGSize
        var button: CGSize?
    }

    private func lines(in width: CGFloat, _ subviews: Subviews) -> Lines {
        let filter = subviews[1].sizeThatFits(.unspecified)
        let button = subviews.count > 2 ? subviews[2].sizeThatFits(.unspecified) : nil
        let beside = button.map { $0.width + Self.spacing } ?? 0
        let isOne = width - beside - filter.width - Self.spacing >= Self.searchWidth
        return Lines(
            isOne: isOne, beside: isOne ? beside + filter.width + Self.spacing : beside,
            height: max(filter.height, button?.height ?? 0), filter: filter, button: button
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Self.searchWidth
        let lines = lines(in: width, subviews)
        return CGSize(width: width, height: lines.isOne ? lines.height : lines.height + Self.spacing + lines.filter.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = lines(in: bounds.width, subviews)
        let middle = bounds.minY + lines.height / 2
        let search = max(0, bounds.width - lines.beside)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: search, height: lines.height))
        if lines.isOne {
            subviews[1].place(at: CGPoint(x: bounds.minX + search + Self.spacing, y: middle), anchor: .leading, proposal: .unspecified)
        } else {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: .unspecified)
        }
        if lines.button != nil {
            subviews[2].place(at: CGPoint(x: bounds.maxX, y: middle), anchor: .trailing, proposal: .unspecified)
        }
    }
}

/// What is selected, ways to select more, and Delete.
private struct ChatSelectionBar: View {
    let list: ChatsList
    let count: Int
    let delete: () -> Void

    var body: some View {
        let canDelete = count > 0 && !list.isDeleting
        HStack(spacing: 10) {
            Text("\(count) selected")
                .monospacedDigit()
                .foregroundStyle(Color.lampSecondaryText)
            Spacer(minLength: 0)
            Menu("Select") {
                Button("All") { list.selectAll() }
                Button("None") { list.selectNone() }
                Divider()
                let now = Date()
                ForEach(ChatsList.ages, id: \.self) { age in
                    let older = list.chats(olderThan: age, now: now).count
                    Button("Older Than \(age.title.capitalized) (\(older))") { list.select(olderThan: age, now: Date()) }
                        .disabled(older == 0 || !list.isCurrent)
                }
            }
            .lampMenu()
            .accessibilityLabel("Select chats")
            Button(ChatDeletion.command(count), role: .destructive, action: delete)
                .buttonStyle(.lampSecondary)
                .foregroundStyle(canDelete ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .disabled(!canDelete)
        }
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
    }
}

private struct ChatRow: View {
    let chat: ListedChat
    let query: String
    /// Nil while chats aren't being selected.
    let isSelected: Bool?
    @State private var hovered = false

    private var summary: LampAgentRemoteChatSummary { chat.summary }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let isSelected {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    // No taller than the title, so the rows keep their height.
                    .font(.system(size: LampMetrics.listTitleSize))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.lampSecondaryText))
                    .padding(.leading, -6)
                    .padding(.trailing, -4)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                marked(chat.title)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    // Short of room, the model is cut first and the passage last.
                    Group {
                        switch chat {
                        case .reader(let reader):
                            if let passage = reader.passage {
                                marked(passage).foregroundStyle(Color.lampLink)
                            } else {
                                Text("No saved passage")
                            }
                        case .writing:
                            HStack(spacing: 4) {
                                Image(systemName: LampLibraryPlace.writing.systemImage).accessibilityHidden(true)
                                Text(LampLibraryPlace.writing.displayName)
                            }
                        }
                    }
                    .layoutPriority(2)
                    Text("·")
                    Text(summary.providerName).layoutPriority(1)
                    Text("·")
                    Text(summary.model.flatMap { $0.isEmpty ? nil : $0 } ?? "Default model")
                        .truncationMode(.middle)
                }
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let date = summary.updatedAt {
                Text(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                    .accessibilityLabel("Last active \(date.formatted())")
            }
        }
        .font(.system(size: LampMetrics.listDetailSize))
        .foregroundStyle(Color.lampSecondaryText)
        .padding(12)
        .contentShape(.rect)
        .background(hovered ? Color.lampRowHover : Color.clear, in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius))
        .onHover { hovered = $0 }
    }

    private func marked(_ text: String) -> Text {
        guard !query.isEmpty else { return Text(text) }
        var rest = text[...]
        var result = Text("")
        while let range = rest.localizedStandardRange(of: query), !range.isEmpty {
            result = result + Text(String(rest[..<range.lowerBound])) + Text.lampFindMatch(rest[range])
            rest = rest[range.upperBound...]
        }
        return result + Text(String(rest))
    }
}
