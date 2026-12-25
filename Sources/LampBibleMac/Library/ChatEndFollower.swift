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
    }

    /// How near the end counts as being at it.
    static let nearTheEnd: CGFloat = 24
    /// Left above a reply shown from its top: clear of the lines that fade
    /// out under the header.
    static let aboveAReply: CGFloat = 14

    private(set) var place = Place.following
    /// Set from the start of a trackpad's scroll until it has come to rest.
    private(set) var readerIsScrolling = false
    /// Left above the newest reply just now: more than `aboveAReply` once the
    /// chat has gained room at its top as a turn ended.
    private(set) var roomAbove = Self.aboveAReply
    /// Set by a message the person sends until its turn has begun.
    private var hasSent = false
    /// The list as the reader last saw it, and where the view stood on it.
    private var seen: Sight?

    private struct Sight: Equatable {
        var offset: CGFloat
        var layout: Layout
        var showsTheEnd: Bool { offset >= layout.end - ChatEndFollower.nearTheEnd }
    }

    /// What became of a turn since the list was last laid out.
    enum TurnChange { case began, ended }

    // MARK: What happens

    /// The chat opened.
    mutating func follow() {
        place = .following
        roomAbove = Self.aboveAReply
    }

    /// The person sent a message, which brings them to the chat's end from
    /// wherever they were, and along with the turn it begins.
    mutating func messageSent() {
        follow()
        hasSent = true
    }

    /// The conversation has a new reply to wait for. Where the person did not
    /// just send its message (it waited its turn, or came from their phone),
    /// only a reader who had the chat's end in view goes on with it. Any other
    /// stays where they are, one stopped at the first line of a long reply
    /// too. Judged by what they last saw: the reply before it may have ended
    /// in the same update, with rows of its own not laid out yet.
    mutating func turnBegan() {
        roomAbove = Self.aboveAReply
        defer { hasSent = false }
        guard !hasSent, let seen, !seen.showsTheEnd else { return place = .following }
        if case .held = place { return }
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

    /// The reader moved the view to `offset`.
    mutating func readerMoved(to offset: CGFloat, in layout: Layout) {
        roomAbove = Self.aboveAReply
        hasSent = false
        stood(at: offset, in: layout)
        let near = layout.end - Self.nearTheEnd
        guard offset >= near else { return hold(at: offset, in: layout) }
        place = followed(in: layout) >= near ? .following : .atTheEnd
    }

    mutating func scrollBegan() { readerIsScrolling = true }
    mutating func scrollEnded() { readerIsScrolling = false }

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
    /// reader is moving it, or once the row they were at has gone.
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
        for id in layout.order {
            guard let frame = layout.rows[id], frame.maxY > offset else { continue }
            place = .held(row: id, below: frame.minY - offset)
            return
        }
    }
}
