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
        case editable(LampEditableModule)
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

    static func editable(_ module: LampEditableModule) -> Self {
        Self(
            id: "editable:\(module.id)",
            name: module.name,
            kind: module.kind,
            exportIdentifier: module.id,
            source: .editable(module)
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
        case .editable:
            [.lamp, .markdown]
        case .installed(let module):
            LampLibrary.supportsMarkdownExport(for: module.kind)
                ? [.lamp, .markdown]
                : [.lamp]
        }
    }

    /// Returns the writings with a picture the file's reader won't find.
    @discardableResult
    func export(
        from library: LampLibrary, format: LampModuleExportFormat, to url: URL
    ) async throws -> [LampWritingPictureFault] {
        switch source {
        case .personal(let module):
            return try await library.exportPersonalModule(module, format: format, to: url)
        case .editable:
            return try await library.exportModuleAsWritten(moduleID: exportIdentifier, format: format, to: url)
        case .installed:
            try await library.exportModule(moduleID: exportIdentifier, format: format, to: url)
            return []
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
    // Keep the selection through a library refresh. If the module goes
    // away, core reports that at export time.
    @State private var choices: [ModuleExportChoice]

    @State private var selectedChoiceID: String
    @State private var format = LampModuleExportFormat.lamp
    @State private var errorMessage: String?
    /// The offer of a book's or commentary's media files and the export
    /// running, which outlasts any change to the selection.
    @State private var media = LampExportWithMedia.SheetState()

    init(choices: [ModuleExportChoice], initialChoiceID: String?) {
        _choices = State(initialValue: choices)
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

    private var selectedInstalledModule: LampInstalledModule? {
        guard let choice = selectedChoice, case .installed(let module) = choice.source else { return nil }
        return module
    }

    /// The installed book or commentary chosen, being exported as a
    /// `.lamp`: the only export that can carry its media files, and the
    /// only one counted.
    private var dryRunKey: String? {
        LampExportWithMedia.dryRunKey(installed: selectedInstalledModule, format: format)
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

                if media.offerKey != nil {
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
            .disabled(media.isExporting || media.exported != nil)
            .onChange(of: selectedChoiceID) { _, _ in
                if !supportsMarkdown { format = .lamp }
            }
            .task(id: dryRunKey) { await countMedia(for: dryRunKey) }

            Divider()
            HStack(spacing: 8) {
                if let exported = media.exported {
                    // No tick: it can go on to say what was left out.
                    Text(exported)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.lampProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    if media.isBusyWithMedia {
                        ProgressView().controlSize(.small)
                        Text(media.offerKey == nil ? "Exporting…" : "Exporting with media files…")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.lampSecondary)
                        .disabled(media.isBusyWithMedia)
                    Button("Export…", systemImage: "square.and.arrow.up") {
                        chooseDestinationAndExport()
                    }
                    .buttonStyle(.lampProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedChoice == nil || media.isExporting)
                    .help("Choose where to save the exported module")
                }
            }
            .padding(16)
        }
        .frame(width: 540, height: 440)
        .interactiveDismissDisabled(media.isBusyWithMedia)
        .alert(
            "Module Could Not Be Exported",
            isPresented: Binding(
                get: { errorMessage != nil || media.failed != nil },
                set: { if !$0 { errorMessage = nil; media.dismissFailure() } }
            )
        ) {
            Button("OK") { errorMessage = nil; media.dismissFailure() }
        } message: {
            Text(errorMessage ?? media.failed ?? "The module could not be exported.")
        }
    }

    /// The media rows for a book or commentary: counting, the toggle with
    /// what it would carry and what it would leave out, or why there is
    /// none where that helps.
    @ViewBuilder
    private var mediaRows: some View {
        switch media.offer {
        case nil:
            LabeledContent("Media files") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Counting…")
                        .foregroundStyle(.secondary)
                }
            }
        case .include(_, let size, let notes)?:
            Toggle(isOn: $media.includeMedia) {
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

    /// Asks core what an export with media would carry for the selection
    /// keyed `key`, on the library's actor rather than the main thread. No
    /// key, as for Markdown, counts nothing. A newer selection cancels this
    /// one, and its answer is then dropped.
    private func countMedia(for key: String?) async {
        media.select(key)
        guard let key, let module = selectedInstalledModule else { return }
        let offer = await LampExportWithMedia.offer(for: module, in: model.library)
        guard !Task.isCancelled else { return }
        media.answer(offer, for: key)
    }

    private var formatDescription: String {
        switch format {
        case .lamp:
            if media.exportsMedia {
                "A copy of the original module with its media files inside, for another library or a phone to install with them."
            } else if selectedInstalledModule == nil {
                "A portable snapshot as it stands now. Pictures and recordings aren’t included."
            } else {
                "A lossless copy of the original module, including all metadata, annotations, and structured content."
            }
        case .markdown:
            selectedChoice?.kind == .devotional
                ? LampExportWithMedia.writingsMarkdownDescription : LampExportWithMedia.markdownDescription
        }
    }

    private func chooseDestinationAndExport() {
        guard let choice = selectedChoice else { return }
        if format == .markdown, choice.kind == .devotional { return exportWritings(choice) }
        let panel = savePanel(for: choice)
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        errorMessage = nil
        if media.exportsMedia, case .installed(let module) = choice.source {
            media.start(.withMedia)
            Task {
                media.end(await LampExportWithMedia.export(module, from: model.library, to: destinationURL))
            }
            return
        }
        media.start(.plain)
        Task {
            do {
                let faults = try await choice.export(from: model.library, format: format, to: destinationURL)
                if let said = LampExportWithMedia.exported(choice.name, faults: faults) {
                    media.end(.exported(said))
                } else {
                    dismiss()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            media.endPlain()
        }
    }
}

extension ModuleExportWizard {
    private func savePanel(for choice: ModuleExportChoice) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = "Export \(choice.name)"
        panel.prompt = "Export"
        panel.nameFieldStringValue = choice.exportIdentifier + (format == .lamp ? ".lamp" : ".md")
        panel.allowedContentTypes = format == .lamp
            ? [UTType(exportedAs: "com.neus.lamp-bible.lamp", conformingTo: .data)]
            : [UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)]
        panel.canCreateDirectories = true
        return panel
    }

    /// Writings go out as Markdown, made whole before the person is asked
    /// where: a file, or a folder where they show pictures or recordings.
    private func exportWritings(_ choice: ModuleExportChoice) {
        errorMessage = nil
        media.start(.withMedia)
        Task {
            var destination: URL?
            do {
                let built = try await model.library.buildMarkdown(ofWritingsIn: choice.exportIdentifier)
                defer { built.remove() }
                let panel: NSSavePanel
                if built.isFolder {
                    let open = NSOpenPanel()
                    open.title = "Export \(choice.name)"
                    open.prompt = "Export Here"
                    open.canChooseFiles = false
                    open.canChooseDirectories = true
                    open.canCreateDirectories = true
                    panel = open
                } else {
                    panel = savePanel(for: choice)
                }
                panel.message = LampExportWithMedia.markdownMessage(built)
                guard panel.runModal() == .OK, let url = panel.url else { return media.cancel() }
                destination = url
                let place = try await built.placeAsChosen(at: url)
                if built.isFolder || built.missing > 0 {
                    media.end(.exported(LampExportWithMedia.exported(built, at: place)))
                } else {
                    dismiss()
                }
            } catch {
                media.end(.failed(LampLibraryAddition.exportFailure(
                    error, title: choice.name, file: destination?.lastPathComponent)))
            }
        }
    }
}

extension LampBuiltExport {
    /// Puts it where a panel has just said: a folder in the one chosen, or a
    /// file over the one that is there now, about which the panel has asked,
    /// and over no other. Gives the place it got.
    @discardableResult
    func placeAsChosen(at url: URL) async throws -> URL {
        let there = try? LampFileIdentity(regularFileAt: url)
        return try await Task.detached(priority: .userInitiated) {
            if isFolder { return try place(in: url) }
            try place(at: url, replacing: there)
            return url
        }.value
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
