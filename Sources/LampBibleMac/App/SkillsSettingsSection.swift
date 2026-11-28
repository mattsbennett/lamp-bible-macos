import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Settings for the skills an agent is given: where each of Lamp's own is
/// used.
///
/// Shown from what `LibraryModel` has last read of the settings, so a choice
/// made on another Mac shows here as it arrives. A choice is written to the
/// settings, never to Lamp's copy of the skill.
struct SkillsSettingsSection: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController
    @State private var yourSkills: [DevotionalAgentSkill] = []
    @State private var editorRequest: DevotionalAgentSkillEditorRequest?
    @State private var loadError: String?
    @State private var skillToRemove: DevotionalAgentSkill?

    /// The ones the reader may choose for, in the table's order.
    private var skills: [LampBundledSkill] {
        LampBundledSkills.table.filter(\.canBeTurnedOff)
    }

    var body: some View {
        builtIn
        yours
    }

    private var builtIn: some View {
        Section {
            ForEach(skills, id: \.name) { skill in
                Picker(selection: use(of: skill)) {
                    ForEach(uses(for: skill), id: \.self) { use in
                        Text(title(of: use, for: skill)).tag(use)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.title)
                        Text(skill.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text("Skills")
        } footer: {
            Text(
                """
                Off takes a skill away from every writing, reader chat and \
                connected app. Writings only keeps it out of reader chats. \
                Lamp's own copy is never changed, and turning it back on \
                gives it back as it ships.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// The reader's own, kept in the library and synced to their other Macs.
    /// A writing uses one only once it is ticked in that writing.
    private var yours: some View {
        Section {
            if yourSkills.isEmpty {
                Text("No skills of your own yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(yourSkills) { skill in
                LabeledContent {
                    HStack(spacing: 8) {
                        Picker("Use in", selection: inReaderChats(skill)) {
                            Text("Writings only").tag(false)
                            Text("Writings and reader chats").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        Button("Edit…") {
                            Task { await edit(skill) }
                        }
                        .buttonStyle(.lampSecondary)
                        .controlSize(.small)
                        Button("Remove…", role: .destructive) {
                            skillToRemove = skill
                        }
                        .buttonStyle(.lampSecondary)
                        .controlSize(.small)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.name)
                        if !skill.description.isEmpty {
                            Text(skill.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        // A reader chat can write nothing, and a skill whose
                        // last step saves a file would fail there.
                        if model.skillChoices.yourSkillsInReaderChats.contains(skill.name) {
                            Text(
                                """
                                Reader chats can't write files. When this skill \
                                would save something, the chat offers to start a \
                                writing instead.
                                """
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("New Skill…", systemImage: "plus") {
                    editorRequest = DevotionalAgentSkillEditorRequest(skill: nil)
                }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
            }
            if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Your Skills")
        } footer: {
            Text(
                """
                Kept in your library and synced to your other Macs. A writing \
                uses one once you add it under that writing's Skills; a reader \
                chat, once you choose it for reader chats here.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .task { await loadYourSkills() }
        // A writing or a sync can change the catalog while Settings stands
        // open behind it; it is read again when the window comes forward.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await loadYourSkills() }
        }
        .onChange(of: syncController.isSyncing) { _, syncing in
            if !syncing { Task { await loadYourSkills() } }
        }
        .confirmationDialog(
            "Remove “\(skillToRemove?.name ?? "")”?",
            isPresented: Binding(get: { skillToRemove != nil }, set: { if !$0 { skillToRemove = nil } }),
            titleVisibility: .visible,
            presenting: skillToRemove
        ) { skill in
            Button("Remove", role: .destructive) {
                Task { await remove(skill) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It leaves every writing and reader chat that uses it, on all your Macs.")
        }
        .sheet(item: $editorRequest) { request in
            DevotionalAgentSkillEditor(request: request) { name, description, instructions in
                await save(
                    name: name, description: description, instructions: instructions,
                    isNew: request.skill == nil
                )
            }
        }
    }

    private func inReaderChats(_ skill: DevotionalAgentSkill) -> Binding<Bool> {
        Binding {
            model.skillChoices.yourSkillsInReaderChats.contains(skill.name)
        } set: { isIn in
            LampSkillChoices.setInReaderChats(isIn, yourSkill: skill.name)
        }
    }

    /// Opened on the skill as the catalog holds it now, not as this list
    /// last read it: saving a copy read before a sync would write over the
    /// newer one.
    private func edit(_ skill: DevotionalAgentSkill) async {
        await loadYourSkills()
        guard let current = yourSkills.first(where: { $0.name == skill.name }) else { return }
        editorRequest = DevotionalAgentSkillEditorRequest(skill: current)
    }

    /// Removed everywhere, and out of reader chats' list too, so a skill
    /// made later under the same name is not given to them unasked.
    private func remove(_ skill: DevotionalAgentSkill) async {
        do {
            try await WorkspaceSkillStore.deleteSkill(named: skill.name, in: model.library.rootURL)
        } catch {
            // Said, and left standing: the list read again below would
            // otherwise clear it, and nothing else has changed.
            let failure = error.localizedDescription
            await loadYourSkills()
            loadError = failure
            return
        }
        LampSkillChoices.setInReaderChats(false, yourSkill: skill.name)
        await loadYourSkills()
    }

    private func loadYourSkills() async {
        do {
            yourSkills = try await DevotionalAgentWorkspaceStore.librarySkills(
                libraryRootURL: model.library.rootURL
            )
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Saving rewrites every writing that uses the skill, on the workspace
    /// files' owner, so the sheet waits for the answer.
    private func save(
        name: String, description: String, instructions: String, isNew: Bool
    ) async -> String? {
        do {
            try await WorkspaceSkillStore.saveSkill(
                name: name, description: description, instructions: instructions,
                in: model.library.rootURL, isNew: isNew
            )
        } catch {
            return error.localizedDescription
        }
        await loadYourSkills()
        return nil
    }

    /// A skill a reader chat is never given has only two: used or not.
    private func uses(for skill: LampBundledSkill) -> [LampSkillChoices.Use] {
        LampBundledSkills.names(for: .readerChat).contains(skill.name)
            ? LampSkillChoices.Use.allCases
            : [.writingsAndReaderChats, .off]
    }

    private func title(of use: LampSkillChoices.Use, for skill: LampBundledSkill) -> String {
        switch use {
        case .writingsAndReaderChats:
            LampBundledSkills.names(for: .readerChat).contains(skill.name)
                ? "Writings and reader chats" : "Writings"
        case .writingsOnly: "Writings only"
        case .off: "Off"
        }
    }

    private func use(of skill: LampBundledSkill) -> Binding<LampSkillChoices.Use> {
        Binding {
            model.skillChoices.use(of: skill.name)
        } set: { use in
            LampSkillChoices.set(use, for: skill.name)
        }
    }
}
