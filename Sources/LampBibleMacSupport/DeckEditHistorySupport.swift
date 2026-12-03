import Foundation
import LampCore

/// The deck as it was, so an edit can be taken back.
///
/// Slide Studio edits a deck in place and saves as you type, which leaves no
/// way back from a deletion or a paste over the wrong slide. There is no
/// document architecture here to undo through, so this keeps whole decks: they
/// are small, comparing them is how the editor already decides to save, and a
/// snapshot cannot drift from the change it describes the way a recorded
/// action can.
///
/// Edits are gathered into bursts. Typing a title would otherwise leave one
/// step per character, and taking back a word would mean pressing undo as many
/// times as the word is long. A control that knows its own gesture says so
/// first (`noteInteraction`), and is gathered by that instead of by time: a
/// slider's drag is one step however long it pauses, and two choices made
/// quickly are two.
public final class LampDeckEditHistory {
    /// What the next change comes from, as the control that makes it knows.
    public enum Interaction: Hashable, Sendable {
        /// One gesture, such as a slider's drag or a choice from a menu: every
        /// change it makes is one step, whatever the pauses between them.
        case gesture(String)
        /// A control that reports no gesture, such as a colour well: its
        /// changes join while each follows the last within `burstPause`.
        case control(String)

        /// A change made at once, such as a choice from a menu, a segment or
        /// a checkbox: a step of its own, however soon it follows another.
        public static var choice: Self { .gesture(UUID().uuidString) }
    }

    /// How long a pause ends a burst. Long enough to join typing, short enough
    /// that a deliberate second change is its own step.
    public static let burstPause: TimeInterval = 1.2
    /// Enough to go back through a working session, bounded so a long one
    /// cannot grow without limit.
    public static let limit = 80

    /// Held from the prune once each change to them is whole (`hold`), so
    /// a prune never sees the step between: an undo's deck gone from `past`
    /// but not yet on screen (Codex, round 5 on item 10's fifth commit).
    private var past: [LampPresentationDeck] = []
    private var future: [LampPresentationDeck] = []
    /// The deck on screen, which may not be saved yet: one an undo just
    /// restored, or one an edit just gave a picture. Its pictures and stills
    /// are held as the history's are. Set, it lets go of what was held only
    /// until it was (`holdUntilOnScreen`).
    public var onScreen: LampPresentationDeck? {
        didSet {
            // The deck it replaces is held until the history records the
            // change (`record`): a drawing that lands puts its deck on
            // screen before the edit is recorded (Codex, round 7 on item
            // 10's fifth commit).
            if let oldValue, oldValue != onScreen { leaving = oldValue }
            hold()
            untilOnScreen.removeAll()
        }
    }
    private var leaving: LampPresentationDeck?
    private var untilOnScreen: [LampPresentationAssetHolds.Hold] = []

    /// Holds `names` from the asset prune until the deck on screen is next
    /// set: for a picture written just before the edit that names it, called
    /// before the file is written (core record 0137).
    public func holdUntilOnScreen(_ names: Set<String>) {
        untilOnScreen.append(LampPresentationAssetHolds.hold(names: names))
    }
    private var lastRecordedAt: Date?
    /// The deck ID the burst belongs to. Changing deck always starts a new
    /// step, however quickly it follows the last edit.
    private var lastDeckID: String?
    /// What the next change recorded comes from, where a control said.
    private var nextInteraction: Interaction?
    /// What the last change recorded came from; nil for typing and every
    /// other edit that says nothing.
    private var lastInteraction: Interaction?

    public init() {}

    /// What the decks an undo or a redo could bring back, and the deck on
    /// screen, name: held from the asset prune (core record 0137), or that
    /// step, or the next save, would leave a slide whose picture or design's
    /// still is gone. Let go with the history.
    private let assets = LampPresentationAssetHolds.hold()

    private func hold() {
        assets.hold(decks: past + future + [onScreen, leaving].compactMap { $0 })
    }

    /// Says what the next change comes from: called by a control just before
    /// it writes, and taken by the next `record`.
    public func noteInteraction(_ interaction: Interaction) {
        nextInteraction = interaction
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// Notes that `previous` has been replaced, so it can be returned to.
    ///
    /// `previous` is the deck *before* the change. Within a burst the first
    /// such deck is kept and the rest dropped, so undo returns to where the
    /// burst began rather than to its second-to-last keystroke.
    public func record(
        _ previous: LampPresentationDeck,
        at time: Date = Date()
    ) {
        let interaction = nextInteraction
        nextInteraction = nil
        defer {
            lastRecordedAt = time
            lastDeckID = previous.id
            lastInteraction = interaction
            // Recorded, or left out of the history as the middle of a
            // burst: held as the history holds it, or not at all.
            leaving = nil
            hold()
        }
        future.removeAll()

        let sameDeck = lastDeckID == previous.id
        let soon = lastRecordedAt.map { time.timeIntervalSince($0) < Self.burstPause } ?? false
        let continuesBurst = switch interaction {
        case .gesture?: sameDeck && interaction == lastInteraction
        case .control?: sameDeck && interaction == lastInteraction && soon
        // Typing after a control's change is a step of its own, however soon.
        case nil: sameDeck && lastInteraction == nil && soon
        }
        guard !continuesBurst else { return }

        past.append(previous)
        if past.count > Self.limit { past.removeFirst(past.count - Self.limit) }
    }

    /// The deck to go back to, given the one on screen now, which it then
    /// is (`onScreen`).
    public func undo(from current: LampPresentationDeck) -> LampPresentationDeck? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        onScreen = previous
        // The next edit starts a burst of its own: an edit made after an undo
        // is a new thought, not a continuation of what was undone.
        lastRecordedAt = nil
        lastDeckID = nil
        lastInteraction = nil
        return previous
    }

    /// The deck to go forward to, given the one on screen now, which it then
    /// is (`onScreen`).
    public func redo(from current: LampPresentationDeck) -> LampPresentationDeck? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        onScreen = next
        lastRecordedAt = nil
        lastDeckID = nil
        lastInteraction = nil
        return next
    }

    /// Forgets everything, for a window that has moved to another deck by a
    /// route that is not an edit.
    public func forget() {
        past.removeAll()
        future.removeAll()
        onScreen = nil
        leaving = nil
        hold()
        lastRecordedAt = nil
        lastDeckID = nil
        nextInteraction = nil
        lastInteraction = nil
    }
}
