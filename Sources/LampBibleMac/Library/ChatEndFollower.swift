import Foundation

/// Where a chat stands, worked out from plain values.
///
/// The place is kept as what the reader is doing, not as a number: the list
/// above and below them changes all the time, and a number is right only
/// until it does. `LampChatScrollView` tells this of the reader's moves and
/// of the turns, and asks it for the offset each time the list is laid out.
///
/// Two things it can't put right. AppKit plans an animated scroll before it
/// begins, and nothing tells its later frames from the reader's own moves:
/// - Page Down to the end, with more than `nearTheEnd` points of words
///   arriving on the way, stops short of the end and is held there.
/// - Send during a key's scroll goes to the end, and a frame that comes after
///   is a move up, which holds the reader short of it.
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

        var isAttached: Bool { if case .held = self { false } else { true } }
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

        func isAboveTheEnd(_ offset: CGFloat) -> Bool { offset < end - ChatEndFollower.rounding }
        func isNearTheEnd(_ offset: CGFloat) -> Bool { offset >= end - ChatEndFollower.nearTheEnd }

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

    /// Two offsets no further apart than this are one place, which AppKit
    /// has rounded to a pixel.
    static let rounding: CGFloat = 0.25
    /// How near the end counts as being at it.
    static let nearTheEnd: CGFloat = 24
    /// Left above a reply shown from its top: clear of the lines that fade
    /// out under the header.
    static let aboveAReply: CGFloat = 14

    private(set) var place = Place.following
    /// How far below the place where they last had the chat's end the view
    /// stands. Words that come take the end away, and not the reader from it:
    /// at zero or more they are following the chat or at its end, and above
    /// that, up to `nearTheEnd` points, held. None for a reader who is further
    /// up, or at the first line of a long reply.
    private(set) var fromTheEnd: CGFloat?
    /// Between AppKit's word of a scroll's beginning and of its end, when
    /// Lamp writes nothing over it.
    private var isScrolling = false
    /// Whether this scroll brought them down to the end from further up.
    private var cameDown = false
    /// Set where Lamp takes the reader to the chat's end during a scroll,
    /// whose remaining moves are then not theirs.
    private(set) var isOverruled = false
    private var readerIsScrolling: Bool { isScrolling && !isOverruled }
    /// Left above the newest reply just now: more than `aboveAReply` once the
    /// chat has gained room at its top as a turn ended.
    private(set) var roomAbove = Self.aboveAReply
    /// The list as the reader last saw it, and where the view stood on it.
    /// None once Lamp is to take them to the end, until it has.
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
        (seen, fromTheEnd) = (nil, nil)
        isOverruled = isScrolling
    }

    /// The conversation has a new reply to wait for. Where the person did not
    /// just send its message (it waited its turn, or came from their phone),
    /// only a reader who had the chat's end in view goes on with it. Any other
    /// stays where they are, one stopped at the first line of a long reply
    /// too. Judged by what they last saw: the reply before it may have ended
    /// in the same update, with rows of its own not laid out yet.
    mutating func turnBegan() {
        roomAbove = Self.aboveAReply
        // Not placed since they were taken to the end, they go on to it.
        guard let seen else { return }
        if !place.isAttached, seen.layout.isAboveTheEnd(seen.offset) { return }
        if !place.isAttached || fromTheEnd != nil {
            place = .following
            fromTheEnd = max(0, fromTheEnd ?? 0)
        } else if let reply = seen.layout.newestReply, let frame = seen.layout.rows[reply], frame.maxY > seen.offset {
            // By the reply they are reading, though a sliver of the row above
            // it is in view: a steps row may come in between the two.
            place = .held(row: reply, below: frame.minY - seen.offset)
        } else {
            hold(at: seen.offset, in: seen.layout)
        }
    }

    /// The list was laid out, and the reader sees it from `offset` down: where
    /// Lamp placed the view, unless they are scrolling.
    mutating func stood(at offset: CGFloat, in layout: Layout) {
        seen = Sight(offset: offset, layout: layout)
        if readerIsScrolling { return }
        fromTheEnd = place.isAttached && layout.isNearTheEnd(offset) ? 0 : nil
    }

    /// The list is laid out anew. A reader held at a row that has gone is
    /// held at the nearest one still there, where they last saw it. They
    /// follow the chat where that is at its end, or where no row is left.
    mutating func rowsChanged(to layout: Layout) {
        guard case .held(let row, _) = place, layout.rows[row] == nil else { return }
        guard let seen, let near = seen.layout.nearest(to: row, stillIn: layout),
              let was = seen.layout.rows[near], let frame = layout.rows[near] else {
            place = .following
            roomAbove = Self.aboveAReply
            fromTheEnd = layout.isNearTheEnd(followed(in: layout)) ? 0 : nil
            return
        }
        place = .held(row: near, below: was.minY - seen.offset)
        if !layout.isAboveTheEnd(frame.minY - was.minY + seen.offset) { attach(in: layout) }
    }

    /// The reader moved the view to `offset`. Down to near the chat's end, or
    /// to where they last had it, they are at it. Up from there, however
    /// little, they are held, or the next words to arrive would undo the move.
    /// A step too small to tell from rounding is left to add up with the next.
    mutating func readerMoved(to offset: CGFloat, in layout: Layout) {
        guard !isOverruled, let seen, abs(offset - seen.offset) > Self.rounding else { return }
        let isDown = offset > seen.offset, below = fromTheEnd.map { $0 + offset - seen.offset }
        let hasTheEnd = below.map { $0 >= -Self.rounding } ?? false
        self.seen = Sight(offset: offset, layout: layout)
        if isDown, layout.isNearTheEnd(offset) {
            if isScrolling, below == nil { cameDown = true }
            attach(in: layout)
            fromTheEnd = max(0, offset - layout.end)
        } else if isDown, hasTheEnd {
            // The words that came may have a first line for them to go on to,
            // but not one they have gone below.
            if !place.isAttached { place = .following }
            if hasPassedTheFirstLine(at: offset, in: layout) { place = .atTheEnd }
            fromTheEnd = 0
        } else if !isDown, place.isAttached, hasTheEnd || !layout.isAboveTheEnd(offset) {
            // A spring back from past the end.
            fromTheEnd = max(0, below ?? 0, offset - layout.end)
        } else {
            hold(at: offset, in: layout)
            fromTheEnd = below.flatMap { $0 < -Self.nearTheEnd ? nil : $0 }
        }
    }

    /// AppKit began a scroll that it will say the end of. Their row may stand
    /// further down than the list now goes, and nothing keeps a scroll within
    /// it, so they are held by what they see.
    mutating func scrollBegan() {
        (isScrolling, cameDown) = (true, false)
        if !place.isAttached, let seen { hold(at: seen.offset, in: seen.layout) }
    }

    /// The scroll came to rest. Fingers drift up as they lift, so one that
    /// came down to the end and is still within `nearTheEnd` of there is at
    /// it. Nothing else is judged.
    mutating func scrollEnded(in layout: Layout) {
        guard isScrolling else { return }
        if isOverruled {
            // It may have left the view anywhere: a move is the reader's again
            // once Lamp has placed it.
            (seen, fromTheEnd) = (nil, nil)
        } else if !place.isAttached {
            if cameDown, fromTheEnd != nil, let seen {
                roomAbove = Self.aboveAReply
                place = hasPassedTheFirstLine(at: seen.offset, in: layout) ? .atTheEnd : .following
                fromTheEnd = 0
            } else {
                fromTheEnd = nil
            }
        }
        (isScrolling, isOverruled, cameDown) = (false, false, false)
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

    /// Whether following the chat would take a reader at `offset` back up.
    private func hasPassedTheFirstLine(at offset: CGFloat, in layout: Layout) -> Bool {
        followed(in: layout) < offset - Self.rounding
    }

    private func followed(in layout: Layout) -> CGFloat {
        guard let reply = layout.newestReply.flatMap({ layout.rows[$0] }) else { return layout.end }
        return max(layout.top, min(layout.end, reply.minY - roomAbove))
    }

    /// The reader is at the chat's end. They follow the chat only where that
    /// is the same place: a reply whose first line is a little above the end
    /// would take them back up to it.
    private mutating func attach(in layout: Layout) {
        roomAbove = Self.aboveAReply
        place = layout.isAboveTheEnd(followed(in: layout)) ? .atTheEnd : .following
        fromTheEnd = 0
    }

    /// By the first row in view, whose place outlives what comes in above it.
    private mutating func hold(at offset: CGFloat, in layout: Layout) {
        guard let row = layout.firstRow(from: offset), let frame = layout.rows[row] else { return }
        place = .held(row: row, below: frame.minY - offset)
    }
}
