import Combine
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

extension OpenReaderChats {
    static let deleted = PassthroughSubject<UUID, Never>()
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

    static func delete(
        _ id: UUID, root: URL,
        trash: @Sendable @escaping (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) async throws {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: id)
        guard !KeptAgentChats.isBusy(in: workspace), deleting.insert(id).inserted else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "This chat is busy. Wait for it to finish before deleting it."
            ])
        }
        defer { deleting.remove(id) }
        try await Task.detached { try trash(workspace) }.value
        release(id)
        for provider in AIProviderCLI.allCases {
            KeptAgentChats.release(provider: provider, workspace: workspace)
        }
        deleted.send(id)
    }
}

@MainActor @Observable
final class ChatsList {
    typealias Chat = LampAgentRemoteChatSummary

    var search = ""
    private(set) var chats: [Chat]?
    private(set) var revision = 0
    /// The revision `chats` was read at.
    private var loaded: Int?

    /// Where a chat was reading, for the Reader to go to. Nil until a chat
    /// that has since gone on is read again: it opens where the Reader is,
    /// not back at the passage before.
    func reading(of chat: Chat) -> LampAgentRemoteReading? { loaded == revision ? chat.reading : nil }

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

    func remove(_ id: UUID) {
        chats?.removeAll { $0.id == id.uuidString }
        reload()
    }

    func load(root: URL) async {
        let ticket = revision
        let provider = ReaderChatTurns.appProviderID
        let scan = Task.detached(priority: .userInitiated) {
            AgentRemoteHost.readerSummaries(root: root, appProviderID: provider).map(\.summary)
        }
        let rows = await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, revision == ticket else { return }
        chats = rows
        loaded = ticket
    }

    func rename(_ id: UUID, to title: String, root: URL) async throws {
        let workspace = ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: root, chatID: id)
        let name = try await Task.detached { try ReaderChatWorkspaceStore.rename(in: workspace, to: title) }.value
        OpenReaderChats.renamed.send((id, name))
    }
}

struct ChatsView: View {
    let root: URL
    let open: (UUID, LampAgentRemoteReading?) -> Void
    @State private var list = ChatsList()

    var body: some View {
        ChatsContent(list: list, root: root, open: open)
            .placeTask(id: list.revision) { await list.load(root: root) }
            .onReceive(OpenReaderChats.deleted) { list.remove($0) }
            .onReceive(OpenReaderChats.renamed) { _ in list.reload() }
            .onReceive(NotificationCenter.default.publisher(for: .lampReaderChatTurnFinished)
                .receive(on: DispatchQueue.main)) { _ in list.reload() }
            .onReceive(NotificationCenter.default.publisher(for: AgentChatChoicesStore.saved)
                .receive(on: DispatchQueue.main)) { list.choicesSaved($0, root: root) }
            .placeChrome {
                $0.navigationTitle(LampLibraryPlace.chats.displayName)
                    .navigationSubtitle(LampLibraryPlace.chats.subtitle ?? "")
            }
    }
}

struct ChatsContent: View {
    @Bindable var list: ChatsList
    let root: URL
    let open: (UUID, LampAgentRemoteReading?) -> Void
    @State private var renaming: ChatsList.Chat?
    @State private var title = ""
    @State private var deleting: ChatsList.Chat?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            search.padding(.vertical, 18)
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
                                    Button { open(id, list.reading(of: chat)) } label: {
                                        ChatRow(chat: chat, query: list.query)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Rename…", systemImage: "pencil") {
                                            title = chat.title
                                            renaming = chat
                                        }
                                        Button("Delete…", systemImage: "trash", role: .destructive) {
                                            deleting = chat
                                        }
                                    }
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
        }
        .onReceive(OpenReaderChats.deleted) { id in
            if renaming?.id == id.uuidString { renaming = nil }
            if deleting?.id == id.uuidString { deleting = nil }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .alert("Rename Chat", isPresented: shown($renaming), presenting: renaming) { chat in
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = title
                perform(chat) { try await list.rename($0, to: name, root: root) }
            }
            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete Chat?", isPresented: shown($deleting), presenting: deleting) { chat in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                perform(chat) { try await OpenReaderChats.delete($0, root: root) }
            }
        } message: { chat in
            Text("“\(chat.title)” will move to the Trash.")
        }
        .alert("Couldn’t Change Chat", isPresented: shown($failure), presenting: failure) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
    }

    private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func perform(_ chat: ChatsList.Chat, action: @escaping @MainActor (UUID) async throws -> Void) {
        guard let id = UUID(uuidString: chat.id) else { return }
        Task {
            do { try await action(id) }
            catch { failure = error.localizedDescription }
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
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct ChatRow: View {
    let chat: ChatsList.Chat
    let query: String
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                marked(chat.title)
                    .font(.system(size: LampMetrics.listTitleSize, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if let passage = chat.subtitle {
                        marked(passage).foregroundStyle(Color.lampLink)
                    } else {
                        Text("No saved passage")
                    }
                    Text("·")
                    Text(chat.providerName)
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
