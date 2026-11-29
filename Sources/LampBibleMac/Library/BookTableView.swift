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
    /// The table's own legend, drawn as a key under it.
    var legend: [LampBookLegendEntry] = []
    /// The legend of the block the table sits in, for a table with none of
    /// its own: a figure's, whose key the figure draws.
    var inheritedLegend: [LampBookLegendEntry] = []
    /// What a cell needs to draw the pictures and recordings its `media`
    /// annotations name; nil draws a cell's words alone.
    var cellMedia: BookCellMediaContext? = nil

    var body: some View {
        let slots = BookTableGeometry.slots(of: rows, columnCount: resolvedColumnCount)
        let tableLegend = BookTableLegend(own: legend, inherited: inheritedLegend)
        VStack(alignment: .leading, spacing: 10) {
            table(slots: slots, legend: tableLegend)
            if !legend.isEmpty {
                BookLegendKeyView(entries: legend)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func table(slots: [BookTableGeometry.Slot], legend: BookTableLegend) -> some View {
        Group {
            if rows.isEmpty {
                Label("Empty table", systemImage: "tablecells")
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else if usesHorizontalScrolling {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableBody(slots: slots, legend: legend)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else {
                tableBody(slots: slots, legend: legend)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator, lineWidth: 1) }
        // A group named Table that keeps each cell its own element, with
        // its legend title as its value: combined, the label stood in for
        // every cell's words.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table")
    }

    /// A `Grid` unless a cell reaches down over another row, which a `Grid`
    /// cannot draw. Both are fed the same slots, so a table without row
    /// spans draws as it always has.
    @ViewBuilder
    private func tableBody(slots: [BookTableGeometry.Slot], legend: BookTableLegend) -> some View {
        if BookTableGeometry.spansRows(slots) {
            spanningTable(slots: slots, legend: legend)
        } else {
            tableGrid(slots: slots, legend: legend)
        }
    }

    private func tableGrid(slots: [BookTableGeometry.Slot], legend: BookTableLegend) -> some View {
        let widths = scrollingColumnWidths
        let slotsByRow = Dictionary(grouping: slots, by: \.row)
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                GridRow(alignment: .top) {
                    ForEach(slotsByRow[rowIndex] ?? [], id: \.column) { slot in
                        slotView(slot, legend: legend, width: widths.map { BookTableGeometry.width(of: slot, in: $0) })
                            .gridCellColumns(slot.columnSpan)
                    }
                }
            }
        }
        .padding(1)
    }

    private func spanningTable(slots: [BookTableGeometry.Slot], legend: BookTableLegend) -> some View {
        BookTableSpanLayout(rows: rows, columnCount: resolvedColumnCount, slots: slots) {
            // The layout offers each slot its exact frame, so no slot sets a
            // width of its own.
            ForEach(slots.indices, id: \.self) { index in
                slotView(slots[index], legend: legend, width: nil)
            }
        }
        .padding(1)
    }

    @ViewBuilder
    private func slotView(_ slot: BookTableGeometry.Slot, legend: BookTableLegend, width: CGFloat?) -> some View {
        let row = rows.indices.contains(slot.row) ? rows[slot.row] : nil
        let shade = legend.step(of: slot.cell, in: row).map { BookLegendShade(legend: legend, step: $0) }
        if let cell = slot.cell {
            BookTableCellView(
                cell: cell,
                document: document,
                width: width,
                rowIndex: slot.row,
                shade: shade,
                tableHasShades: legend.stepCount > 0,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                typeface: typeface,
                selectFootnote: selectFootnote,
                mediaContext: cellMedia
            )
            .bookLegendTitle(shade.flatMap { legend.title(of: $0.step) })
        } else {
            BookTableEmptyCell(width: width, shade: shade)
        }
    }

    private var resolvedColumnCount: Int {
        LampBookTableLayout.resolvedColumnCount(declared: columnCount, rows: rows)
    }

    /// Only the scrolling table sets its own widths. The Grid sizes its columns
    /// to what they hold, which is already what the weights are for; a table
    /// too wide to fit gave every column the same width whatever was in it.
    private var scrollingColumnWidths: [CGFloat]? {
        guard usesHorizontalScrolling else { return nil }
        return BookTableGeometry.scrollingColumnWidths(rows: rows, columnCount: resolvedColumnCount)
    }

    private var usesHorizontalScrolling: Bool {
        BookTableGeometry.usesHorizontalScrolling(columnCount: resolvedColumnCount)
    }
}

/// What a table cell needs to draw the media its words name, beyond what it
/// draws its words with.
struct BookCellMediaContext {
    let moduleID: String
    let libraryRootURL: URL
    let presentImage: (NSImage, String) -> Void
    /// Off in a figure, where a picture's alt text is its accessibility
    /// label only.
    var showsAltAsCaption = true
}

struct BookTableCellView: View {
    let cell: BookReaderTableCell
    let document: BookSectionReaderDocument
    let width: CGFloat?
    let rowIndex: Int
    /// The shade of the legend label the cell or its row carries.
    var shade: BookLegendShade?
    /// Whether the table's legend shades any of it, so that a tint of the
    /// accent in it stands for a label alone.
    var tableHasShades = false
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    let selectFootnote: (BookReaderFootnote) -> Void
    var mediaContext: BookCellMediaContext? = nil
    @Environment(\.layoutDirection) private var layoutDirection

    /// The pictures and recordings the cell's `media` annotations name, each
    /// once, drawn under its words. Every table cell, in a figure or out of
    /// one, by the one rule: a figure's stored content kept them, so a
    /// reader drawing that content showed them, and drawn as words alone a
    /// cell lost them. Core's rule for which a text places
    /// (`BookFigureParts.mediaIDs`); one the book lacks is left out, as
    /// prose leaves it. A cell's picture draws no media of its caption's.
    var mediaBlocks: [BookMediaBlockView] {
        guard let mediaContext else { return [] }
        return BookFigureParts.mediaIDs(in: cell.content).compactMap { document.mediaByID[$0] }.map {
            BookMediaBlockView(
                media: $0,
                caption: nil,
                alignment: nil,
                showWaveform: true,
                autoplay: false,
                moduleID: mediaContext.moduleID,
                libraryRootURL: mediaContext.libraryRootURL,
                document: document,
                selectFootnote: selectFootnote,
                presentImage: mediaContext.presentImage,
                showsAltAsCaption: mediaContext.showsAltAsCaption,
                drawsCaptionMedia: false
            )
        }
    }

    var body: some View {
        Group {
            if let width {
                cellContent.frame(width: width, alignment: frameAlignment)
            } else {
                cellContent.frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        }
        .frame(minHeight: BookTableGeometry.minimumRowHeight, maxHeight: .infinity, alignment: frameAlignment)
        // A plain rectangle, named: given only a colour, the ground took
        // rounded corners, and a labelled row or a spanning cell read as
        // separate tiles rather than one band.
        .background(background, in: Rectangle())
        .overlay { Rectangle().stroke(.separator.opacity(0.7), lineWidth: 0.5) }
    }

    @ViewBuilder
    private var cellContent: some View {
        let media = mediaBlocks
        if media.isEmpty {
            cellText
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
        } else {
            VStack(alignment: frameAlignment.horizontal, spacing: 8) {
                cellText
                ForEach(media, id: \.media.id) { $0 }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }
    }

    private var cellText: some View {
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
        .multilineTextAlignment(textAlignment)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    /// A cell's `align` is a side of the page, so it is placed by the
    /// book's direction: the reader sets a right-to-left book's.
    private var placement: BookTableGeometry.CellPlacement {
        BookTableGeometry.placement(ofAlign: cell.alignment, rightToLeft: layoutDirection == .rightToLeft)
    }

    private var frameAlignment: Alignment {
        switch placement {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }

    private var textAlignment: TextAlignment {
        switch placement {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var background: Color {
        // A label is what the author marked the cell as, so its shade is
        // drawn over a header's ground or a row's stripe.
        if let shade {
            return shade.color
        }
        if cell.isHeader {
            // In a shaded table a header in the accent's tint would read as
            // a label: at 14% it is the first step's own shade in light
            // appearance, and between two steps in dark.
            return tableHasShades ? Color.primary.opacity(0.07) : Color.accentColor.opacity(0.14)
        }
        return rowIndex.isMultiple(of: 2)
            ? Color.primary.opacity(0.035)
            : Color.clear
    }
}

private extension View {
    /// What a labelled cell's shade stands for, read out with its words: the
    /// shade alone says nothing to someone who cannot see it.
    @ViewBuilder
    func bookLegendTitle(_ title: String?) -> some View {
        if let title {
            accessibilityValue(title)
        } else {
            self
        }
    }
}

struct BookTableEmptyCell: View {
    let width: CGFloat?
    /// A gap in a labelled row is drawn in the row's shade, so the row reads
    /// as one.
    var shade: BookLegendShade?

    var body: some View {
        Group {
            if let width {
                Color.clear.frame(width: width)
            } else {
                Color.clear.frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: BookTableGeometry.minimumRowHeight, maxHeight: .infinity)
        .background(shade?.color ?? .clear, in: Rectangle())
        .overlay { Rectangle().stroke(.separator.opacity(0.7), lineWidth: 0.5) }
    }
}
