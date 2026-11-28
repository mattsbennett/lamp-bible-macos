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
    @Environment(\.openWindow) private var openWindow
    @State private var isSaving = false

    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    /// Each reference's text as last read or saved, and as edited now.
    @State private var savedReferences: [String: String] = [:]
    @State private var references: [String: String] = [:]
    @State private var savedDescription = ""
    @State private var savedInstructions = ""
    /// SKILL.md as this window read it, to tell a save from a write over a
    /// copy changed elsewhere since.
    @State private var loadedSkillFile: String?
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
                    .disabled(isSaving)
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
                .disabled(isSaving)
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
                .disabled(isReadOnly || isSaving)
                Text("Instructions").font(.caption).foregroundStyle(.secondary)
                // Held still while a save runs, so what is saved is what shows.
                MarkdownTextEditor(
                    text: $instructions, selection: $selection, fontSize: 13, isEditable: !isReadOnly && !isSaving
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
                    selection: $selection, fontSize: 13, isEditable: !isReadOnly && !isSaving
                )
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            }
        }
    }

    private var footer: some View {
        HStack {
            if !isReadOnly, !isNew, files.count == 1 {
                Button("Add a Reference File…", systemImage: "doc.badge.plus") { isNamingReference = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(isSaving)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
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
                    .disabled(!canSave || isSaving)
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
        loadedSkillFile = files.first { $0.path == "SKILL.md" }?.text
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

    /// What is written is taken before the first wait, and only that is
    /// marked saved: typing on through a slow save leaves those edits unsaved,
    /// and Save still on for them.
    private func save() async {
        let root = model.library.rootURL
        let wasNew = isNew
        let skillName = name
        let writtenDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let writtenInstructions = instructions
        let writtenReferences = references
        let changedReferences = writtenReferences.filter { savedReferences[$0.key] != $0.value }
        // The whole save checked before anything is written, so a refusal
        // leaves nothing half saved.
        if let big = changedReferences.first(where: { Data($0.value.utf8).count > 256 * 1024 }) {
            errorMessage = "\(big.key) is over 256 KB, the most a reference can hold."
            return
        }
        if writtenReferences.count > 64 {
            errorMessage = "A skill can hold at most 64 references."
            return
        }
        isSaving = true
        defer { isSaving = false }
        // Not over a copy changed on another Mac since this window read it.
        if !wasNew {
            let current = try? await WorkspaceSkillStore.markdownFiles(ofSkill: skillName, in: root)
                .first { $0.path == "SKILL.md" }?.text
            guard current == loadedSkillFile else {
                errorMessage = current == nil
                    ? "This skill was removed on another Mac. Copy what you need, then close this window."
                    : "This skill was changed on another Mac. Close this window and open it again to see the change."
                return
            }
        }
        do {
            if wasNew || writtenDescription != savedDescription || writtenInstructions != savedInstructions {
                if wasNew, let path = request.writingWorkspacePath {
                    try await DevotionalAgentWorkspaceStore.writeSkill(
                        name: skillName, description: writtenDescription, instructions: writtenInstructions,
                        to: URL(fileURLWithPath: path, isDirectory: true), libraryRootURL: root, isNew: true
                    )
                } else {
                    try await WorkspaceSkillStore.saveSkill(
                        name: skillName, description: writtenDescription, instructions: writtenInstructions,
                        in: root, isNew: wasNew
                    )
                }
            }
            for (path, text) in changedReferences.sorted(by: { $0.key < $1.key }) {
                try await WorkspaceSkillStore.saveReference(
                    ofSkill: skillName, relativePath: path, text: text, in: root,
                    creating: savedReferences[path] == nil
                )
                savedReferences[path] = text
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        errorMessage = nil
        if description.trimmingCharacters(in: .whitespacesAndNewlines) == writtenDescription {
            description = writtenDescription
        }
        savedDescription = writtenDescription
        savedInstructions = writtenInstructions
        loadedSkillFile = try? await WorkspaceSkillStore.markdownFiles(ofSkill: skillName, in: root)
            .first { $0.path == "SKILL.md" }?.text
        isNew = false
        // A new skill's window becomes the skill's own, so New Skill… opens
        // a fresh one and Edit… finds this one rather than a second.
        if wasNew {
            openWindow(id: Self.sceneID, value: SkillEditorRequest(name: skillName))
            dismiss()
        }
    }

    private func addReference() {
        let base = newReferenceName.trimmingCharacters(in: .whitespacesAndNewlines)
        newReferenceName = ""
        // `.md` in lower case, as `read_skill` reads a reference by.
        let stem = base.lowercased().hasSuffix(".md") ? String(base.dropLast(3)) : base
        let file = stem + ".md"
        let path = "\(WorkspaceSkillStore.referencesFolder)/\(file)"
        guard WorkspaceSkillStore.isReferencePath(path) else {
            errorMessage = "A reference's name can't start with a dot or hold a slash, colon or backslash."
            return
        }
        // By the volume's rule, not the dictionary's: on a Mac's disk
        // `Notes.md` and `notes.md` are one file, and the new one would be
        // written over the old.
        if let existing = references.keys.first(where: { $0.lowercased() == path.lowercased() }) {
            selectedFile = existing
            return
        }
        references[path] = "# \(base)\n\n"
        selectedFile = path
        errorMessage = nil
    }

    private func removeReference(_ path: String) async {
        // Held as a save is, so a Save pressed meanwhile can't write it back.
        isSaving = true
        defer { isSaving = false }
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
