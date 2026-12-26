import Foundation

/// Where a chat stands, worked out from plain values.
///
/// The place is kept as what the reader is doing, not as a number: the list
/// above and below them changes all the time, and a number is right only
/// until it does. `LampChatScrollView` tells this of the reader's moves and
/// of the turns, and asks it for the offset each time the list is laid out.
struct ChatEndFollower: Equatable {
    enum Place: Equatable {
        /// The reader has not scrolled away: the chat's end, or the top of
        /// the newest reply, whichever comes first going down. A reply longer
        /// than the pane is so shown from its first line, which stays where
        /// it is while the rest fills in below.
        case following
        /// The reader went to the end of a reply longer than the pane, and
        /// keeps to it until the next turn.
        case atTheEnd
        /// Anywhere else: this row's top stays `below` points below the top
        /// of the view.
        case held(row: UUID, below: CGFloat)
    }

    /// The list as it is laid out, from its own top down.
    struct Layout: Equatable {
        /// The rows drawn, in order, and where each stands.
        var order: [UUID] = []
        var rows: [UUID: CGRect] = [:]
        /// How tall the list is, and the view over it.
        var height: CGFloat = 0
        var viewport: CGFloat = 0
        /// The part of the view the message field covers.
        var inset: CGFloat = 0
        /// The conversation's newest reply, once it has words.
        var newestReply: UUID?

        /// The furthest down the view goes: the last row stands on the
        /// message field. Below zero for a list shorter than the room over
        /// the field, which stands on it too.
        var end: CGFloat { height + inset - viewport }
        /// The furthest up.
        var top: CGFloat { min(0, end) }

        /// Whether the end is below a view at `offset`, by more than AppKit
        /// rounds a place to the pixel.
        func isAboveTheEnd(_ offset: CGFloat) -> Bool { offset < end - 0.25 }

        /// The first row in view from `offset` down.
        func firstRow(from offset: CGFloat) -> UUID? {
            order.first { rows[$0].map { $0.maxY > offset } ?? false } ?? order.last
        }

        /// `row`, or the nearest to it that is still there in `next`: the one
        /// below before the one above.
        func nearest(to row: UUID, stillIn next: Layout) -> UUID? {
            if next.rows[row] != nil { return row }
            guard let index = order.firstIndex(of: row) else { return nil }
            for step in 1..<max(2, order.count) {
                for near in [index + step, index - step] where order.indices.contains(near) {
                    if rows[order[near]] != nil, next.rows[order[near]] != nil { return order[near] }
                }
            }
            return nil
        }
    }

    /// What the reader scrolls with. A trackpad's scroll is one move from
    /// the fingers' touch until it has come to rest, momentum included; each
    /// notch of a wheel is a move of its own.
    enum Scroll { case trackpad, wheel }

    /// How near the end counts as being at it.
    static let nearTheEnd: CGFloat = 24
    /// Left above a reply shown from its top: clear of the lines that fade
    /// out under the header.
    static let aboveAReply: CGFloat = 14

    private(set) var place = Place.following
    private var scroll: Scroll?
    /// Set where Lamp takes the reader to the chat's end during a scroll,
    /// whose remaining moves are then not theirs.
    private(set) var isOverruled = false
    private var readerIsScrolling: Bool { scroll == .trackpad && !isOverruled }
    /// Left above the newest reply just now: more than `aboveAReply` once the
    /// chat has gained room at its top as a turn ended.
    private(set) var roomAbove = Self.aboveAReply
    /// The list as the reader last saw it, and where the view stood on it.
    /// None once they are taken to the end, until it is laid out again.
    private var seen: Sight?

    private struct Sight: Equatable {
        var offset: CGFloat
        var layout: Layout
    }

    /// What became of a turn since the list was last laid out.
    enum TurnChange { case began, ended }

    // MARK: What happens

    /// The chat opened, or the person sent a message, which brings them to
    /// the chat's end from wherever they were, a scroll still running or not,
    /// and along with the turn it begins.
    mutating func follow() {
        place = .following
        roomAbove = Self.aboveAReply
        seen = nil
        isOverruled = scroll != nil
    }

    /// The conversation has a new reply to wait for. Where the person did not
    /// just send its message (it waited its turn, or came from their phone),
    /// only a reader who had the chat's end in view goes on with it. Any other
    /// stays where they are, one stopped at the first line of a long reply
    /// too. Judged by what they last saw: the reply before it may have ended
    /// in the same update, with rows of its own not laid out yet.
    mutating func turnBegan() {
        roomAbove = Self.aboveAReply
        guard let seen else { return place = .following }
        // One who moved up from the end, however little, has left it.
        if case .held = place, seen.layout.isAboveTheEnd(seen.offset) { return }
        guard seen.offset < seen.layout.end - Self.nearTheEnd else { return place = .following }
        // By the reply they are reading, though a sliver of the row above it
        // is in view: a steps row may come in between the two.
        if let reply = seen.layout.newestReply, let frame = seen.layout.rows[reply], frame.maxY > seen.offset {
            place = .held(row: reply, below: frame.minY - seen.offset)
        } else {
            hold(at: seen.offset, in: seen.layout)
        }
    }

    /// The list was laid out, and the reader sees it from `offset` down.
    mutating func stood(at offset: CGFloat, in layout: Layout) {
        seen = Sight(offset: offset, layout: layout)
    }

    /// The list is laid out anew. A reader held at a row that has gone is
    /// held at the nearest one still there, where they last saw it, or is at
    /// the end where that is now all there is below.
    mutating func rowsChanged(to layout: Layout) {
        guard case .held(let row, _) = place, layout.rows[row] == nil, let seen,
              let near = seen.layout.nearest(to: row, stillIn: layout),
              let was = seen.layout.rows[near], let frame = layout.rows[near] else { return }
        place = .held(row: near, below: was.minY - seen.offset)
        if frame.minY - was.minY + seen.offset >= layout.end - Self.nearTheEnd { stayAtTheEnd(of: layout) }
    }

    /// The reader moved the view to `offset`. A move up leaves the end at
    /// once, however small, or the next words to arrive would undo it. One
    /// that only springs back to the end from past it doesn't.
    mutating func readerMoved(to offset: CGFloat, in layout: Layout) {
        guard !isOverruled else { return }
        let isUp = layout.isAboveTheEnd(offset) && seen.map { offset < $0.offset - 0.25 } ?? false
        roomAbove = Self.aboveAReply
        stood(at: offset, in: layout)
        if isUp || offset < layout.end - Self.nearTheEnd {
            hold(at: offset, in: layout)
        } else {
            stayAtTheEnd(of: layout)
        }
    }

    private mutating func stayAtTheEnd(of layout: Layout) {
        place = followed(in: layout) >= layout.end - Self.nearTheEnd ? .following : .atTheEnd
    }

    mutating func scrollBegan(with scroll: Scroll) {
        self.scroll = scroll
        isOverruled = false
    }

    /// The scroll came to rest at `offset`. A trackpad's counts by where that
    /// is, whichever way it came: fingers seldom stop at the very end.
    mutating func scrollEnded(at offset: CGFloat, in layout: Layout) {
        if scroll == .trackpad { readerMoved(to: offset, in: layout) }
        scroll = nil
        isOverruled = false
    }

    /// The view's top went `distance` points up the window, with its bottom
    /// where it was: a header above the chat came or went. As a turn begins
    /// or ends, what the reader sees stays still in the window; at any other
    /// time it goes with the view's top. A reader following a turn as it
    /// begins is on their way to the end, with no first line to keep still.
    mutating func topRose(by distance: CGFloat, as turn: TurnChange?) {
        switch place {
        case .held(let row, let below) where turn != nil:
            place = .held(row: row, below: below + distance)
        case .following where turn == .ended || distance < 0:
            roomAbove = max(Self.aboveAReply, roomAbove + distance)
        default:
            break
        }
    }

    // MARK: Where the view goes

    /// Where the view is to stand, which is where it is (`offset`) while the
    /// reader is moving it.
    func offset(in layout: Layout, from offset: CGFloat) -> CGFloat {
        switch place {
        case .following, .atTheEnd:
            // An overscroll is the reader's, and springs back by itself.
            if readerIsScrolling { return offset }
            return place == .following ? followed(in: layout) : layout.end
        case .held(let row, let below):
            guard let frame = layout.rows[row] else { return min(offset, layout.end) }
            let target = frame.minY - below
            return readerIsScrolling ? target : min(layout.end, max(layout.top, target))
        }
    }

    private func followed(in layout: Layout) -> CGFloat {
        guard let reply = layout.newestReply.flatMap({ layout.rows[$0] }) else { return layout.end }
        return max(layout.top, min(layout.end, reply.minY - roomAbove))
    }

    /// By the first row in view, whose place outlives what comes in above it.
    private mutating func hold(at offset: CGFloat, in layout: Layout) {
        guard let row = layout.firstRow(from: offset), let frame = layout.rows[row] else { return }
        place = .held(row: row, below: frame.minY - offset)
    }
}
