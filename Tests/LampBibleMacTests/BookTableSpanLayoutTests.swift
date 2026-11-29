import AppKit
import Foundation
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The spanning table as SwiftUI draws it: hosted, laid out once, and read
/// back. Nothing waits for a frame; the layout is asked for directly.
@MainActor
struct BookTableSpanLayoutTests {
    private static let long = String(
        repeating: "A cell that reaches down over the rows beside it, and says a great deal. ", count: 6
    )

    /// Three columns; the first cell reaches down all three rows and holds
    /// far more than the short cells beside it.
    private static let spannedTableJSON = #"""
    [{"type":"table","rows":[
      {"cells":[{"content":{"text":"\#(long)"},"column":0,"rowSpan":3},
                {"content":{"text":"Beside it"},"column":1},{"content":{"text":"One"},"column":2}]},
      {"cells":[{"content":{"text":"Below that"},"column":1},{"content":{"text":"Two"},"column":2}]},
      {"cells":[{"content":{"text":"Last"},"column":1},{"content":{"text":"Three"},"column":2}]}
    ]}]
    """#

    private static func document(_ json: String) -> BookSectionReaderDocument {
        BookSectionReaderDocument(
            sectionID: "section", moduleID: "book", contentJSON: json, footnotesJSON: nil, mediaJSON: nil
        )
    }

    private static func fittingSize<Content: View>(_ view: Content) -> CGSize {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        return size
    }

    @Test func aSpannedTableIsAsTallAsTheGeometrySays() throws {
        let document = Self.document(Self.spannedTableJSON)
        let block = try #require(document.decoded.blocks.first)
        let width: CGFloat = 600
        let tableHeight = Self.fittingSize(
            BookTableBlockView(
                rows: block.rows, columnCount: block.columnCount, document: document,
                fontSize: 16, lineSpacing: 5, typeface: .serif, selectFootnote: { _ in }
            )
            .frame(width: width)
        ).height

        // Each cell measured alone at its columns' width, as the layout does,
        // then arranged by the geometry. The table pads itself by a point.
        let columns = LampBookTableLayout.resolvedColumnCount(declared: block.columnCount, rows: block.rows)
        let slots = BookTableGeometry.slots(of: block.rows, columnCount: columns)
        #expect(BookTableGeometry.spansRows(slots))
        let widths = BookTableGeometry.columnWidths(rows: block.rows, columnCount: columns, available: width - 2)
        let arrangement = BookTableGeometry.arrange(slots, rowCount: block.rows.count, columnWidths: widths) { index, cellWidth in
            guard let cell = slots[index].cell else { return BookTableGeometry.minimumRowHeight }
            return Self.fittingSize(
                BookTableCellView(
                    cell: cell, document: document, width: cellWidth, rowIndex: slots[index].row,
                    fontSize: 16, lineSpacing: 5, typeface: .serif, selectFootnote: { _ in }
                )
            ).height
        }
        // The long cell made its rows taller, or there was nothing to share.
        #expect(arrangement.rowHeights.allSatisfy { $0 > BookTableGeometry.minimumRowHeight })
        #expect(abs(tableHeight - (arrangement.size.height + 2)) <= 1, "\(tableHeight) vs \(arrangement.size.height + 2)")
    }

    // MARK: Right to left

    private final class Frames {
        var byIndex: [Int: CGRect] = [:]
    }

    /// A slot that records where it is drawn, in the table's own space.
    private struct Probe: View {
        let index: Int
        let frames: Frames

        var body: some View {
            GeometryReader { proxy in
                let _ = frames.byIndex[index] = proxy.frame(in: .named("table"))
                Color.clear
            }
            .frame(minHeight: 30)
        }
    }

    private static let rows: [BookReaderTableRow] = [
        BookReaderTableRow(cells: [
            BookReaderTableCell(content: BookReaderAnnotatedText(text: "a"), column: 0, rowSpan: 2),
            BookReaderTableCell(content: BookReaderAnnotatedText(text: "b"), column: 1),
            BookReaderTableCell(content: BookReaderAnnotatedText(text: "a much longer cell"), column: 2),
        ]),
        BookReaderTableRow(cells: [
            BookReaderTableCell(content: BookReaderAnnotatedText(text: "c"), column: 1),
            BookReaderTableCell(content: BookReaderAnnotatedText(text: "d"), column: 2),
        ]),
    ]

    private static let width: CGFloat = 300

    private static func spanLayoutFrames(_ direction: LayoutDirection) -> [Int: CGRect] {
        let frames = Frames()
        let slots = BookTableGeometry.slots(of: rows, columnCount: 3)
        _ = fittingSize(
            BookTableSpanLayout(rows: rows, columnCount: 3, slots: slots) {
                ForEach(slots.indices, id: \.self) { Probe(index: $0, frames: frames) }
            }
            .coordinateSpace(.named("table"))
            .frame(width: width)
            .environment(\.layoutDirection, direction)
        )
        return frames.byIndex
    }

    /// The same three columns in a `Grid`, a row each, with no row span:
    /// the first column's top slot alone.
    private static func gridFrames(_ direction: LayoutDirection) -> [Int: CGRect] {
        let frames = Frames()
        _ = fittingSize(
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    Probe(index: 0, frames: frames).frame(width: 50)
                    Probe(index: 1, frames: frames).frame(width: 100)
                    Probe(index: 2, frames: frames).frame(width: 150)
                }
            }
            .coordinateSpace(.named("table"))
            .frame(width: width)
            .environment(\.layoutDirection, direction)
        )
        return frames.byIndex
    }

    private static func mirrored(_ frame: CGRect) -> CGRect {
        CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    @Test func aGridMirrorsInRightToLeft() throws {
        let ltr = Self.gridFrames(.leftToRight)
        let rtl = Self.gridFrames(.rightToLeft)
        #expect(ltr.count == 3)
        #expect(try #require(ltr[0]).minX < 1, "the first column starts at the left")
        for index in 0..<3 {
            let left = try #require(ltr[index]), right = try #require(rtl[index])
            #expect(abs(right.minX - Self.mirrored(left).minX) <= 0.5, "column \(index): \(left) \(right)")
        }
    }

    @Test func theSpanningLayoutMirrorsInRightToLeftAsAGridDoes() throws {
        let ltr = Self.spanLayoutFrames(.leftToRight)
        let rtl = Self.spanLayoutFrames(.rightToLeft)
        let slots = BookTableGeometry.slots(of: Self.rows, columnCount: 3)
        #expect(ltr.count == slots.count)
        #expect(try #require(ltr[0]).minX < 1, "the spanning cell starts at the left")
        for index in slots.indices {
            let left = try #require(ltr[index]), right = try #require(rtl[index])
            #expect(abs(right.minX - Self.mirrored(left).minX) <= 0.5, "slot \(index): \(left) \(right)")
            #expect(abs(right.width - left.width) <= 0.5 && right.height == left.height, "slot \(index): \(left) \(right)")
        }
    }

    // MARK: A cell's align

    /// Each line's inked span across a cell drawn `width` wide: its words in
    /// black on nothing, read back pixel by pixel. The cell's border is left
    /// out, a few points in from each edge.
    private static func inkedLines(
        align: String?, _ direction: LayoutDirection, width: CGFloat = 400
    ) throws -> [ClosedRange<Int>] {
        let cell = BookReaderTableCell(
            content: BookReaderAnnotatedText(text: "x\nxxxxxxxxxxxx"), column: 0, alignment: align
        )
        let renderer = ImageRenderer(content:
            BookTableCellView(
                cell: cell, document: document("[]"), width: width, rowIndex: 1,
                fontSize: 16, lineSpacing: 5, typeface: .serif, selectFootnote: { _ in }
            )
            .environment(\.layoutDirection, direction)
            .environment(\.colorScheme, .light)
        )
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let (w, h) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let context = try #require(CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let margin = 4
        var lines: [ClosedRange<Int>] = []
        var current: ClosedRange<Int>?
        for y in margin..<(h - margin) {
            let inked = (margin..<(w - margin)).filter { pixels[(y * w + $0) * 4 + 3] > 128 }
            if let first = inked.first, let last = inked.last {
                current = current.map { min($0.lowerBound, first)...max($0.upperBound, last) } ?? first...last
            } else if let line = current {
                lines.append(line)
                current = nil
            }
        }
        if let current { lines.append(current) }
        return lines
    }

    /// `left` and `right` are sides of the page in either direction, the
    /// cell's frame and its lines alike: a short line sits at the long
    /// one's edge. With no `align`, the edge the book's lines start from.
    @Test func aCellsWordsSitOnTheSideItsAlignNames() throws {
        let width = 400
        for (align, direction, onTheRight) in [
            ("left", LayoutDirection.leftToRight, false), ("left", .rightToLeft, false),
            ("right", .leftToRight, true), ("right", .rightToLeft, true),
            (nil, .leftToRight, false), (nil, .rightToLeft, true),
        ] as [(String?, LayoutDirection, Bool)] {
            let lines = try Self.inkedLines(align: align, direction, width: CGFloat(width))
            let label = "\(align ?? "nil") \(direction): \(lines)"
            try #require(lines.count == 2, "\(label)")
            let (short, long) = (lines[0], lines[1])
            #expect(short.count < long.count, "\(label)")
            if onTheRight {
                #expect(long.lowerBound > width / 2, "\(label)")
                #expect(abs(short.upperBound - long.upperBound) <= 2, "\(label)")
            } else {
                #expect(long.upperBound < width / 2, "\(label)")
                #expect(abs(short.lowerBound - long.lowerBound) <= 2, "\(label)")
            }
        }
    }
}
