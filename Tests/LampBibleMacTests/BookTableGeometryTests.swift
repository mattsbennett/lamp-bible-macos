import CoreGraphics
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct BookTableGeometryTests {
    /// `left` and `right` are sides of the page whichever way the book
    /// reads; no `align` is the edge its lines start from.
    @Test func aCellsAlignNamesASideOfThePage() {
        let cases: [(align: String?, rightToLeft: Bool, placement: BookTableGeometry.CellPlacement)] = [
            (nil, false, .leading), (nil, true, .leading),
            ("left", false, .leading), ("left", true, .trailing),
            ("right", false, .trailing), ("right", true, .leading),
            ("center", false, .center), ("center", true, .center),
            ("justify", true, .leading),
        ]
        for (align, rightToLeft, placement) in cases {
            #expect(
                BookTableGeometry.placement(ofAlign: align, rightToLeft: rightToLeft) == placement,
                "\(align ?? "nil"), right to left \(rightToLeft)"
            )
        }
    }

    private static func cell(
        _ text: String, _ column: Int, columnSpan: Int = 1, rowSpan: Int = 1, label: String? = nil
    ) -> LampBookTableCell {
        LampBookTableCell(
            content: LampBookAnnotatedText(text: text),
            column: column, columnSpan: columnSpan, rowSpan: rowSpan, label: label
        )
    }

    private static func row(_ cells: LampBookTableCell..., label: String? = nil) -> LampBookTableRow {
        LampBookTableRow(cells: cells, label: label)
    }

    /// Tables that reach every way a slot can: spans down and across, a gap
    /// under a span, a blank placeholder under one, a span stopped by a cell
    /// with words, one running past the table's end, and a sparse row.
    private static let tables: [(rows: [LampBookTableRow], columns: Int?)] = [
        ([
            row(cell("A", 0, rowSpan: 3), cell("B", 1), cell("C", 2)),
            row(cell("D", 1), cell("E", 2)),
            row(cell("", 0), cell("F", 1), cell("G", 2)),
        ], nil),
        ([
            row(cell("A", 0, columnSpan: 2, rowSpan: 2), cell("B", 2)),
            row(cell("C", 2)),
            row(cell("D", 0), cell("E", 1, rowSpan: 9), cell("F", 2)),
            row(cell("G", 0)),
        ], 3),
        ([
            row(cell("A", 0, rowSpan: 3), cell("B", 1)),
            row(cell("words", 0), cell("C", 1)),
            row(cell("D", 1, rowSpan: 2)),
        ], nil),
        ([
            row(cell("A", 1)),
            row(cell("B", 0), cell("C", 3, columnSpan: 2)),
        ], 6),
    ]

    @Test func slotsTileEveryRowAndColumnExactlyOnce() {
        for table in Self.tables {
            let columns = LampBookTableLayout.resolvedColumnCount(declared: table.columns, rows: table.rows)
            let slots = BookTableGeometry.slots(of: table.rows, columnCount: columns)
            var covered = [[Int]](repeating: [Int](repeating: 0, count: columns), count: table.rows.count)
            for slot in slots {
                for row in slot.row..<(slot.row + slot.rowSpan) {
                    for column in slot.column..<(slot.column + slot.columnSpan) {
                        covered[row][column] += 1
                    }
                }
            }
            #expect(covered.allSatisfy { $0.allSatisfy { $0 == 1 } }, "\(table.rows): \(covered)")

            let gridCells = LampBookTableLayout.grid(of: table.rows, columnCount: columns)
                .flatMap { $0 }
                .compactMap(\.cell)
            #expect(slots.compactMap(\.cell) == gridCells)
        }
    }

    @Test func aTableWithoutRowSpansHasEachRowsPlacements() {
        let rows = [
            Self.row(Self.cell("Head", 0, columnSpan: 2), Self.cell("C", 2)),
            Self.row(Self.cell("B", 1)),
            Self.row(Self.cell("A", 0), Self.cell("Wide", 1, columnSpan: 5)),
            Self.row(Self.cell("off the table", -1), Self.cell("A", 0), Self.cell("A again", 0)),
        ]
        let columns = LampBookTableLayout.resolvedColumnCount(declared: nil, rows: rows)
        let slots = BookTableGeometry.slots(of: rows, columnCount: columns)
        #expect(!BookTableGeometry.spansRows(slots))
        for (index, row) in rows.enumerated() {
            let drawn = slots.filter { $0.row == index }.map {
                LampBookTableLayout.Placement(column: $0.column, span: $0.columnSpan, cell: $0.cell)
            }
            #expect(drawn == LampBookTableLayout.placements(of: row, columnCount: columns))
        }
    }

    @Test func aSpanningCellTallerThanItsRowsGrowsThemEqually() throws {
        let rows = [
            Self.row(Self.cell("tall", 0, rowSpan: 3), Self.cell("B", 1)),
            Self.row(Self.cell("C", 1)),
            Self.row(Self.cell("D", 1)),
        ]
        let slots = BookTableGeometry.slots(of: rows, columnCount: 2)
        #expect(BookTableGeometry.spansRows(slots))
        let tall = try #require(slots.firstIndex { $0.cell?.content.text == "tall" })
        let tallRow = try #require(slots.firstIndex { $0.cell?.content.text == "C" })
        let heights: [Int: CGFloat] = [tall: 330, tallRow: 60]
        let arrangement = BookTableGeometry.arrange(slots, rowCount: 3, columnWidths: [100, 200]) { index, _ in
            heights[index] ?? 50
        }
        // 50 + 60 + 50 rows, 170 short of the cell: each a third more.
        let share: CGFloat = (330 - 160) / 3
        #expect(arrangement.rowHeights == [50 + share, 60 + share, 50 + share])
        #expect(arrangement.frames[tall] == CGRect(x: 0, y: 0, width: 100, height: 330))
        // The cell's frame is the rows it reaches: the column beside it, top
        // to bottom.
        let beside = slots.indices.filter { slots[$0].column == 1 }
            .map { arrangement.frames[$0] }
            .reduce(CGRect.null) { $0.union($1) }
        #expect(arrangement.frames[tall].minY == beside.minY)
        #expect(arrangement.frames[tall].maxY == beside.maxY)
        #expect(arrangement.size == CGSize(width: 300, height: 330))
    }

    @Test func aSpanningCellShorterThanItsRowsGrowsNothing() {
        let rows = [
            Self.row(Self.cell("short", 0, rowSpan: 2), Self.cell("B", 1)),
            Self.row(Self.cell("C", 1)),
        ]
        let slots = BookTableGeometry.slots(of: rows, columnCount: 2)
        let arrangement = BookTableGeometry.arrange(slots, rowCount: 2, columnWidths: [80, 80]) { index, _ in
            slots[index].cell?.content.text == "short" ? 20 : 70
        }
        #expect(arrangement.rowHeights == [70, 70])
        #expect(arrangement.frames[0] == CGRect(x: 0, y: 0, width: 80, height: 140))
    }

    @Test func noRowIsDrawnUnderTheShortestRowHeight() {
        let rows = [Self.row(Self.cell("A", 0)), Self.row(Self.cell("B", 0))]
        let slots = BookTableGeometry.slots(of: rows, columnCount: 1)
        let arrangement = BookTableGeometry.arrange(slots, rowCount: 2, columnWidths: [50]) { _, _ in 10 }
        #expect(arrangement.rowHeights == [42, 42])
    }

    @Test func aScrollingTableKeepsTodaysColumnWidths() {
        let rows = [
            Self.row(Self.cell("Name", 0), Self.cell("A long definition of the word that runs on", 1),
                     Self.cell("x", 2), Self.cell("y", 3), Self.cell("z", 4), Self.cell("w", 5)),
        ]
        let columns = 6
        // As the table view worked them out before row spans: the weights of
        // 165 points a column, none under 96.
        let today = LampBookTableLayout.columnWeights(rows: rows, columnCount: columns)
            .map { max(CGFloat(columns) * 165 * CGFloat($0), 96) }
        #expect(BookTableGeometry.usesHorizontalScrolling(columnCount: columns))
        #expect(!BookTableGeometry.usesHorizontalScrolling(columnCount: 4))
        #expect(BookTableGeometry.scrollingColumnWidths(rows: rows, columnCount: columns) == today)
        // Offered a width or not, the spanning layout draws the same widths.
        #expect(BookTableGeometry.columnWidths(rows: rows, columnCount: columns, available: 700) == today)
        #expect(BookTableGeometry.columnWidths(rows: rows, columnCount: columns, available: nil) == today)
    }

    @Test func aFittedTableSharesTheWidthItIsOffered() {
        let rows = [Self.row(Self.cell("Term", 0), Self.cell("What the term means, at length", 1))]
        let widths = BookTableGeometry.columnWidths(rows: rows, columnCount: 2, available: 600)
        let weights = LampBookTableLayout.columnWeights(rows: rows, columnCount: 2)
        #expect(widths == weights.map { 600 * CGFloat($0) })
        #expect(abs(widths.reduce(0, +) - 600) < 0.001)
    }

    // MARK: Legend

    private static let legend = [
        LampBookLegendEntry(label: "good-king", title: "Did right"),
        LampBookLegendEntry(label: "untitled", title: ""),
        LampBookLegendEntry(label: "bad-king", title: "Did evil"),
        LampBookLegendEntry(label: "good-king", title: "Also did right"),
        LampBookLegendEntry(label: "mixed", title: "Both"),
    ]

    @Test func theKeyListsTheLegendsLinesInOrder() {
        let block = LampBookContentBlock(type: "table", rows: [], legend: Self.legend)
        let lines = LampBookDrawnText.lines(of: block, figures: .asParts)
            .map { $0.map(\.text.text).joined() }
        #expect(BookTableLegend(own: Self.legend).entries.map(\.title) == lines)
    }

    @Test func eachLabelTakesAStepByTheLegendsOrder() {
        let legend = BookTableLegend(own: Self.legend)
        #expect(legend.stepCount == 3)
        #expect(legend.step(of: "good-king") == 0)
        #expect(legend.step(of: "bad-king") == 1)
        #expect(legend.step(of: "mixed") == 2)
        // A label whose only entry has no title is not in the key, so no
        // shade can be told what it means.
        #expect(legend.step(of: "untitled") == nil)
        #expect(legend.step(of: "unknown") == nil)
        #expect(legend.title(of: 1) == "Did evil")
        #expect(legend.strength(of: 0) == 1)
        #expect(legend.strength(of: 2) == 0.25)
        #expect(BookTableLegend(own: [Self.legend[0]]).strength(of: 0) == 1)
    }

    @Test func aTablesOwnLegendWinsOverTheOneItSitsIn() {
        let own = [LampBookLegendEntry(label: "a", title: "A")]
        let figure = [LampBookLegendEntry(label: "b", title: "B")]
        #expect(BookTableLegend(own: own, inherited: figure).entries == own)
        #expect(BookTableLegend(own: [], inherited: figure).entries == figure)
    }

    @Test func aCellsLabelWinsOverItsRows() {
        let legend = BookTableLegend(own: Self.legend)
        let row = Self.row(Self.cell("x", 0), label: "bad-king")
        #expect(legend.step(of: Self.cell("x", 0, label: "mixed"), in: row) == 2)
        #expect(legend.step(of: Self.cell("x", 0), in: row) == 1)
        // A gap takes its row's.
        #expect(legend.step(of: nil, in: row) == 1)
        // Marked as unlike its row, even with a label the legend leaves out.
        #expect(legend.step(of: Self.cell("x", 0, label: "unknown"), in: row) == nil)
    }

    /// CIE lightness from WCAG relative luminance: equal steps of it look
    /// equally far apart, which a contrast ratio does not.
    private static func lightness(_ color: LampRGB) -> Double {
        let y = color.luminance
        return y > 0.008_856 ? 116 * cbrt(y) - 16 : 903.3 * y
    }

    /// The words on a cell are the label colour, black or white at 85%, so
    /// they are measured as drawn, laid over the cell.
    private static let labelOpacity = 0.847

    /// Every ground a step can be drawn on: the step laid over the table's
    /// own faint ground (`Color.primary` at 2.5%) on the page. The page is
    /// the palette tests' white and raised dark surface, and in dark the
    /// text background too, a step lighter.
    private static let pages: [(page: LampRGB, isDark: Bool)] = [
        (LampRGB(0xFFFFFF), false), (LampRGB(0x1C1C1E), true), (LampRGB(0x1E1E1E), true),
    ]

    private static func grounds(_ legend: BookTableLegend, on page: LampRGB, isDark: Bool) -> (table: LampRGB, steps: [LampRGB]) {
        let accent = LampColorRole.accent.color
        let table = page.under(LampRGB(isDark ? 0xFFFFFF : 0x000000), opacity: 0.025 * labelOpacity)
        let steps = (0..<legend.stepCount).map { step in
            let ground = legend.ground(of: step, accent: isDark ? accent.dark : accent.light, isDark: isDark)
            return table.under(ground.color, opacity: ground.opacity)
        }
        return (table, steps)
    }

    private static func legend(steps: Int) -> BookTableLegend {
        BookTableLegend(own: (0..<steps).map { LampBookLegendEntry(label: "\($0)", title: "Step \($0)") })
    }

    /// A cell's words can hold verse references and footnote markers, drawn
    /// in the link blue, which core's colour rules hold to 4.5:1; its other
    /// words keep 7:1. Both on every step of every legend.
    @Test func linksAndWordsOnEveryStepKeepTheirContrast() {
        let link = LampColorRole.link.color
        for count in 1...4 {
            let legend = Self.legend(steps: count)
            for (page, isDark) in Self.pages {
                let words = LampRGB(isDark ? 0xFFFFFF : 0x000000)
                for (step, ground) in Self.grounds(legend, on: page, isDark: isDark).steps.enumerated() {
                    let where_ = "step \(step) of \(count) on \(page.hex)"
                    #expect(LampRGB.contrast(isDark ? link.dark : link.light, ground) >= 4.5, "link, \(where_)")
                    let text = ground.under(words, opacity: Self.labelOpacity)
                    #expect(LampRGB.contrast(text, ground) >= 7, "words, \(where_)")
                }
            }
        }
    }

    /// The steps can still be told apart by lightness alone: each fainter
    /// than the last by as much as before the links held them to a narrow
    /// band in dark appearance (2.5 of CIE lightness, the word analysis's
    /// lifted shades), and as much as that band leaves in light, where the
    /// four steps and the page share about eight. The faintest stands off
    /// the table's own ground as far.
    @Test func everyStepIsFainterThanTheLastByAsMuchAsTheBandAllows() {
        let legend = Self.legend(steps: 4)
        for (page, isDark) in Self.pages {
            let grounds = Self.grounds(legend, on: page, isDark: isDark)
            let apart = isDark ? 2.5 : 1.8
            let lightness = (grounds.steps + [grounds.table]).map(Self.lightness)
            for step in 0..<legend.stepCount {
                // Fainter is lighter in light appearance, darker in dark.
                let gap = isDark ? lightness[step] - lightness[step + 1] : lightness[step + 1] - lightness[step]
                #expect(gap >= apart, "step \(step) on \(page.hex): \(gap)")
            }
        }
    }
}
