import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct VerseHighlightEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: LibraryModel

    let verse: LampVerse
    /// The verse's translation, as this opened: the reader behind it moves to
    /// another when sync removes the one it is on.
    @State private var translationID: String?

    @State private var selection: NSRange
    @State private var color = StudyHighlightPalette.colors[0].hex
    @State private var style = LampHighlightStyle.highlight
    @State private var sets: [LampHighlightSet] = []
    @State private var selectedSetID = ""
    @State private var themes: [LampHighlightTheme] = []
    @State private var showingNewSet = false
    @State private var showingDeleteSet = false
    @State private var showingSaveTheme = false
    @State private var newSetName = ""
    @State private var newSetDescription = ""
    /// The set chosen as the theme's sheet opened. The picker goes back to the
    /// default where that set is deleted meanwhile, and the theme must not.
    @State private var themeSet: (id: String, translationID: String?) = ("", nil)
    @State private var themeName = ""
    @State private var themeDescription = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(verse: LampVerse, translationID: String?) {
        self.verse = verse
        _translationID = State(initialValue: translationID)
        _selection = State(initialValue: NSRange(location: 0, length: verse.text.utf16.count))
    }

    /// The translation's ORIGINAL id, because a highlight set is a synced
    /// identity and must read the same on every device whatever that device
    /// calls the module today. Core normalises what it writes; an id passed
    /// in explicitly is taken as given, so this has to be right here.
    private var defaultSetID: String {
        guard let translationID else {
            return "personal-highlights:translation"
        }
        return LibraryModel.defaultHighlightSetID(of: translationID)
    }

    /// What is already highlighted here, and the way to remove one of them.
    ///
    /// Without this the editor could only add. A highlight over the wrong
    /// words could be covered by another or cleared along with every other
    /// highlight on the verse, but not taken off by itself.
    @ViewBuilder
    private var existingHighlights: some View {
        let highlights = model.personalHighlights(for: verse.id).filter {
            LampTranslationID.sameTranslation($0.translationID, translationID ?? "")
        }
        if !highlights.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Already Highlighted")
                    .font(.headline)
                ForEach(highlights) { highlight in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(nsColor: readerColor(highlight.color) ?? .systemYellow))
                            .frame(width: 13, height: 13)
                        Text(words(of: highlight))
                            .lineLimit(1)
                        Text(setName(highlight.setID))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            remove(highlight)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Remove this highlight")
                    }
                }
            }
        }
    }

    /// The words a highlight covers, for telling two of them apart.
    private func words(of highlight: LampVerseHighlight) -> String {
        let indices = Array(verse.text.indices) + [verse.text.endIndex]
        guard highlight.startOffset >= 0,
              highlight.endOffset > highlight.startOffset,
              highlight.endOffset < indices.count
        else { return verse.text }
        return String(verse.text[indices[highlight.startOffset]..<indices[highlight.endOffset]])
    }

    private func setName(_ setID: String) -> String {
        if LampExactID.same(setID, defaultSetID) { return "My Highlights" }
        return sets.first { LampExactID.same($0.id, setID) }?.name ?? ""
    }

    private func readerColor(_ hex: String?) -> NSColor? {
        guard let hex else { return nil }
        var value: UInt64 = 0
        guard Scanner(string: hex.hasPrefix("#") ? String(hex.dropFirst()) : hex)
            .scanHexInt64(&value), hex.count >= 6 else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private func remove(_ highlight: LampVerseHighlight) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await model.deleteVerseHighlight(highlight)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deleteSelectedSet() {
        let id = selectedSetID
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await model.deleteHighlightSet(id: id)
                selectedSetID = defaultSetID
                await loadSets()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private var selectedCharacterRange: ReaderTextRange? {
        ReaderTextRangeMapper.characterRange(in: verse.text, utf16Range: selection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Highlight \(model.describeVerse(verse.id, in: translationID))")
                    .font(.title2.bold())
                Text("Select the exact words to highlight, then choose a set, color, and style.")
                    .foregroundStyle(.secondary)
            }

            SelectableVerseText(text: verse.text, selection: $selection)
                .frame(minHeight: 150)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(.separator)
                }

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 14) {
                GridRow {
                    Text("Highlight Set")
                    HStack {
                        Picker("Highlight Set", selection: $selectedSetID) {
                            Text("My Highlights").tag(defaultSetID)
                            ForEach(sets.filter { !LampExactID.same($0.id, defaultSetID) }) { set in
                                Text(set.name).tag(set.id)
                            }
                        }
                        .labelsHidden()
                        Button("New Set…", systemImage: "plus") { showingNewSet = true }
                        Button("Delete Set…", systemImage: "trash", role: .destructive) {
                            showingDeleteSet = true
                        }
                        // The default set is where an ordinary highlight goes,
                        // so deleting it would only mean the next highlight
                        // made it again, empty.
                        .disabled(LampExactID.same(selectedSetID, defaultSetID))
                    }
                }
                if !themes.isEmpty {
                    GridRow {
                        Text("Theme")
                        Menu("Apply a Theme") {
                            ForEach(themes) { theme in
                                Button(theme.name) {
                                    color = theme.color
                                    style = theme.style
                                }
                            }
                        }
                    }
                }
                GridRow {
                    Text("Style")
                    LampSegmentedPicker(
                        "Style",
                        selection: $style,
                        items: LampHighlightStyle.allCases.map { .init(id: $0, title: $0.displayName) }
                    )
                    .controlSize(.small)
                }
                GridRow {
                    Text("Color")
                    HStack(spacing: 12) {
                        ForEach(StudyHighlightPalette.colors) { item in
                            Button {
                                color = item.hex
                            } label: {
                                Circle()
                                    .fill(item.color.opacity(0.82))
                                    .frame(width: 26, height: 26)
                                    .overlay {
                                        if color == item.hex {
                                            Circle().stroke(.primary, lineWidth: 2).padding(2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(item.name)
                        }
                        Button("Save Theme…", systemImage: "bookmark") {
                            themeSet = (selectedSetID.isEmpty ? defaultSetID : selectedSetID, translationID)
                            showingSaveTheme = true
                        }
                        .buttonStyle(.lampSecondary)
                        .controlSize(.small)
                    }
                }
            }

            if selectedCharacterRange == nil {
                Label("Select one or more characters in the verse.", systemImage: "selection.pin.in.out")
                    .foregroundStyle(.orange)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            existingHighlights

            Spacer()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(isWorking ? "Saving…" : "Save Highlight") { save() }
                    .buttonStyle(.lampProminent)
                    .controlSize(.small)
                    .disabled(selectedCharacterRange == nil || isWorking)
            }
        }
        .padding(24)
        .frame(minWidth: 680, minHeight: 500)
        // Read again after a pass, which can fold the chosen set away. The
        // model says so: a reader tab's own host is not given the sync
        // controller.
        .task(id: model.highlightSets) { await loadSets() }
        .onChange(of: selectedSetID) { _, _ in Task { await loadThemes() } }
        .confirmationDialog(
            "Delete this highlight set?",
            isPresented: $showingDeleteSet,
            titleVisibility: .visible
        ) {
            Button("Delete Set", role: .destructive) { deleteSelectedSet() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every highlight in \(setName(selectedSetID)) goes with it, in this translation and any other. Highlights in your other sets are not affected.")
        }
        .sheet(isPresented: $showingNewSet) {
            HighlightNameSheet(
                title: "New Highlight Set", prompt: "Name", action: "Create",
                name: $newSetName, description: $newSetDescription, save: createSet
            ) { EmptyView() }
            .frame(width: 440)
        }
        .sheet(isPresented: $showingSaveTheme) {
            HighlightNameSheet(
                title: "Save Highlight Theme", prompt: "Theme Name", action: "Save",
                name: $themeName, description: $themeDescription, save: saveTheme
            ) {
                Circle().fill((Color(lampHex: color) ?? .yellow).opacity(0.8))
                    .frame(width: 24, height: 24)
                Text(style.displayName)
            }
            .frame(width: 460)
        }
    }

    static func selectionAfterRefresh(
        _ selected: String, available: [String], defaultID: String
    ) -> String {
        available.contains(where: { LampExactID.same($0, selected) }) ? selected : defaultID
    }

    private func loadSets() async {
        guard let translationID else { return }
        do {
            let refreshed = try await model.library.highlightSets(translationID: translationID)
            guard !Task.isCancelled else { return }
            sets = refreshed
            let selection = Self.selectionAfterRefresh(
                selectedSetID, available: sets.map(\.id), defaultID: defaultSetID
            )
            if !LampExactID.same(selection, selectedSetID) {
                // A confirmation for the old set must never delete the one now chosen.
                showingDeleteSet = false
                selectedSetID = selection
            }
            await loadThemes()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadThemes() async {
        guard !selectedSetID.isEmpty else { return }
        themes = (try? await model.library.highlightThemes(setID: selectedSetID)) ?? []
    }

    private func saveTheme() async throws {
        try await Self.save(
            LampHighlightTheme(
                setID: themeSet.id, color: color, style: style, name: themeName, description: themeDescription
            ),
            translationID: themeSet.translationID, in: model.library
        )
        await loadThemes()
        showingSaveTheme = false
        themeName = ""
        themeDescription = ""
    }

    /// Saves a theme, making the translation's default set where that is the
    /// theme's: nothing may have been highlighted in it yet. Any other set was
    /// there to be chosen, so one that is missing has been deleted since, and
    /// stays deleted.
    static func save(_ theme: LampHighlightTheme, translationID: String?, in library: LampLibrary) async throws {
        let isDefault = translationID.map {
            LampExactID.same(theme.setID, LibraryModel.defaultHighlightSetID(of: $0))
        } ?? false
        do {
            if isDefault, let translationID { _ = try await library.ensureDefaultHighlightSet(translationID: translationID) }
            try await library.saveHighlightTheme(theme)
        } catch {
            if !isDefault, let sets = try? await library.highlightSets(),
               !sets.contains(where: { LampExactID.same($0.id, theme.setID) }) {
                throw HighlightNameError.setIsGone
            }
            throw HighlightNameError.themeNotSaved
        }
    }

    private func createSet() async throws {
        guard let translationID else { throw HighlightNameError.setNotSaved }
        let saved = try await Self.save(
            LampHighlightSet(name: newSetName, description: newSetDescription, translationID: translationID),
            in: model.library
        )
        sets.append(saved)
        sets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        selectedSetID = saved.id
        showingNewSet = false
        newSetName = ""
        newSetDescription = ""
    }

    static func save(_ set: LampHighlightSet, in library: LampLibrary) async throws -> LampHighlightSet {
        do {
            return try await library.saveHighlightSet(set)
        } catch {
            throw HighlightNameError.setNotSaved
        }
    }

    private func save() {
        guard let range = selectedCharacterRange, let translationID else { return }
        // A refresh can reset the picker while this save waits to run.
        let setID = selectedSetID.isEmpty ? defaultSetID : selectedSetID
        isWorking = true
        Task {
            do {
                try await model.saveVerseHighlight(
                    reference: verse.id,
                    startOffset: range.startOffset,
                    endOffset: range.endOffset,
                    style: style,
                    color: color,
                    setID: setID,
                    translationID: translationID
                )
                dismiss()
            } catch LampLibraryError.highlightSetNotFound {
                await loadSets()
                errorMessage = "This highlight set has been deleted. Choose another set, then save the highlight."
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// Why a set or theme just named wasn't saved, for the sheet it was named in.
enum HighlightNameError: LocalizedError {
    case setIsGone, themeNotSaved, setNotSaved

    var errorDescription: String? {
        switch self {
        case .setIsGone: "This highlight set has been deleted. Cancel, choose another set, then save the theme."
        case .themeNotSaved: "Lamp couldn’t save this theme. Try again."
        case .setNotSaved: "Lamp couldn’t create this set. Try again."
        }
    }
}

/// Names a new highlight set or theme. It stays up, with what was typed and
/// the reason, when `save` fails; whoever shows it takes it down.
struct HighlightNameSheet<Detail: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String
    let action: String
    @Binding var name: String
    @Binding var description: String
    let save: @MainActor () async throws -> Void
    @ViewBuilder let detail: Detail
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.bold())
            TextField(prompt, text: $name)
            TextField("Description (optional)", text: $description)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                detail
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action) { startSaving() }
                    .buttonStyle(.lampProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
            }
        }
        .padding(24)
    }

    private func startSaving() {
        isSaving = true
        errorMessage = nil
        Task {
            do { try await save() } catch { errorMessage = error.localizedDescription }
            isSaving = false
        }
    }
}

private struct SelectableVerseText: NSViewRepresentable {
    let text: String
    @Binding var selection: NSRange

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSScrollView {
        // Lamp's text view, which asks the AI switch each time Writing
        // Tools are offered.
        let scrollView = LampTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.font = .systemFont(ofSize: 20)
        textView.string = text
        textView.setSelectedRange(selection)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text { textView.string = text }
        if textView.selectedRange() != selection { textView.setSelectedRange(selection) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var selection: NSRange

        init(selection: Binding<NSRange>) {
            _selection = selection
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            selection = textView.selectedRange()
        }
    }
}

private extension LampHighlightStyle {
    var displayName: String {
        switch self {
        case .highlight: "Highlight"
        case .underlineSolid: "Underline"
        case .underlineDashed: "Dashed"
        case .underlineDotted: "Dotted"
        }
    }
}
