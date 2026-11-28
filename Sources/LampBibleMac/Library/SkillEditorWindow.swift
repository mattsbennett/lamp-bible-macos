import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Which skill a skill window shows: one of the reader's own by name, one of
/// Lamp's, or a new one. A new one made from a writing is ticked in that
/// writing once it is saved.
struct SkillEditorRequest: Hashable, Codable {
    var name: String?
    var isBuiltIn = false
    /// The workspace of the writing a new skill was asked for from, by path.
    var writingWorkspacePath: String?
}

/// A skill's own window: its name, when to use it, its instructions, and the
/// reference files it reads, each written as Markdown source.
///
/// A window rather than a writing (`decisions/0051`): a skill belongs to the
/// library, not to one writing, and its Markdown is the instructions an agent
/// reads, byte for byte, which the writing editor would reformat. Saving is
/// a button, never automatic, because a save rewrites every writing that
/// uses the skill. Lamp's own skills open read-only.
struct SkillEditorWindow: View {
    static let sceneID = "skill-editor"

    let request: SkillEditorRequest
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    /// Each reference's text as last read or saved, and as edited now.
    @State private var savedReferences: [String: String] = [:]
    @State private var references: [String: String] = [:]
    @State private var savedDescription = ""
    @State private var savedInstructions = ""
    @State private var selectedFile = "SKILL.md"
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var isNew = true
    @State private var errorMessage: String?
    @State private var newReferenceName = ""
    @State private var isNamingReference = false
    @State private var referenceToRemove: String?

    private var isReadOnly: Bool { request.isBuiltIn }

    private var hasChanges: Bool {
        description != savedDescription || instructions != savedInstructions || references != savedReferences
    }

    /// SKILL.md, then each reference by path.
    private var files: [String] { ["SKILL.md"] + references.keys.sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            HStack(alignment: .top, spacing: 12) {
                // The list only once there is more than SKILL.md to choose.
                if files.count > 1 {
                    fileList.frame(width: 200)
                }
                detail
            }
            footer
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 480)
        .task(id: request) { await load() }
        .navigationTitle(isNew ? "New Skill" : name)
        .alert("Name the reference", isPresented: $isNamingReference) {
            TextField("word-list", text: $newReferenceName)
            Button("Add") { addReference() }
            Button("Cancel", role: .cancel) { newReferenceName = "" }
        } message: {
            Text("A Markdown file in this skill's references folder, which its instructions can point the assistant to.")
        }
        .confirmationDialog(
            "Remove “\(referenceToRemove ?? "")”?",
            isPresented: Binding(get: { referenceToRemove != nil }, set: { if !$0 { referenceToRemove = nil } }),
            titleVisibility: .visible,
            presenting: referenceToRemove
        ) { path in
            Button("Remove", role: .destructive) { Task { await removeReference(path) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It leaves this skill on all your Macs.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isNew {
                TextField("Name", text: $name, prompt: Text("sermon-outline"))
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                Text("Lowercase letters and numbers, joined by hyphens. It can't be changed once saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(name).font(.title2.bold())
                if isReadOnly {
                    Text("One of Lamp's own skills, shown as it ships. It can be turned off in Settings, but not changed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(files, id: \.self, selection: Binding(
                get: { selectedFile }, set: { if let file = $0 { selectedFile = file } }
            )) { file in
                Text(file)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .listStyle(.bordered)
            if !isReadOnly, !isNew {
                HStack {
                    Button("New Reference…", systemImage: "plus") { isNamingReference = true }
                    Spacer()
                    if selectedFile != "SKILL.md" {
                        Button("Remove", systemImage: "minus") { referenceToRemove = selectedFile }
                            .labelStyle(.iconOnly)
                            .help("Remove this reference from the skill")
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if selectedFile == "SKILL.md" {
            VStack(alignment: .leading, spacing: 8) {
                Text("When to use it").font(.caption).foregroundStyle(.secondary)
                TextField(
                    "When to use it", text: $description,
                    prompt: Text("When asked to outline a sermon from a passage…"), axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .disabled(isReadOnly)
                Text("Instructions").font(.caption).foregroundStyle(.secondary)
                MarkdownTextEditor(
                    text: $instructions, selection: $selection, fontSize: 13, isEditable: !isReadOnly
                )
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(selectedFile).font(.caption.monospaced()).foregroundStyle(.secondary)
                MarkdownTextEditor(
                    text: Binding(
                        get: { references[selectedFile] ?? "" },
                        set: { references[selectedFile] = $0 }
                    ),
                    selection: $selection, fontSize: 13, isEditable: !isReadOnly
                )
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            }
        }
    }

    private var footer: some View {
        HStack {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if !isReadOnly, !isNew, files.count == 1 {
                Button("Add a Reference File…", systemImage: "doc.badge.plus") { isNamingReference = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            Spacer()
            if isReadOnly {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
            } else {
                Button(hasChanges || isNew ? "Cancel" : "Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampSecondary)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.lampProminent)
                    .disabled(!canSave)
            }
        }
    }

    private var canSave: Bool {
        WorkspaceSkillStore.isValidSkillName(name)
            && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (isNew || hasChanges)
    }

    // MARK: Reading and writing

    private func load() async {
        isNew = request.name == nil
        name = request.name ?? ""
        let files: [(path: String, text: String)]
        if request.isBuiltIn, let named = request.name {
            files = LampBundledSkills.markdownFiles(ofSkill: named)
        } else if let named = request.name {
            files = (try? await WorkspaceSkillStore.markdownFiles(ofSkill: named, in: model.library.rootURL)) ?? []
        } else {
            files = []
        }
        let parsed = files.first { $0.path == "SKILL.md" }.map { Self.parse($0.text) }
        description = parsed?.description ?? ""
        instructions = parsed?.instructions ?? ""
        savedDescription = description
        savedInstructions = instructions
        references = Dictionary(files.filter { $0.path != "SKILL.md" }.map { ($0.path, $0.text) },
                                uniquingKeysWith: { first, _ in first })
        savedReferences = references
    }

    /// A SKILL.md's description and body, as the store writes one.
    static func parse(_ document: String) -> (description: String, instructions: String) {
        let lines = document.components(separatedBy: "\n")
        guard lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") else {
            return ("", document)
        }
        let description = lines[1..<close].first { $0.hasPrefix("description:") }.map { line -> String in
            let raw = line.dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
            return (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
        } ?? ""
        let body = lines[(close + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (description, body)
    }

    private func save() async {
        let root = model.library.rootURL
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if isNew || description != savedDescription || instructions != savedInstructions {
                if isNew, let path = request.writingWorkspacePath {
                    try await DevotionalAgentWorkspaceStore.writeSkill(
                        name: name, description: trimmed, instructions: instructions,
                        to: URL(fileURLWithPath: path, isDirectory: true), libraryRootURL: root, isNew: true
                    )
                } else {
                    try await WorkspaceSkillStore.saveSkill(
                        name: name, description: trimmed, instructions: instructions, in: root, isNew: isNew
                    )
                }
            }
            for (path, text) in references where savedReferences[path] != text {
                try await WorkspaceSkillStore.saveReference(ofSkill: name, relativePath: path, text: text, in: root)
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        errorMessage = nil
        description = trimmed
        savedDescription = trimmed
        savedInstructions = instructions
        savedReferences = references
        isNew = false
    }

    private func addReference() {
        let base = newReferenceName.trimmingCharacters(in: .whitespacesAndNewlines)
        newReferenceName = ""
        let file = base.lowercased().hasSuffix(".md") ? base : base + ".md"
        let path = "\(WorkspaceSkillStore.referencesFolder)/\(file)"
        guard WorkspaceSkillStore.isReferencePath(path) else {
            errorMessage = "A reference's name can't start with a dot or hold a slash, colon or backslash."
            return
        }
        guard references[path] == nil else {
            selectedFile = path
            return
        }
        references[path] = "# \(base)\n\n"
        selectedFile = path
        errorMessage = nil
    }

    private func removeReference(_ path: String) async {
        // Not yet saved is only forgotten; saved goes everywhere.
        if savedReferences[path] != nil {
            do {
                try await WorkspaceSkillStore.removeReference(
                    ofSkill: name, relativePath: path, in: model.library.rootURL
                )
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        references[path] = nil
        savedReferences[path] = nil
        selectedFile = "SKILL.md"
    }
}
