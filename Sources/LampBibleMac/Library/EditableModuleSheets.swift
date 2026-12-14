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
                    TextField("Name", text: $name, selection: $selection)
                        .focused($focused)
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
                .disabled(!LibraryModel.canNameModule(name))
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
    let deckTitles: [String]

    var message: String {
        var items = "all its notes"
        if module.kind == .devotional {
            items = writingIDs.count == 1 ? "1 writing" : "\(writingIDs.count) writings"
            if !deckTitles.isEmpty {
                let count = deckTitles.count == 1 ? "1 deck" : "\(deckTitles.count) decks"
                items += " and \(count) (\(deckTitles.joined(separator: ", ")))"
            }
        }
        return "This deletes “\(module.name)” and \(items). It also removes the module from your other synced devices."
    }
}
