import Foundation
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// `LampTextScale` itself is core's, and core tests how it clamps and steps.
/// What is this app's own is the nine scales it ships beyond the two the phone
/// shares, and a scale whose default sits outside its own range is a control
/// that cannot be returned to its default.
struct TextScaleSupportTests {
    @Test func shippedScalesContainTheirDefaults() {
        for scale in [
            LampTextScale.readerText,
            .readerLineSpacing,
            .commentaryText,
            .commentaryLineSpacing,
            .quizText,
            .quizLineSpacing,
            .writingReadingText,
            .writingReadingLineSpacing,
            .writingEditorText,
        ] {
            #expect(scale.range.contains(scale.defaultValue))
        }
    }

    private func text(
        _ size: Double, _ lineSpacing: Double, _ typeface: LampProseTypeface? = .serif, default standard: LampProseTypeface? = .serif
    ) -> LampTextAppearance {
        LampTextAppearance(size: size, lineSpacing: lineSpacing, typeface: typeface, defaultTypeface: standard,
                           sizes: .bookText, lineSpacings: .bookLineSpacing)
    }

    @Test func aTextStopsAtTheEndsOfItsScales() {
        let sizes = LampTextScale.bookText, spacings = LampTextScale.bookLineSpacing
        for (text, allowed) in [
            (text(sizes.minimum, spacings.maximum), [LampTextAppearance.Change.larger, .tighter, .reset]),
            (text(sizes.maximum, spacings.minimum), [.smaller, .looser, .reset]),
            (text(sizes.defaultValue, spacings.defaultValue), [.larger, .smaller, .looser, .tighter]),
        ] {
            for change in [LampTextAppearance.Change.larger, .smaller, .looser, .tighter, .reset] {
                #expect(text.allows(change) == allowed.contains(change), "\(change)")
                // What isn't allowed would change nothing, and what is would.
                #expect((text.applying(change) != text) == allowed.contains(change), "\(change)")
            }
        }
        #expect(text(18, 6).applying(.larger) == text(19, 6) && text(18, 6).applying(.smaller) == text(17, 6))
        #expect(text(18, 6).applying(.looser) == text(18, 7) && text(18, 6).applying(.tighter) == text(18, 5))
    }

    @Test func resettingATextPutsBackEachOfItsParts() {
        for changed in [text(19, 6), text(18, 7), text(18, 6, .sansSerif)] {
            #expect(changed.allows(.reset) && changed.applying(.reset) == text(18, 6))
        }
        #expect(text(18, 6).applying(.typeface(.sansSerif)) == text(18, 6, .sansSerif))
        // A place with only one typeface has none to choose or put back.
        let plain = text(18, 6, nil)
        #expect(!plain.allows(.typeface(.sansSerif)) && plain.applying(.typeface(.sansSerif)) == plain && !plain.allows(.reset))
        #expect(!text(18, 6, .sansSerif, default: nil).allows(.reset))
    }
}
