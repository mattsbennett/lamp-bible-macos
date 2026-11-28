import SwiftUI
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// A skill as the editor and the lists that open it show it: one of the
/// reader's own from the library's catalog, or one of Lamp's, shown and
/// never changed.
struct DevotionalAgentSkill: Identifiable, Equatable {
    let name: String
    let description: String
    let instructions: String
    let isBuiltIn: Bool

    var id: String { name }
}


/// Asks for a skill to be shown or edited: nil for a new one.
struct DevotionalAgentSkillEditorRequest: Identifiable {
    let id = UUID()
    let skill: DevotionalAgentSkill?
}

/// The sheet a skill is written in, from Settings or from a writing.
/// `save` writes it and answers with what went wrong, if anything.
struct DevotionalAgentSkillEditor: View {
    let request: DevotionalAgentSkillEditorRequest
    let save: (String, String, String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var instructions: String
    @State private var errorMessage: String?

    init(
        request: DevotionalAgentSkillEditorRequest,
        save: @escaping (String, String, String) async -> String?
    ) {
        self.request = request
        self.save = save
        _name = State(initialValue: request.skill?.name ?? "")
        _description = State(initialValue: request.skill?.description ?? "")
        _instructions = State(initialValue: request.skill?.instructions ?? "")
    }

    private var isReadOnly: Bool { request.skill?.isBuiltIn == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(
                isReadOnly
                    ? "Built-in Workspace Skill"
                    : request.skill == nil ? "New Library Skill" : "Edit Library Skill"
            )
                .font(.title2.bold())
            if isReadOnly {
                Text("This skill ships with Lamp Bible. You can inspect and copy its definition, but it cannot be changed from a writing workspace.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    definitionField("Name", value: name)
                    definitionField("Description", value: description)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Instructions")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView {
                            Text(instructions)
                                .font(.body.monospaced())
                                .multilineTextAlignment(.leading)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(
                            maxWidth: .infinity,
                            minHeight: 160,
                            maxHeight: .infinity,
                            alignment: .leading
                        )
                        .background(.quaternary.opacity(0.35))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text("Custom skills are stored in your synced Lamp library and can be added to any writing workspace.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Form {
                    TextField("Name", text: $name, prompt: Text("sermon-outline"))
                        .disabled(request.skill != nil)
                    TextField("Description", text: $description, axis: .vertical)
                    LabeledContent("Instructions") {
                        TextEditor(text: $instructions)
                            .font(.body.monospaced())
                            .frame(minHeight: 220)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                    }
                }
                .formStyle(.grouped)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if isReadOnly {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.lampProminent)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.lampSecondary)
                    Button("Save Skill") {
                        // Writing the skill takes its turn on
                        // `WritingWorkspaceFiles`, so the sheet waits for the
                        // answer rather than the window waiting for the write.
                        Task {
                            if let error = await save(
                                name.trimmingCharacters(in: .whitespacesAndNewlines),
                                description.trimmingCharacters(in: .whitespacesAndNewlines),
                                instructions
                            ) {
                                errorMessage = error
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
                    .disabled(
                        !DevotionalAgentWorkspaceStore.isValidSkillName(name)
                        || description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .padding(20)
        .frame(width: 650, height: isReadOnly ? 560 : 480)
    }

    private func definitionField(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
