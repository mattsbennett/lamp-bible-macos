import Foundation
import LampCore
import Testing
@testable import LampBibleMac

/// Slide Studio checks its deck off the main thread, one check at a time,
/// and reads what was found only against the deck it was found in (Codex,
/// round 1 on the Studio fixes).
@MainActor
@Suite(.serialized)
struct SlideStudioDeckCheckTests {
    private static func deck(_ title: String, slides: Int = 1) -> LampPresentationDeck {
        LampPresentationDeck(title: title, slides: (0..<slides).map { index in
            LampPresentationSlide(layout: .title, blocks: [.init(kind: .title, text: "Slide \(index)")])
        })
    }

    /// An unfinished draft's errors aren't read against the valid deck
    /// opened after it: that deck is unchecked until its own check is in.
    @Test func whatWasFoundIsReadOnlyAgainstItsDeck() {
        var draft = Self.deck("Draft")
        draft.slides[0].blocks = []
        let found = SlideStudioView.issues(in: draft)
        #expect(found.contains { $0.severity == .error })
        let check = SlideStudioDeckCheck(deck: draft, issues: found)
        #expect(check.issues(for: Self.deck("Valid")) == nil)
        #expect(check.issues(for: nil) == nil)
        // The same deck a keystroke on is still read by it until its next
        // check is in.
        var edited = draft
        edited.title = "Draft, retitled"
        #expect(check.issues(for: edited) == found)
    }

    /// A slide or block moved, added or removed keeps the deck's id, but a
    /// path found before names another slide or block now: the deck is
    /// unchecked until its next check is in (Codex, round 2).
    @Test func whatWasFoundIsNotReadAgainstMovedSlidesOrBlocks() {
        var deck = Self.deck("Moved", slides: 3)
        deck.slides[1].blocks.append(.init(kind: .body, text: ""))
        let check = SlideStudioDeckCheck(deck: deck, issues: SlideStudioView.issues(in: deck))
        #expect(check.issues(for: deck) != nil)
        var reordered = deck
        reordered.slides.swapAt(0, 1)
        #expect(check.issues(for: reordered) == nil)
        var removed = deck
        removed.slides.remove(at: 0)
        #expect(check.issues(for: removed) == nil)
        var blockGone = deck
        blockGone.slides[1].blocks.removeLast()
        #expect(check.issues(for: blockGone) == nil)
        var blocksSwapped = deck
        blocksSwapped.slides[1].blocks.swapAt(0, 1)
        #expect(check.issues(for: blocksSwapped) == nil)
        // Words typed keep every slide and block where it was.
        var typed = deck
        typed.slides[1].blocks[1].text = "Typed"
        #expect(check.issues(for: typed) == check.issues)
    }

    /// Export Deck and Export PDF ask of the deck as it is when chosen,
    /// not of the validator's last answer (Codex, round 3).
    @Test func aDeckIsPublishedOnlyWithoutErrorsAsItIsNow() {
        var deck = Self.deck("Now")
        #expect(SlideStudioView.canPublish(deck))
        deck.slides[0].blocks = []
        #expect(!SlideStudioView.canPublish(deck))
    }

    /// Counts the checks the fake validator runs, and the most at once.
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private var startedCount = 0
        private var mostRunning = 0

        /// Read under the lock the runs write under.
        var started: Int { lock.withLock { startedCount } }
        var mostAtOnce: Int { lock.withLock { mostRunning } }
        /// Held shut until the test opens it, so the first check is still
        /// running while later edits arrive. A minute at most, so a test
        /// that never opens it fails rather than holding the run.
        let gate = DispatchSemaphore(value: 0)
        private var gateTimedOut = false
        /// Whether the first check gave up waiting for the gate.
        var gaveUpWaiting: Bool { lock.withLock { gateTimedOut } }

        func run() {
            let first = lock.withLock {
                startedCount += 1
                running += 1
                mostRunning = max(mostRunning, running)
                return startedCount == 1
            }
            if first, gate.wait(timeout: .now() + 60) == .timedOut { lock.withLock { gateTimedOut = true } }
            lock.withLock { running -= 1 }
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(20)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Edits made while a deck's first check is still running don't each
    /// start one of their own beside it: an edit superseded before its
    /// check began never runs, and the latest runs once the first is done.
    @Test func editsDuringALongCheckRunOneAtATime() async {
        let runs = Runs()
        let checker = SlideStudioDeckChecker(pause: .zero) { _ in
            runs.run()
            return []
        }
        var deck = Self.deck("Long")
        // Each edit cancels the check before it, as the window's task does.
        let first = Task { [deck] in await checker.check(deck) }
        await Self.waitUntil { runs.started == 1 }
        first.cancel()
        deck.title = "Long, edited"
        let second = Task { [deck] in await checker.check(deck) }
        try? await Task.sleep(for: .milliseconds(50))
        second.cancel()
        deck.title = "Long, edited again"
        let latest = Task { [deck] in await checker.check(deck) }
        try? await Task.sleep(for: .milliseconds(50))
        // Nothing else began while the first ran.
        #expect(runs.started == 1)
        runs.gate.signal()
        let answer = await latest.value
        _ = await first.value
        _ = await second.value
        #expect(answer == [], "the latest edit is checked")
        #expect(runs.started == 2, "the first and the latest; the superseded edit never ran")
        #expect(runs.mostAtOnce == 1)
        #expect(!runs.gaveUpWaiting)
    }

    /// A check for a deck already asked about waits for typing to pause,
    /// even when no check of it has finished yet.
    @Test func aSecondAskWaitsForThePause() async {
        let runs = Runs()
        runs.gate.signal()
        let checker = SlideStudioDeckChecker(pause: .seconds(30)) { _ in
            runs.run()
            return []
        }
        let deck = Self.deck("Paused")
        _ = await checker.check(deck)
        #expect(runs.started == 1)
        let again = Task { await checker.check(deck) }
        try? await Task.sleep(for: .milliseconds(200))
        // Still pausing: superseded, as the next keystroke supersedes it.
        #expect(runs.started == 1)
        again.cancel()
        #expect(await again.value == nil)
        #expect(runs.started == 1)
    }
}
