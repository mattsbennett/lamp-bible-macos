import AppKit
import Foundation
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// What the book pane spends getting a section ready and laying it out the
/// first time, taken before the figure, row-span and link work changes how a
/// section is prepared and drawn, so that work has a number to be held to.
/// This is the book pane's; the commentary pane's, which had none until
/// its blocks were to be drawn, is `CommentaryPaneMeasurementTests`.
///
/// Skipped unless `LAMP_SCALE=1`:
///
///     LAMP_SCALE=1 swift test --filter BookPaneMeasurementTests
///
/// Three sections: 90,000 characters of prose; the same with a 24-column,
/// 40-row table in the middle; and a section of 4-column tables. Each is
/// prepared as the reader prepares one (`BookSectionReaderDocument`, which
/// the app runs off the main thread) and then laid out once, its blocks in a
/// `VStack` as the reader stacks them, hosted at 760 points wide. The layout
/// is asked for directly — `fittingSize`, then `layoutSubtreeIfNeeded` — so
/// nothing here runs the run loop or waits for a frame.
///
/// `LAMP_SCALE_BOOK_RUNS` repeats each section (default 3). Every line of
/// output begins `SCALE`. Nothing asserts a timing.
struct BookPaneMeasurementTests {
    private static func enabled() -> Bool {
        ProcessInfo.processInfo.environment["LAMP_SCALE"] == "1"
    }

    private static let width: CGFloat = 760

    private var runs: Int {
        ProcessInfo.processInfo.environment["LAMP_SCALE_BOOK_RUNS"].flatMap(Int.init) ?? 3
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000
            + Double(duration.components.attoseconds) / 1e15
    }

    // MARK: Fixtures

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// A paragraph as a book carries one: a passage cited, a word in italics,
    /// and every fifth a footnote.
    private static func paragraph(_ index: Int, length: Int) -> String {
        let lead = "As it is written in John 3:16, "
        let filler = "the word was read aloud and kept, and those who heard it went home. "
        var text = lead
        while text.count < length {
            text += filler
        }
        text = String(text.prefix(length))
        let footnote = index.isMultiple(of: 5)
            ? #","footnote_refs":[{"id":"note-\#(index)","offset":\#(text.unicodeScalars.count)}]"#
            : ""
        return #"""
        {"type":"paragraph","content":{"text":"\#(escaped(text))","annotations":[\#
        {"type":"scripture","start":20,"end":29,"data":{"sv":43003016,"ev":43003016}},\#
        {"type":"emphasis","start":31,"end":39,"data":{"style":"italic"}}]\#(footnote)}}
        """#
    }

    private static func heading(_ index: Int) -> String {
        #"{"type":"heading","level":2,"content":{"text":"Part \#(index)"}}"#
    }

    /// Prose to `characters`, a heading every twenty paragraphs.
    private static func proseBlocks(characters: Int) -> (blocks: [String], footnotes: [Int]) {
        var blocks: [String] = []
        var footnotes: [Int] = []
        var written = 0
        var index = 0
        while written < characters {
            if index.isMultiple(of: 20) {
                blocks.append(heading(index / 20 + 1))
            }
            let length = min(500, characters - written)
            blocks.append(paragraph(index, length: length))
            if index.isMultiple(of: 5) { footnotes.append(index) }
            written += length
            index += 1
        }
        return (blocks, footnotes)
    }

    /// A table whose first row is headers; every cell a short distinct text,
    /// since the document styles each distinct text once.
    private static func table(id: Int, columns: Int, rows: Int) -> String {
        // Typed: with GRDB visible here, an untyped closure of string literals
        // is inferred as `SQL` and joined into its debug description.
        let rowsJSON = (0..<rows).map { row -> String in
            let cells = (0..<columns).map { column -> String in
                let header = row == 0 ? #","header":true"# : ""
                let text = row == 0
                    ? "Column \(column + 1)"
                    : "T\(id) r\(row) c\(column): \(column.isMultiple(of: 3) ? "Genesis 1:\(row)" : "a value")"
                return #"{"content":{"text":"\#(text)"},"column":\#(column)\#(header)}"#
            }.joined(separator: ",")
            return #"{"cells":[\#(cells)]}"#
        }.joined(separator: ",")
        return #"{"type":"table","columnCount":\#(columns),"rows":[\#(rowsJSON)]}"#
    }

    private static func footnotesJSON(_ indices: [Int]) -> String {
        "[" + indices.map {
            #"{"id":"note-\#($0)","content":{"text":"A note on paragraph \#($0 + 1), with its source."}}"#
        }.joined(separator: ",") + "]"
    }

    private struct Fixture {
        let name: String
        let contentJSON: String
        let footnotesJSON: String
    }

    private static func fixtures() -> [Fixture] {
        let prose = proseBlocks(characters: 90_000)
        var withTable = prose.blocks
        withTable.insert(table(id: 0, columns: 24, rows: 40), at: withTable.count / 2)
        // A section of tables and little else: twenty 4-column tables of
        // twelve rows, each after a short paragraph.
        var tables: [String] = []
        for index in 0..<20 {
            tables.append(paragraph(index * 5 + 1, length: 200))
            tables.append(table(id: index + 1, columns: 4, rows: 12))
        }
        return [
            Fixture(
                name: "prose",
                contentJSON: "[" + prose.blocks.joined(separator: ",") + "]",
                footnotesJSON: footnotesJSON(prose.footnotes)
            ),
            Fixture(
                name: "prose+24x40table",
                contentJSON: "[" + withTable.joined(separator: ",") + "]",
                footnotesJSON: footnotesJSON(prose.footnotes)
            ),
            Fixture(
                name: "4col-tables",
                contentJSON: "[" + tables.joined(separator: ",") + "]",
                footnotesJSON: "[]"
            ),
        ]
    }

    // MARK: Measurement

    private struct SectionBlocks: View {
        let document: BookSectionReaderDocument
        let libraryRootURL: URL

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(document.decoded.blocks.indices, id: \.self) { index in
                    BookContentBlockView(
                        block: document.decoded.blocks[index],
                        document: document,
                        moduleID: "scale-book",
                        libraryRootURL: libraryRootURL,
                        fontSize: 16,
                        lineSpacing: 5,
                        typeface: .serif,
                        selectFootnote: { _ in },
                        presentImage: { _, _ in }
                    )
                    .id(index)
                }
            }
            .padding(.horizontal, 28)
            .frame(width: BookPaneMeasurementTests.width, alignment: .leading)
        }
    }

    @Test(.enabled(if: enabled()))
    @MainActor
    func measuresPreparingAndFirstLayingOutABookSection() throws {
        let libraryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-book-pane-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: libraryRoot) }
        let clock = ContinuousClock()

        for fixture in Self.fixtures() {
            for run in 1...max(runs, 1) {
                var document: BookSectionReaderDocument?
                let prepare = clock.measure {
                    document = BookSectionReaderDocument(
                        sectionID: "scale-section",
                        moduleID: "scale-book",
                        contentJSON: fixture.contentJSON,
                        footnotesJSON: fixture.footnotesJSON,
                        mediaJSON: nil
                    )
                }
                let prepared = try #require(document)
                // A fixture that fails to decode would time an empty pane.
                #expect(prepared.decoded.discardedBlockCount == 0 && !prepared.decoded.blocks.isEmpty,
                        "\(fixture.name) decoded whole")
                var characters = 0
                for block in prepared.decoded.blocks {
                    characters += block.content?.text.count ?? 0
                    for row in block.rows {
                        for cell in row.cells { characters += cell.content.text.count }
                    }
                }

                var size = CGSize.zero
                let hosting = NSHostingView(
                    rootView: SectionBlocks(document: prepared, libraryRootURL: libraryRoot)
                )
                let layout = clock.measure {
                    size = hosting.fittingSize
                    hosting.frame = NSRect(origin: .zero, size: size)
                    hosting.layoutSubtreeIfNeeded()
                }
                #expect(size.height > 0, "the section was laid out")

                print("""
                    SCALE bookPane section=\(fixture.name) run=\(run) \
                    blocks=\(prepared.decoded.blocks.count) characters=\(characters) \
                    footnotes=\(prepared.referencedFootnotes.count) width=\(Int(Self.width)) \
                    prepareMs=\(String(format: "%.1f", Self.milliseconds(prepare))) \
                    firstLayoutMs=\(String(format: "%.1f", Self.milliseconds(layout))) \
                    height=\(Int(size.height))
                    """)
            }
        }
    }
}
