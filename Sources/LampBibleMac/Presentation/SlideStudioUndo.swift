import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// How a Slide Studio control makes its change one step of the window's
/// undo. Studio records the deck as it was whenever it changes, gathering
/// changes that come close together, so typing a word is one step. A
/// control knows better: a slider's drag is one step however long it
/// pauses, and two choices made quickly are two. So it says what its change
/// comes from (`LampDeckEditHistory.Interaction`) as it writes.
enum SlideStudioUndo {
    /// Writes `edited` through `value`, telling `history` first what it
    /// comes from: `.choice` for a menu item, segment or checkbox,
    /// `.gesture(id)` with one id for a whole drag, `.control(id)` for a
    /// control that reports no gesture, such as a colour well. A write that
    /// changes nothing is left out, so it can't hand its gesture to the next
    /// edit.
    static func write<Value: Equatable>(
        _ edited: Value, to value: Binding<Value>,
        as interaction: LampDeckEditHistory.Interaction, history: LampDeckEditHistory?
    ) {
        guard edited != value.wrappedValue else { return }
        history?.noteInteraction(interaction)
        value.wrappedValue = edited
    }
}

private struct SlideStudioEditHistoryKey: EnvironmentKey {
    static let defaultValue: LampDeckEditHistory? = nil
}

extension EnvironmentValues {
    /// The window's undo, for a control to tell what its change comes from
    /// (`SlideStudioUndo.write`). Nil outside a Studio window.
    var slideStudioEditHistory: LampDeckEditHistory? {
        get { self[SlideStudioEditHistoryKey.self] }
        set { self[SlideStudioEditHistoryKey.self] = newValue }
    }
}
