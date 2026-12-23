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
    /// Whether the list is shown, from when Writing is first opened here. The
    /// setting is every window's, and says only how one starts.
    var isShown: Bool?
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
            // The window's sidebar is a table too, and can be there first.
            let place = convert(bounds, to: nil)
            func table(in view: NSView) -> NSTableView? {
                if let table = view as? NSTableView {
                    guard let scroll = table.enclosingScrollView,
                          scroll.convert(scroll.bounds, to: nil).insetBy(dx: 1, dy: 1).intersects(place) else { return nil }
                    return table
                }
                return view.subviews.lazy.compactMap(table).first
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
@MainActor @Observable
final class WritingPlaces {
    /// A new writing left before Writing learned its id, from its first save.
    struct NewWriting: Equatable {
        let writing: WritingDestination
        /// Its editor's way out is still running, and may yet save it.
        fileprivate(set) var isSaving = true
    }

    private struct Key: Hashable {
        let module: LampExactID
        let writing: LampExactID
    }

    @ObservationIgnored let list = WritingListState()
    /// The one to come back to, until it is, or something else is chosen.
    private(set) var newWriting: NewWriting?
    /// The writing shown as Writing was left. Apart from what a link asks for:
    /// coming back to it changes no search or filter.
    @ObservationIgnored var left: WritingDestination?
    /// The writing the pane last knew it had open.
    @ObservationIgnored var known: LampExactID?
    /// By module as well: an id can be another writing's in another module.
    @ObservationIgnored private var places: [Key: WritingPlace] = [:]

    func place(of writingID: String, in moduleID: String) -> WritingPlace? {
        places[Key(module: LampExactID(moduleID), writing: LampExactID(writingID))]
    }

    /// - Parameter isNew: opened as a new writing. Its first save may be made
    ///   on the way out, or so shortly before that Writing hasn't heard of it.
    func leave(_ writingID: String, in moduleID: String, at place: WritingPlace, isNew: Bool) {
        let key = Key(module: LampExactID(moduleID), writing: LampExactID(writingID))
        places[key] = place
        if isNew, known != key.writing { newWriting = NewWriting(writing: WritingDestination(id: key.writing, module: key.module)) }
    }

    /// The way out of `writingID`'s editor has ended.
    /// - Parameter saved: what it is stored as, or nil where it never was.
    func finishedLeaving(_ writingID: String, savedAs saved: WritingDestination?) {
        guard let left = newWriting, left.writing.id == LampExactID(writingID) else { return }
        newWriting = saved.map { NewWriting(writing: $0, isSaving: false) }
    }

    func forgetNewWriting() {
        if newWriting != nil { newWriting = nil }
    }
}

extension EnvironmentValues {
    /// The window's, for the writing editors in it.
    @Entry var writingPlaces: WritingPlaces?
}
