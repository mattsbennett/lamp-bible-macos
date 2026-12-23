import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// How a writing's editor was left. No words of the writing are in it, so
/// putting it back can never put old text back.
struct WritingPlace {
    var showsMarkdown = false
    /// The Details groups folded or opened by hand, by title.
    var folds: [String: Bool] = [:]
}

/// What the Writing list shows. The list reads and writes it here, where it
/// outlasts the list.
@MainActor @Observable
final class WritingListState {
    var filters = WritingFilters()
    /// Which writings hold the query in their body. Kept with the query: a
    /// writing found by its body alone would otherwise look filtered out on
    /// the way back, until the bodies are read again.
    var bodyMatches: BodyMatches?
    var layout = WritingInPlaceLayout()
    /// The list's width, as the reader dragged it.
    var width = 340.0
    /// The list on screen, asked once as Writing is left how far down it is.
    @ObservationIgnored weak var table: NSTableView?
    private struct Top { let row: Int, offset: Double }
    @ObservationIgnored private var top: Top?

    /// By row, since the table only guesses the heights of rows it has not
    /// drawn.
    func leave() {
        guard let table, let clip = table.enclosingScrollView?.contentView else { return }
        let y = clip.bounds.minY
        let row = table.row(at: NSPoint(x: table.bounds.midX, y: max(y, 0)))
        top = row > 0 ? Top(row: row, offset: y - table.rect(ofRow: row).minY) : nil
    }

    /// Once, as the list is first laid out with its rows.
    func scrollBack() {
        guard let top, let table, let scroll = table.enclosingScrollView, scroll.contentSize.height > 0,
              table.numberOfRows > 0 else { return }
        self.top = nil
        let clip = scroll.contentView
        let row = min(top.row, table.numberOfRows - 1)
        // The table learns a row's height as it lays it out, so where this
        // one lies is known only once those shown with it are laid out.
        for _ in 0..<4 {
            table.layoutSubtreeIfNeeded()
            let y = table.rect(ofRow: row).minY + top.offset
            let there = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin
            guard there != clip.bounds.origin else { break }
            clip.scroll(to: there)
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Finds the table of the list it lies behind, for `WritingListState`.
struct WritingListScroll: NSViewRepresentable {
    let list: WritingListState

    final class Finder: NSView {
        var list: WritingListState?

        override func layout() {
            super.layout()
            find()
            // And after the pass, in which the table may get its rows.
            DispatchQueue.main.async { [weak self] in self?.find() }
        }

        private func find() {
            guard window != nil, let list else { return }
            if list.table?.window == nil { list.table = nearestTable }
            list.scrollBack()
        }

        private var nearestTable: NSTableView? {
            func table(in view: NSView) -> NSTableView? {
                (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
            }
            var view = superview
            while let current = view {
                if let found = table(in: current) { return found }
                view = current.superview
            }
            return nil
        }
    }

    func makeNSView(context: Context) -> Finder {
        let view = Finder()
        view.list = list
        return view
    }

    func updateNSView(_ view: Finder, context: Context) {}
}

/// How one window left Writing: its list, and each writing opened in it. Held
/// by the window for as long as it is open, since Writing's views last only
/// while Writing is the section shown.
@MainActor
final class WritingPlaces {
    let list = WritingListState()

    private var places: [LampExactID: WritingPlace] = [:]
    private var draft: String?

    func place(of writingID: String?) -> WritingPlace? {
        writingID.flatMap { places[LampExactID($0)] }
    }

    /// - Parameter isUnsaved: a new writing with no save yet. One made on the
    ///   way out is the first the library hears of it.
    func leave(_ writingID: String, at place: WritingPlace, isUnsaved: Bool) {
        places[LampExactID(writingID)] = place
        if isUnsaved { draft = writingID }
    }

    /// The new writing last left before its first save, given once.
    func takeDraft() -> String? {
        defer { draft = nil }
        return draft
    }
}

extension EnvironmentValues {
    /// The window's, for the writing editors in it.
    @Entry var writingPlaces: WritingPlaces?
}
