import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

extension LampStudyPane.Showing {
    var chatBackLabel: String {
        switch self {
        case .tool(let tool): "Back to \(tool.title)"
        case .pinned(let item): "Back to \(item.title)"
        }
    }
}

struct ReaderChatSidebarView: View {
    @EnvironmentObject private var libraryModel: LibraryModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage("reader.chat.provider") private var providerID = AIProviderCLI.codex.rawValue
    @AppStorage("agent.moduleAccess.enabled") private var moduleAccessEnabled = true
    @AppStorage("agent.moduleAccess.scope")
    private var moduleAccessScope = AgentModuleAccessScope.enabledModules.rawValue
    @AppStorage("agent.moduleAccess.personal") private var personalContentEnabled = false
    @State private var configuration: LampAgentMCPConfiguration?
    @State private var preparationError: String?
    /// What this window's chat is set to run with, read from beside its own
    /// transcript. `providerID` above is what the app remembers, which is the
    /// default a new chat opens on.
    @State private var chatChoices = AgentChatChoices()

    /// Which chat this pane is on. Handed in by the window, which took it up
    /// from the library; see `OpenReaderChats`.
    let chatID: UUID
    let isHidden: Bool
    /// Puts this tab on another chat, or on a new one for nil. The window
    /// owns the move, since it is the tab's chat that changes.
    let resume: (UUID?) -> Void
    /// Whether anything has been said in this chat, and no reply is running.
    @State private var canStartNewChat = false
    @State private var newChatAsked = false
    @State private var typed = ChatsTyped()
    /// New Chat, from the chat in this folder to the one it started, until
    /// that is ready to be given the words typed and not sent in the first.
    @State private var newChat: (from: URL, to: UUID?)?
    @State private var forkError: String?
    /// A writing about to be started from this chat, while the reader
    /// confirms it.
    @State private var writingToStart: WritingFromChat?
    @State private var writingError: String?
    /// The writings started from this chat, read from beside its transcript.
    @State private var startedWritings: [ReaderChatWritingCopy.Started] = []
    @State private var isReplying = false
    let backTo: LampStudyPane.Showing
    let close: () -> Void
    /// The reader of the tab this chat belongs to. A question is prepared
    /// with that tab's place when it is sent, which for a queued one is
    /// after it was asked: read from the window's current reader, a question
    /// queued in one tab and sent after a switch carried the other tab's
    /// chapter.
    @ObservedObject var reader: ReaderWorkspace

    @State private var isChoosingChat = false
    /// A selection the reader asked to send without, until another is made.
    @State private var dismissedSelection: ReaderSelectedPassage?
    /// Bumped as the reader's selection changes: the selection is the text
    /// view's store's, not the reader's, so this view would not hear of it.
    @State private var selectionChanges = 0
    /// Whether the setup under the header row is open. Folded to begin with,
    /// as the writing assistant's is: the conversation leads, and who
    /// answers and with what is one row that opens on a click.
    @AppStorage("reader.chat.showsSetup") private var showsSetup = false
    @State private var providerConnection = AIProviderConnectionState.checking
    /// The setup was opened because the provider needed it, so it folds
    /// again once the provider is connected.
    @State private var setupOpenedForConnection = false

    private var provider: AIProviderCLI {
        ReaderChatTurns.provider(chatChoices: chatChoices, appDefault: providerID)
    }

    /// Picking a provider sets this chat's, and what the app remembers, so the
    /// next window opens on it. Windows already open keep their own.
    private var providerSelection: Binding<String> {
        Binding(
            get: { provider.rawValue },
            set: { chosen in
                // Set on what the file holds, not this pane's copy; see
                // `AgentChatChoicesStore.picking`.
                chatChoices = AgentChatChoicesStore.picking(
                    chosen, for: AgentChatChoices.providerKey, over: chatChoices, in: workspace
                )
                providerID = chosen
            }
        )
    }

    /// Takes the conversation up to a turn into a chat of its own and opens
    /// it, leaving this one where it was.
    ///
    /// The tab moves to the fork, because the reader asked to follow the
    /// tangent; the thread it came from is in the chat list, where every
    /// other conversation is.
    private func forkFromTurn(_ turn: UUID) {
        do {
            guard let forked = try ReaderChatWorkspaceStore.fork(
                chat: chatID, at: turn, providerID: provider.rawValue,
                libraryRootURL: libraryModel.library.rootURL
            ) else {
                forkError = "That turn is no longer part of this conversation."
                return
            }
            resume(forked)
        } catch {
            forkError = "Could not start a chat from that turn: \(error.localizedDescription)"
        }
    }

    /// Offers to start a writing from the conversation, up to `turn` or the
    /// whole of it.
    ///
    /// What the sheet shows is read here, as it opens, and handed in: see
    /// the chat chooser's popover for why it is not read from this view's
    /// state inside the sheet.
    private func offerWriting(upTo turn: UUID?) {
        let transcript = AgentChatTranscriptStore.load(providerID: provider.rawValue, in: workspace)
        let turns = transcript.turns.filter { $0.question != nil }
        writingToStart = WritingFromChat(
            turn: turn,
            title: (turn.flatMap { id in turns.first { $0.id == id }?.question } ?? turns.first?.question)
                .map { ReaderChatWorkspaceStore.label($0) } ?? "",
            hasConversation: !turns.isEmpty
        )
    }

    /// Starts the writing, copies the conversation into it and opens it with
    /// its chat showing.
    private func startWriting(_ request: WritingFromChat, title: String) {
        writingToStart = nil
        // Whether a reply has begun since the sheet opened is asked by
        // `startWriting` itself, just before it copies, which is the only
        // place the answer cannot go stale.
        Task {
            do {
                let saved = try await libraryModel.startWriting(
                    title: title,
                    fromReaderChat: request.hasConversation ? chatID : nil,
                    upTo: request.turn,
                    providerID: provider.rawValue
                )
                if !request.hasConversation {
                    // Nothing to copy, but still this chat's writing.
                    try? ReaderChatWritingCopy.recordStarted(
                        .init(writingID: saved.id, title: saved.title),
                        chat: chatID, libraryRootURL: libraryModel.library.rootURL
                    )
                }
                loadStartedWritings()
                open(writingID: saved.id)
            } catch {
                writingError = error.localizedDescription
            }
        }
    }

    private func open(writingID: String) {
        if OpenWritingEditors.bringForward(writingID) {
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: writingID)
            return
        }
        openWindow(
            id: "devotional-editor",
            value: DevotionalEditorRequest(devotionalID: writingID, opensAgentPane: true)
        )
    }

    private func loadStartedWritings() {
        let started = ReaderChatWritingCopy.started(
            chat: chatID, libraryRootURL: libraryModel.library.rootURL
        )
        if started != startedWritings { startedWritings = started }
    }

    private var workspace: URL {
        ReaderChatWorkspaceStore.workspaceURL(
            libraryRootURL: libraryModel.library.rootURL, chatID: chatID
        )
    }

    private var accessPolicy: LampAgentAccessPolicy {
        ReaderChatTurns.accessPolicy(
            moduleAccessEnabled: moduleAccessEnabled,
            moduleAccessScope: moduleAccessScope,
            personalContentEnabled: personalContentEnabled,
            libraryModel: libraryModel
        )
    }

    /// Whether this chat is on screen, to answer New Chat: not while it is
    /// made ready, nor where that failed.
    private var showsChat: Bool { configuration?.readerChatID == chatID }

    /// What the chat can reach, in the words the setting uses.
    private var moduleAccessDescription: String {
        guard moduleAccessEnabled else { return "Module access is off in AI & Agents settings" }
        let scope = AgentModuleAccessScope(rawValue: moduleAccessScope) ?? .enabledModules
        let modules = scope == .enabledModules ? "Enabled modules" : "All installed modules"
        return personalContentEnabled ? "\(modules) and personal study content" : modules
    }

    private var context: ReaderChatContext? { capture()?.context(notes: []) }

    /// The reader's selection as it is now, dismissed or not.
    private var currentSelection: ReaderSelectedPassage? {
        _ = selectionChanges
        return reader.textSelection.current
    }

    /// The text selected in the reader that the next message goes with: the
    /// selection, unless the reader dismissed it.
    private var attachedSelection: ReaderSelectedPassage? {
        _ = selectionChanges
        guard let passage = reader.textSelection.current, passage != dismissedSelection else { return nil }
        return passage
    }

    private func capture() -> ReaderChatTurns.Capture? {
        guard let book = reader.selectedBook,
              let translation = libraryModel.translations.first(where: { $0.id == reader.selectedTranslationID })
        else { return nil }
        let selection = attachedSelection.map { passage in
            ReaderChatContext.Selection(
                text: passage.text,
                reference: passage.reference,
                translationName: passage.translationID.map { id in
                    libraryModel.modules.first { $0.id == id }?.name ?? id
                } ?? translation.name
            )
        }
        return ReaderChatTurns.capture(
            book: book,
            chapter: reader.selectedChapterNumber,
            translation: translation,
            selectedVerse: reader.selectedVerseReference,
            selection: selection,
            chapterVerses: reader.contents.chapter?.verses ?? [],
            policy: accessPolicy,
            libraryModel: libraryModel
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                setupToggle
                // The list's New Chat: the conversation left is kept there.
                Button("New Chat", systemImage: ChatSymbol.newChat) { newChatAsked = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(ChatControlButtonStyle())
                    .disabled(!canStartNewChat || !showsChat)
                    .help("Start a new chat, and keep this one in the list")
                Button("Start a Writing", systemImage: "square.and.pencil") {
                    offerWriting(upTo: nil)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(ChatControlButtonStyle())
                .disabled(isReplying)
                .help("Start a writing from this conversation")
                Button("Chats", systemImage: "clock.arrow.circlepath") {
                    isChoosingChat = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(ChatControlButtonStyle())
                .help("Go back to an earlier chat, or start a new one")
                .popover(isPresented: $isChoosingChat, arrowEdge: .bottom) {
                    ReaderChatChooser(
                        current: chatID,
                        inUse: OpenReaderChats.inUse,
                        libraryRootURL: libraryModel.library.rootURL
                    ) { chosen in
                        isChoosingChat = false
                        if chosen == nil, showsChat { newChatAsked = true } else { resume(chosen) }
                    }
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            // The writing assistant's setup row is this height, so the two
            // chats' headers are one thing, wherever each is met.
            .frame(height: LampMetrics.paneHeaderHeight)
            Divider()

            Button(backTo.chatBackLabel, systemImage: "chevron.left", action: close)
                .labelStyle(.titleAndIcon)
                .buttonStyle(.lampText)
                .lineLimit(1)
                .help(backTo.chatBackLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, StudyPaneMetrics.contentInset)
                .padding(.vertical, 9)
            Divider()

            if showsSetup {
                VStack(alignment: .leading, spacing: 10) {
                    // Who answers, with what, in one quiet row of menus that each
                    // say their whole choice. Bordered pop-ups side by side in a
                    // pane this narrow cut "Default model" to "Defa…model".
                    HStack(spacing: 2) {
                        Menu {
                            Picker("Provider", selection: providerSelection) {
                                ForEach(AIProviderCLI.allCases) { provider in
                                    Text(provider.shortName).tag(provider.rawValue)
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        } label: {
                            ChatControlMenuLabel(title: provider.shortName, systemImage: provider.systemImage)
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .buttonStyle(ChatControlButtonStyle())
                        .fixedSize()
                        .accessibilityLabel("Provider")
                        .accessibilityValue(provider.shortName)
                        .help("Which AI answers in this chat")

                        AgentChatProviderChoice(
                            kind: .model, provider: provider, workspace: workspace,
                            chatChoices: $chatChoices
                        )
                        AgentChatProviderChoice(
                            kind: .effort, provider: provider, workspace: workspace,
                            chatChoices: $chatChoices
                        )
                        if AgentChatProviderChoice.Kind.mode.isOffered(provider.wireProvider) {
                            AgentChatProviderChoice(
                                kind: .mode, provider: provider, workspace: workspace, surface: .reader,
                                chatChoices: $chatChoices
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, -6)

                    contextCard
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Divider()
            }

            // Not setup: where this chat's work went, so it stays in view.
            if hasStartedWritings {
                startedWritingsLine
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                Divider()
            }

            // Only a configuration made for **this** chat. The pane is kept
            // when its tab moves to another chat, and a chat mounted with the
            // last one's configuration would hand its helper the wrong chat
            // — a writing asked for in it would take that other conversation.
            if let configuration, showsChat {
                NativeAgentChatView(
                    provider: provider,
                    workspace: workspace,
                    typed: typed[workspace],
                    mode: .reader(configuration),
                    canSend: context != nil,
                    preparePrompt: { question in
                        guard let capture = capture() else {
                            throw CocoaError(.fileReadUnknown, userInfo: [
                                NSLocalizedDescriptionKey: "Choose a chapter in the reader first.",
                            ])
                        }
                        let skills = try await ReaderChatTurns.prepareTurn(
                            workspace: workspace, libraryModel: libraryModel
                        )
                        let notes = await ReaderChatTurns.notes(on: capture.noteReferences, libraryModel: libraryModel)
                        return (capture.context(notes: notes).prompt(for: question, skills: skills), capture.reading)
                    },
                    onRunningChanged: { running in
                        if isReplying != running { isReplying = running }
                    },
                    forkFromTurn: forkFromTurn,
                    startWritingFromTurn: { offerWriting(upTo: $0) }
                )
                .attachment(
                    attachedSelection.map { passage in
                        ChatAttachment(place: passage.reference, text: passage.text)
                    },
                    dismiss: { dismissedSelection = reader.textSelection.current }
                )
                .writingTitles({ [libraryModel] in libraryModel.title(ofWriting: $0) },
                               lists: { [libraryModel] in await libraryModel.listsOwnWriting($0) },
                               folders: { [libraryModel] in libraryModel.title(ofFolder: $0) })
                // The setup row names the provider and whether it is
                // connected, so the chat's own header does not say it again.
                .identityShownByHost()
                .newChatShownByHost(asked: $newChatAsked) { canStartNewChat = $0 }
                .newChatOpenedByHost {
                    newChat = (from: workspace, to: nil)
                    resume(nil)
                }
                .hiddenByHost(isHidden)
                .onConnectionChanged { state in providerConnection = state }
                // Named by the passage the tab is on, and led back to by
                // the chat, which one of this window's tabs holds.
                .turnNotifications(
                    title: ["Reader Chat", capture()?.reference].compactMap { $0 }.joined(separator: " \u{00B7} "),
                    route: .readerChat(chatID)
                )
                // Heard before the change is made; the bump redraws after it,
                // when the store holds the new selection.
                .onReceive(reader.textSelection.objectWillChange) { _ in selectionChanges &+= 1 }
                // A dismissal lasts until the selection changes: selected
                // again later, the same words are sent again.
                .onChange(of: currentSelection) { _, selection in
                    if selection != dismissedSelection { dismissedSelection = nil }
                }
                .id("\(provider.rawValue)|\(workspace.path)")
            } else if let preparationError {
                ContentUnavailableView {
                    Label("Chat Unavailable", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                } description: {
                    Text(preparationError)
                } actions: {
                    Button("Try Again", action: prepareWorkspace)
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Preparing Chat…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The same ground as the study tools, which take this column's other
        // half: `.background` is `windowBackgroundColor`, which is the
        // window's own ground in light, so the chat pane stood white beside a
        // study pane a step back from the page. One pane, one ground.
        .background(Color.lampPaneGround)
        .alert(
            "Could not start a chat from that turn",
            isPresented: Binding(
                get: { forkError != nil },
                set: { if !$0 { forkError = nil } }
            ),
            presenting: forkError
        ) { _ in
            Button("OK", role: .cancel) { forkError = nil }
        } message: { reason in
            Text(reason)
        }
        .alert(
            "Could not start the writing",
            isPresented: Binding(
                get: { writingError != nil },
                set: { if !$0 { writingError = nil } }
            ),
            presenting: writingError
        ) { _ in
            Button("OK", role: .cancel) { writingError = nil }
        } message: { reason in
            Text(reason)
        }
        .sheet(item: $writingToStart) { request in
            StartWritingFromChatSheet(request: request) { title in
                startWriting(request, title: title)
            } cancel: {
                writingToStart = nil
            }
        }
        .onAppear {
            prepareWorkspace()
            loadStartedWritings()
        }
        // A writing an agent asked for in this chat is started when its
        // reply finishes, by the library, which hears that from the chat
        // whether or not this pane is open; and tried again here, for one
        // left waiting.
        .task { await libraryModel.takeInRequestedWritings() }
        .onChange(of: libraryModel.startedWritingsRevision) { _, _ in loadStartedWritings() }
        .onChange(of: chatID) { _, chat in
            if newChat?.to == nil { newChat?.to = chat } else { newChat = nil }
            prepareWorkspace()
            loadStartedWritings()
        }
        .onReceive(OpenReaderChats.deleted) { ids in
            for id in ids {
                typed.empty(ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: libraryModel.library.rootURL, chatID: id))
            }
        }
        .onChange(of: provider) { _, _ in loadChoices() }
        // A skill turned off or on in Settings, here or on another Mac,
        // reaches the chat's folder and instructions before its next turn.
        // Not during a reply: the turn keeps the skills it started with, and
        // the next one is prepared with the change anyway.
        .onChange(of: libraryModel.skillChoices) { _, _ in
            if !isReplying { prepareWorkspace() }
        }
        // Moved to another provider, model or effort from a phone: shown,
        // and run, as the phone left it.
        .onReceive(NotificationCenter.default.publisher(for: AgentChatChoicesStore.changedElsewhere)) { note in
            if AgentChatChoicesStore.isChange(note, in: workspace) { loadChoices() }
        }
        // A provider not installed or not signed in: the setup opens, with
        // its picker beside the chat's Connect, so another can be chosen.
        // As the writing assistant does.
        .onChange(of: providerConnection) { _, state in
            switch state {
            case .checking:
                break
            case .connected:
                if setupOpenedForConnection {
                    withAnimation(.easeInOut(duration: 0.15)) { showsSetup = false }
                    setupOpenedForConnection = false
                }
            case .notInstalled, .notConnected, .unavailable:
                if !showsSetup {
                    withAnimation(.easeInOut(duration: 0.15)) { showsSetup = true }
                    setupOpenedForConnection = true
                }
            }
        }
        .onChange(of: accessPolicy) { _, _ in
            do {
                try writeAccessPolicy()
            } catch {
                preparationError = error.localizedDescription
                configuration = nil
            }
        }
    }

    /// The header's own row, opened on the whole of it: who answers, with
    /// what model, about which passage, and whether it is connected. The
    /// setup it opens holds the choices and the context card.
    private var setupToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { showsSetup.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showsSetup ? 90 : 0))
                    .frame(width: 10)
                Image(systemName: provider.systemImage)
                    .foregroundStyle(.secondary)
                Text(setupSummary)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if providerConnection != .connected {
                    Label(providerConnection.label, systemImage: providerConnection.systemImage)
                        .labelStyle(.iconOnly)
                        .font(.callout)
                        .foregroundStyle(providerConnection.color)
                        .help(providerConnection.label)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showsSetup ? "Hide the chat's setup"
              : "Choose the provider and model, and see what each message is sent with")
    }

    private var setupSummary: String {
        // The model this chat runs, where one is chosen; the provider's own
        // default goes unnamed, as its menu calls it only "Default model".
        let key = AgentChatModelChoice.defaultsKey(provider.wireProvider)
        let model = chatChoices.value(for: key, orAppDefault: UserDefaults.standard.string(forKey: key)) ?? ""
        return ([provider.shortName, model.isEmpty ? nil : model, capture()?.reference].compactMap { $0 })
            .joined(separator: " · ")
    }

    private var hasStartedWritings: Bool {
        startedWritings.contains { started in
            libraryModel.devotionals.contains { $0.id == started.writingID }
        }
    }

    /// What each message is sent with, gathered in one card: the passage and
    /// translation, what else rides along, and what the chat may read. It
    /// was four loose lines of grey, which read as debugging output.
    @ViewBuilder
    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let capture = capture() {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "book")
                        .foregroundStyle(.secondary)
                    Text(capture.reference)
                        .fontWeight(.semibold)
                    Text(capture.translationName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(capture.translationName)
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                ReaderChatAttachmentsLine(
                    selection: reader.textSelection,
                    dismissed: dismissedSelection,
                    selectedVerse: capture.selectedVerse,
                    personalStudy: capture.sharesPersonalStudy
                        ? .shared(
                            notedVerses: capture.noteReferences.count,
                            highlights: capture.highlights.count
                        )
                        : .notShared
                )
            } else {
                Text("Choose a chapter in the reader to begin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label("Read-only", systemImage: "lock")
                Text("·").foregroundStyle(.tertiary)
                Text(moduleAccessDescription)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(moduleAccessDescription)
                Spacer(minLength: 4)
                // To AI & Agents, where this pane's settings are — the
                // provider accounts, module access, and how long chats are
                // kept. `SettingsLink` opens the window wherever it was last
                // left, which from here is almost never where the reader
                // meant to go.
                Button {
                    SettingsDestination.shared.section = .aiAndAgents
                    SettingsDestination.shared.anchor = .readerChats
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("AI provider, module access, and chat settings")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.lampCardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.lampCardStroke)
        }
    }

    /// The writings started from this chat that are still in the library,
    /// each a way to it. The chat says where its conversation went, and only
    /// that: the writing's chat is its own from the moment it was copied.
    @ViewBuilder
    private var startedWritingsLine: some View {
        let present = startedWritings.filter { started in
            libraryModel.devotionals.contains { $0.id == started.writingID }
        }
        if !present.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(present) { started in
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.pencil")
                            .foregroundStyle(.secondary)
                        Text("Started \u{201C}\(started.title)\u{201D}")
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("A writing started from this chat. It has its own copy of the conversation.")
                        Spacer(minLength: 4)
                        Button("Open") { open(writingID: started.writingID) }
                            .buttonStyle(.lampText)
                    }
                }
            }
            .font(.caption)
        }
    }

    private func writeAccessPolicy() throws {
        try ReaderChatTurns.writeAccessPolicy(accessPolicy, workspace: workspace)
    }

    private func loadChoices() {
        chatChoices = AgentChatOwnChoices.pinned(in: workspace, appProviderID: providerID)
    }

    private func prepareWorkspace() {
        // Before the chat pane is given a configuration to mount with, so it
        // is never built against a provider this chat is not on.
        loadChoices()
        do {
            let configuration = try ReaderChatTurns.prepare(
                workspace: workspace,
                policy: accessPolicy,
                libraryRootURL: libraryModel.library.rootURL
            )
            self.configuration = configuration
            preparationError = nil
            if let newChat, newChat.to == chatID {
                typed[workspace].words = typed[newChat.from].words
                typed[newChat.from].words = ""
                self.newChat = nil
            }
        } catch {
            preparationError = error.localizedDescription
        }
        // The reader's own skills chosen for reader chats, which are copied
        // on the workspace files' owner, so not before the pane can mount.
        let workspace = workspace, libraryModel = libraryModel
        Task {
            do {
                _ = try await ReaderChatTurns.prepareTurn(workspace: workspace, libraryModel: libraryModel)
            } catch {
                preparationError = error.localizedDescription
            }
        }
    }
}

/// A writing to be started from a reader chat: up to which turn, what to
/// call it, and whether there is any conversation to bring.
private struct WritingFromChat: Identifiable {
    let id = UUID()
    /// Nil for the whole conversation.
    let turn: UUID?
    let title: String
    let hasConversation: Bool
}

/// Asks before starting a writing from a chat, and says what doing so means:
/// a copy, made once, after which the two conversations are separate.
private struct StartWritingFromChatSheet: View {
    let request: WritingFromChat
    let start: (String) -> Void
    let cancel: () -> Void
    @State private var title: String

    init(request: WritingFromChat, start: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.request = request
        self.start = start
        self.cancel = cancel
        _title = State(initialValue: request.title)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.turn == nil ? "Start a Writing from This Chat" : "Start a Writing from Here")
                .font(.headline)
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !trimmedTitle.isEmpty { start(trimmedTitle) } }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampSecondary)
                Button("Start Writing") { start(trimmedTitle) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
                    .disabled(trimmedTitle.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var explanation: String {
        guard request.hasConversation else {
            return "Nothing has been said in this chat yet, so the writing starts with an empty chat of its own."
        }
        let what = request.turn == nil
            ? "this conversation is"
            : "this conversation, up to the question you chose, is"
        return "A new writing is made and \(what) copied into its chat, where you can carry it on. "
            + "It is copied once: nothing said afterwards in either chat reaches the other, "
            + "and this chat stays as it is."
    }
}

/// A new chat, and the conversations there are to go back to.
///
/// A conversation open in another tab is shown and not offered, since two
/// panes writing one transcript is worse than starting a second.
private struct ReaderChatChooser: View {
    let current: UUID
    @State private var chats: [ReaderChatWorkspaceStore.Chat] = []
    @State private var loaded = false
    let inUse: Set<UUID>
    let libraryRootURL: URL
    let pick: (UUID?) -> Void

    /// Beyond this many, the list scrolls rather than growing the popover.
    private static let shownWhole = 6

    @State private var query = ""
    @State private var matches: [ReaderChatWorkspaceStore.Match] = []
    @State private var searching: Task<Void, Never>?

    /// A chat is found by what was said in it, not only by how it opened.
    /// The list reads by its opening line, which answers "where was that
    /// conversation about Romans 8" only when the conversation began with
    /// it — and it rarely did.
    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { pick(nil) } label: {
                Label("New Chat", systemImage: ChatSymbol.newChat)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search what was said", text: $query)
                    .textFieldStyle(.plain)
                if isSearching {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .onChange(of: query) { _, _ in runSearch() }

            Divider()

            if isSearching {
                searchResults
            } else if !loaded {
                ProgressView().controlSize(.small).padding()
            } else if chats.isEmpty {
                // Said rather than left blank, so the list looks the same
                // whether or not there is anything in it yet.
                VStack(alignment: .leading, spacing: 3) {
                    Text("No chats to go back to")
                    Text(
                        """
                        Conversations you have here are kept, and listed \
                        for as long as AI & Agents settings say.
                        """
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else if chats.count <= Self.shownWhole {
                // Laid out plainly, so the popover takes its height from the
                // rows themselves. A `ScrollView` has no ideal height to
                // offer, and one here stood at nothing until it had been
                // measured — which is after the popover has taken its size.
                rows
            } else {
                ScrollView { rows }
                    .frame(height: 360)
            }
        }
        .frame(width: 320)
        .task {
            let root = libraryRootURL
            let offered = await Task.detached(priority: .userInitiated) {
                ReaderChatWorkspaceStore.chats(libraryRootURL: root, includeTitles: true)
            }.value
            guard !Task.isCancelled else { return }
            chats = offered.filter { $0.id != current }
            loaded = true
        }
    }

    /// Searched off the main actor, a moment after the typing stops.
    ///
    /// Every chat's transcripts are decoded for a search, which is over a
    /// second for a couple of hundred chats; run on each keystroke, on the
    /// main actor, that is typing that stops while it works.
    private func runSearch() {
        searching?.cancel()
        guard isSearching else {
            matches = []
            return
        }
        let wanted = query, libraryRootURL = libraryRootURL
        searching = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            // The scan itself is cancelled, not merely its result
            // discarded: it reads every transcript, and several of those
            // running at once because the typing paused is the cost this
            // was moved off the main actor to avoid.
            let scan = Task.detached(priority: .userInitiated) {
                ReaderChatWorkspaceStore.search(wanted, libraryRootURL: libraryRootURL)
            }
            let found = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            guard !Task.isCancelled, wanted == query else { return }
            matches = found
        }
    }

    @ViewBuilder private var searchResults: some View {
        if matches.isEmpty {
            Text("Nothing said in any chat matches that.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        } else {
            let list = VStack(alignment: .leading, spacing: 0) {
                ForEach(matches) { match in
                    Button { pick(match.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.snippet)
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                // Whose words these are, because finding
                                // your own question and finding the answer
                                // to it are different findings.
                                Text(match.saidByReader ? "You" : "Reply")
                                if let lastSpoken = match.lastSpoken {
                                    Text("·")
                                    Text(lastSpoken.formatted(.relative(presentation: .named)))
                                }
                                if inUse.contains(match.id) {
                                    Text("·")
                                    Text("Open in another tab")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(inUse.contains(match.id))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    if match.id != matches.last?.id { Divider().padding(.leading, 12) }
                }
            }
            if matches.count <= Self.shownWhole {
                list
            } else {
                ScrollView { list }.frame(height: 360)
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chats, id: \.id) { chat in
                row(chat)
                if chat.id != chats.last?.id { Divider().padding(.leading, 12) }
            }
        }
    }

    @ViewBuilder private func row(_ chat: ReaderChatWorkspaceStore.Chat) -> some View {
        let elsewhere = inUse.contains(chat.id)
        Button { pick(chat.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title ?? chat.opening ?? "Nothing said yet")
                    .lineLimit(2)
                    .foregroundStyle(chat.opening == nil ? .secondary : .primary)
                HStack(spacing: 6) {
                    if let lastSpoken = chat.lastSpoken {
                        Text(lastSpoken.formatted(.relative(presentation: .named)))
                    }
                    if elsewhere { Text("Open in another tab") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(elsewhere)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Which chat each open tab is on.
///
/// A reader chat lasts as long as its transcript, not as long as the tab that
/// opened it: a tab remembers the one it was on and takes it up again, and any
/// other is chosen from the list. Held only for this run of the app, to keep
/// two tabs off one conversation — two views of one transcript, each writing
/// it, is worse than opening a new one.
@MainActor
enum OpenReaderChats {
    private static var held: Set<UUID> = []
    static var deleting: Set<UUID> = []

    /// The chats open in some tab right now, for a list to show as in use and
    /// for a scrub to leave alone.
    static var inUse: Set<UUID> { held }

    /// Takes up a chat already in the library — remembered by a tab, or picked
    /// from the list — and says whether it was free to take.
    ///
    /// A chat another tab holds is refused rather than shared, and a chat that
    /// is no longer on disk is refused too: a scrub may have taken it while
    /// the tab that remembered it sat closed.
    static func take(_ id: UUID, libraryRootURL: URL) -> Bool {
        guard !held.contains(id), !deleting.contains(id) else { return false }
        let workspace = ReaderChatWorkspaceStore.workspaceURL(
            libraryRootURL: libraryRootURL, chatID: id
        )
        guard FileManager.default.fileExists(atPath: workspace.path) else { return false }
        held.insert(id)
        return true
    }

    static func resume(
        _ chat: UUID?, in tabs: inout ReaderTabCollection, root: URL, listed: Bool = false,
        leave: (UUID) -> Void
    ) {
        let left = tabs.selectedTab?.chatID
        guard chat != left else { return }
        if let chat {
            if listed {
                guard !deleting.contains(chat), held.insert(chat).inserted else { return }
            } else if !take(chat, libraryRootURL: root) {
                return
            }
        }
        if let left { leave(left) }
        tabs.updateSelected(chatID: chat ?? start(libraryRootURL: root))
    }

    /// A conversation of its own for a tab that has none, its workspace made
    /// so there is somewhere for the chat to be.
    ///
    /// Called when the pane is opened, never when a tab is made: a tab nobody
    /// chats in should leave nothing behind in the library.
    static func start(libraryRootURL: URL) -> UUID {
        let id = UUID()
        held.insert(id)
        try? FileManager.default.createDirectory(
            at: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: libraryRootURL, chatID: id),
            withIntermediateDirectories: true
        )
        return id
    }

    static func release(_ id: UUID) {
        held.remove(id)
    }
}

/// The letting go of old chats, which belongs to the launch rather than to a
/// window.
///
/// Done once, by whichever window reads the library first, and never again
/// while the app runs: a chat removed mid-run could be one a tab is about to
/// take up from its saved identifier, or one being read in a window that has
/// not finished opening. Nothing is lost by waiting for the next launch.
@MainActor
enum ReaderChatHousekeeping {
    private static var done = false

    /// - Returns: the chats that went, for a caller that wants to say so.
    @discardableResult
    static func letGoOfOldChats(libraryRootURL: URL) -> [UUID] {
        guard !done else { return [] }
        done = true
        return ReaderChatWorkspaceStore.scrub(
            libraryRootURL: libraryRootURL,
            retention: ReaderChatWorkspaceStore.Retention.chosen(),
            heldBy: OpenReaderChats.inUse
        )
    }
}

/// Which tab session each open window is on.
///
/// The window's tabs are kept under it, and it is taken up again at the next
/// launch, which is how a window comes back to what it was reading. Separate
/// from the chats since a chat belongs to a tab: one window holds one session
/// and as many conversations as it has tabs with the pane opened.
@MainActor
enum OpenReaderWindows {
    private static var held: Set<UUID> = []

    /// - Returns: the session this window keeps its tabs under, and whether it
    ///   is picking up where the app left off — true when no other window held
    ///   one, which is what a launch looks like, and a lone window being
    ///   opened again. Only then are the last window's tabs a fallback.
    static func claim(defaults: UserDefaults = ReaderTabSessionStore.store) -> (session: UUID, resuming: Bool) {
        let resuming = held.isEmpty
        let id = ReaderTabSessionStore.claimingSession(
            from: ReaderTabSessionStore.sessions(defaults: defaults), heldBy: held
        ) ?? UUID()
        held.insert(id)
        return (id, resuming)
    }

    static func release(_ id: UUID) {
        held.remove(id)
    }
}

/// What each message is sent with besides the chapter, said where the
/// reader can see it before sending: the chat being told of a selection or a
/// note should never be a surprise.
private struct ReaderChatAttachmentsLine: View {
    enum PersonalStudy {
        case notShared
        case shared(notedVerses: Int, highlights: Int)
    }

    @ObservedObject var selection: ReaderTextSelectionStore
    /// A selection the reader asked to send without, which is not sent.
    let dismissed: ReaderSelectedPassage?
    let selectedVerse: String?

    private var sent: ReaderSelectedPassage? {
        guard let passage = selection.current, passage != dismissed else { return nil }
        return passage
    }
    let personalStudy: PersonalStudy

    private var parts: [String] {
        var parts: [String] = []
        if let passage = sent {
            parts.append("Selection: \(passage.reference)")
        } else if let selectedVerse {
            parts.append(selectedVerse)
        }
        switch personalStudy {
        case .notShared:
            parts.append("notes and highlights not shared")
        case .shared(0, 0):
            parts.append("no notes or highlights here")
        case .shared(let notedVerses, let highlights):
            var counts: [String] = []
            if notedVerses > 0 { counts.append(notedVerses == 1 ? "1 note" : "\(notedVerses) notes") }
            if highlights > 0 { counts.append(highlights == 1 ? "1 highlight" : "\(highlights) highlights") }
            parts.append("your " + counts.joined(separator: ", "))
        }
        return parts
    }

    private var help: String {
        var help = "Each message is sent with the chapter, the verse marked in the reader"
        help += ", any text selected in it"
        switch personalStudy {
        case .notShared:
            help += ". Your notes and highlights are not, because personal study content is off in AI & Agents settings."
        case .shared:
            help += ", and your own notes and highlights in the chapter."
        }
        if let passage = sent {
            help += "\n\nSelected: “\(passage.text.prefix(300))\(passage.text.count > 300 ? "…" : "")”"
        }
        return help
    }

    var body: some View {
        Label(parts.joined(separator: " · "), systemImage: "paperclip")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .help(help)
    }
}

/// The text selected in the reader, as the reader chat is told it.
///
/// One selection across the reader, as there is one in a document: each
/// paragraph is its own text view, and each keeps its own selection, so
/// selecting in one clears the one before. Told only of the reader's own
/// selecting; see `ReaderTextView.setSelectedRanges`.
@MainActor
final class ReaderTextSelectionStore: ObservableObject {
    @Published private(set) var selection: ReaderSelectedPassage?
    private weak var holder: NSTextView?

    /// The selection, while the text it was made in is still on screen. A
    /// chapter left, or text scrolled far enough away to be put away, takes
    /// its selection with it, as it does from sight.
    var current: ReaderSelectedPassage? {
        holder?.window == nil ? nil : selection
    }

    func textView(_ textView: NSTextView, selected passage: ReaderSelectedPassage?) {
        let previous = holder
        holder = passage == nil ? nil : textView
        if let previous, previous !== textView {
            previous.setSelectedRange(NSRange(location: previous.selectedRange().location, length: 0))
        }
        if selection != passage { selection = passage }
    }
}

private struct ReaderTextSelectionKey: EnvironmentKey {
    static let defaultValue: ReaderTextSelectionStore? = nil
}

extension EnvironmentValues {
    var readerTextSelection: ReaderTextSelectionStore? {
        get { self[ReaderTextSelectionKey.self] }
        set { self[ReaderTextSelectionKey.self] = newValue }
    }
}
