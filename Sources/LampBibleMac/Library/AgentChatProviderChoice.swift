#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// One of the settings a chat hands to its provider's CLI: which model to run,
/// or how hard to think.
///
/// Lamp names nothing of its own here beyond what the provider itself
/// publishes. The menu offers the provider's default, the names the provider
/// stands behind, and whatever the reader has typed, which is passed on
/// untouched. A list of identifiers baked into an app goes stale the week
/// after it ships, and a reader whose provider has something newer would be
/// stuck with whatever was current when their build was made.
///
/// A choice belongs to the chat it was made in, so two windows can be reading
/// with two models at once. What the app remembers is the default a new chat
/// opens on; see `AgentChatChoices`.
struct AgentChatProviderChoice: View {
    enum Kind {
        case model
        case effort
        /// Antigravity's session mode; see `AgentChatModeChoice`.
        case mode

        var title: String {
            switch self {
            case .model: "Model"
            case .effort: "Effort"
            case .mode: "Mode"
            }
        }

        /// What the button says when nothing has been picked.
        var defaultLabel: String {
            switch self {
            case .model: "Default model"
            case .effort: "Default effort"
            case .mode: "Default mode"
            }
        }

        func defaultsKey(_ provider: AgentChatWireProvider) -> String {
            switch self {
            case .model: AgentChatModelChoice.defaultsKey(provider)
            case .effort: AgentChatEffortChoice.defaultsKey(provider)
            case .mode: AgentChatModeChoice.defaultsKey(provider)
            }
        }

        func offered(_ provider: AgentChatWireProvider) -> [String] {
            switch self {
            case .model: AgentChatModelChoice.aliases(provider)
            case .effort: AgentChatEffortChoice.levels(provider)
            // What the installed Antigravity reports, once asked; until
            // then the asking mode, which every turn can ask for.
            case .mode: [AgentChatModeChoice.asking]
            }
        }

        func hint(_ provider: AgentChatWireProvider) -> String {
            switch self {
            case .model: AgentChatModelChoice.hint(provider)
            case .effort: AgentChatEffortChoice.hint(provider)
            case .mode: AgentChatModeChoice.hint(provider)
            }
        }

        /// Whether a chat with this provider shows this control. Only
        /// Antigravity has modes to choose.
        func isOffered(_ provider: AgentChatWireProvider) -> Bool {
            self != .mode || provider == .antigravity
        }
    }

    let kind: Kind
    let provider: AIProviderCLI
    /// The chat this setting belongs to, as its workspace on disk. The chat
    /// keeps its own choice beside its transcript, which is what lets one
    /// window run a model another window is not on.
    let workspace: URL?
    /// Which chat a mode is chosen for, which decides the modes offered
    /// (`AgentChatModeChoice`): a reader chat's unless said.
    var surface: AgentChatModeChoice.Surface = .reader

    // One key per provider and kind, because a name means nothing to another
    // provider. Stored properties rather than one dynamic key: `@AppStorage`
    // binds to a key when the view is made, and a key that changed underneath
    // it would write the new provider's choice into the old provider's slot.
    @AppStorage(AgentChatModelChoice.defaultsKey(.claude)) private var claudeModel = ""
    @AppStorage(AgentChatModelChoice.defaultsKey(.codex)) private var codexModel = ""
    @AppStorage(AgentChatModelChoice.defaultsKey(.openCode)) private var openCodeModel = ""
    @AppStorage(AgentChatEffortChoice.defaultsKey(.claude)) private var claudeEffort = ""
    @AppStorage(AgentChatEffortChoice.defaultsKey(.codex)) private var codexEffort = ""
    @AppStorage(AgentChatEffortChoice.defaultsKey(.openCode)) private var openCodeEffort = ""
    @AppStorage(AgentChatModelChoice.defaultsKey(.antigravity)) private var antigravityModel = ""
    @AppStorage(AgentChatEffortChoice.defaultsKey(.antigravity)) private var antigravityEffort = ""
    @AppStorage(AgentChatModeChoice.defaultsKey(.antigravity)) private var antigravityMode = ""

    /// This chat's own choices, held by the pane the chat is in so that the
    /// controls and the run all read one copy.
    @Binding var chatChoices: AgentChatChoices
    /// What the installed OpenCode says this model's variants are. Asked of
    /// the CLI, because they differ by model and are not Lamp's to name.
    @State private var variants: [String] = []
    /// What the installed Antigravity says it offers, with its own names for
    /// each, so the reader picks "Gemini 4 Neon" rather than typing its ID.
    @State private var loadedCatalogue: AgentACPCatalogue?

    /// Antigravity's catalogue, for Antigravity only: a chat that has just
    /// switched provider must never offer another provider its model IDs.
    private var antigravity: AgentACPCatalogue? {
        wire == .antigravity ? loadedCatalogue : nil
    }
    @State private var isEditing = false
    @State private var typed = ""

    private var wire: AgentChatWireProvider { provider.wireProvider }

    private var appDefault: Binding<String> {
        switch (kind, wire) {
        case (.model, .claude): $claudeModel
        case (.model, .codex): $codexModel
        case (.model, .openCode): $openCodeModel
        case (.effort, .claude): $claudeEffort
        case (.effort, .codex): $codexEffort
        case (.effort, .openCode): $openCodeEffort
        case (.model, .antigravity): $antigravityModel
        case (.effort, .antigravity): $antigravityEffort
        // Shown for Antigravity alone (`Kind.isOffered`).
        case (.mode, _): $antigravityMode
        }
    }

    private var modelAppDefault: Binding<String> {
        switch wire {
        case .claude: $claudeModel
        case .codex: $codexModel
        case .openCode: $openCodeModel
        case .antigravity: $antigravityModel
        }
    }

    /// For OpenCode this control is the model's variant rather than a setting
    /// of its own. That is the only place OpenCode reads effort from, and one
    /// place for it means the control can never show a level the run would not
    /// use.
    private var editsTheModelsVariant: Bool {
        kind == .effort && AgentChatEffortChoice.isCarriedByTheModel(wire)
    }

    /// The model this chat is on.
    private func model(in choices: AgentChatChoices) -> String {
        choices.value(
            for: AgentChatModelChoice.defaultsKey(wire),
            orAppDefault: modelAppDefault.wrappedValue
        ) ?? ""
    }

    private var chatModel: String { model(in: chatChoices) }

    private var value: String {
        if editsTheModelsVariant {
            return AgentChatOpenCodeVariants.chosen(in: chatModel) ?? ""
        }
        return chatChoices.value(
            for: kind.defaultsKey(wire), orAppDefault: appDefault.wrappedValue
        ) ?? ""
    }

    private var offered: [String] {
        if editsTheModelsVariant { return variants }
        if let antigravity {
            switch kind {
            case .model: return antigravity.models.map(\.value)
            case .effort:
                if let levels = antigravity.levels(for: chatModel) { return levels.map(\.value) }
            case .mode: return antigravity.offeredModes(on: surface).map(\.value)
            }
        }
        return kind.offered(wire)
    }

    /// The modes Antigravity reports that Lamp holds back, shown in the
    /// menu but not chosen, so the reader knows they exist and why.
    private var heldBack: [String] {
        guard kind == .mode, let antigravity else { return [] }
        return antigravity.modes.map(\.value).filter { !AgentChatModeChoice.isOffered($0, on: surface) }
    }

    /// What a menu calls a value: the provider's own name where it gives one.
    private func title(_ value: String) -> String {
        guard let antigravity else { return value }
        switch kind {
        case .model: return antigravity.modelName(value)
        case .effort: return antigravity.levelName(value, model: chatModel)
        case .mode: return antigravity.modeName(value)
        }
    }

    /// The default, named where the provider says what it is.
    private var defaultTitle: String {
        if kind == .model, let antigravity, let model = antigravity.defaultModel {
            return "\(provider.shortName) default (\(antigravity.modelName(model)))"
        }
        return "\(provider.shortName) default"
    }

    /// For a mode, one Lamp does not offer — kept from before, or typed —
    /// counts as none: the turn asks for the asking mode instead.
    private var chosen: String? {
        let chosen = AgentChatModelChoice.canonical(value)
        if kind == .mode, let mode = chosen, !AgentChatModeChoice.isOffered(mode, on: surface) { return nil }
        return chosen
    }

    /// What the chosen mode lets the assistant do without asking, if it
    /// acts unasked.
    private var chosenWarning: String? {
        guard kind == .mode, let chosen else { return nil }
        return AgentChatModeChoice.warning(chosen, on: surface)
    }

    /// Whether this setting can reach the provider as things stand.
    private var isAvailable: Bool {
        switch kind {
        case .model, .mode: true
        case .effort:
            AgentChatEffortChoice.isAvailable(provider: wire, model: chatModel)
                && antigravity?.levels(for: chatModel)?.isEmpty != true
        }
    }

    var body: some View {
        // Always drawn, even where it cannot be set yet: a control that came
        // and went as a model was named would leave the row jumping about, and
        // what it would say instead is worth saying.
        picker
            .task(id: variantRequest) { await loadVariants() }
            .task(id: wire) { await loadAntigravity() }
    }

    private var picker: some View {
        Menu {
            if isAvailable {
                // Antigravity's own default mode is one of those it lists,
                // and is what a chat with none chosen asks for.
                if kind != .mode {
                    Button {
                        choose("")
                    } label: {
                        Label(defaultTitle, systemImage: chosen == nil ? "checkmark" : "")
                    }
                }
                if !offered.isEmpty {
                    if kind != .mode { Divider() }
                    ForEach(offered, id: \.self) { option in
                        Button {
                            choose(option)
                        } label: {
                            Label(title(option), systemImage: isChecked(option) ? "checkmark" : "")
                            // A menu draws a second line of a label as its
                            // subtitle, under the name.
                            if kind == .mode, let warning = AgentChatModeChoice.warning(option, on: surface) {
                                Text(warning)
                            }
                        }
                    }
                }
                if !heldBack.isEmpty {
                    Divider()
                    ForEach(heldBack, id: \.self) { option in
                        Button(title(option)) {}
                            .disabled(true)
                            .help(AgentChatModeChoice.heldBackReason(option, on: surface))
                    }
                }
                // A mode is one Antigravity reports, never one typed: a
                // typed one would be held back anyway.
                if kind != .mode {
                    Divider()
                    // Something the reader knows and this build does not: the
                    // only way a picker outlives the list it was written with.
                    Button(chosen == nil || offered.contains(chosen ?? "") ? "Other \(kind.title)…" : "Change…") {
                        typed = value
                        isEditing = true
                    }
                }
            } else {
                Text(unavailableReason)
            }
        } label: {
            ChatControlMenuLabel(
                title: chosen.map(title) ?? kind.defaultLabel,
                systemImage: chosenWarning == nil ? nil : "exclamationmark.triangle",
                isPlaceholder: chosen == nil,
                // Capped rather than sized to its content: a qualified model
                // name runs to forty characters, and in the reader's sidebar
                // that would push what sits beside it off the edge. Cut in
                // the middle it keeps its family and its date, and the
                // tooltip carries the whole of it.
                maxTitleWidth: kind == .model ? 150 : 110
            )
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ChatControlButtonStyle())
        // Its own width, always: the default labels are short, and a pop-up
        // offered less than its title squeezed "Default model" to "Defa…model".
        .fixedSize()
        .help(helpText)
        .accessibilityLabel(kind.title)
        .accessibilityValue(chosen.map(title) ?? (kind == .mode ? title(AgentChatModeChoice.asking) : defaultTitle))
        .accessibilityHint(chosenWarning ?? "")
        .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(kind.title).font(.headline)
                TextField("Default", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                    .onSubmit { commit() }
                Text(kind.hint(wire))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 260, alignment: .leading)
                HStack {
                    Button("Use Default") {
                        typed = ""
                        commit()
                    }
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                    Spacer()
                    Button("Done") { commit() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.lampProminent)
                        .controlSize(.small)
                }
            }
            .padding(14)
        }
    }

    /// Whether `option` is what this chat runs with; a chat with no mode
    /// chosen runs in the asking one.
    private func isChecked(_ option: String) -> Bool {
        kind == .mode ? (chosen ?? AgentChatModeChoice.asking) == option : chosen == option
    }

    private var helpText: String {
        guard isAvailable else { return unavailableReason }
        if kind == .mode, chosen == nil {
            return "Mode: \(title(AgentChatModeChoice.asking)), which asks before edits and commands"
        }
        guard let chosen else {
            return "\(kind.title): whatever \(provider.shortName) uses by default"
        }
        let named = title(chosen)
        let said = named == chosen ? "\(kind.title): \(chosen)" : "\(kind.title): \(named) (\(chosen))"
        return chosenWarning.map { "\(said). \($0)" } ?? said
    }

    /// Why this control cannot be set. OpenCode has no effort setting of its
    /// own — a variant of the model is where it reads one — so until a model
    /// is named there is nothing to name a variant of.
    private var unavailableReason: String {
        if antigravity?.levels(for: chatModel)?.isEmpty == true {
            return "This model has no thinking level to set."
        }
        return "Name a model first: \(provider.shortName) sets effort as a variant of the model."
    }

    private func commit() {
        choose(typed)
        isEditing = false
    }

    /// Which choice this control writes, and what the app remembers of it. For
    /// OpenCode's effort that is the model, because the variant it sets lives
    /// on the model's own name.
    private var writtenKey: String {
        editsTheModelsVariant ? AgentChatModelChoice.defaultsKey(wire) : kind.defaultsKey(wire)
    }

    private var writtenAppDefault: Binding<String> {
        editsTheModelsVariant ? modelAppDefault : appDefault
    }

    private func choose(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = editsTheModelsVariant
            ? AgentChatOpenCodeVariants.applying(variant: trimmed, to: chatModel)
            : trimmed
        if let workspace,
           let saved = try? AgentChatChoicesStore.setting(written, for: writtenKey, over: chatChoices, in: workspace) {
            chatChoices = saved
        } else {
            chatChoices.set(written, for: writtenKey)
        }
        // A mode that acts without asking is chosen chat by chat, so no new
        // chat opens in one nobody chose for it.
        if kind == .mode, AgentChatModeChoice.warning(written, on: surface) != nil { return }
        // And what the app remembers, so the next new chat opens on this one's
        // choice rather than on the provider's default. Chats already open keep
        // what was pinned into them.
        writtenAppDefault.wrappedValue = written
    }

    private func loadAntigravity() async {
        guard wire == .antigravity else {
            loadedCatalogue = nil
            return
        }
        let answer = await AntigravityCatalogue.catalogue()
        // A load the provider changed under has been replaced; its answer is
        // for a picker no longer showing.
        guard !Task.isCancelled else { return }
        loadedCatalogue = answer
    }

    private func loadVariants() async {
        guard editsTheModelsVariant else { return }
        variants = await OpenCodeVariantCatalogue.variants(of: chatModel, workspace: workspace)
    }

    /// Asked again whenever the answer could differ: another model has another
    /// model's variants, and another project directory another OpenCode
    /// configuration.
    private var variantRequest: String {
        "\(workspace?.path ?? "")|\(chatModel)"
    }
}

/// A chat's own choices, read from beside its transcript and pinned to what
/// the chat is running with.
///
/// Pinned when a chat is first shown and again when it changes provider: each
/// provider has a model and an effort of its own, which were never pinned
/// while another was current. Without pinning, a chat is still only following
/// what the app remembers — and the app remembers whatever was picked last in
/// any window, so a pick made in a second window would move the first with it.
@MainActor
enum AgentChatOwnChoices {
    static func pinned(in workspace: URL, appProviderID: String) -> AgentChatChoices {
        let loaded = AgentChatChoicesStore.load(in: workspace)
        let current = AIProviderCLI(
            rawValue: loaded.value(
                for: AgentChatChoices.providerKey, orAppDefault: appProviderID
            ) ?? appProviderID
        ) ?? .codex
        let wire = current.wireProvider
        let result = AgentChatChoicesPin.pinning(
            loaded,
            providerID: current.rawValue,
            provider: wire,
            model: UserDefaults.standard.string(forKey: AgentChatModelChoice.defaultsKey(wire)) ?? "",
            effort: UserDefaults.standard.string(forKey: AgentChatEffortChoice.defaultsKey(wire)) ?? "",
            mode: UserDefaults.standard.string(forKey: AgentChatModeChoice.defaultsKey(wire)) ?? ""
        )
        if result.changed { try? AgentChatChoicesStore.save(result.choices, in: workspace) }
        return result.choices
    }
}

/// What the installed OpenCode says each of its models can vary.
///
/// Asked of the CLI once per project directory for the app's run: `opencode
/// api GET /api/model` is its published list, a CLI does not change under a
/// running app, and the alternative is a process launch every time a menu is
/// drawn. A failed or empty answer is not kept, so a reader who signs OpenCode
/// in while Lamp is open is not told for the rest of the session that their
/// models have no variants.
@MainActor
enum OpenCodeVariantCatalogue {
    private static var byDirectory: [String: [String: [String]]] = [:]

    static func variants(of model: String?, workspace: URL?) async -> [String] {
        guard AgentChatModelChoice.canonical(model) != nil else { return [] }
        let directory = workspace ?? FileManager.default.homeDirectoryForCurrentUser
        if let known = byDirectory[directory.path] {
            return AgentChatOpenCodeVariants.variants(of: model, in: known)
        }
        let result = await AgentCLIProcessRunner().run(
            executableName: AIProviderCLI.openCode.executable,
            arguments: AgentChatOpenCodeVariants.probeArguments,
            workingDirectory: directory
        )
        guard result.exitCode == 0 else { return [] }
        let catalogue = AgentChatOpenCodeVariants.parse(result.output)
        guard !catalogue.isEmpty else { return [] }
        byDirectory[directory.path] = catalogue
        return AgentChatOpenCodeVariants.variants(of: model, in: catalogue)
    }
}

/// What the installed Antigravity offers, asked once for the app's run.
///
/// Like OpenCode's variants: a CLI does not change under a running app, the
/// question opens an `agy acp` session, and a failed answer is not kept, so a
/// reader who signs in while Lamp is open is asked again. Both of a chat's
/// controls ask at once, so they share the one question in flight.
@MainActor
enum AntigravityCatalogue {
    private static var known: AgentACPCatalogue?
    private static var asking: Task<AgentACPCatalogue?, Never>?

    static func catalogue() async -> AgentACPCatalogue? {
        if let known { return known }
        if let asking { return await asking.value }
        let task = Task { await AIProviderCommandRunner.antigravityCatalogue() }
        asking = task
        let answer = await task.value
        asking = nil
        if let answer, !answer.models.isEmpty { known = answer }
        return answer
    }
}

/// The title of one of a chat's menus, with the chevron that says it opens.
struct ChatControlMenuLabel: View {
    let title: String
    var systemImage: String?
    /// The provider's own default, said in a quieter voice than a choice.
    var isPlaceholder = false
    var maxTitleWidth: CGFloat?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isPlaceholder ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .frame(maxWidth: maxTitleWidth, alignment: .leading)
                .fixedSize(horizontal: maxTitleWidth == nil, vertical: false)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
        }
    }
}

/// A chat's quiet controls: no bezel until the pointer is over one, as in
/// the title bars of Mail and Messages, so the conversation is what the eye
/// meets rather than a row of grey lozenges above it.
struct ChatControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChatControlButtonBody(configuration: configuration)
    }
}

private struct ChatControlButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 22)
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.12 : (isHovered && isEnabled ? 0.07 : 0)),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { isHovered = $0 }
    }
}
