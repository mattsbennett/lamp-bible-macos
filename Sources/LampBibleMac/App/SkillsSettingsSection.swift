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

    /// The ones the reader may choose for, in the table's order.
    private var skills: [LampBundledSkill] {
        LampBundledSkills.table.filter(\.canBeTurnedOff)
    }

    var body: some View {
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
