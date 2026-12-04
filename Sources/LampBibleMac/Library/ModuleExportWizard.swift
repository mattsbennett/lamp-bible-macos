import AppKit
import Combine
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI
import UniformTypeIdentifiers

struct ModuleExportChoice: Identifiable {
    enum Source {
        case personal(LampPersonalModule)
        case installed(LampInstalledModule)
    }

    let id: String
    let name: String
    let kind: LampModuleKind
    let exportIdentifier: String
    let source: Source

    static func personal(_ module: LampPersonalModule) -> Self {
        Self(
            id: "personal:\(module.id)",
            name: module.name,
            kind: module.kind,
            exportIdentifier: module.id,
            source: .personal(module)
        )
    }

    static func installed(_ module: LampInstalledModule) -> Self {
        Self(
            id: "installed:\(module.kind.rawValue):\(module.id)",
            name: module.name,
            kind: module.kind,
            exportIdentifier: module.id,
            source: .installed(module)
        )
    }

    var supportedFormats: [LampModuleExportFormat] {
        switch source {
        case .personal(let module):
            LampLibrary.supportedExportFormats(for: module)
        case .installed(let module):
            LampLibrary.supportsMarkdownExport(for: module.kind)
                ? [.lamp, .markdown]
                : [.lamp]
        }
    }
}

struct ModuleExportRequest: Identifiable {
    let id = UUID()
    let initialChoiceID: String?
}

struct ModuleExportWizard: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: LibraryModel
    let choices: [ModuleExportChoice]

    @State private var selectedChoiceID: String
    @State private var format = LampModuleExportFormat.lamp
    @State private var isExporting = false
    @State private var errorMessage: String?
    /// For a book or commentary: what core's dry run found to carry, once
    /// it has answered for the module chosen. Nil while it counts, and for
    /// every other kind.
    @State private var mediaOffer: LampExportWithMedia.Offer?
    @State private var includeMedia = false
    /// What an export with media carried, shown in place of the footer's
    /// buttons until the sheet is closed.
    @State private var exportedMedia: String?

    init(choices: [ModuleExportChoice], initialChoiceID: String?) {
        self.choices = choices
        let initialID = initialChoiceID.flatMap { requestedID in
            choices.first(where: { $0.id == requestedID })?.id
        } ?? choices.first?.id ?? ""
        _selectedChoiceID = State(initialValue: initialID)
    }

    private var selectedChoice: ModuleExportChoice? {
        choices.first { $0.id == selectedChoiceID }
    }

    private var supportsMarkdown: Bool {
        selectedChoice?.supportedFormats.contains(.markdown) == true
    }

    /// The installed book or commentary chosen, being exported as a
    /// `.lamp`: the only export that can carry its media files.
    private var moduleThatCanCarryMedia: LampInstalledModule? {
        guard format == .lamp, let choice = selectedChoice, case .installed(let module) = choice.source,
              LampExportWithMedia.canCarryMedia(module.kind) else { return nil }
        return module
    }

    private var exportsMedia: Bool {
        guard moduleThatCanCarryMedia != nil, includeMedia, case .include? = mediaOffer else { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Export Personal Module", systemImage: "square.and.arrow.up")
                    .font(.title2.bold())
                Text("Choose a personal or user-installed module and the portable format to create.")
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 24)

            Form {
                Picker("Module", selection: $selectedChoiceID) {
                    ForEach(choices) { choice in
                        Text("\(choice.name) — \(choice.kind.exportDisplayName)")
                            .tag(choice.id)
                    }
                }
                .help("Choose the personal or user-installed module to export")

                if supportsMarkdown {
                    Picker("Format", selection: $format) {
                        Text("Lamp Module (.lamp)")
                            .tag(LampModuleExportFormat.lamp)
                        Text("Markdown (.md)")
                            .tag(LampModuleExportFormat.markdown)
                    }
                    .pickerStyle(.radioGroup)
                    .help("Choose the exported file format")
                } else {
                    LabeledContent("Format") {
                        Text("Lamp Module (.lamp)")
                    }
                    .accessibilityLabel("Format: Lamp Module")
                }

                if moduleThatCanCarryMedia != nil {
                    mediaRows
                }

                LabeledContent("About this format") {
                    Text(formatDescription)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 330, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .disabled(isExporting || exportedMedia != nil)
            .onChange(of: selectedChoiceID) { _, _ in
                if !supportsMarkdown { format = .lamp }
            }
            .task(id: selectedChoiceID) { await countMedia() }

            Divider()
            HStack(spacing: 8) {
                if let exportedMedia {
                    Label(exportedMedia, systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.lampProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    if isExporting, exportsMedia {
                        ProgressView().controlSize(.small)
                        Text("Exporting with media files…")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.lampSecondary)
                        .disabled(isExporting && exportsMedia)
                    Button("Export…", systemImage: "square.and.arrow.up") {
                        chooseDestinationAndExport()
                    }
                    .buttonStyle(.lampProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedChoice == nil || isExporting)
                    .help("Choose where to save the exported module")
                }
            }
            .padding(16)
        }
        .frame(width: 540, height: 440)
        .interactiveDismissDisabled(isExporting && exportsMedia)
        .alert(
            "Module Could Not Be Exported",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The module could not be exported.")
        }
    }

    /// The media rows for a book or commentary: counting, the toggle with
    /// what it would carry and what it would leave out, or why there is
    /// none where that helps.
    @ViewBuilder
    private var mediaRows: some View {
        switch mediaOffer {
        case nil:
            LabeledContent("Media files") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Counting…")
                        .foregroundStyle(.secondary)
                }
            }
        case .include(_, let size, let notes)?:
            Toggle(isOn: $includeMedia) {
                Text("Include media files")
                Text(size)
            }
            .help("Put the module’s pictures and recordings inside the exported file")
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .plainOnly(let reason?)?:
            LabeledContent("Media files") {
                Text(reason)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 330, alignment: .leading)
            }
        case .plainOnly(nil)?:
            EmptyView()
        }
    }

    /// Asks core what an export with media would carry, on the library's
    /// actor rather than the main thread, for the module chosen. A newer
    /// choice cancels this one, whose answer is then dropped.
    private func countMedia() async {
        mediaOffer = nil
        includeMedia = false
        guard let choice = selectedChoice, case .installed(let module) = choice.source,
              LampExportWithMedia.canCarryMedia(module.kind) else { return }
        let offer = await LampExportWithMedia.offer(for: module, in: model.library)
        guard !Task.isCancelled, selectedChoiceID == choice.id else { return }
        mediaOffer = offer
    }

    private var formatDescription: String {
        switch format {
        case .lamp:
            if exportsMedia {
                "A copy of the original module with its media files inside, for another library or a phone to install with them."
            } else if let choice = selectedChoice, case .personal = choice.source {
                "A portable snapshot of the current personal collection, preserving its structured content and metadata."
            } else {
                "A lossless copy of the original module, including all metadata, annotations, and structured content."
            }
        case .markdown:
            "A readable text version of the module. Use the Lamp format when you need to preserve every module feature."
        }
    }

    private func chooseDestinationAndExport() {
        guard let choice = selectedChoice else { return }
        let panel = NSSavePanel()
        panel.title = "Export \(choice.name)"
        panel.prompt = "Export"
        panel.nameFieldStringValue = choice.exportIdentifier + (format == .lamp ? ".lamp" : ".md")
        panel.allowedContentTypes = format == .lamp
            ? [UTType(exportedAs: "com.neus.lamp-bible.lamp", conformingTo: .data)]
            : [UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isExporting = true
        errorMessage = nil
        if exportsMedia, case .installed(let module) = choice.source {
            Task {
                switch await LampExportWithMedia.export(module, from: model.library, to: destinationURL) {
                case .exported(let words):
                    exportedMedia = words
                case .failed(let words):
                    errorMessage = words
                }
                isExporting = false
            }
            return
        }
        Task {
            do {
                switch choice.source {
                case .personal(let module):
                    try await model.library.exportPersonalModule(
                        module,
                        format: format,
                        to: destinationURL
                    )
                case .installed(let module):
                    try await model.library.exportModule(
                        moduleID: module.id,
                        format: format,
                        to: destinationURL
                    )
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }
}

private extension LampModuleKind {
    var exportDisplayName: String {
        switch self {
        case .translation: "Translation"
        case .dictionary: "Dictionary"
        case .commentary: "Commentary"
        case .book: "Book"
        case .devotional: "Writing"
        case .notes: "Notes"
        case .plan: "Reading Plan"
        case .highlights: "Highlights"
        case .quiz: "Quiz"
        }
    }
}
