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
        var follower = Follower()
        follower.readerMoved(to: -480, in: layout([(question, 50)]))
        #expect(follower.place == .following)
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
        var follower = Follower()
        let long = layout([(earlier, 2000), (reply, 3000)])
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
        var follower = Follower()
        let before = layout([(earlier, 2000), (question, 50), (reply, 3000)])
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
        func held(at offset: CGFloat) -> Follower {
            var follower = Follower()
            follower.readerMoved(to: offset, in: layout(rows))
            return follower
        }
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
    }

    /// One notch of a wheel, a key or a selection dragged past the edge.
    @Test func aMoveUpLeavesTheEndAtOnceHoweverSmall() {
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 320)])
        for scroll in [nil, Follower.Scroll.wheel] {
            var follower = Follower()
            follower.stood(at: list.end, in: list)
            scroll.map { follower.scrollBegan(with: $0) }
            follower.readerMoved(to: list.end - 1, in: list)
            if scroll != nil { follower.scrollEnded(at: list.end - 1, in: list) }
            #expect(follower.offset(in: longer, from: list.end - 1) == list.end - 1)
            // Nor does the turn of a message that waited bring them back.
            follower.turnBegan()
            #expect(follower.offset(in: longer, from: list.end - 1) == list.end - 1)
            // A move down that comes near the end does.
            follower.readerMoved(to: list.end - 0.5, in: list)
            #expect(follower.offset(in: longer, from: list.end - 0.5) == longer.end)
        }
    }

    /// Past the end, the view springs back up to it, and is still there.
    @Test func springingBackToTheEndIsNotLeavingIt() {
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 320)])
        var follower = Follower()
        follower.scrollBegan(with: .trackpad)
        follower.readerMoved(to: list.end + 40, in: list)
        follower.scrollEnded(at: list.end + 40, in: list)
        for past in [20, 5, 0] as [CGFloat] { follower.readerMoved(to: list.end + past, in: list) }
        #expect(follower.offset(in: longer, from: list.end) == longer.end)
        follower.readerMoved(to: list.end - 1, in: list)
        #expect(follower.offset(in: longer, from: list.end - 1) == list.end - 1)
    }

    /// Whichever way the fingers went.
    @Test func aTrackpadsScrollThatRestsNearTheEndIsAtIt() {
        let list = layout([(earlier, 2000), (reply, 300)]), longer = layout([(earlier, 2000), (reply, 320)])
        for (up, isAtTheEnd) in [(24, true), (25, false)] as [(CGFloat, Bool)] {
            var follower = Follower()
            follower.stood(at: list.end, in: list)
            follower.scrollBegan(with: .trackpad)
            follower.readerMoved(to: list.end - up, in: list)
            #expect(follower.offset(in: longer, from: list.end - up) == list.end - up)
            follower.scrollEnded(at: list.end - up, in: list)
            #expect(follower.offset(in: longer, from: list.end - up) == (isAtTheEnd ? longer.end : list.end - up))
        }
    }

    /// A message the person sends ends their scroll, whatever it has left to
    /// run; the next one they begin is theirs again.
    @Test func aSendWinsOverAScrollStillRunning() {
        let list = layout([(earlier, 2000), (question, 50)])
        for scroll in [Follower.Scroll.trackpad, .wheel] {
            var follower = Follower()
            follower.scrollBegan(with: scroll)
            follower.readerMoved(to: 900, in: list)
            follower.follow()
            follower.turnBegan()
            follower.readerMoved(to: 860, in: list)
            #expect(follower.offset(in: list, from: 860) == list.end)
            follower.scrollEnded(at: 860, in: list)
            #expect(follower.offset(in: list, from: 860) == list.end)
            follower.scrollBegan(with: scroll)
            follower.readerMoved(to: 900, in: list)
            #expect(follower.offset(in: list, from: 900) == 900)
        }
    }

    /// Nothing is written over a scroll, so an overscroll springs back by
    /// itself, but for the rows that come in above it.
    @Test func aScrollIsTheReaders() {
        var follower = Follower()
        let list = layout([(earlier, 2000), (question, 50)])
        follower.scrollBegan(with: .trackpad)
        follower.readerMoved(to: list.end + 40, in: list)
        #expect(follower.offset(in: list, from: list.end + 40) == list.end + 40)
        follower.readerMoved(to: -30, in: list)
        #expect(follower.offset(in: list, from: -30) == -30)
        #expect(follower.offset(in: layout([(UUID(), 300), (earlier, 2000), (question, 50)]), from: -30) == 270)
        follower.scrollEnded(at: -30, in: list)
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

        follower.readerMoved(to: 1200, in: list)
        follower.topRose(by: 37, as: .ended)
        #expect(follower.offset(in: list, from: 1200) == 1163)
        follower.topRose(by: -37, as: .began)
        #expect(follower.offset(in: list, from: 1163) == 1200)
        follower.topRose(by: -37, as: nil)
        #expect(follower.offset(in: list, from: 1200) == 1200)
    }
}
