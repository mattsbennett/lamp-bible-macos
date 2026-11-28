import SwiftUI
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// A skill as the lists that open its window show it: one of the reader's
/// own from the library's catalog, or one of Lamp's, shown and never
/// changed. The window itself is `SkillEditorWindow`.
struct DevotionalAgentSkill: Identifiable, Equatable {
    let name: String
    let description: String
    let instructions: String
    let isBuiltIn: Bool

    var id: String { name }
}
