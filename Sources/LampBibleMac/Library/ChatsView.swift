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
        /// Why each of the others couldn't be moved.
        fileprivate(set) var failed: [UUID: String] = [:]

        var ids: Set<UUID> { busy.union(failed.keys) }
    }

    nonisolated static let moveToTrash: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }

    /// Moves chats to the Trash, passing over any that is busy, already being
    /// deleted, or won't move. All that go are let go of and then announced
    /// together, so a list of chats is read again once however many there are.
    static func delete(
        _ ids: Set<UUID>, root: URL, trash: @Sendable @escaping (URL) throws -> Void = moveToTrash
    ) async -> NotDeleted {
        var left = NotDeleted()
        var going: [UUID: URL] = [:]
        for id in ids {
            let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: id)
            if !KeptAgentChats.isBusy(in: workspace), deleting.insert(id).inserted {
                going[id] = workspace
            } else {
                left.busy.insert(id)
            }
        }
        defer { deleting.subtract(going.keys) }
        left.failed = await Task.detached { [going] in
            going.compactMapValues { workspace in
                do {
                    try trash(workspace)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        }.value
        let gone = going.filter { left.failed[$0.key] == nil }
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

@MainActor @Observable
final class ChatsList {
    typealias Chat = LampAgentRemoteChatSummary

    var search = ""
    private(set) var chats: [Chat]? {
        didSet { forgetUnlisted() }
    }
    private(set) var revision = 0
    /// The revision `chats` was read at.
    private var loaded: Int?
    /// The chats ticked, those a search hides among them. Nil while chats
    /// aren't being selected.
    private(set) var selection: Set<UUID>?
    private(set) var isDeleting = false
    /// The row a ⇧-click selects from.
    private var lastClicked: UUID?
    /// Chats deleted, and not listed again since. An alert that is up may
    /// still name one.
    private(set) var gone: Set<UUID> = []
    private let read: @Sendable (_ root: URL, _ appProviderID: String) -> [Chat]

    init(
        read: @escaping @Sendable (_ root: URL, _ appProviderID: String) -> [Chat] = {
            AgentRemoteHost.readerSummaries(root: $0, appProviderID: $1).map(\.summary)
        }
    ) {
        self.read = read
    }

    /// Where a chat was reading, for the Reader to go to. Nil until a chat
    /// that has since gone on is read again: it opens where the Reader is,
    /// not back at the passage before.
    func reading(of chat: Chat) -> LampAgentRemoteReading? { isCurrent ? chat.reading : nil }

    /// Whether nothing has happened since `chats` was read that asks for
    /// another read.
    var isCurrent: Bool { loaded == revision }

    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var matches: [Chat]? {
        let term = query
        guard !term.isEmpty else { return chats }
        return chats?.filter {
            $0.title.localizedStandardContains(term) || $0.subtitle?.localizedStandardContains(term) == true
        }
    }

    func reload() { revision += 1 }

    func choicesSaved(_ note: Notification, root: URL) {
        let directory = ReaderChatWorkspaceStore.directory(libraryRootURL: root).standardizedFileURL
        guard let path = note.object as? String, path.hasPrefix(directory.path + "/") else { return }
        reload()
    }

    func remove(_ ids: Set<UUID>) {
        gone.formUnion(ids)
        chats?.removeAll { UUID(uuidString: $0.id).map(ids.contains) == true }
        reload()
    }

    func load(root: URL) async {
        let ticket = revision
        let provider = ReaderChatTurns.appProviderID
        let scan = Task.detached(priority: .userInitiated) { [read] in read(root, provider) }
        let rows = await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, revision == ticket else { return }
        chats = rows
        loaded = ticket
        // Any delete since would have asked for another read, so one listed
        // here is back from the Trash.
        gone.subtract(ids(rows))
    }

    func rename(_ id: UUID, to title: String, root: URL) async throws {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: id)
        let name = try await Task.detached { try ReaderChatWorkspaceStore.rename(in: workspace, to: title) }.value
        OpenReaderChats.renamed.send((id, name))
    }
}

/// Selecting chats, and deleting those selected.
extension ChatsList {
    typealias Age = ReaderChatWorkspaceStore.Retention

    /// The ages Settings offers to keep chats for.
    static let ages = Age.allCases.filter { $0.days != nil }

    var isSelecting: Bool { selection != nil }

    /// What is both selected and shown, which is all that counts and all that
    /// Delete takes.
    var selected: [Chat] { (matches ?? []).filter(isSelected) }

    func isSelected(_ chat: Chat) -> Bool {
        UUID(uuidString: chat.id).map { selection?.contains($0) == true } ?? false
    }

    func startSelecting() {
        if selection == nil { selection = [] }
    }

    func endSelecting() {
        selection = nil
        lastClicked = nil
    }

    /// Takes a click on a row, and says whether it opens the chat: a plain
    /// one does, unless chats are being selected.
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
        var ids = selection ?? []
        if ids.remove(id) == nil { ids.insert(id) }
        selection = ids
        lastClicked = id
    }

    /// Adds the rows from the last one clicked to this one, or this one alone
    /// where that row isn't shown.
    private func selectThrough(_ id: UUID) {
        let rows = ids(matches ?? [])
        guard let end = rows.firstIndex(of: id) else { return }
        let start = lastClicked.flatMap { rows.firstIndex(of: $0) } ?? end
        selection = (selection ?? []).union(rows[min(start, end)...max(start, end)])
        lastClicked = id
    }

    /// Adds every chat shown, and keeps those a search hides.
    func selectAll() { selection = (selection ?? []).union(ids(matches ?? [])) }

    func selectNone() { selection = [] }

    /// The chats shown that were last active longer ago than `age`. One with
    /// no date never is.
    func chats(olderThan age: Age, now: Date) -> [Chat] {
        (matches ?? []).filter { $0.updatedAt.map { age.isOver(since: $0, now: now) } == true }
    }

    /// Selects the chats older than `age` in place of any selected. Not while
    /// the list waits to be read again: a chat gone on with since would go by
    /// its old date.
    func select(olderThan age: Age, now: Date) {
        guard isCurrent else { return }
        selection = Set(ids(chats(olderThan: age, now: now)))
    }

    /// What Delete on a row asks about: all that is selected if the row is
    /// part of it, and that chat alone if not.
    func deletion(from chat: Chat) -> ChatDeletion {
        ChatDeletion(chats: isSelected(chat) ? selected : [chat])
    }

    /// Whether all of the chats a question is about have been deleted, which
    /// leaves nothing to answer.
    func areGone(_ chats: [Chat]) -> Bool { gone.isSuperset(of: ids(chats)) }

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
        let ids = Set(self.ids(asked.chats)).subtracting(gone)
        let tookSelected = selection?.isDisjoint(with: ids) == false
        let left = await OpenReaderChats.delete(ids, root: root, trash: trash)
        if tookSelected, var rest = selection {
            rest.subtract(ids.subtracting(left.ids))
            if rest.isEmpty { endSelecting() } else { selection = rest }
        }
        return ChatFailure(left).map(Deletion.left) ?? .done
    }

    private func forgetUnlisted() {
        guard let selection, let chats else { return }
        let listed = selection.intersection(ids(chats))
        if chats.isEmpty { endSelecting() } else if listed != selection { self.selection = listed }
    }

    private func ids(_ chats: [Chat]) -> [UUID] { chats.compactMap { UUID(uuidString: $0.id) } }
}

/// The chats an alert asks about, fixed as it opens.
struct ChatDeletion {
    let chats: [ChatsList.Chat]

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
    let open: (UUID, LampAgentRemoteReading?) -> Void
    var heldKeys = ChatsContent.eventKeys

    var body: some View {
        // Another library's chats are a list of their own, with nothing
        // selected or asked about in the one before.
        ChatsPage(root: root, open: open, heldKeys: heldKeys)
            .id(root)
            .placeChrome {
                $0.navigationTitle(LampLibraryPlace.chats.displayName)
                    .navigationSubtitle(LampLibraryPlace.chats.subtitle ?? "")
            }
    }
}

struct ChatsPage: View {
    let root: URL
    let open: (UUID, LampAgentRemoteReading?) -> Void
    let heldKeys: () -> NSEvent.ModifierFlags
    @State var list = ChatsList()

    var body: some View {
        ChatsContent(list: list, root: root, open: open, heldKeys: heldKeys)
            .placeTask(id: list.revision) { await list.load(root: root) }
            .onReceive(OpenReaderChats.deleted) { list.remove($0) }
            .onReceive(OpenReaderChats.renamed) { _ in list.reload() }
            .onReceive(NotificationCenter.default.publisher(for: .lampReaderChatTurnFinished)
                .receive(on: DispatchQueue.main)) { _ in list.reload() }
            .onReceive(NotificationCenter.default.publisher(for: AgentChatChoicesStore.saved)
                .receive(on: DispatchQueue.main)) { list.choicesSaved($0, root: root) }
    }
}

struct ChatsContent: View {
    @Bindable var list: ChatsList
    let root: URL
    let open: (UUID, LampAgentRemoteReading?) -> Void
    /// The keys held as a row is clicked.
    var heldKeys = eventKeys
    static let eventKeys: () -> NSEvent.ModifierFlags = { NSApp.currentEvent?.modifierFlags ?? [] }
    @State private var renaming: ChatsList.Chat?
    @State private var title = ""
    @State private var deletion: ChatDeletion?
    @State private var failure: ChatFailure?

    var body: some View {
        let selected = list.isSelecting ? list.selected.count : 0
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                search
                if list.chats?.isEmpty == false { selectButton }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 18)
            Divider()
            if let rows = list.matches {
                if rows.isEmpty {
                    Group {
                        if list.query.isEmpty {
                            ContentUnavailableView(
                                "No Chats", systemImage: LampLibraryPlace.chats.systemImage,
                                description: Text("Open Chat in Reader to ask about a passage.")
                            )
                        } else {
                            ContentUnavailableView.search(text: list.query)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { chat in
                                if let id = UUID(uuidString: chat.id) {
                                    row(chat, id: id, selected: selected)
                                    Divider()
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func row(_ chat: ChatsList.Chat, id: UUID, selected: Int) -> some View {
        let isSelected = list.isSelected(chat)
        return Button {
            if list.click(id, holding: heldKeys()) { open(id, list.reading(of: chat)) }
        } label: {
            ChatRow(chat: chat, query: list.query, isSelected: list.isSelecting ? isSelected : nil)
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
                list.toggle(id)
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
                .help("Select chats to delete")
        }
    }

    private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func rename(_ chat: ChatsList.Chat, to name: String) {
        guard let id = UUID(uuidString: chat.id) else { return }
        Task {
            do { try await list.rename(id, to: name, root: root) }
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
        // As tall as the button beside it.
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.06), in: Capsule())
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
    let chat: ChatsList.Chat
    let query: String
    /// Nil while chats aren't being selected.
    let isSelected: Bool?
    @State private var hovered = false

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
                        if let passage = chat.subtitle {
                            marked(passage).foregroundStyle(Color.lampLink)
                        } else {
                            Text("No saved passage")
                        }
                    }
                    .layoutPriority(2)
                    Text("·")
                    Text(chat.providerName).layoutPriority(1)
                    Text("·")
                    Text(chat.model.flatMap { $0.isEmpty ? nil : $0 } ?? "Default model")
                        .truncationMode(.middle)
                }
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let date = chat.updatedAt {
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
