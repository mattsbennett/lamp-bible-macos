import Foundation
import Testing
@testable import LampBibleMac

/// What holds of a reader's place after any run of moves, words, turns and
/// layouts: random ones from fixed seeds, over a pane made of plain values.
struct ChatEndFollowerPropertyTests {
    private typealias Follower = ChatEndFollower

    /// SplitMix64, so a seed gives the same run everywhere.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func points(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(Int.random(in: range, using: &self)) / 2 }
    }

    private enum Event: CustomStringConvertible {
        case step(CGFloat), begin, springBack, end, endUnlaid, settle, words(CGFloat), rowsAbove(CGFloat), turn, reply(CGFloat), send, undo
        var description: String {
            switch self {
            case .step(let by): "step \(by)"
            case .begin: "scroll begins"
            case .springBack: "spring back"
            case .end: "scroll ends"
            case .endUnlaid: "scroll ends, not laid out"
            case .settle: "settle"
            case .words(let height): "\(height) of words"
            case .rowsAbove(let height): "\(height) of rows above"
            case .turn: "a turn"
            case .reply(let height): "a reply of \(height)"
            case .send: "send"
            case .undo: "undo"
            }
        }
    }

    /// The scroll view as `LampChatScrollView` keeps it.
    private struct Pane {
        var follower = Follower()
        var rows: [(id: UUID, height: CGFloat)] = []
        var hasAReply = false
        var offset: CGFloat = 0
        var isLive = false
        /// Not from the end of a scroll that a message ended until Lamp next
        /// places the view: a move in between is no one's.
        var isPlaced = false

        init(using random: inout Seeded) {
            for _ in 0..<Int.random(in: 6...12, using: &random) { rows.append((UUID(), random.points(80...800))) }
            hasAReply = Bool.random(using: &random)
            // One about as tall as the pane, or a good deal taller.
            if hasAReply, Bool.random(using: &random) { rows[rows.count - 1].height = random.points(1000...3000) }
            settle()
        }

        var layout: Follower.Layout {
            var layout = Follower.Layout(viewport: 600, inset: 60)
            for row in rows {
                layout.order.append(row.id)
                layout.rows[row.id] = CGRect(x: 0, y: layout.height, width: 400, height: row.height)
                layout.height += row.height
            }
            layout.newestReply = hasAReply ? rows.last?.id : nil
            return layout
        }

        /// Where a chat that is followed stands.
        var followed: CGFloat {
            let layout = layout
            guard let reply = layout.newestReply.flatMap({ layout.rows[$0] }) else { return layout.end }
            return max(layout.top, min(layout.end, reply.minY - Follower.aboveAReply))
        }

        /// How far below the view's top a row stands, and the one they are
        /// held at.
        func below(_ row: UUID) -> CGFloat? { layout.rows[row].map { $0.minY - offset } }
        var held: CGFloat? { row.flatMap(below) }

        /// The row they are held at.
        var row: UUID? { if case .held(let row, _) = follower.place { row } else { nil } }

        mutating func settle() {
            let layout = layout
            follower.rowsChanged(to: layout)
            offset = follower.offset(in: layout, from: offset)
            follower.stood(at: offset, in: layout)
            isPlaced = true
        }

        /// Scrolls as far as AppKit would: past an end only in a live scroll,
        /// or on the way back from there.
        mutating func step(_ by: CGFloat) {
            let layout = layout, room: CGFloat = isLive ? 40 : 0
            let low = min(offset, layout.top - room), high = max(offset, layout.end + room)
            offset = min(high, max(low, offset + by))
            follower.readerMoved(to: offset, in: layout)
        }

        /// It has sprung back by the time it rests.
        mutating func springBack() {
            step(min(layout.end, max(layout.top, offset)) - offset)
        }

        mutating func end() {
            isLive = false
            if follower.isOverruled { isPlaced = false }
            follower.scrollEnded(in: layout)
        }

        mutating func happen(_ event: Event) {
            switch event {
            case .step(let by): step(by)
            case .begin:
                settle()
                isLive = true
                follower.scrollBegan()
            case .springBack: springBack()
            case .end:
                end()
                settle()
            case .endUnlaid: end()
            case .settle: settle()
            case .words(let height):
                rows[rows.count - 1].height += height
                settle()
            case .rowsAbove(let height):
                // The list moves in the view, which stands where it did.
                rows.insert((UUID(), height), at: 0)
                offset += height
                settle()
            case .turn, .send:
                if case .send = event { follower.follow() }
                follower.turnBegan()
                rows += [(UUID(), 50), (UUID(), 35)]
                hasAReply = false
                settle()
            case .reply(let height):
                rows[rows.count - 1].height += height
                hasAReply = true
                settle()
            case .undo:
                rows.removeLast(min(rows.count - 6, 3))
                hasAReply = false
                settle()
            }
        }
    }

    private static func event(in pane: Pane, using random: inout Seeded) -> Event {
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<14: .step(0)
        case 14..<44: .step(random.points(-60...60))
        case 44..<52: .step(random.points(-1600...1600))
        // Down to the end, or a little short of it or past it.
        case 52..<58: .step(pane.layout.end - pane.offset + random.points(-60...20))
        // Past the top, a scroll springs back before it ends.
        case 58..<70 where pane.isLive && pane.offset < pane.layout.top: .springBack
        case 58..<61: pane.isLive ? .springBack : .begin
        case 61..<64: pane.isLive ? .endUnlaid : .begin
        case 64..<70: pane.isLive ? .end : .begin
        case 70..<75: .settle
        case 75..<82: .words(random.points(1...300))
        case 82..<87: .rowsAbove(random.points(80...800))
        case 87..<91: .turn
        case 91..<94: .reply(random.points(1...1600))
        case 94..<97: .send
        default: pane.rows.count > 6 ? .undo : .settle
        }
    }

    /// After every event of every run, in a live scroll and out of one. A
    /// failure gives its seed and the events up to the one that broke it,
    /// which is the shortest run that does.
    @Test func whatHoldsAfterEveryEvent() {
        let runs = 3000, events = 60
        var checked: [String: Int] = [:]
        for seed in 1...UInt64(runs) {
            var random = Seeded(state: seed), pane = Pane(using: &random), past: [Event] = []
            // Whether this scroll has brought the reader to the end from
            // further up, and what a reader who left it sees since.
            var broughtDown = false, isLeft = false, left: (row: UUID, below: CGFloat)?, failure: String?
            func holds(_ property: String, _ isSo: Bool) {
                checked[property, default: 0] += 1
                if !isSo, failure == nil { failure = property }
            }
            for _ in 0..<events {
                let event = Self.event(in: pane, using: &random), before = pane
                past.append(event)
                pane.happen(event)
                let layout = pane.layout, was = before.follower, now = pane.follower
                let wasHeld = !was.place.isAttached, isHeld = !now.place.isAttached
                let isStep = switch event { case .step, .springBack: true; default: false }
                let moved = isStep ? pane.offset - before.offset : 0
                // Whether a step is the reader's, and lands at or below where
                // they had the end.
                let isTheirs = isStep && moved != 0 && before.isPlaced && !was.isOverruled
                let isBack = was.fromTheEnd.map { $0 + moved >= 0 } ?? false

                // 1. A notice at the same place.
                var noticed = pane
                noticed.follower.readerMoved(to: pane.offset, in: layout)
                holds("1 a notice changes nothing", noticed.follower == now)
                noticed.follower.readerMoved(to: pane.offset, in: layout)
                holds("1 twice is once", noticed.follower == now)

                // 8. Settling.
                var once = pane
                once.settle()
                var twice = once
                twice.settle()
                holds("8 settling twice is once", twice.follower == once.follower && twice.offset == once.offset)
                holds("8 settling attaches and detaches no one", once.follower.place.isAttached == now.place.isAttached)

                // 9. Follow, whatever came before, a scroll still running too.
                var sent = pane
                sent.follower.follow()
                sent.step(-20)
                sent.settle()
                holds("9 follow goes to the followed place", sent.offset == sent.followed && sent.follower.place == .following)

                // 7. Moves that land at or past the end.
                if isStep, !wasHeld, pane.offset >= layout.end { holds("7 a move at or past the end keeps it", !isHeld) }

                // 12. The place and how far they are from the end agree.
                if let from = now.fromTheEnd {
                    holds("12 at or below where they had the end is attached", (from >= 0) != isHeld && from >= -Follower.nearTheEnd)
                }

                // 3. What brings a held reader to the end.
                if wasHeld {
                    let isAllowed = switch event {
                    case .step, .springBack: isTheirs && moved > 0 && (layout.isNearTheEnd(pane.offset) || isBack)
                    case .end, .endUnlaid: broughtDown && was.fromTheEnd != nil
                    case .send: true
                    case .turn: !before.layout.isAboveTheEnd(before.offset)
                    case .undo: before.row.map { layout.rows[$0] == nil } ?? false
                    default: false
                    }
                    holds("3 what attaches", isHeld || isAllowed)
                }
                // 4. What takes the end from one who has it.
                if !wasHeld, was.fromTheEnd != nil {
                    holds("4 what leaves the end", !isHeld || isTheirs && moved < 0 && layout.isAboveTheEnd(pane.offset) && !isBack)
                }
                // 11. Words that come during a scroll.
                if case .words = event, pane.isLive, !now.isOverruled {
                    holds("11 words change nothing", now.place == was.place && now.fromTheEnd == was.fromTheEnd && pane.offset == before.offset)
                }
                // 13. The end of a scroll, before Lamp places the view.
                if before.isLive, !was.isOverruled {
                    var rested = before
                    rested.end()
                    if wasHeld, broughtDown, was.fromTheEnd != nil {
                        holds("13 a scroll's end forgives a drift", rested.follower.place.isAttached)
                    } else {
                        holds("13 and changes nothing else", rested.follower.place == was.place)
                    }
                }
                // 14. Where Lamp takes them once they have moved down.
                if isTheirs, moved > 0 {
                    var rested = pane
                    if rested.isLive { rested.end() }
                    rested.settle()
                    holds("14 down is never undone", rested.offset >= min(pane.offset, layout.end))
                }

                // 2. Once left, the place outlasts all but a move down, a
                // message sent, the row going and a forgiven drift.
                switch event {
                case .step, .springBack:
                    if isTheirs, moved < 0, layout.isAboveTheEnd(pane.offset), !isBack { isLeft = true } else if moved != 0 { isLeft = false }
                    left = nil
                case .end, .endUnlaid:
                    if broughtDown, was.fromTheEnd != nil { isLeft = false }
                case .send, .undo: isLeft = false
                default: break
                }
                if isLeft {
                    holds("2 one who moved up stays held", isHeld)
                    if let left { holds("2 and what they read stays still", once.below(left.row) == left.below) }
                    left = once.row.flatMap { row in once.below(row).map { (row, $0) } }
                } else {
                    left = nil
                }
                switch event {
                case .begin: broughtDown = false
                case .step, .springBack: if pane.isLive, moved > 0, was.fromTheEnd == nil, now.fromTheEnd != nil { broughtDown = true }
                default: break
                }
                if let failure {
                    Issue.record("\(failure): seed \(seed), after \(past.map(\.description).joined(separator: ", ")); from \(was.place), \(String(describing: was.fromTheEnd)) at \(before.offset), now \(now.place), \(String(describing: now.fromTheEnd)) at \(pane.offset), the end \(layout.end)")
                    return
                }
            }
        }
        report(checked, runs: runs)
    }

    private func report(_ checked: [String: Int], runs: Int) {
        for (property, count) in checked.sorted(by: { $0.key < $1.key }) { print("PROPERTY \(property): \(count) checks in \(runs) runs") }
        #expect(checked.values.allSatisfy { $0 >= 1000 }, "\(checked)")
    }

    /// A pane somewhere: the reader held or not, at the end or not.
    private func pane(using random: inout Seeded) -> Pane {
        var pane = Pane(using: &random)
        for _ in 0..<Int.random(in: 0...4, using: &random) {
            let event = Self.event(in: pane, using: &random)
            if case .begin = event { continue }
            pane.happen(event)
        }
        return pane
    }

    /// Steps the same way, zeros among them, that add up to `whole`.
    private func parts(of whole: CGFloat, using random: inout Seeded) -> [CGFloat] {
        var left = abs(whole), parts: [CGFloat] = []
        while left > 0 {
            if Int.random(in: 0..<4, using: &random) == 0 { parts.append(0) }
            let part = min(left, random.points(1...max(2, Int(abs(whole)))))
            parts.append(whole < 0 ? -part : part)
            left -= part
        }
        return parts + [0]
    }

    private func kind(_ place: Follower.Place) -> String {
        switch place { case .following: "following"; case .atTheEnd: "at the end"; case .held: "held" }
    }

    /// 5 and 6: a move one way is the same in one step or many, and any run
    /// of steps is the same in a live scroll as out of one, until it rests.
    @Test func aMoveIsTheSameHoweverItIsMade() {
        let runs = 20000
        var checked: [String: Int] = [:]
        for seed in 1...UInt64(runs) {
            var random = Seeded(state: seed)
            var start = pane(using: &random)
            // Held by what they see, as a scroll that does nothing leaves them.
            start.happen(.begin)
            start.happen(.end)
            let layout = start.layout
            var live = start.follower, loose = start.follower, offset = start.offset
            live.scrollBegan()
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                var by = random.points(-200...200)
                if Int.random(in: 0..<3, using: &random) == 0 { by = layout.end - offset + random.points(-60...40) }
                let steps = parts(of: by, using: &random)
                var whole = loose
                whole.readerMoved(to: offset + by, in: layout)
                let from = "\(loose.place) at \(offset)"
                for step in steps {
                    offset += step
                    loose.readerMoved(to: offset, in: layout)
                    live.readerMoved(to: offset, in: layout)
                    guard live.place == loose.place, live.fromTheEnd == loose.fromTheEnd else {
                        Issue.record("6: \(live.place), not \(loose.place): seed \(seed), by \(steps) from \(from), the end \(layout.end)")
                        return
                    }
                }
                checked["5 split \(kind(whole.place))", default: 0] += 1
                checked["6 live \(kind(live.place))", default: 0] += 1
                guard kind(loose.place) == kind(whole.place) else {
                    Issue.record("5: \(loose.place), not \(whole.place): seed \(seed), by \(steps) from \(from), the end \(layout.end)")
                    return
                }
            }
        }
        report(checked, runs: runs)
    }

    /// 10: rows built above a live scroll don't change what it comes to.
    @Test func rowsBuiltAboveALiveScrollDoNotChangeItsJudgement() {
        let runs = 10000
        var checked: [String: Int] = [:]
        for seed in 1...UInt64(runs) {
            var random = Seeded(state: seed)
            var plain = pane(using: &random)
            plain.settle()
            plain.happen(.begin)
            var built = plain, past: [Event] = []
            for _ in 0..<Int.random(in: 1...8, using: &random) {
                // Not past the top, which rows above would move away.
                let by = switch Int.random(in: 0..<8, using: &random) {
                case 0, 1: random.points(-600...600)
                case 2, 3: plain.layout.end - plain.offset + random.points(-60...20)
                default: random.points(-60...60)
                }
                let step = Event.step(max(by, plain.layout.top - plain.offset))
                past.append(step)
                plain.happen(step)
                built.happen(step)
                if Bool.random(using: &random) {
                    past.append(.rowsAbove(random.points(80...800)))
                    built.happen(past.last!)
                }
            }
            for index in [0, 1] {
                if index == 0 { plain.happen(.springBack); plain.happen(.end) } else { built.happen(.springBack); built.happen(.end) }
            }
            checked["10 \(kind(plain.follower.place))", default: 0] += 1
            guard kind(built.follower.place) == kind(plain.follower.place), built.held == plain.held else {
                Issue.record("10: \(built.follower.place), not \(plain.follower.place): seed \(seed), \(past.map(\.description).joined(separator: ", "))")
                return
            }
        }
        report(checked, runs: runs)
    }

    /// 11: words that come after a scroll's last step down leave the reader as
    /// they would be without them.
    @Test func wordsDuringAScrollChangeNothing() {
        let runs = 10000
        var checked: [String: Int] = [:]
        for seed in 1...UInt64(runs) {
            var random = Seeded(state: seed), quiet = pane(using: &random), past: [Event] = []
            quiet.happen(.begin)
            func isDown() -> Event { .step(quiet.layout.end - quiet.offset + random.points(-60...40)) }
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                past.append(Bool.random(using: &random) ? .step(random.points(-400...60)) : isDown())
                quiet.happen(past.last!)
            }
            var told = quiet
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                if Bool.random(using: &random) {
                    past.append(.words(random.points(1...300)))
                } else {
                    past.append(.step(random.points(-24...0)))
                    quiet.happen(past.last!)
                }
                told.happen(past.last!)
            }
            quiet.happen(.end)
            told.happen(.end)
            let isHeld = !quiet.follower.place.isAttached
            checked[isHeld ? "11 held" : "11 attached", default: 0] += 1
            guard told.follower.place.isAttached != isHeld else {
                Issue.record("11: \(told.follower.place), not \(quiet.follower.place): seed \(seed), \(past.map(\.description).joined(separator: ", "))")
                return
            }
        }
        report(checked, runs: runs)
    }
}
