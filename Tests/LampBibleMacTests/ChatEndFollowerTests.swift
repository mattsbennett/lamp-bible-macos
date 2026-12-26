import Foundation
import Testing
@testable import LampBibleMac

/// Where the chat stands, on plain values: a pane 600 points tall whose
/// message field covers 60, and rows of the heights given, one under another.
struct ChatEndFollowerTests {
    private typealias Follower = ChatEndFollower
    private let question = UUID(), reply = UUID(), earlier = UUID()

    /// The list of `rows`, `reply` its newest reply where it is among them.
    private func layout(_ rows: [(UUID, CGFloat)], viewport: CGFloat = 600, inset: CGFloat = 60) -> Follower.Layout {
        var layout = Follower.Layout(viewport: viewport, inset: inset)
        for (id, height) in rows {
            layout.order.append(id)
            layout.rows[id] = CGRect(x: 0, y: layout.height, width: 400, height: height)
            layout.height += height
        }
        layout.newestReply = layout.rows[reply] == nil ? nil : reply
        return layout
    }

    /// A reader whose view Lamp last placed at `offset`, held there or not.
    private func reader(at offset: CGFloat, in layout: Follower.Layout, held: Bool = true) -> Follower {
        var follower = Follower()
        follower.stood(at: held ? offset + 1 : offset, in: layout)
        if held {
            follower.readerMoved(to: offset, in: layout)
            follower.stood(at: offset, in: layout)
        }
        return follower
    }

    @Test func aChatFollowedStandsAtItsEndAsItGrowsAndShrinks() {
        let follower = Follower()
        // Waiting: no reply has words yet.
        #expect(follower.offset(in: layout([(earlier, 2000), (question, 50)]), from: 0) == 1510)
        #expect(follower.offset(in: layout([(earlier, 2000), (question, 90)]), from: 1510) == 1550)
        #expect(follower.offset(in: layout([(earlier, 1500), (question, 50)]), from: 1550) == 1010)
        // The pane shorter, and the field taller.
        #expect(follower.offset(in: layout([(earlier, 2000), (question, 50)], viewport: 500), from: 1510) == 1610)
        #expect(follower.offset(in: layout([(earlier, 2000), (question, 50)], inset: 100), from: 1510) == 1550)
    }

    @Test func aChatShorterThanThePaneStandsOnTheField() {
        #expect(Follower().offset(in: layout([(question, 50), (reply, 70)]), from: 0) == -420)
    }

    /// The end until the reply's first line reaches the top, then that line.
    @Test func aLongReplyIsShownFromItsFirstLine() {
        let follower = Follower()
        func stands(_ height: CGFloat) -> CGFloat { follower.offset(in: layout([(earlier, 2000), (reply, height)]), from: 0) }
        #expect(stands(500) == 1960)
        let top = 2000 - Follower.aboveAReply
        #expect(stands(540 - Follower.aboveAReply) == top)
        #expect(stands(700) == top)
        #expect(stands(5000) == top)
    }

    @Test func aReaderAtTheEndOfALongReplyKeepsToItUntilTheNextTurn() {
        let long = layout([(earlier, 2000), (reply, 3000)])
        var follower = reader(at: long.end - 300, in: long)
        follower.readerMoved(to: long.end - 23, in: long)
        #expect(follower.place == .atTheEnd)
        let longer = layout([(earlier, 2000), (reply, 3500)])
        #expect(follower.offset(in: longer, from: long.end) == longer.end)
        follower.turnBegan()
        #expect(follower.place == .following)
    }

    /// Anywhere further from the end than that, the first row in view stays
    /// where it is, whatever comes in above it or below.
    @Test func aReaderAnywhereElseKeepsTheirRow() {
        let before = layout([(earlier, 2000), (question, 50), (reply, 3000)])
        var follower = reader(at: before.end, in: before, held: false)
        follower.readerMoved(to: before.end - 25, in: before)
        #expect(follower.place == .held(row: reply, below: 2050 - (before.end - 25)))
        follower.readerMoved(to: 1200, in: before)
        #expect(follower.place == .held(row: earlier, below: -1200))
        #expect(follower.offset(in: layout([(UUID(), 300), (earlier, 2000), (question, 50), (reply, 9000)]), from: 1200) == 1500)
        // Not by a turn that begins without them, only by a message of theirs.
        follower.turnBegan()
        #expect(follower.offset(in: before, from: 1200) == 1200)
        follower.follow()
        #expect(follower.offset(in: before, from: 1200) == 2050 - Follower.aboveAReply)
    }

    /// A message that waited begins its turn in the same update as the reply
    /// before it ends: a steps row, the message and its dots all come in with
    /// no layout between, and what the reader last saw is all there is to go by.
    @Test func aTurnThePersonDidNotJustSendMovesOnlyAReaderAtTheEnd() {
        let steps = UUID(), next = UUID(), dots = UUID()
        func after(_ height: CGFloat) -> Follower.Layout {
            var layout = layout([(earlier, 2000), (steps, 40), (reply, height), (next, 50), (dots, 40)])
            layout.newestReply = nil
            return layout
        }
        // Stopped at a long reply's first line, its end below the view.
        var follower = Follower()
        let long = layout([(earlier, 2000), (reply, 3000)]), top = 2000 - Follower.aboveAReply
        follower.stood(at: follower.offset(in: long, from: 0), in: long)
        follower.turnBegan()
        #expect(follower.offset(in: after(3000), from: top) == top + 40)
        // The strip its message waited in goes: the words stay still.
        follower.topRose(by: 30, as: .began)
        #expect(follower.offset(in: after(3000), from: top) == top + 10)

        // The person's own message, from the same place.
        follower = Follower()
        follower.stood(at: top, in: long)
        follower.follow()
        follower.turnBegan()
        #expect(follower.offset(in: after(3000), from: top) == after(3000).end)

        // At the end, through one short reply after another.
        follower = Follower()
        for height in [60, 90, 30] as [CGFloat] {
            let short = layout([(earlier, 2000), (reply, height)])
            #expect(follower.offset(in: short, from: 0) == short.end)
            follower.stood(at: short.end, in: short)
            follower.turnBegan()
            follower.topRose(by: 30, as: .began)
            #expect(follower.offset(in: after(height), from: short.end) == after(height).end)
            follower.stood(at: after(height).end, in: after(height))
        }
        // The room the strip left is not kept above the next long reply.
        #expect(follower.offset(in: long, from: 0) == top)
    }

    /// A row that has gone hands over to the nearest one still there, where
    /// the reader last saw it.
    @Test func aRowThatHasGoneHandsOverToTheNearestStillThere() {
        let below = UUID(), rows: [(UUID, CGFloat)] = [(earlier, 2000), (question, 50), (below, 700), (reply, 3000)]
        func held(at offset: CGFloat) -> Follower { self.reader(at: offset, in: layout(rows)) }
        var follower = held(at: 2010)
        #expect(follower.place == .held(row: question, below: -10))
        follower.rowsChanged(to: layout(rows))
        #expect(follower.place == .held(row: question, below: -10))
        // The one below before the one above.
        let without = layout(rows.filter { $0.0 != question })
        follower.rowsChanged(to: without)
        #expect(follower.place == .held(row: below, below: 40))
        #expect(follower.offset(in: without, from: 2010) == 1960)
        // With nothing left below them, they are at the end.
        follower = held(at: 2010)
        let all = layout([(earlier, 2000)])
        follower.rowsChanged(to: all)
        #expect(follower.place == .following)
        #expect(follower.offset(in: all, from: 2010) == all.end)
        // Near the end is not at it for one who hasn't moved.
        follower = held(at: 2010)
        let nearly = layout([(earlier, 2560)])
        #expect(nearly.isNearTheEnd(2010) && nearly.isAboveTheEnd(2010))
        follower.rowsChanged(to: nearly)
        #expect(follower.place == .held(row: earlier, below: -2010))
        // Nothing they had built is left, only rows from further up.
        follower = held(at: 2010)
        let others = layout([(UUID(), 4000)])
        follower.rowsChanged(to: others)
        #expect(follower.place == .following)
        #expect(follower.offset(in: others, from: 2010) == others.end)
        #expect(follower.fromTheEnd == 0)
        // Where a long reply is what is left, its first line isn't the end.
        let waiting = layout([(earlier, 2000), (question, 50)])
        follower = self.reader(at: 1000, in: waiting)
        follower.rowsChanged(to: layout([(UUID(), 4000), (reply, 3000)]))
        #expect(follower.place == .following)
        #expect(follower.fromTheEnd == nil)
    }

    /// Steps outside a live scroll, from where the reader stood to where the
    /// view is now, both told from the end.
    @Test(arguments: [
        ("too small to count, held", -10, -10.25, true, true), ("too small to count, at the end", 0, -0.25, false, false),
        ("the same place, held near the end", -10, -10, true, true),
        ("up, landing above the end", 0, -0.5, false, true), ("up, held already", -10, -11, true, true),
        ("up, landing at the end", 40, 0, false, false), ("up, landing past the end", 40, 20, false, false),
        ("down, landing near", -30, -24, true, false), ("down, landing past the end", -30, 3, true, false),
        ("down, landing short", -300, -24.5, true, true),
    ] as [(String, CGFloat, CGFloat, Bool, Bool)])
    func aStep(_ what: String, from: CGFloat, to: CGFloat, wasHeld: Bool, isHeld: Bool) {
        let list = layout([(earlier, 2000), (reply, 300)])
        var follower = reader(at: list.end + from, in: list, held: wasHeld)
        let before = follower
        follower.readerMoved(to: list.end + to, in: list)
        #expect(follower.place.isAttached != isHeld)
        if what.contains("too small") || what.contains("same place") || what.contains("up, landing at") || what.contains("past the end") && !wasHeld {
            #expect(follower.place == before.place)
        } else if isHeld {
            #expect(follower.offset(in: list, from: 0) == list.end + to)
        }
        // Whoever has left the end is not brought back by more words, nor by
        // the turn of a message that waited.
        let longer = layout([(earlier, 2000), (reply, 320)])
        let stood = follower.offset(in: longer, from: 0)
        #expect((stood == longer.end) != isHeld)
        follower.turnBegan()
        #expect(follower.place.isAttached != isHeld)
    }

    /// A whole live scroll, by its steps, told from the end. Until it rests,
    /// each step leaves the reader where it would outside of one.
    @Test(arguments: [
        ("nothing", 0, [], false, false), ("there and back", 0, [-60, 60], false, false), ("there and back, held", -100, [-60, 60], true, true),
        ("up, resting past the end", 40, [-30], false, false), ("past the end and back up to it", 0, [30, -30], false, false),
        ("down, resting near", -300, [280], true, false), ("down, with a drift up", -300, [300, -3], true, false),
        ("down near the end, with a drift up away from it", -300, [280, -20], true, false),
        ("down near the end, and up more than a drift", -300, [280, -25], true, true),
        ("down near the end, and back to where it began", -20, [15, -15], true, false),
        ("down, resting short", -300, [200], true, true), ("down, then up to rest above its start", -20, [15, -30], true, true),
        ("a nudge up", 0, [-3], false, true), ("up to where it is still near", 0, [-24], false, true),
        ("up, then down to near the end", 0, [-40, 24], false, false), ("up, down, and up again", 0, [-20, 5, -5], false, true),
        ("held near the end, up and back a point short", -10, [-200, 199], true, false),
        ("held near the end, up and back", -10, [-200, 200], true, false),
        ("held near the end, up and back a point over", -10, [-200, 201], true, false),
        ("up, reading, and back near the end", 0, [-200, 190], false, false), ("up and back, but short", 0, [-200, 170], false, true),
    ] as [(String, CGFloat, [CGFloat], Bool, Bool)])
    func aLiveScroll(_ what: String, from: CGFloat, steps: [CGFloat], wasHeld: Bool, isHeld: Bool) {
        let list = layout([(earlier, 2000), (reply, 300)])
        var follower = reader(at: list.end + from, in: list, held: wasHeld), offset = list.end + from
        var loose = follower
        follower.scrollBegan()
        for step in steps {
            offset += step
            follower.readerMoved(to: offset, in: list)
            loose.readerMoved(to: offset, in: list)
            #expect(follower.place == loose.place && follower.fromTheEnd == loose.fromTheEnd)
            // Nothing is written over it.
            #expect(follower.offset(in: list, from: offset) == offset)
        }
        follower.scrollEnded(in: list)
        #expect(follower.place.isAttached != isHeld)
        #expect(follower.offset(in: list, from: offset) == (isHeld ? offset : list.end))
        #expect((follower.fromTheEnd == nil) == isHeld)
    }

    /// Each too small to be told from rounding.
    @Test func smallStepsAddUp() {
        let list = layout([(earlier, 2000), (reply, 300)])
        var follower = reader(at: list.end, in: list, held: false)
        for step in 1...5 { follower.readerMoved(to: list.end - 0.1 * CGFloat(step), in: list) }
        #expect(!follower.place.isAttached)
    }

    /// Where the reply's first line stands a little above the end, a reader
    /// who went to the end is not taken back up to it.
    @Test func theEndOfAReplyBarelyLongerThanThePaneIsItsEnd() {
        let list = layout([(earlier, 2000), (reply, 540)]), longer = layout([(earlier, 2000), (reply, 640)])
        #expect(list.end - (2000 - Follower.aboveAReply) == 14)
        var follower = reader(at: list.end - 14, in: list, held: false)
        follower.readerMoved(to: list.end, in: list)
        #expect(follower.place == .atTheEnd)
        #expect(follower.offset(in: longer, from: list.end) == longer.end)
    }

    /// Before Lamp has placed the view, a move is from a place that is gone.
    @Test func aMoveBeforeTheChatIsPlacedIsNoOnes() {
        let list = layout([(earlier, 2000), (reply, 300)])
        var follower = reader(at: list.end, in: list, held: false)
        #expect(follower.fromTheEnd == 0)
        follower.follow()
        let sent = follower
        #expect(follower.fromTheEnd == nil)
        follower.readerMoved(to: 880, in: list)
        #expect(follower == sent)
    }

    /// Two scrolls that AppKit planned before it knew better, as they are.
    @Test func theLimitsOfAnAnimatedScroll() {
        // Page Down to the end, 100 points of words coming on the way.
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 400)])
        var follower = reader(at: list.end - 300, in: list)
        follower.readerMoved(to: list.end - 100, in: list)
        follower.stood(at: list.end - 100, in: longer)
        follower.readerMoved(to: list.end, in: longer)
        #expect(!follower.place.isAttached)
        // The next move that reaches the end follows.
        follower.readerMoved(to: longer.end, in: longer)
        #expect(follower.place.isAttached)
        // Send during a key's scroll up, whose next frame comes after it.
        follower = reader(at: 900, in: list)
        follower.follow()
        follower.stood(at: list.end, in: list)
        follower.readerMoved(to: 880, in: list)
        #expect(!follower.place.isAttached)
    }

    /// A message the person sends ends their scroll, whatever it has left to
    /// run; the next one they begin is theirs again.
    @Test func aSendWinsOverAScrollStillRunning() {
        let list = layout([(earlier, 2000), (question, 50)])
        var follower = reader(at: list.end, in: list, held: false)
        follower.scrollBegan()
        follower.readerMoved(to: 900, in: list)
        follower.follow()
        follower.turnBegan()
        follower.stood(at: list.end, in: list)
        follower.readerMoved(to: 860, in: list)
        #expect(follower.offset(in: list, from: 860) == list.end)
        follower.scrollEnded(in: list)
        #expect(follower.offset(in: list, from: 860) == list.end)
        // What the scroll left behind is no one's move either.
        follower.readerMoved(to: 840, in: list)
        #expect(follower.place == .following)
        follower.stood(at: list.end, in: list)
        follower.scrollBegan()
        follower.readerMoved(to: 850, in: list)
        #expect(follower.offset(in: list, from: 850) == 850)
        follower.scrollEnded(in: list)
        #expect(!follower.place.isAttached)
        #expect(follower.offset(in: list, from: 850) == 850)
    }

    /// Words that come during a live scroll, after its first step, told from
    /// the end as it was. They move no one: a reader is held who went up from
    /// where they had the end, but for the drift of a scroll that came down.
    @Test(arguments: [
        ("a swipe down", 0, [5], 30, false), ("a swipe down, with a drift up", 0, [5, -4], 500, false),
        ("fingers laid on it", 0, [], 30, false), ("the spring back from past the end", 30, [-10, -20], 40, false),
        ("the spring back, and on up", 30, [-10, -21], 40, true), ("a nudge up", 0, [-1], 30, true),
        ("up, then down past where it began", 0, [-200, 201], 500, true), ("up, and back to where it began", 0, [-200, 200], 500, true),
        ("up, and not quite back", 0, [-200, 199], 500, true),
        ("a little up, and down past where it began", 0, [-3, 4], 30, false), ("a little down, then a nudge up", 0, [1, -10], 30, true),
        ("down from above the end", -200, [150], 30, true),
        ("down to the end", -300, [300], 500, false), ("down past the end, springing back", -300, [330, -30], 500, false),
        ("the spring back, and a drift up", -300, [330, -50], 500, false),
        ("down near the end, with a drift up", -300, [280, -24], 500, false), ("down near the end, then up", -300, [280, -25], 500, true),
        ("down near the end, up, and down short of it", -300, [280, -40, 40], 100, true),
        ("down near the end, up, and down to it again", -300, [280, -40, 140], 100, false),
        ("down past the end, and up again more than a drift", 0, [30, -60], 500, true),
        ("up to reread, and down near the end again", 0, [-200, 290], 100, false),
        ("down near the end, and up past where it began", -20, [15, -20], 30, false),
        ("down at the end, short of the new one", 0, [5, 10], 500, false),
    ] as [(String, CGFloat, [CGFloat], CGFloat, Bool)])
    func wordsDuringALiveScroll(_ what: String, from: CGFloat, steps: [CGFloat], words: CGFloat, isHeld: Bool) {
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 300 + words)])
        var follower = reader(at: list.end + from, in: list, held: from < 0), offset = list.end + from
        follower.scrollBegan()
        if let first = steps.first {
            offset += first
            follower.readerMoved(to: offset, in: list)
        }
        follower.stood(at: offset, in: longer)
        for step in steps.dropFirst() {
            offset += step
            follower.readerMoved(to: offset, in: longer)
        }
        follower.scrollEnded(in: longer)
        #expect(follower.place.isAttached != isHeld)
    }

    /// A reply that outgrows the pane as they scroll at its end is shown from
    /// its first line, as it is to anyone following, but not once they have
    /// gone below that line.
    @Test(arguments: [
        (300, [], true), (300, [5], true), (300, [-3], true), (300, [-3, 4], true), (300, [400], false), (300, [-3, 403], false), (300, [690], false),
        (3000, [], false), (3000, [5], false),
    ] as [(CGFloat, [CGFloat], Bool)])
    func aScrollKeepsThePlaceItHadAtTheEnd(reply height: CGFloat, then steps: [CGFloat], isFollowing: Bool) {
        let list = layout([(earlier, 2000), (reply, height)]), longer = layout([(earlier, 2000), (reply, height + 700)])
        var follower = reader(at: list.end - 300, in: list), offset = list.end
        follower.scrollBegan()
        follower.readerMoved(to: offset, in: list)
        follower.stood(at: offset, in: longer)
        for step in steps {
            offset += step
            follower.readerMoved(to: offset, in: longer)
        }
        follower.scrollEnded(in: longer)
        #expect(follower.place == (isFollowing ? .following : .atTheEnd))
        #expect(follower.offset(in: longer, from: offset) >= offset)
    }

    /// AppKit may tell of a scroll's end and the next one's beginning, or a
    /// turn may begin, before the words that came during it have moved the
    /// view.
    @Test func whatComesBeforeTheNextLayoutFindsThemAtTheEnd() {
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 400)])
        var rested = reader(at: list.end - 300, in: list)
        rested.scrollBegan()
        rested.readerMoved(to: list.end, in: list)
        rested.stood(at: list.end, in: longer)
        rested.scrollEnded(in: longer)
        for (step, isHeld) in [(0, false), (5, false), (-5, true)] as [(CGFloat, Bool)] {
            var follower = rested
            follower.scrollBegan()
            follower.readerMoved(to: list.end + step, in: longer)
            follower.scrollEnded(in: longer)
            #expect(follower.place.isAttached != isHeld)
        }
        // At the end of a long reply, they go on from it.
        let long = layout([(earlier, 2000), (reply, 3000)]), grown = layout([(earlier, 2000), (reply, 3100)])
        rested = reader(at: long.end, in: long, held: false)
        rested.readerMoved(to: long.end + 1, in: long)
        #expect(rested.place == .atTheEnd)
        rested.scrollBegan()
        rested.stood(at: long.end, in: grown)
        rested.scrollEnded(in: grown)
        rested.turnBegan()
        #expect(rested.place == .following)
    }

    /// However few steps it took to come down there.
    @Test(arguments: [[2018], [1990, 2018]] as [[CGFloat]])
    func aDriftIsForgivenAfterAScrollDownFromAFirstLine(steps: [CGFloat]) {
        let list = layout([(earlier, 2000), (reply, 560)]), top = 2000 - Follower.aboveAReply
        #expect(list.end == 2020 && !list.isNearTheEnd(top))
        var follower = reader(at: top, in: list, held: false)
        #expect(follower.place == .following)
        follower.scrollBegan()
        for step in steps { follower.readerMoved(to: step, in: list) }
        follower.readerMoved(to: 2010, in: list)
        #expect(!follower.place.isAttached)
        follower.scrollEnded(in: list)
        #expect(follower.place == .atTheEnd)
    }

    /// From the first line of a long reply, which is followed but is not the
    /// end.
    @Test func aScrollDownFromAFirstLineThatRestsShortOfTheEndHolds() {
        let list = layout([(earlier, 2000), (reply, 3000)]), top = 2000 - Follower.aboveAReply
        var follower = reader(at: top, in: list, held: false)
        follower.scrollBegan()
        follower.readerMoved(to: top + 50, in: list)
        follower.scrollEnded(in: list)
        #expect(!follower.place.isAttached)
        #expect(follower.offset(in: list, from: top + 50) == top + 50)
    }

    /// The end the turn brings is theirs too, though words have come between,
    /// and they had gone to the end of a long reply.
    @Test(arguments: [300, 3000] as [CGFloat])
    func aTurnTakesAlongAScrollThatNeverLeftTheEnd(reply height: CGFloat) {
        let list = layout([(earlier, 2000), (reply, height)]), longer = layout([(earlier, 2000), (reply, height + 100)])
        var follower = reader(at: list.end - 300, in: list)
        follower.readerMoved(to: list.end, in: list)
        #expect(follower.place == (height == 300 ? .following : .atTheEnd))
        follower.scrollBegan()
        follower.stood(at: list.end, in: longer)
        follower.turnBegan()
        follower.scrollEnded(in: longer)
        #expect(follower.place == .following)
    }

    /// Rows below them have gone, and left their row further down than the
    /// list goes. Words that come before the scroll's first step don't move
    /// the view to it.
    @Test func aScrollBeginsFromWhereTheReaderStands() {
        let list = layout([(earlier, 2000), (question, 400)]), shorter = layout([(earlier, 2000)])
        var follower = reader(at: list.end - 100, in: list)
        #expect(follower.offset(in: shorter, from: list.end - 100) == shorter.end)
        follower.stood(at: shorter.end, in: shorter)
        follower.scrollBegan()
        #expect(follower.offset(in: layout([(earlier, 2000), (reply, 40)]), from: shorter.end) == shorter.end)
    }

    /// Rows below go and others come during one scroll: up from past the end
    /// to where it is still is not leaving it.
    @Test func theEndThatRowsHaveLeftIsWhereItIsNow() {
        let list = layout([(earlier, 2000), (question, 100)]), shorter = layout([(earlier, 2000)]), longer = layout([(earlier, 2000), (reply, 300)])
        var follower = reader(at: list.end, in: list, held: false)
        follower.scrollBegan()
        follower.stood(at: list.end, in: shorter)
        follower.readerMoved(to: shorter.end + 60, in: shorter)
        #expect(follower.place.isAttached && follower.fromTheEnd == 60)
        follower.stood(at: shorter.end + 60, in: longer)
        follower.readerMoved(to: shorter.end + 65, in: longer)
        #expect(follower.place.isAttached)
    }

    /// A turn that begins during a scroll takes along one who then comes back
    /// to where they had the end, and no one else.
    @Test(arguments: [true, false])
    func aTurnThatBeginsDuringAScrollGoesByWhereItComesTo(atTheEnd: Bool) {
        let list = layout([(earlier, 2000), (reply, 3000)]), top = 2000 - Follower.aboveAReply
        var next = layout([(earlier, 2000), (reply, 3000), (question, 50), (UUID(), 35)])
        next.newestReply = nil
        let start = atTheEnd ? list.end : top
        var follower = reader(at: start, in: list, held: false)
        follower.scrollBegan()
        follower.readerMoved(to: start - 5, in: list)
        follower.turnBegan()
        #expect(!follower.place.isAttached)
        follower.stood(at: start - 5, in: next)
        follower.readerMoved(to: start, in: next)
        follower.scrollEnded(in: next)
        #expect(follower.place.isAttached == atTheEnd)
        #expect(follower.offset(in: next, from: start) == (atTheEnd ? next.end : start))
    }

    /// Nothing is written over a scroll, so an overscroll springs back by
    /// itself, but for the rows that come in above it.
    @Test func aScrollIsTheReaders() {
        let list = layout([(earlier, 2000), (question, 50)])
        var follower = reader(at: list.end, in: list, held: false)
        follower.scrollBegan()
        follower.readerMoved(to: list.end + 40, in: list)
        #expect(follower.offset(in: list, from: list.end + 40) == list.end + 40)
        follower.readerMoved(to: -30, in: list)
        #expect(follower.offset(in: list, from: -30) == -30)
        #expect(follower.offset(in: layout([(UUID(), 300), (earlier, 2000), (question, 50)]), from: -30) == 270)
        follower.scrollEnded(in: list)
        #expect(follower.offset(in: list, from: -30) == 0)
    }

    /// A header above the chat that goes as a turn ends leaves its room above
    /// what is read, and takes it again as the next begins.
    @Test func whatIsReadStaysInTheWindowAsATurnBeginsOrEnds() {
        let list = layout([(earlier, 2000), (reply, 3000)]), top = 2000 - Follower.aboveAReply
        var follower = Follower()
        follower.topRose(by: 37, as: .ended)
        #expect(follower.offset(in: list, from: top) == top - 37)
        // At another time, the first line goes with the pane's top.
        follower.topRose(by: -20, as: nil)
        #expect(follower.offset(in: list, from: top) == top - 17)
        follower.topRose(by: -50, as: nil)
        #expect(follower.offset(in: list, from: top) == top)
        follower.topRose(by: 20, as: nil)
        #expect(follower.offset(in: list, from: top) == top)

        follower.stood(at: top, in: list)
        follower.readerMoved(to: 1200, in: list)
        follower.topRose(by: 37, as: .ended)
        #expect(follower.offset(in: list, from: 1200) == 1163)
        follower.topRose(by: -37, as: .began)
        #expect(follower.offset(in: list, from: 1163) == 1200)
        follower.topRose(by: -37, as: nil)
        #expect(follower.offset(in: list, from: 1200) == 1200)
    }
}
