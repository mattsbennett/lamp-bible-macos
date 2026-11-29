#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// A book table whose cells reach down over the rows below them, placed by
/// `BookTableGeometry`. SwiftUI's `Grid` spans columns but not rows, and
/// cannot share a tall spanning cell's height among the rows it covers.
///
/// Its subviews are the table's slots, one each, in the order of `slots`.
/// Each is measured once at its columns' width and placed at its frame,
/// offered that frame's height, so a cell's ground and border fill the rows
/// it reaches. In a right-to-left layout SwiftUI mirrors the frames, as it
/// does a `Grid`'s (`BookTableSpanLayoutTests`).
struct BookTableSpanLayout: Layout {
    let rows: [BookReaderTableRow]
    let columnCount: Int
    let slots: [BookTableGeometry.Slot]

    struct Cache {
        var columnWidths: [CGFloat]?
        var arrangement: BookTableGeometry.Arrangement?
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let arrangement = arrangement(width: bounds.width, subviews: subviews, cache: &cache)
        for (index, subview) in subviews.enumerated() {
            guard arrangement.frames.indices.contains(index) else {
                // A subview with no slot: none is made, but placed nowhere it
                // would draw at its own size over the table.
                subview.place(at: bounds.origin, proposal: .zero)
                continue
            }
            let frame = arrangement.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    /// Measured once per set of column widths: SwiftUI asks for the size
    /// and then places at it, and a cell's text is laid out to measure it.
    private func arrangement(
        width: CGFloat?,
        subviews: Subviews,
        cache: inout Cache
    ) -> BookTableGeometry.Arrangement {
        let widths = BookTableGeometry.columnWidths(rows: rows, columnCount: columnCount, available: width)
        if let arrangement = cache.arrangement, cache.columnWidths == widths {
            return arrangement
        }
        let arrangement = BookTableGeometry.arrange(
            slots,
            rowCount: rows.count,
            columnWidths: widths
        ) { index, width in
            guard subviews.indices.contains(index) else { return 0 }
            return subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        cache.columnWidths = widths
        cache.arrangement = arrangement
        return arrangement
    }
}
