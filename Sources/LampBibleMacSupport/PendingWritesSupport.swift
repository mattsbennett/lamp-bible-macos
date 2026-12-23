import Foundation

/// What has been typed but not yet written, and the app's promise not to quit
/// on top of it.
///
/// Lamp's editors write on a short delay — long enough that typing never waits
/// on a disk — and that delay is spent inside a SwiftUI `.task`, which is
/// cancelled when its view goes away. A view can cover its own disappearance.
/// It cannot cover the process exiting: the save runs on a task of its own, and
/// nothing holds the app open for it.
///
/// So editors register here, the application delegate asks everything to write
/// before it lets the app close, and the count of writes in flight says when it
/// is safe to go.
@MainActor
public final class LampPendingWrites {
    public static let shared = LampPendingWrites()

    private var flushes: [UUID: () -> Void] = [:]
    private var inFlight = 0
    private var quietHandler: (() -> Void)?
    private var lasting = 0
    private var lastingHandler: (() -> Void)?

    /// How long quitting waits for a write, unless it is a lasting one. After
    /// that it isn't expected to land. A test makes it longer.
    public var patience: TimeInterval = 5

    public init() {}

    /// Registers something holding unwritten work, keyed so that a view can
    /// take it back when it goes away.
    public func register(_ id: UUID, flush: @escaping () -> Void) {
        flushes[id] = flush
    }

    public func unregister(_ id: UUID) {
        flushes.removeValue(forKey: id)
    }

    public var registrationCount: Int { flushes.count }

    /// A write has started. The app should wait for it.
    public func begin() {
        inFlight += 1
    }

    /// A write has finished, whether it succeeded or failed. A failed write is
    /// still over, and holding the app open for it would only stop it quitting.
    public func end() {
        guard inFlight > 0 else { return }
        inFlight -= 1
        guard inFlight == 0, let waiting = quietHandler else { return }
        quietHandler = nil
        waiting()
    }

    public var isQuiet: Bool { inFlight == 0 }

    /// A write quitting waits for however long it takes (`giveUp`): one
    /// that, lost, is not an edit lost but a wrong answer later, such as the
    /// sync records, where an upload missing from them reads, next pass, as
    /// another device's copy. It ends by finishing or by failing, as a write
    /// to the Mac's own disk does, so the wait is bounded by the write.
    public func beginLasting() {
        lasting += 1
        begin()
    }

    /// A lasting write has finished or failed.
    public func endLasting() {
        guard lasting > 0 else { return }
        lasting -= 1
        end()
        guard lasting == 0, let waiting = lastingHandler else { return }
        lastingHandler = nil
        waiting()
    }

    /// The wait given up on, as quitting does when it has waited long
    /// enough, except for the lasting writes. Returns `true` when none is in
    /// flight, and the caller may go; nothing is called back then. Otherwise
    /// `onLastingDone` runs once the last of them is over, and the handler
    /// `flushAll` or `whenQuiet` was given never runs.
    @discardableResult
    public func giveUp(butWaitForLasting onLastingDone: @escaping () -> Void) -> Bool {
        quietHandler = nil
        guard lasting > 0 else { return true }
        lastingHandler = onLastingDone
        return false
    }

    /// Asks everything registered to write what it is holding.
    ///
    /// Returns `true` when nothing is left to wait for — in that case
    /// `onQuiet` is never called, and the caller can go ahead. Otherwise
    /// `onQuiet` runs once the last write finishes.
    ///
    /// Flushing is what *starts* those writes, so the count is only meaningful
    /// after every flush has run.
    @discardableResult
    public func flushAll(onQuiet: @escaping () -> Void) -> Bool {
        for flush in flushes.values { flush() }
        return whenQuiet(onQuiet)
    }

    /// Waits for the writes in flight, and starts none: `true` when there are
    /// none, and otherwise `onQuiet` runs once the last finishes.
    public func whenQuiet(_ onQuiet: @escaping () -> Void) -> Bool {
        if inFlight == 0 { return true }
        quietHandler = onQuiet
        return false
    }

    /// Drops a handler that is no longer wanted, so a later write cannot call
    /// it. Used when the wait has already been given up on.
    public func cancelQuietHandler() {
        quietHandler = nil
    }

    /// An editor's way out, in two steps.
    ///
    /// First, at once, `saveReported` writes what the editor already holds:
    /// text the page reported is in the document, and never waits on the
    /// page. A page that stalls, or answers after its read was given up on,
    /// can then cost only the typing it had not yet reported.
    ///
    /// Then the wait, counted from before it starts, so quitting waits on it:
    /// `whenPageTextIsIn` runs its argument once the page's last text is in,
    /// and `saveWhatArrived` writes whatever that brought. The count ends
    /// once that save is over, not when the page answers.
    public func leave(
        saveReported: () -> Void,
        whenPageTextIsIn: (@escaping () -> Void) -> Void,
        saveWhatArrived: @escaping () async -> Void
    ) {
        saveReported()
        begin()
        whenPageTextIsIn {
            Task {
                await saveWhatArrived()
                self.end()
            }
        }
    }

    /// Makes a save, and makes it again while what it saved was overtaken.
    ///
    /// An autosave that finds the text moved on while it was being written
    /// gives up, because the edit that overtook it starts the next autosave.
    /// A caller that has to know the text landed, or one on the way out where
    /// no autosave follows, tries again instead, up to `tries` times.
    ///
    /// Each try waits on `ready`, which also says whether a save may be made
    /// at all; takes what is `held` then; and `save`s it. A save that fails
    /// while the held text is still what it submitted failed for its own
    /// reasons, and making it again would fail the same way, so it is not
    /// repeated.
    public static func saveUntilLanded<Held: Equatable>(
        tries: Int,
        ready: () async -> Bool,
        held: () -> Held,
        save: (Held) async -> Bool
    ) async -> Bool {
        for _ in 0..<tries {
            guard await ready() else { return false }
            let submitted = held()
            if await save(submitted) { return true }
            guard held() != submitted else { return false }
        }
        return false
    }
}
