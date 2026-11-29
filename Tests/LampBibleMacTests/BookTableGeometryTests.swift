import CoreGraphics
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct BookTableGeometryTests {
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

    private static func luminance(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func luminance(_ color: LampRGB) -> Double {
        0.2126 * luminance(color.red) + 0.7152 * luminance(color.green) + 0.0722 * luminance(color.blue)
    }

    private static func over(_ top: LampRGB, _ opacity: Double, _ ground: LampRGB) -> LampRGB {
        LampRGB(
            red: top.red * opacity + ground.red * (1 - opacity),
            green: top.green * opacity + ground.green * (1 - opacity),
            blue: top.blue * opacity + ground.blue * (1 - opacity)
        )
    }

    @Test func everyStepIsLighterThanTheLastAndKeepsItsTextLegible() {
        let legend = BookTableLegend(own: [
            LampBookLegendEntry(label: "a", title: "A"), LampBookLegendEntry(label: "b", title: "B"),
            LampBookLegendEntry(label: "c", title: "C"), LampBookLegendEntry(label: "d", title: "D"),
        ])
        let accent = LampColorRole.accent.color
        let white = LampRGB(0xFFFFFF)
        let darkSurface = LampRGB(0x1C1C1E)
        var lastLight = 0.0, lastDark = 0.0
        for step in 0..<legend.stepCount {
            let light = legend.ground(of: step, accent: accent.light, isDark: false)
            let lightGround = Self.luminance(Self.over(light.color, light.opacity, white))
            let dark = legend.ground(of: step, accent: accent.dark, isDark: true)
            let darkGround = Self.luminance(Self.over(dark.color, dark.opacity, darkSurface))
            #expect(lightGround > lastLight, "step \(step) in light")
            #expect(darkGround > lastDark, "step \(step) in dark")
            lastLight = lightGround
            lastDark = darkGround
            #expect((lightGround + 0.05) / 0.05 >= 7, "black on step \(step)")
            #expect(1.05 / (darkGround + 0.05) >= 7, "white on step \(step)")
        }
    }
}
