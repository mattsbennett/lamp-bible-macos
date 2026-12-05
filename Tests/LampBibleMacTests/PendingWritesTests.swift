import Foundation
import Testing
@testable import LampBibleMacSupport

/// Holding the app open until what was typed has been written.
///
/// Quit asks everything to write and then waits on this count, so the count is
/// what decides whether an edit survives closing the app. Most of what is held
/// here is about letting go: a hook that never says it is finished stops the
/// app quitting at all, which is worse than the bug it exists to fix.
@MainActor
struct PendingWritesTests {
    @Test func anappWithNothingToWriteGoesStraightAway() {
        let writes = LampPendingWrites()
        var finished = false

        let quiet = writes.flushAll { finished = true }

        #expect(quiet, "nothing was outstanding, so there is nothing to wait for")
        #expect(
            finished == false,
            "the caller goes ahead on the return value; calling back as well would answer twice"
        )
    }

    /// An editor holding something registers, is asked, and starts a write. The
    /// app waits for that write and not for the asking.
    @Test func thewaitLastsUntilTheWriteItStartedIsDone() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false

        let quiet = writes.flushAll { finished = true }

        #expect(quiet == false)
        #expect(finished == false, "the write has not landed yet")

        writes.end()

        #expect(finished, "the last write finished, so the app may go")
    }

    @Test func everyWriteHasToFinishBeforeTheAppGoes() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        writes.register(UUID()) { writes.begin() }
        var finished = false

        #expect(writes.flushAll { finished = true } == false)
        writes.end()
        #expect(finished == false, "one editor has written; the other has not")

        writes.end()
        #expect(finished)
    }

    /// A save that fails still ends. Waiting for a write that already gave up
    /// would hold the app open for ever.
    @Test func afailedWriteStillCountsAsFinished() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)

        writes.end()

        #expect(finished, "end() says the write is over, not that it succeeded")
    }

    /// The five-second deadline gives up on a write and lets the app quit. A
    /// write landing afterwards must not then answer a question already
    /// answered.
    @Test func awriteThatLandsAfterTheWaitWasAbandonedSaysNothing() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)

        writes.cancelQuietHandler()
        writes.end()

        #expect(finished == false, "the deadline already let the app go")
    }

    /// The deadline gives up on an ordinary write but not on a lasting one:
    /// the app goes when that write lands, or fails, and not before.
    @Test func theDeadlineWaitsOutAlastingWrite() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        writes.beginLasting()
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)

        #expect(writes.giveUp(butWaitForLasting: { answered += 1 }) == false, "a lasting write is in flight")
        writes.end()
        #expect(answered == 0, "the ordinary write was given up on, and the lasting one is still going")
        writes.endLasting()
        #expect(answered == 1, "the lasting write is over, so the app may go")
        #expect(writes.isQuiet)
    }

    /// With no lasting write in flight the deadline lets the app go at
    /// once, and a write landing later answers nothing.
    @Test func theDeadlineWithNoLastingWriteGoesAtOnce() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)
        #expect(writes.giveUp(butWaitForLasting: { answered += 1 }))
        writes.end()
        #expect(answered == 0)
    }

    /// Before the deadline, a lasting write is waited for like any other.
    @Test func alastingWriteLandingInTimeLetsTheAppGo() {
        let writes = LampPendingWrites()
        writes.beginLasting()
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)
        writes.endLasting()
        #expect(answered == 1)
    }

    @Test func aneditorThatHasGoneAwayIsNotAsked() {
        let writes = LampPendingWrites()
        let id = UUID()
        var asked = 0
        writes.register(id) { asked += 1 }

        writes.unregister(id)
        #expect(writes.flushAll {} )

        #expect(asked == 0)
        #expect(writes.registrationCount == 0)
    }

    /// Reopening the same editor must not leave two registrations behind, or a
    /// stale one would be asked to write on behalf of a view that is gone.
    @Test func registeringTwiceUnderOneKeyKeepsOneRegistration() {
        let writes = LampPendingWrites()
        let id = UUID()
        writes.register(id) {}
        writes.register(id) {}

        #expect(writes.registrationCount == 1)
    }

    /// Belt and braces: an unbalanced `end()` must not drive the count below
    /// zero, where a later real write would never bring it back to quiet.
    @Test func anunmatchedEndDoesNotBreakTheCount() {
        let writes = LampPendingWrites()
        writes.end()
        writes.end()
        #expect(writes.isQuiet)

        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)
        writes.end()

        #expect(finished, "the count still reaches quiet after a stray end()")
    }

    // MARK: - The way out

    /// The page's read never answers. What the page had already reported is
    /// saved anyway, at once, and quitting is still held for the wait.
    @Test func whatIsReportedIsSavedBeforeThePageIsWaitedOn() {
        let writes = LampPendingWrites()
        var reported = false
        var quietWhenThePageWasAsked: Bool?
        var arrived = false

        writes.leave(
            saveReported: { reported = true },
            whenPageTextIsIn: { _ in quietWhenThePageWasAsked = writes.isQuiet },
            saveWhatArrived: { arrived = true }
        )

        #expect(reported, "text already in the document does not wait on the page")
        #expect(
            quietWhenThePageWasAsked == false,
            "counted from before the wait, so a quit meanwhile waits for it"
        )
        #expect(writes.isQuiet == false, "the page has not answered yet")
        #expect(arrived == false)
    }

    /// Quit asks, the page answers, and the app waits until what the page
    /// brought is saved, not merely until the page has answered.
    @Test func quittingWaitsUntilWhatArrivedIsSaved() async {
        let writes = LampPendingWrites()
        let gate = Gate()
        var pageTextIsIn: (() -> Void)?
        var saving = false
        var saved = false
        writes.register(UUID()) {
            writes.leave(
                saveReported: {},
                whenPageTextIsIn: { pageTextIsIn = $0 },
                saveWhatArrived: {
                    saving = true
                    await gate.wait()
                    saved = true
                }
            )
        }
        var finished = false

        #expect(writes.flushAll { finished = true } == false)
        #expect(finished == false, "the page has not answered")

        pageTextIsIn?()
        await settle { saving }
        #expect(saving, "the page answered, so the save of what it brought began")
        #expect(finished == false, "that save has not landed")
        #expect(writes.isQuiet == false)

        gate.open()
        await settle { finished }
        #expect(saved)
        #expect(finished, "the save landed, so the app may go")
    }

    /// Text arriving while the save is written overtakes it; the save is made
    /// again with that text, since on the way out no autosave follows.
    @Test func aSaveOvertakenByArrivingTextIsMadeAgain() async {
        var held = "older"
        var submitted: [String] = []

        let landed = await LampPendingWrites.saveUntilLanded(
            tries: 3,
            ready: { true },
            held: { held },
            save: { text in
                submitted.append(text)
                if submitted.count == 1 {
                    held = "newer"
                    return false
                }
                return true
            }
        )

        #expect(landed)
        #expect(submitted == ["older", "newer"])
    }

    /// A save that fails with nothing having overtaken it would fail the same
    /// way again.
    @Test func aSaveThatFailsIsNotRepeated() async {
        var submitted: [String] = []

        let landed = await LampPendingWrites.saveUntilLanded(
            tries: 3,
            ready: { true },
            held: { "text" },
            save: { text in
                submitted.append(text)
                return false
            }
        )

        #expect(landed == false)
        #expect(submitted == ["text"])
    }

    /// Lets the main actor run what is queued on it until `done`, or gives up
    /// after a bounded number of turns so a broken hand-off fails, not hangs.
    private func settle(until done: () -> Bool) async {
        for _ in 0..<1_000 where !done() {
            await Task.yield()
        }
    }
}

/// A save held open until the test lets it finish.
@MainActor
private final class Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }
}
