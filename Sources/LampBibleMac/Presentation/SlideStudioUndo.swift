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

/// Studio's wash control (record 0111): its slider and its Least button,
/// each writing through the one writer (`LampStudioWash`).
enum SlideStudioWash {
    /// Sets `block`'s wash to `amount`, telling `history` what it comes
    /// from: a slider's whole drag as one `.gesture(id)`, the Least button
    /// as a `.choice`.
    static func set(
        _ amount: Double?, on block: Binding<LampPresentationBlock>,
        as interaction: LampDeckEditHistory.Interaction, history: LampDeckEditHistory?
    ) {
        var edited = block.wrappedValue
        LampStudioWash.write(amount, to: &edited)
        SlideStudioUndo.write(edited, to: block, as: interaction, history: history)
    }

    /// The wash the slider and its label show: the one drawn, so a value a
    /// deck can hold but Lamp draws as none, such as 1e100, shows as none
    /// rather than trapping on its way to a whole number (Codex, round 1).
    static func shown(_ block: LampPresentationBlock) -> Double {
        block.drawnWash ?? 0
    }

    /// The wash Least sets from `solved`: its least where one was found and
    /// confirmed; nil, leaving the wash as it is, where none was or the
    /// picture couldn't be read.
    static func settable(_ solved: LampWashSolve?) -> Double? {
        guard let solved, solved.result == .found else { return nil }
        return solved.least
    }

    /// `deck` with `solved`'s wash written on block `blockID` of slide
    /// `slideID` (record 0111): where a wash was found, both are still
    /// there, and the slide and the deck's look are as they were when the
    /// solve began (`snapshot`, `style`). Nil, leaving the deck alone, where
    /// the slide or its picture went, or anything it was solved for changed
    /// meanwhile: its picture, tint, ink or wash (Codex, round 3 on item 5).
    static func applying(
        _ solved: LampWashSolve?, toBlock blockID: String, onSlide slideID: String,
        solvedFrom snapshot: LampPresentationSlide, style: LampPresentationDeck, in deck: LampPresentationDeck
    ) -> LampPresentationDeck? {
        guard let least = settable(solved),
              // The deck it was solved in: a copy holds the same IDs
              // (Codex, round 4 on item 5).
              deck.id == style.id,
              deck.theme == style.theme, deck.aspectRatio == style.aspectRatio,
              let slideIndex = deck.slides.firstIndex(where: { $0.id == slideID }),
              deck.slides[slideIndex] == snapshot,
              let blockIndex = deck.slides[slideIndex].blocks.firstIndex(where: { $0.id == blockID })
        else { return nil }
        var edited = deck
        LampStudioWash.write(least, to: &edited.slides[slideIndex].blocks[blockIndex])
        return edited
    }

    /// Whether `block` is offered the wash: only the picture `slide` draws
    /// behind it, not a second background it doesn't draw.
    static func offered(_ block: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        slide.pictureBehind?.id == block.id && !SlideStudioPictureChoices.isDesignsStill(block, on: slide)
    }
}
