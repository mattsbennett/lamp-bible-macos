import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI
import UniformTypeIdentifiers

private extension UTType {
    static let lampModuleFile = UTType(
        exportedAs: "com.neus.lamp-bible.lamp",
        conformingTo: .data
    )
}

extension UTType {
    /// Markdown, for importing notes and writing: here, and from Writing's
    /// empty state.
    static let markdownFile = UTType(
        importedAs: "net.daringfireball.markdown",
        conformingTo: .plainText
    )
}

private enum LibraryAdditionPath: String, CaseIterable, Identifiable {
    case installModule
    case importBible
    case importStudyData
    case buildModule

    var id: Self { self }

    var title: String {
        switch self {
        case .installModule: "Install Module"
        case .importBible: "Import a Bible"
        case .importStudyData: "Import Personal Content"
        case .buildModule: "Create Module"
        }
    }

    var sidebarDescription: String {
        switch self {
        case .installModule: "Install a finished .lamp content package"
        case .importBible: "Bring in a USFM, OSIS, XML or SWORD Bible you own"
        case .importStudyData: "Import .md writing or restore Lamp exports"
        case .buildModule: "Validate source .json and build a .lamp file"
        }
    }

    var systemImage: String {
        switch self {
        case .installModule: "shippingbox.and.arrow.backward"
        case .importBible: "text.book.closed"
        case .importStudyData: "arrow.up.arrow.down.square"
        case .buildModule: "hammer"
        }
    }
}

/// Asks whether the modules chosen may replace those installed, once nothing
/// is installing and no error is shown.
struct AsksBeforeReplacingModules: ViewModifier {
    @ObservedObject var model: LibraryModel
    @State private var isShown = false
    /// What the alert asks about. A module held while it is up waits.
    @State private var asked: [LibraryModel.ModuleReplacement] = []
    @State private var oneAtATime = false

    private struct Situation: Equatable {
        let pending: [UUID]
        let isBusy, isShown: Bool
    }

    private var situation: Situation {
        Situation(
            pending: model.pendingModuleReplacements.map(\.id),
            isBusy: model.isImporting || model.errorMessage != nil, isShown: isShown
        )
    }

    func body(content: Content) -> some View {
        let prompt = LampLibraryAddition.replacementPrompt(for: asked.map(\.question))
        content
            .alert(prompt.title, isPresented: $isShown) {
                Button(prompt.replace) { answer(replace: true) }
                if asked.count > 1 {
                    Button("Choose Each") { oneAtATime = true }
                }
                Button(prompt.keep, role: .cancel) { answer(replace: false) }
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text(prompt.message)
            }
            .onChange(of: situation, initial: true) { _, now in
                if now.pending.isEmpty { oneAtATime = false }
                if now.isShown {
                    // Answered in another window.
                    if !asked.contains(where: { now.pending.contains($0.id) }) { isShown = false }
                } else if !now.isBusy, !now.pending.isEmpty {
                    asked = Array(model.pendingModuleReplacements.prefix(oneAtATime ? 1 : now.pending.count))
                    isShown = true
                }
            }
    }

    private func answer(replace: Bool) {
        model.answerModuleReplacements(asked.map(\.id), replace: replace)
    }
}

/// One front door for installing modules, restoring personal data, and authoring
/// module packages. The authoring workspace is embedded so the entire workflow
/// stays in this window.
struct AddToLibraryView: View {
    @EnvironmentObject private var model: LibraryModel
    @StateObject private var moduleStudioModel = ModuleStudioModel()
    @State private var selection = LibraryAdditionPath.installModule
    @State private var showingModuleImporter = false
    @State private var showingBibleImporter = false
    @State private var unlockKey = ""
    @State private var showingStudyDataImporter = false
    @State private var showingNotesMarkdownImporter = false
    @State private var showingDevotionalsMarkdownImporter = false
    /// Whether AI features are shown (`AIFeatures`). Off, Lamp offers no agent
    /// anywhere, so the writing import says nothing about handing the
    /// converting to one.
    @AppStorage(AIFeatures.key) private var aiFeaturesEnabled = AIFeatures.defaultValue
    /// Whether an agent may send an import at all. Off, the prompt would end
    /// in a refusal naming the setting, so the offer says so first.
    @AppStorage(AgentModuleAccessPreferences.allowsWritingStartsKey)
    private var agentAllowsWritingStarts = false
    @State private var hasCopiedAgentPrompt = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Modules") {
                    pathRow(.installModule)
                    pathRow(.importBible)
                    pathRow(.buildModule)
                }

                Section("Personal Data") {
                    pathRow(.importStudyData)
                }
            }
            .navigationTitle("Import or Create Content")
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            switch selection {
            case .installModule:
                ScrollView {
                    installModulePane
                        .frame(maxWidth: 610, alignment: .leading)
                        .padding(40)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            case .importBible:
                ScrollView {
                    importBiblePane
                        .frame(maxWidth: 610, alignment: .leading)
                        .padding(40)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            case .importStudyData:
                ScrollView {
                    importStudyDataPane
                        .frame(maxWidth: 610, alignment: .leading)
                        .padding(40)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            case .buildModule:
                ModuleStudioView(model: moduleStudioModel)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 980, minHeight: 600)
        // A confirmation belongs to the pane that was showing when its import
        // ran. Switching panes, or opening the window again, starts clean.
        .onAppear {
            clearConfirmation()
            if model.pendingWritingImport != nil { selection = .importStudyData }
        }
        .onChange(of: selection) { _, _ in clearConfirmation() }
        .fileImporter(
            isPresented: $showingModuleImporter,
            // Not only `.lamp`: a Bible in another format chosen here is read
            // by the Bible importer rather than refused, so there is no
            // reason the picker cannot offer one.
            allowedContentTypes: [.lampModuleFile, .folder, .data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.install(urls)
            }
        }
        .fileImporter(
            isPresented: $showingBibleImporter,
            // USFM has no system type of its own, and a Bible may be a folder
            // of books; the importer says what it can't read.
            allowedContentTypes: [.folder, .data],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.readTranslation(at: url)
            }
        }
        .sheet(item: $model.pendingTranslationImport) { pending in
            TranslationImportSheet(pending: pending, installed: model.modules) { name, abbreviation, language in
                model.importTranslation(pending, name: name, abbreviation: abbreviation, language: language)
            }
        }
        .fileImporter(
            isPresented: $showingStudyDataImporter,
            allowedContentTypes: [.json, .lampModuleFile],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.importPersonalStudyData(urls)
            }
        }
        .fileImporter(
            isPresented: $showingNotesMarkdownImporter,
            allowedContentTypes: [.markdownFile],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.importPersonalMarkdown(urls, as: .notes)
            }
        }
        .fileImporter(
            isPresented: $showingDevotionalsMarkdownImporter,
            allowedContentTypes: [.markdownFile, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.planWritingImport(urls)
            }
        }
        .sheet(item: $model.pendingWritingImport) { pending in
            WritingImportSheet(
                pending: pending,
                onImport: { model.applyWritingImport(pending, selecting: $0) },
                onCancel: { model.cancelWritingImport(pending) }
            )
        }
        .sheet(item: $model.writingImportReceipt, onDismiss: { model.closeWritingImportReceipt() }) { receipt in
            WritingImportResultSheet(
                receipt: receipt,
                openWriting: { id in
                    if OpenWritingEditors.bringForward(id) { return }
                    openWindow(id: "devotional-editor", value: DevotionalEditorRequest(devotionalID: id))
                },
                openDeck: { id in
                    openWindow(id: "slide-studio", value: SlideStudioRequest(deckID: id))
                }
            )
        }
        .alert(
            "Lamp Bible",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "The operation could not be completed.")
        }
        .modifier(AsksBeforeReplacingModules(model: model))
        .alert(
            "Unlock Module",
            isPresented: Binding(
                get: { model.translationUnlockRequest != nil },
                set: { if !$0 { model.translationUnlockRequest = nil } }
            ),
            presenting: model.translationUnlockRequest
        ) { request in
            TextField("Unlock key", text: $unlockKey)
            Button("Unlock") {
                let key = unlockKey
                unlockKey = ""
                model.translationUnlockRequest = nil
                model.readTranslation(at: request.url, unlockKey: key)
            }
            Button("Cancel", role: .cancel) {
                unlockKey = ""
                model.translationUnlockRequest = nil
            }
            .buttonStyle(.lampSecondary)
        } message: { request in
            Text(request.prompt)
        }
        .alert(
            "Personal Content Imported",
            isPresented: Binding(
                get: { model.studyImportMessage != nil },
                set: { if !$0 { model.studyImportMessage = nil } }
            )
        ) {
            Button("OK") { model.studyImportMessage = nil }
        } message: {
            Text(model.studyImportMessage ?? "Your personal study data was imported.")
        }
    }

    private var installModulePane: some View {
        pathPane(
            title: "Install a .lamp Module",
            systemImage: "shippingbox.and.arrow.backward",
            description: "Open a finished .lamp package to install ready-to-use library content. A module can contain a Bible translation, reading plan, writing, quiz, dictionary, commentary, or book.",
            distinction: "Input: a finished .lamp content module. This adds reference content to your library; it does not restore or alter personal notes and highlights.",
            steps: [
                ("Choose one or more finished .lamp modules.", "Lamp validates each package before adding it to your library. A Bible in another format chosen here is read by Import a Bible instead."),
                ("Use the new content immediately.", "Installed modules appear in their matching library section and can be enabled or disabled in Settings."),
            ]
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Button("Choose .lamp Modules…", systemImage: "folder") {
                    showingModuleImporter = true
                }
                .buttonStyle(.lampProminent)
                .controlSize(.large)
                .disabled(model.isImporting)

                if model.isImporting {
                    ProgressView("Installing modules…")
                }
                confirmation
            }
        }
    }

    private var importBiblePane: some View {
        pathPane(
            title: "Import a Bible You Own",
            systemImage: "text.book.closed",
            description: "Turn a Bible you already have into a translation in your library: USFM, OSIS, Zefania or another XML Bible, or a SWORD module — as a single file, a folder, or a zip. A locked SWORD module opens with the key you bought for it.",
            distinction: "Input: a Bible in another app’s format. Lamp converts it once and keeps the translation in your library, where it syncs like your other modules. Import only Bibles you have the right to use.",
            steps: [
                ("Choose the file, folder or zip.", "For a SWORD module, choose its zip, its folder or its .conf file. Lamp reads it — asking for the key if it's locked — and shows what it found, including anything it had to leave out, such as books outside the 66. A finished .lamp module chosen here is simply installed."),
                ("Name it and import.", "Give the translation a name and abbreviation. Importing the same abbreviation again replaces the earlier import."),
            ]
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Button("Choose a Bible…", systemImage: "folder") {
                    showingBibleImporter = true
                }
                .buttonStyle(.lampProminent)
                .controlSize(.large)
                .disabled(model.isReadingTranslation || model.isImporting)

                if model.isReadingTranslation {
                    ProgressView("Reading the Bible…")
                } else if model.isImporting {
                    ProgressView("Importing…")
                }
                confirmation
            }
        }
    }

    private var importStudyDataPane: some View {
        pathPane(
            title: "Import Personal Content",
            systemImage: "arrow.up.arrow.down.square",
            description: "Bring editable Markdown into My Notes or My Writing, or restore notes and highlights from a structured Lamp Bible export.",
            distinction: "Markdown (.md) imports editable notes or writing. Lamp exports (.json or .lamp) restore structured notes or highlights. None of these install reference-library content.",
            steps: [
                ("Import writing.", "Choose .md files or a whole folder of them. Pictures and recordings they link to, and a deck named after a file, come too. Lamp shows what each file becomes before anything is written, importing the same files again updates their writings rather than adding copies, and the last few imports can be undone."),
                ("Import verse-linked notes.", "A notes .md file is read by its verse headings, such as ## John 3 and ### 3:16."),
                ("Or restore a Lamp export.", "A personal-study .json or .lamp file preserves structured notes or highlights."),
            ]
        ) {
            // One child, because `pathPane` lays its actions out in a row: a
            // second one here is a second column, which is where the agent
            // offer went when it was written as a sibling.
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Button("Import Notes from .md…", systemImage: "note.text") {
                            showingNotesMarkdownImporter = true
                        }
                        .buttonStyle(.lampProminent)

                        Button("Import Writing…", systemImage: LampLibraryPlace.writing.systemImage) {
                            showingDevotionalsMarkdownImporter = true
                        }
                        .buttonStyle(.lampProminent)
                    }

                    Button("Restore Notes or Highlights from .json/.lamp…", systemImage: "archivebox") {
                        showingStudyDataImporter = true
                    }

                    if let last = model.lastWritingImport {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Undo Last Writing Import", systemImage: "arrow.uturn.backward") {
                                model.undoLastWritingImport()
                            }
                            Text("From \(last.sourceName), \(last.undo.importedAt.formatted(date: .abbreviated, time: .shortened)): \(last.undo.writings.count) writing\(last.undo.writings.count == 1 ? "" : "s")\(last.undo.decks.isEmpty ? "" : " and \(last.undo.decks.count) deck\(last.undo.decks.count == 1 ? "" : "s")"). Anything changed since is left as it is.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 6)
                    }
                }
                .controlSize(.large)
                .disabled(model.isImportingStudyData)
                .onAppear { model.refreshWritingImportUndo() }

                if model.isImportingStudyData {
                    ProgressView("Importing study data…")
                }

                agentImportOffer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What someone holding thirty Word files needs to know, said where they
    /// arrive with them.
    ///
    /// The buttons above take Markdown. Everything else — Word, Pages, a notes
    /// app's export — has to be converted first, and an app allowed to read the
    /// library can do that and check it against Lamp before anything is shown
    /// for review. Lamp ships the instructions for it as a bundled skill, and
    /// until now nothing in the app said so: the skill was installed into each
    /// writing's agent workspace, which is the last place to look for a way to
    /// bring in writings that do not exist yet.
    ///
    /// Behind the AI features switch, like every other agent surface: with AI
    /// off Lamp offers no agent anywhere, and this would be the one exception.
    @ViewBuilder private var agentImportOffer: some View {
        if aiFeaturesEnabled {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.vertical, 4)

                Label("Or have an agent prepare the files", systemImage: "sparkles")
                    .font(.headline)

                Text(
                    """
                    The buttons above take Markdown. An app you have allowed \
                    to read your library — Claude Code, Codex, Claude Desktop \
                    — can convert Word, Pages or notes-app exports, check them \
                    against Lamp, and send them here for the same review. \
                    Nothing is imported until you tick it. Give it this, with \
                    the folder they are in:
                    """
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 10) {
                    Text(Self.agentImportPrompt)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            Color.lampTileFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )

                    Button(
                        hasCopiedAgentPrompt ? "Copied" : "Copy",
                        systemImage: hasCopiedAgentPrompt ? "checkmark" : "doc.on.doc"
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.agentImportPrompt, forType: .string)
                        hasCopiedAgentPrompt = true
                    }
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                }

                if !agentAllowsWritingStarts {
                    Label(
                        """
                        An agent needs “Allow agents to start a writing” \
                        turned on before it can send one.
                        """,
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Button("Set Up Other Apps…", systemImage: "gearshape") {
                    SettingsDestination.shared.section = .aiAndAgents
                    SettingsDestination.shared.anchor = .otherApps
                    openSettings()
                }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
            }
            .padding(.top, 8)
        }
    }

    /// Written out rather than built from the skill, which an agent reads for
    /// itself: this only has to get it to the skill. It names `read_skill`
    /// because a terminal agent has no copy on disk to find — the skill is
    /// Lamp's, served over the `lamp` server.
    private static let agentImportPrompt = """
        Bring my writing into Lamp Bible. Read Lamp's import-lamp-writing \
        skill first, with the lamp server's read_skill tool, then follow it. \
        My files are in <folder>.
        """

    /// What the last import did, said beside the button that started it
    /// rather than in a sheet to dismiss.
    ///
    /// A module install reports here; so does a Bible import, whose own
    /// report used to arrive as an alert — two kinds of answer to the same
    /// question, in the same window.
    @ViewBuilder private var confirmation: some View {
        if let message = model.moduleInstallMessage ?? model.translationImportMessage {
            Label {
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func clearConfirmation() {
        model.moduleInstallMessage = nil
        model.translationImportMessage = nil
    }

    private func pathRow(_ path: LibraryAdditionPath) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(path.title)
                Text(path.sidebarDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: path.systemImage)
        }
        .tag(path)
        .padding(.vertical, 4)
    }

    private func pathPane<Actions: View>(
        title: String,
        systemImage: String,
        description: String,
        distinction: String,
        steps: [(title: String, detail: String)],
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(.tint)
                Text(title)
                    .font(.largeTitle.bold())
                Text(description)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GroupBox {
                Label {
                    Text(distinction)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.tint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text("How it works")
                    .font(.headline)
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(.tint, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.title)
                                .font(.headline)
                            Text(step.detail)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                actions()
            }
        }
    }
}
