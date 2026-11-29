import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookTableBlockView: View {
    let rows: [BookReaderTableRow]
    let columnCount: Int?
    let document: BookSectionReaderDocument
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void
    /// The legend of the block the table sits in, for a table with none of
    /// its own. Nothing passes or draws one yet.
    var inheritedLegend: [LampBookLegendEntry] = []

    var body: some View {
        Group {
            if rows.isEmpty {
                Label("Empty table", systemImage: "tablecells")
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else if usesHorizontalScrolling {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableGrid
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else {
                tableGrid
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator, lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Table")
    }

    private var tableGrid: some View {
        let columnCount = resolvedColumnCount
        let widths = columnWidths
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                GridRow(alignment: .top) {
                    let placements = LampBookTableLayout.placements(
                        of: row, columnCount: columnCount
                    )
                    ForEach(placements, id: \.column) { placement in
                        if let cell = placement.cell {
                            BookTableCellView(
                                cell: cell,
                                document: document,
                                width: width(for: placement, in: widths),
                                rowIndex: rowIndex,
                                fontSize: fontSize,
                                lineSpacing: lineSpacing,
                                typeface: typeface,
                                selectFootnote: selectFootnote
                            )
                            .gridCellColumns(placement.span)
                        } else {
                            BookTableEmptyCell(
                                width: width(for: placement, in: widths)
                            )
                            .gridCellColumns(placement.span)
                        }
                    }
                }
            }
        }
        .padding(1)
    }

    private var resolvedColumnCount: Int {
        LampBookTableLayout.resolvedColumnCount(declared: columnCount, rows: rows)
    }

    /// Only the scrolling table sets its own widths. The Grid sizes its columns
    /// to what they hold, which is already what the weights are for; a table
    /// too wide to fit gave every column the same width whatever was in it.
    private var columnWidths: [CGFloat] {
        let total = CGFloat(resolvedColumnCount) * 165
        return LampBookTableLayout
            .columnWeights(rows: rows, columnCount: resolvedColumnCount)
            .map { max(total * CGFloat($0), 96) }
    }

    private var usesHorizontalScrolling: Bool {
        resolvedColumnCount > 4
    }

    private func width(
        for placement: LampBookTableLayout.Placement,
        in widths: [CGFloat]
    ) -> CGFloat? {
        guard usesHorizontalScrolling else { return nil }
        let columns = placement.column..<min(placement.column + placement.span, widths.count)
        guard !columns.isEmpty else { return nil }
        return columns.reduce(0) { $0 + widths[$1] }
    }
}

struct BookTableCellView: View {
    let cell: BookReaderTableCell
    let document: BookSectionReaderDocument
    let width: CGFloat?
    let rowIndex: Int
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void

    var body: some View {
        Group {
            if let width {
                cellContent.frame(width: width, alignment: .topLeading)
            } else {
                cellContent.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(minHeight: 42, maxHeight: .infinity, alignment: .topLeading)
        .background(background)
        .overlay { Rectangle().stroke(.separator.opacity(0.7), lineWidth: 0.5) }
    }

    private var cellContent: some View {
        BookInlineText(
            attributedText: document.attributedText(for: cell.content),
            footnotes: document.footnotes,
            selectFootnote: selectFootnote
        )
        .font(.system(
            size: max(fontSize - 1, 11),
            weight: cell.isHeader ? .semibold : .regular,
            design: typeface.design
        ))
        .lineSpacing(max(lineSpacing - 1, 0))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private var background: Color {
        if cell.isHeader {
            return Color.accentColor.opacity(0.14)
        }
        return rowIndex.isMultiple(of: 2)
            ? Color.primary.opacity(0.035)
            : Color.clear
    }
}

struct BookTableEmptyCell: View {
    let width: CGFloat?

    var body: some View {
        Group {
            if let width {
                Color.clear.frame(width: width)
            } else {
                Color.clear.frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 42, maxHeight: .infinity)
        .overlay { Rectangle().stroke(.separator.opacity(0.7), lineWidth: 0.5) }
    }
}
