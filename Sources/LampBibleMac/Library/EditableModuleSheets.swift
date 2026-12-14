import LampCore
import LampModuleKit
import SwiftUI

enum EditableModuleRequest: Identifiable {
    case new(LampModuleKind)
    case rename(LampEditableModule)

    var id: String {
        switch self {
        case .new(let kind): "new:\(kind.rawValue)"
        case .rename(let module): "rename:\(module.id)"
        }
    }

    func canSubmit(_ name: String) -> Bool {
        guard LibraryModel.canNameModule(name) else { return false }
        if case .rename(let module) = self {
            return name.trimmingCharacters(in: .whitespacesAndNewlines) != module.name
        }
        return true
    }

    func nameWarning(_ name: String, editable: [LampEditableModule], installed: [LampInstalledModule]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ other: String) -> Bool { trimmed.localizedCaseInsensitiveCompare(other) == .orderedSame }
        let kind: LampModuleKind
        let except: String?
        switch self {
        case .new(let requested): kind = requested; except = nil
        case .rename(let module): kind = module.kind; except = module.id
        }
        if LampPersonalModule.allCases.contains(where: { matches($0.name) }) {
            return "A personal collection already uses this name."
        }
        if editable.contains(where: { $0.kind == kind && !LampExactID.same($0.id, except) && matches($0.name) })
            || installed.contains(where: { $0.kind == kind && matches($0.name) }) {
            return "Another module of this kind already uses this name."
        }
        return nil
    }

    var title: String {
        switch self {
        case .new(let kind): kind == .notes ? "New Notes Module" : "New Writing Module"
        case .rename: "Rename Module"
        }
    }
}

struct EditableModuleSheet: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var selection: TextSelection?
    @State private var name: String
    @State private var details: String
    @State private var saving = false
    @State private var failure: String?
    let request: EditableModuleRequest

    init(_ request: EditableModuleRequest, name: String = "", details: String = "") {
        self.request = request
        if case .rename(let module) = request {
            _name = State(initialValue: module.name)
        } else {
            _name = State(initialValue: name)
        }
        _details = State(initialValue: details)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(request.title).font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Name")
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Name", text: $name, selection: $selection)
                            .focused($focused)
                        if let warning = request.nameWarning(name, editable: model.editableModules, installed: model.modules) {
                            Text(warning).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if case .new = request {
                    GridRow {
                        Text("Description")
                        TextField("Description", text: $details, prompt: Text("Optional"))
                    }
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampSecondary)
                Button(action: save) {
                    if case .new = request { Text("Create") } else { Text("Rename") }
                }
                .buttonStyle(.lampProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!request.canSubmit(name))
            }
            .controlSize(.large)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(24)
        .frame(width: 440)
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            focused = true
            if case .rename = request {
                selection = TextSelection(range: name.startIndex..<name.endIndex)
            }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                switch request {
                case .new(let kind):
                    try await model.createEditableModule(kind: kind, name: name, description: details)
                case .rename(let module):
                    try await model.renameEditableModule(module, name: name)
                }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct EditableModuleDeletion {
    let module: LampEditableModule
    let writingIDs: [String]
    let writingRevision: LampLibrary.PersonalRevision?
    let deckTitles: [String]
    let deckFiles: [LampExactID: DeckFile]

    // Recheck file identities without decoding the decks again.
    struct DeckFile: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init(_ url: URL) throws {
            var info = stat()
            guard stat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    var message: String {
        var items = "all its notes"
        if module.kind == .devotional {
            items = writingIDs.count == 1 ? "1 writing" : "\(writingIDs.count) writings"
            if !deckTitles.isEmpty {
                let count = deckTitles.count == 1 ? "1 deck" : "\(deckTitles.count) decks"
                items += " and \(count) (\(deckTitles.joined(separator: ", ")))"
            }
        }
        let contents = module.kind == .devotional && writingIDs.isEmpty ? "" : " and \(items)"
        let open = module.kind == .notes ? "notes" : "writings"
        return "This deletes “\(module.name)”\(contents). Open \(open) in it close and are deleted with it. "
            + "It also removes the module from your other synced devices."
    }
}
