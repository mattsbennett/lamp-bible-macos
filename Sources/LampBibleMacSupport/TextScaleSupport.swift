import Foundation
import LampModuleKit

/// The text measurements this app has, beyond the two it shares with the phone.
///
/// `LampTextScale` itself is core's, as are `bookText` and `bookLineSpacing`:
/// both apps read the same books, and a size set on one should mean the same
/// thing on the other. The rest are surfaces only this app has.
public extension LampTextScale {
    /// Scripture quoted inside a list or a side panel — a search hit, an
    /// occurrence row, a rendering in the analysis.
    ///
    /// Follows the reader's own setting rather than a fixed caption size,
    /// which was the one place in the app that setting did not reach. A
    /// little smaller than the reader, because these are glimpses of the text
    /// among other things rather than the text itself, and a list of them at
    /// full reading size shows two of them at once. Never below the reader
    /// scale's own floor.
    static func studyText(readerSize: Double) -> Double {
        max(readerText.minimum, readerSize - 4)
    }

    /// Scripture is the one thing on screen a reader stares at for an hour, so it
    /// stretches further in both directions than the study panels beside it.
    static let readerText = LampTextScale(
        minimum: 14,
        maximum: 34,
        step: 1,
        defaultValue: 20
    )

    /// Nine to begin with, as on the phone (owner, Nov 2026). The two apps
    /// each declare this; keep them the same.
    static let readerLineSpacing = LampTextScale(
        minimum: 2,
        maximum: 16,
        step: 1,
        defaultValue: 9
    )

    /// Commentary is prose about the text rather than the text itself, and it sits
    /// in a narrow panel, but it is still read at length beside scripture. It
    /// starts a little above the system body size: at 13 it was set at about
    /// half the reader's size, and reading the two side by side meant
    /// refocusing at every glance across.
    static let commentaryText = LampTextScale(
        minimum: 11,
        maximum: 26,
        step: 1,
        defaultValue: 15
    )

    /// Commentary runs to dense paragraphs of it; the default is deliberately
    /// looser than the near-zero spacing SwiftUI gives a plain `Text`. Seven
    /// to begin with, as the phone's tool panel (owner, Nov 2026): reference
    /// reading, set closer than the reader's.
    static let commentaryLineSpacing = LampTextScale(
        minimum: 0,
        maximum: 14,
        step: 1,
        defaultValue: 7
    )

    /// Quiz cards need to stay compact beside a plan reading, but their prompts
    /// benefit from a larger starting size than dense commentary paragraphs.
    static let quizText = LampTextScale(
        minimum: 11,
        maximum: 30,
        step: 1,
        defaultValue: 17
    )

    static let quizLineSpacing = LampTextScale(
        minimum: 0,
        maximum: 14,
        step: 1,
        defaultValue: 5
    )

    /// A writing as its readers meet it, on its own page. It stretches as far as
    /// scripture does: a writer proofreading their own prose zooms in further
    /// than a reader ever does.
    static let writingReadingText = LampTextScale(
        minimum: 13,
        maximum: 32,
        step: 1,
        defaultValue: 17
    )

    static let writingReadingLineSpacing = LampTextScale(
        minimum: 0,
        maximum: 16,
        step: 1,
        defaultValue: 6
    )

    /// The Markdown source surface. Monospaced text reads smaller than prose at the
    /// same point size, so it starts below the size the writing is read at.
    static let writingEditorText = LampTextScale(
        minimum: 11,
        maximum: 24,
        step: 1,
        defaultValue: 15
    )
}

/// The text of a place that shows prose, as the place has it stored, and what
/// each change to it comes to: the one rule for the place's own menu and for
/// the View menu.
public struct LampTextAppearance: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case larger, smaller, looser, tighter, typeface(LampProseTypeface), reset
    }

    public private(set) var size: Double
    public private(set) var lineSpacing: Double
    /// Nil where the place has only the one.
    public private(set) var typeface: LampProseTypeface?
    public let defaultTypeface: LampProseTypeface?
    public let sizes: LampTextScale
    public let lineSpacings: LampTextScale

    public init(
        size: Double, lineSpacing: Double, typeface: LampProseTypeface?, defaultTypeface: LampProseTypeface?,
        sizes: LampTextScale, lineSpacings: LampTextScale
    ) {
        self.size = size
        self.lineSpacing = lineSpacing
        self.typeface = typeface
        self.defaultTypeface = defaultTypeface
        self.sizes = sizes
        self.lineSpacings = lineSpacings
    }

    /// Whether there is any further to go: not past an end of a scale, nor
    /// back to the defaults from the defaults.
    public func allows(_ change: Change) -> Bool {
        switch change {
        case .larger: sizes.canIncrease(size)
        case .smaller: sizes.canDecrease(size)
        case .looser: lineSpacings.canIncrease(lineSpacing)
        case .tighter: lineSpacings.canDecrease(lineSpacing)
        case .typeface: typeface != nil
        case .reset: applying(.reset) != self
        }
    }

    public func applying(_ change: Change) -> LampTextAppearance {
        var text = self
        switch change {
        case .larger: text.size = sizes.stepped(size, by: 1)
        case .smaller: text.size = sizes.stepped(size, by: -1)
        case .looser: text.lineSpacing = lineSpacings.stepped(lineSpacing, by: 1)
        case .tighter: text.lineSpacing = lineSpacings.stepped(lineSpacing, by: -1)
        case .typeface(let chosen): if typeface != nil { text.typeface = chosen }
        case .reset:
            text.size = sizes.defaultValue
            text.lineSpacing = lineSpacings.defaultValue
            if let defaultTypeface, typeface != nil { text.typeface = defaultTypeface }
        }
        return text
    }
}
