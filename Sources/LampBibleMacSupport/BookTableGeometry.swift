import CoreGraphics
import Foundation
import LampCore
import LampModuleKit

/// Where a book table's cells are drawn: the slots `LampBookTableLayout.grid`
/// lays its rows out in, the widths of its columns, and the height of each
/// row once a cell reaches down over several.
///
/// Kept apart from the view so it can be checked without drawing: SwiftUI's
/// `Grid` cannot let a cell reach down over the rows below it, so a table
/// with row spans is placed by a layout of the app's own, and that layout is
/// only as right as these numbers.
public enum BookTableGeometry {
    /// The shortest a row is drawn, as the cells always were.
    public static let minimumRowHeight: CGFloat = 42
    /// Past this many columns a table keeps widths of its own and scrolls
    /// sideways, rather than squeezing every column into the reading width.
    public static let widestFittedColumnCount = 4
    /// A scrolling table's width per column, shared out by the columns'
    /// weights; no column narrower than `narrowestScrollingColumn`.
    public static let scrollingColumnWidth: CGFloat = 165
    public static let narrowestScrollingColumn: CGFloat = 96

    /// One place a view is drawn: a cell, or a gap no cell fills, at its
    /// row and columns, reaching down `rowSpan` rows. A slot a cell above
    /// covers is no slot: that cell's own slot reaches over it.
    public struct Slot: Equatable, Sendable {
        public let row: Int
        public let column: Int
        public let columnSpan: Int
        public let rowSpan: Int
        /// Nil for a gap.
        public let cell: LampBookTableCell?

        public init(row: Int, column: Int, columnSpan: Int, rowSpan: Int, cell: LampBookTableCell?) {
            self.row = row
            self.column = column
            self.columnSpan = columnSpan
            self.rowSpan = rowSpan
            self.cell = cell
        }
    }

    /// The table's slots in reading order, row by row, from core's grid, so
    /// that a cell is where search and the section index say it is.
    public static func slots(of rows: [LampBookTableRow], columnCount: Int) -> [Slot] {
        var slots: [Slot] = []
        for (row, line) in LampBookTableLayout.grid(of: rows, columnCount: columnCount).enumerated() {
            for placement in line where placement.coveringRow == nil {
                slots.append(Slot(
                    row: row,
                    column: placement.column,
                    columnSpan: placement.span,
                    rowSpan: placement.rowSpan,
                    cell: placement.cell
                ))
            }
        }
        return slots
    }

    /// Whether any cell reaches down over another row: only such a table
    /// needs the spanning layout, and every other keeps the `Grid` it has.
    public static func spansRows(_ slots: [Slot]) -> Bool {
        slots.contains { $0.rowSpan > 1 }
    }

    public static func usesHorizontalScrolling(columnCount: Int) -> Bool {
        columnCount > widestFittedColumnCount
    }

    /// A scrolling table's column widths: the columns' weights of 165 points
    /// a column, none under 96.
    public static func scrollingColumnWidths(rows: [LampBookTableRow], columnCount: Int) -> [CGFloat] {
        let total = CGFloat(columnCount) * scrollingColumnWidth
        return LampBookTableLayout
            .columnWeights(rows: rows, columnCount: columnCount)
            .map { max(total * CGFloat($0), narrowestScrollingColumn) }
    }

    /// A fitted table's column widths: `available` shared by the columns'
    /// weights.
    public static func fittedColumnWidths(
        rows: [LampBookTableRow], columnCount: Int, available: CGFloat
    ) -> [CGFloat] {
        LampBookTableLayout
            .columnWeights(rows: rows, columnCount: columnCount)
            .map { max(available, 0) * CGFloat($0) }
    }

    /// The columns' widths the spanning layout draws with: a scrolling
    /// table's own, or the width it is offered shared out. Offered no width,
    /// a fitted table takes a scrolling table's 165 points a column.
    public static func columnWidths(
        rows: [LampBookTableRow], columnCount: Int, available: CGFloat?
    ) -> [CGFloat] {
        if usesHorizontalScrolling(columnCount: columnCount) {
            return scrollingColumnWidths(rows: rows, columnCount: columnCount)
        }
        let available = available.flatMap { $0.isFinite ? $0 : nil }
            ?? CGFloat(columnCount) * scrollingColumnWidth
        return fittedColumnWidths(rows: rows, columnCount: columnCount, available: available)
    }

    /// The width of a slot's columns.
    public static func width(of slot: Slot, in columnWidths: [CGFloat]) -> CGFloat {
        let end = min(slot.column + slot.columnSpan, columnWidths.count)
        guard slot.column < end else { return 0 }
        return columnWidths[slot.column..<end].reduce(0, +)
    }

    /// Where a cell's words sit across it, by the reading direction's edges,
    /// which is how SwiftUI places them.
    public enum CellPlacement: Equatable, Sendable {
        case leading, center, trailing
    }

    /// A cell's `align` names a side of the page — the format's `left` and
    /// `right` (`book_schema.json`), not the `leading` and `trailing` a
    /// slide's block takes — so in a right-to-left book `left` is the
    /// trailing edge. Read as edges of the direction, a right-to-left
    /// book's `right` cells were drawn on the left. A cell with no `align`
    /// takes the reader's own: the edge the book's lines start from.
    public static func placement(ofAlign align: String?, rightToLeft: Bool) -> CellPlacement {
        switch align {
        case "left": rightToLeft ? .trailing : .leading
        case "right": rightToLeft ? .leading : .trailing
        case "center": .center
        default: .leading
        }
    }

    /// Each row's height and each slot's frame, left to right from the
    /// table's top left; mirroring is the layout's.
    public struct Arrangement: Equatable, Sendable {
        public let rowHeights: [CGFloat]
        /// By slot, in the order the slots were given.
        public let frames: [CGRect]
        public let size: CGSize
    }

    /// Lays the slots out. `height` is how tall slot `index` is at `width`.
    ///
    /// A row is as tall as its tallest cell that stays in it, and never
    /// under 42 points. A cell reaching down over rows that come to less
    /// than it needs makes each of them taller by an equal share of what is
    /// missing: added to one, that row alone would stand open under its own
    /// short cells. Shorter spans are settled first, so a longer one over
    /// them counts the height they already added. A spanning cell's frame
    /// is the rows it reaches, so its ground and border cover them.
    public static func arrange(
        _ slots: [Slot],
        rowCount: Int,
        columnWidths: [CGFloat],
        height: (_ index: Int, _ width: CGFloat) -> CGFloat
    ) -> Arrangement {
        var rowHeights = [CGFloat](repeating: minimumRowHeight, count: max(rowCount, 0))
        var spanning: [(index: Int, height: CGFloat)] = []
        for (index, slot) in slots.enumerated() where rowHeights.indices.contains(slot.row) {
            let needed = height(index, width(of: slot, in: columnWidths))
            let reach = min(slot.rowSpan, rowCount - slot.row)
            if reach > 1 {
                spanning.append((index, needed))
            } else {
                rowHeights[slot.row] = max(rowHeights[slot.row], needed)
            }
        }
        spanning.sort { lhs, rhs in
            let left = slots[lhs.index], right = slots[rhs.index]
            return (left.rowSpan, left.row, left.column) < (right.rowSpan, right.row, right.column)
        }
        for (index, needed) in spanning {
            let rows = reachedRows(of: slots[index], rowCount: rowCount)
            let shortfall = needed - rowHeights[rows].reduce(0, +)
            guard shortfall > 0 else { continue }
            let share = shortfall / CGFloat(rows.count)
            for row in rows { rowHeights[row] += share }
        }

        var rowTops: [CGFloat] = []
        var top: CGFloat = 0
        for height in rowHeights {
            rowTops.append(top)
            top += height
        }
        var columnLefts: [CGFloat] = []
        var left: CGFloat = 0
        for width in columnWidths {
            columnLefts.append(left)
            left += width
        }
        let frames = slots.map { slot -> CGRect in
            guard rowHeights.indices.contains(slot.row) else { return .zero }
            let rows = reachedRows(of: slot, rowCount: rowCount)
            let x = columnLefts.indices.contains(slot.column) ? columnLefts[slot.column] : left
            return CGRect(
                x: x,
                y: rowTops[slot.row],
                width: width(of: slot, in: columnWidths),
                height: rowHeights[rows].reduce(0, +)
            )
        }
        return Arrangement(rowHeights: rowHeights, frames: frames, size: CGSize(width: left, height: top))
    }

    private static func reachedRows(of slot: Slot, rowCount: Int) -> Range<Int> {
        slot.row..<min(slot.row + max(slot.rowSpan, 1), rowCount)
    }
}

/// The legend a table is drawn with, and the shade of the accent each of
/// its labels is drawn in.
///
/// Core's colour rules give a chart one hue, the accent, its marks told
/// apart by lightness and by words. A table's labels are such marks: each
/// label named in the legend takes a step of the accent, by the legend's
/// order, from full strength to a quarter, and the key beside the table
/// gives each step its words.
public struct BookTableLegend: Equatable, Sendable {
    /// What the key lists, in the legend's order: each entry with a title,
    /// as `LampBookDrawnText` reads a legend's lines.
    public let entries: [LampBookLegendEntry]
    private let stepByLabel: [String: Int]
    /// How many shades the labels take: one per distinct label.
    public let stepCount: Int

    /// The table's own legend, or, with none, the one of the block it sits
    /// in (a figure's).
    public init(own: [LampBookLegendEntry], inherited: [LampBookLegendEntry] = []) {
        let legend = own.isEmpty ? inherited : own
        entries = legend.filter { !$0.title.isEmpty }
        var steps: [String: Int] = [:]
        for entry in entries where steps[entry.label] == nil {
            steps[entry.label] = steps.count
        }
        stepByLabel = steps
        stepCount = steps.count
    }

    /// The step a label is drawn in, if the legend names it.
    public func step(of label: String?) -> Int? {
        label.flatMap { stepByLabel[$0] }
    }

    /// The step a slot in `row` is drawn in. A cell's own label decides,
    /// even one the legend does not name: the author marked that cell as
    /// unlike its row. A gap takes its row's.
    public func step(of cell: LampBookTableCell?, in row: LampBookTableRow?) -> Int? {
        if let label = cell?.label { return step(of: label) }
        return step(of: row?.label)
    }

    /// The title a label is drawn for, for the words a cell's shade stands for.
    public func title(of step: Int) -> String? {
        entries.first { stepByLabel[$0.label] == step }?.title
    }

    /// A step's strength, 1 for the first down to 0.25 for the last: three
    /// quarters of the range, as the word analysis spreads a share's shades,
    /// so that the steps can be matched to their key.
    public func strength(of step: Int) -> Double {
        guard stepCount > 1 else { return 1 }
        let step = min(max(step, 0), stepCount - 1)
        return 1 - 0.75 * Double(step) / Double(stepCount - 1)
    }

    /// The ground a step is drawn on: the accent laid over the table at an
    /// opacity that falls with the step's strength, so the words on it keep
    /// their colour, and the steps fade toward the page in both appearances.
    ///
    /// What bounds the shades is a link on them. A cell's words can hold
    /// verse references and footnote markers in the link blue, which keeps
    /// 4.5:1 on every step only while the ground stays light in light
    /// appearance and dark in dark, so the steps share a narrow band of
    /// lightness at the page's end. The word analysis lightens its dark
    /// shades toward white instead; here that would lift them out of the
    /// band, and fading spreads the steps further apart inside it than
    /// lifting does (`BookTableGeometryTests`).
    public func ground(of step: Int, accent: LampRGB, isDark: Bool) -> (color: LampRGB, opacity: Double) {
        (accent, (isDark ? Self.strongestDarkOpacity : Self.strongestLightOpacity) * strength(of: step))
    }

    /// As strong as the first step can be with a link on it still at 4.5:1
    /// on the table's ground: over white in light appearance, and over the
    /// raised dark surface or the text background in dark.
    static let strongestLightOpacity = 0.14
    static let strongestDarkOpacity = 0.26
}
