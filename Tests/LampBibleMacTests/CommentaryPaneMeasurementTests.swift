import AppKit
import Foundation
import LampCore
import LampModuleKit
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// What the commentary pane spends building a chapter and laying it out the
/// first time, taken before it draws a unit's blocks (tables, pictures,
/// figures), so that work has a number to be held to. The book pane has its
/// own measurement (`BookPaneMeasurementTests`); this is the commentary
/// pane's.
///
/// Skipped unless `LAMP_SCALE=1`:
///
///     LAMP_SCALE=1 swift test --filter CommentaryPaneMeasurementTests
///
/// Four chapters, each one module's page of units:
///
/// - (a) `nic-2.2`: 90,000 characters of comment in 2.2 columns, shaped as
///   NIC's Galatians 2:15 group is (99 pericopes of about 950 characters
///   under four titled sections, three references each, two notes on two of
///   every three).
/// - (b) `esvsb-2.3`: the same words as 2.3 paragraph blocks, one verse
///   unit a paragraph, as ESVSB stores them, and no notes, as ESVSB has
///   none.
/// - (c) `esvsb-2.3+figures`: (b) with five figures among the units: two
///   11-column, 16-row tables with row-spanning cells (ESVSB's largest),
///   two captioned pictures and one 4-column table.
/// - (d) `esvsb-2.3+figures+24x40`: (c) with the book pane's 24-column,
///   40-row table as a bare table block in the middle.
/// - (e) `front-matter-78k`: not a chapter but one front-matter section,
///   built as the pane builds one (`CommentaryDocument.build(frontMatter:)`),
///   shaped as ESVSB's Chronicles Key Themes is: 78,000 characters in 10
///   blocks, a heading, eight paragraphs and a 6-column, 14-row comparison
///   table.
///
/// `measuresSearchingWithFrontMatter` times core's module search with and
/// without front matter on 27 volumes of it.
///
/// `measuresTheReadersNumbering` times what the pane works out beside a
/// reader numbered otherwise (M4 item 1): the chapters shown and the verse
/// map at a chapter, for Psalm 119 in the Septuagint's scheme, and the
/// mapping each reader-anchor event makes, both ways.
///
/// `measuresResolvingALink` times a commentary link resolved through the
/// library, as the pane reads one (M4 item 2), and a click on a link to a
/// note away: resolved, its page read and built (item 3).
///
/// `measuresTwoPagesAgainstOne` times the pane's read and build of the
/// original's Malachi 3, the English 3 and 4, against the English
/// Malachi 3 alone, on a scratch library.
///
/// `measuresTheFrontMatterReads` times the three library reads a section
/// opens with (its book's sections, the section, the volume's media) on a
/// scratch library holding that section among 22 top-level ones, as
/// Revelation's are.
///
/// The pane draws a 2.3 unit's prose blocks as its text, and its figures,
/// tables and pictures as the book reader's views of them, each an
/// attachment (`CommentaryBlockAttachment`). Each unit also carries core's
/// projection of its blocks as its stored copy
/// for an older reader, as a 2.3 compiler writes it, which is what the pane
/// drew of every unit before it drew blocks (the "before" numbers, taken at
/// 7aa03bd5). Each line says what it measures (`draws=`).
///
/// Each chapter is built as the pane builds one (`CommentaryDocument.build`,
/// which the app runs off the main thread), from fresh units each run, since
/// a unit keeps the references it reads. It is then shown in the pane, as
/// `clicksOverTheTextReachTheTextView` shows one, in a window that is never
/// put on screen, at 410 and 760 points wide, and laid out directly, so
/// nothing runs the run loop or waits for a frame:
///
/// - `showMs`: the text set in the pane.
/// - `viewportMs`: the first viewport laid out (`layoutViewport`).
/// - `wholeMs`: the whole text laid out (`ensureLayout` over the document).
/// - `longestFragmentMs`: the longest any one paragraph took, in a second
///   pane laid out paragraph by paragraph from the top; no slice of the
///   pane's layout ahead can be shorter than that paragraph.
/// - `attachments`, `attachmentHeight`: attachment characters in the text,
///   and the height of the paragraphs holding them.
///
/// `LAMP_SCALE_COMMENTARY_RUNS` repeats each chapter at each width (default
/// 5), and a `mean` line follows the runs. Every line of output begins
/// `SCALE commentaryPane`. Nothing asserts a timing; it asserts only that
/// each chapter decoded whole and was laid out.
///
/// The tests run one at a time: run together, each timed the others.
@Suite(.serialized)
struct CommentaryPaneMeasurementTests {
    private static func enabled() -> Bool {
        ProcessInfo.processInfo.environment["LAMP_SCALE"] == "1"
    }

    private static let widths: [CGFloat] = [410, 760]
    private static let height: CGFloat = 800
    private static let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private var runs: Int {
        ProcessInfo.processInfo.environment["LAMP_SCALE_COMMENTARY_RUNS"].flatMap(Int.init) ?? 5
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

    /// A pericope's comment: three references, each written where its
    /// annotation says, as NIC's columns mark them.
    private struct Comment {
        let text: String
        /// `{"text":…,"annotations":[…]}`, the column's and the paragraph
        /// block's content alike.
        let json: String
    }

    private static func comment(length: Int) -> Comment {
        let lead = "Paul turns to Gal. 2:16 here, "
        let middle = "and the argument runs back through Rom. 3:28 and on, "
        let filler = "for the one who is justified is justified by faith and not by works of the law. "
        var text = lead + middle
        while text.count < length - 20 {
            text += filler
        }
        text = String(text.prefix(length - 20)) + " (see Hab. 2:4)."
        func offset(of needle: String) -> (Int, Int) {
            let range = text.range(of: needle)!
            let start = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: range.lowerBound)
            return (start, start + needle.unicodeScalars.count)
        }
        let gal = offset(of: "Gal. 2:16")
        let rom = offset(of: "Rom. 3:28")
        let hab = offset(of: "Hab. 2:4")
        let json = #"""
        {"text":"\#(escaped(text))","annotations":[\#
        {"type":"scripture","start":\#(gal.0),"end":\#(gal.1),"text":"Gal. 2:16","data":{"sv":48002016,"ev":48002016}},\#
        {"type":"scripture","start":\#(rom.0),"end":\#(rom.1),"text":"Rom. 3:28","data":{"sv":45003028,"ev":45003028}},\#
        {"type":"scripture","start":\#(hab.0),"end":\#(hab.1),"text":"Hab. 2:4","data":{"sv":35002004,"ev":35002004}}]}
        """#
        return Comment(text: text, json: json)
    }

    /// Two notes, as NIC stores a pericope's: an array of labelled notes.
    private static func notes(_ index: Int) -> (text: String, json: String) {
        let first = "On the phrase in v. 16, see the discussion of the works of the law above, and the literature cited there (\(index))."
        let second = "Some manuscripts read the name the other way round; the sense is not affected."
        let json = #"""
        [{"id":"\#(index)a","label":"\#(index * 2 + 1)","content":{"text":"\#(first)"}},\#
        {"id":"\#(index)b","label":"\#(index * 2 + 2)","content":{"text":"\#(second)"}}]
        """#
        return (first + "\n\n" + second, json)
    }

    /// One cell's JSON, where its row puts it.
    private static func cell(_ column: Int, _ text: String, header: Bool = false, rowSpan: Int? = nil) -> String {
        let header = header ? #","header":true"# : ""
        let span = rowSpan.map { #","rowSpan":\#($0)"# } ?? ""
        return #"{"column":\#(column),"content":{"text":"\#(escaped(text))"}\#(header)\#(span)}"#
    }

    /// A table of `columns` and `rows`, its first row headers, as ESVSB
    /// draws its charts; with `spans`, the first column's cells each span
    /// three rows, and the two rows under each leave that column out.
    private static func table(id: Int, columns: Int, rows: Int, spans: Bool = false) -> String {
        let rowsJSON = (0..<rows).map { row -> String in
            let cells = (0..<columns).compactMap { column -> String? in
                if row == 0 { return cell(column, "Column \(column + 1)", header: true) }
                if spans, column == 0 {
                    // Rows 1, 4, 7… begin a span over three rows.
                    guard (row - 1).isMultiple(of: 3) else { return nil }
                    return cell(0, "Period \(row / 3 + 1)", rowSpan: min(3, rows - row))
                }
                let text = column.isMultiple(of: 3)
                    ? "T\(id) r\(row) c\(column): 2 Kings \(row):\(column + 1)"
                    : "T\(id) r\(row) c\(column): a value"
                return cell(column, text)
            }.joined(separator: ",")
            return #"{"cells":[\#(cells)]}"#
        }.joined(separator: ",")
        return #"{"type":"table","columnCount":\#(columns),"rows":[\#(rowsJSON)]}"#
    }

    private static func figure(id: String, role: String, title: String, caption: String?, child: String) -> String {
        let caption = caption.map { #","caption":{"text":"\#(escaped($0))"}"# } ?? ""
        return #"""
        {"type":"figure","id":"\#(id)","role":"\#(role)","title":{"text":"\#(escaped(title))"}\#(caption),"children":[\#(child)]}
        """#
    }

    private static func paragraphBlock(_ comment: Comment) -> String {
        #"{"type":"paragraph","content":\#(comment.json)}"#
    }

    /// The five figures (c) adds, each a unit of its own.
    private static func figures() -> [String] {
        [
            figure(id: "chart-1", role: "chart", title: "The Kings of Judah and Israel", caption: nil,
                   child: table(id: 1, columns: 11, rows: 16, spans: true)),
            figure(id: "map-1", role: "map", title: "Paul's Journeys", caption:
                    "Paul went up to Jerusalem by way of Syria and Cilicia, and from there to Antioch, where he opposed Cephas to his face.",
                   child: #"{"type":"image","mediaId":"map-1"}"#),
            figure(id: "chart-2", role: "chart", title: "The Chronology of Galatians", caption: nil,
                   child: table(id: 2, columns: 11, rows: 16, spans: true)),
            figure(id: "map-2", role: "map", title: "Antioch of Syria", caption:
                    "Antioch on the Orontes, the city where the disciples were first called Christians.",
                   child: #"{"type":"image","mediaId":"map-2"}"#),
            figure(id: "chart-3", role: "chart", title: "Works and Faith", caption: nil,
                   child: table(id: 3, columns: 4, rows: 12)),
        ]
    }

    /// A unit's stored body: its blocks, and the copy of them a 2.3
    /// compiler stores for an older reader, which is what the pane draws.
    private struct Body {
        let blocksJSON: String
        let commentary: String
        let commentaryJSON: String
    }

    private static func body(blocks: [String]) throws -> Body {
        let json = "[" + blocks.joined(separator: ",") + "]"
        let decoded = LampPortableBookJSON.decodeArray(json, as: LampBookContentBlock.self)
        // A fixture that fails to decode would time an empty unit.
        #expect(decoded.discardedCount == 0 && decoded.items.count == blocks.count, "the blocks decode whole")
        #expect(LampCommentaryStoredBody.drawnBlocks(blocksJSON: json) != nil, "the blocks draw")
        let projection = LampBookDrawnText.projection(of: decoded.items, figures: .asParts)
        let projected = try #require(String(data: JSONEncoder().encode(projection), encoding: .utf8))
        return Body(blocksJSON: json, commentary: projection.text, commentaryJSON: projected)
    }

    private struct Fixture {
        let name: String
        /// What the pane draws of the units: their 2.2 text, or their blocks,
        /// figures by views.
        let draws: String
        let makeUnits: () throws -> [LampCommentaryUnit]
        /// A front-matter section in place of a chapter's units.
        var makeFrontMatter: (() throws -> CommentaryFrontMatterLoad)? = nil

        /// What one run builds from, made afresh, and how many units or
        /// blocks it is.
        enum Input {
            case pages([LampCommentaryPage])
            case frontMatter(CommentaryFrontMatterLoad)
        }

        func input() throws -> (Input, Int) {
            if let makeFrontMatter {
                let load = try makeFrontMatter()
                guard case .page(let page) = load else { throw CancellationError() }
                return (.frontMatter(load), page.page.blocks.count)
            }
            let units = try makeUnits()
            return (.pages([LampCommentaryPage(units: units)]), units.count)
        }

        /// The document, built as the pane builds it.
        static func build(_ input: Input) -> CommentaryDocument? {
            switch input {
            case .pages(let pages):
                CommentaryDocument.build(title: "Galatians 2", pages: pages, style: CommentaryPaneMeasurementTests.style)
            case .frontMatter(let load):
                CommentaryDocument.build(frontMatter: load, style: CommentaryPaneMeasurementTests.style)
            }
        }
    }

    /// (e)'s section: a heading, eight paragraphs of comment and a
    /// comparison table, 78,000 characters in all.
    static func frontMatterBlocks() -> String {
        let table = table(id: 5, columns: 6, rows: 14)
        let tableText = LampBookDrawnText.projection(
            of: LampPortableBookJSON.decodeArray("[" + table + "]", as: LampBookContentBlock.self).items, figures: .asParts
        ).text.count
        let paragraphs = (0..<8).map { _ in paragraphBlock(comment(length: (78_000 - 40 - tableText) / 8)) }
        let heading = #"{"type":"heading","level":2,"content":{"text":"Key Themes of Chronicles"}}"#
        return "[" + ([heading] + paragraphs.prefix(4) + [table] + paragraphs.suffix(4)).joined(separator: ",") + "]"
    }

    static func frontMatterLoad() throws -> CommentaryFrontMatterLoad {
        let json = frontMatterBlocks()
        let blocks = LampPortableBookJSON.decodeArray(json, as: LampBookContentBlock.self)
        #expect(blocks.discardedCount == 0 && blocks.items.count == 10, "the section's blocks decode whole")
        let section = LampCommentaryFrontMatterSection(
            moduleID: "SCALE", bookNumber: 13, sectionID: "themes", parentSectionID: nil,
            title: "Key Themes", depth: 0, orderIndex: 0
        )
        let root = URL(fileURLWithPath: "/nonexistent-library")
        return .page(CommentaryFrontMatterPage(
            place: CommentaryFrontMatterPlace(moduleID: "SCALE", bookNumber: 13, sectionID: "themes"),
            contents: LampCommentaryFrontMatterContents(sections: [section]),
            page: LampCommentaryFrontMatterPage(section: section, blocks: blocks.items, blocksJSON: json),
            media: CommentaryModuleMedia(
                items: [],
                folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "SCALE", kind: .commentary, otherModulesOfKind: ["SCALE"]),
                libraryRootURL: root
            )
        ))
    }

    private static let sectionTitles = [
        "1. Justification by Faith (2:15–16)",
        "2. An Objection Answered (2:17–18)",
        "3. Dead to the Law (2:19–20)",
        "4. Grace Not Set Aside (2:21)",
    ]

    /// How many pericopes, of what length, make 90,000 characters.
    private static let pericopes = 99
    private static let commentLength = 90_000 / 99

    private static func fixtures() -> [Fixture] {
        func unit(
            _ id: String, order: Int, type: String, level: Int, parent: String? = nil, hasChildren: Bool = false,
            title: String? = nil, commentary: String? = nil, commentaryJSON: String? = nil,
            footnotes: String? = nil, footnotesJSON: String? = nil, blocksJSON: String? = nil, start: Int = 48_002_015
        ) -> LampCommentaryUnit {
            LampCommentaryUnit(
                unitID: id, moduleID: "SCALE", moduleName: "Scale", bookNumber: 48, chapterNumber: 2,
                startReference: start, endReference: type == "section" ? 48_002_021 : nil, unitType: type, level: level,
                parentID: parent, title: title, commentary: commentary, footnotes: footnotes,
                orderIndex: order, hasChildren: hasChildren,
                commentaryJSON: commentaryJSON, footnotesJSON: footnotesJSON, blocksJSON: blocksJSON
            )
        }
        /// The section a pericope sits under: a quarter of them each.
        func section(of index: Int) -> Int { min(index * sectionTitles.count / pericopes, sectionTitles.count - 1) }

        let nic: () throws -> [LampCommentaryUnit] = {
            var units: [LampCommentaryUnit] = []
            var order = 0
            for index in 0..<pericopes {
                if index == 0 || section(of: index) != section(of: index - 1) {
                    order += 1
                    units.append(unit("s\(section(of: index))", order: order, type: "section", level: 2,
                                      hasChildren: true, title: sectionTitles[section(of: index)]))
                }
                let comment = Self.comment(length: commentLength)
                let notes = index % 3 == 2 ? nil : Self.notes(index)
                order += 1
                units.append(unit("p\(index)", order: order, type: "pericope", level: 1, parent: "s\(section(of: index))",
                                  commentary: comment.text, commentaryJSON: comment.json,
                                  footnotes: notes?.text, footnotesJSON: notes?.json))
            }
            return units
        }

        /// ESVSB's shape: titled sections, and a verse unit a paragraph,
        /// each its verse; `extra` units of blocks at their places among
        /// the paragraphs.
        func esvsb(extra: [(after: Int, blocks: [String])]) -> () throws -> [LampCommentaryUnit] {
            {
                var units: [LampCommentaryUnit] = []
                var order = 0
                for index in 0..<pericopes {
                    let verse = 48_002_015 + index * 6 / pericopes
                    if index == 0 || section(of: index) != section(of: index - 1) {
                        order += 1
                        units.append(unit("s\(section(of: index))", order: order, type: "section", level: 1,
                                          hasChildren: true, title: sectionTitles[section(of: index)], start: verse))
                    }
                    let comment = Self.comment(length: commentLength)
                    order += 1
                    units.append(unit("v\(index)", order: order, type: "verse", level: 2, parent: "s\(section(of: index))",
                                      commentary: comment.text, commentaryJSON: comment.json,
                                      blocksJSON: "[" + paragraphBlock(comment) + "]", start: verse))
                    for (number, piece) in extra.enumerated() where piece.after == index {
                        let body = try Self.body(blocks: piece.blocks)
                        order += 1
                        units.append(unit("x\(number)", order: order, type: "verse", level: 2, parent: "s\(section(of: index))",
                                          commentary: body.commentary, commentaryJSON: body.commentaryJSON,
                                          blocksJSON: body.blocksJSON, start: verse))
                    }
                }
                return units
            }
        }
        let figureUnits = figures().enumerated().map { (after: ($0.offset + 1) * pericopes / 6, blocks: [$0.element]) }
        let bigTable = (after: pericopes / 2 + 3, blocks: [table(id: 9, columns: 24, rows: 40)])
        return [
            Fixture(name: "a-nic-2.2", draws: "text", makeUnits: nic),
            Fixture(name: "b-esvsb-2.3", draws: "blocks", makeUnits: esvsb(extra: [])),
            Fixture(name: "c-esvsb-2.3+figures", draws: "blocks+views", makeUnits: esvsb(extra: figureUnits)),
            Fixture(name: "d-esvsb-2.3+figures+24x40", draws: "blocks+views", makeUnits: esvsb(extra: figureUnits + [bigTable])),
            Fixture(name: "e-front-matter-78k", draws: "blocks+views", makeUnits: { [] }, makeFrontMatter: frontMatterLoad),
        ]
    }

    // MARK: Measurement

    /// The pane in a window never put on screen, at `width`.
    @MainActor
    private final class Pane {
        let window: NSWindow
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView: CommentaryScrollView
        let textView: CommentaryTextView
        let layoutManager: NSTextLayoutManager

        init(width: CGFloat) throws {
            window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: CommentaryPaneMeasurementTests.height),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let content = try #require(window.contentView)
            scrollView = CommentaryScrollView(frame: content.bounds)
            content.addSubview(scrollView)
            coordinator.attach(to: scrollView)
            textView = try #require(scrollView.documentView as? CommentaryTextView)
            layoutManager = try #require(textView.textLayoutManager)
            scrollView.tile()
            content.layoutSubtreeIfNeeded()
        }

        func close() {
            coordinator.detach()
            window.close()
        }
    }

    private struct Numbers {
        var buildMs = 0.0
        var showMs = 0.0
        var viewportMs = 0.0
        var wholeMs = 0.0
        var longestFragmentMs = 0.0
        var longestFragmentCharacters = 0
        var height = 0.0
        var attachments = 0
        var attachmentHeight = 0.0

        static func mean(_ all: [Numbers]) -> Numbers {
            let count = Double(max(all.count, 1))
            var mean = Numbers()
            mean.buildMs = all.map(\.buildMs).reduce(0, +) / count
            mean.showMs = all.map(\.showMs).reduce(0, +) / count
            mean.viewportMs = all.map(\.viewportMs).reduce(0, +) / count
            mean.wholeMs = all.map(\.wholeMs).reduce(0, +) / count
            mean.longestFragmentMs = all.map(\.longestFragmentMs).reduce(0, +) / count
            mean.longestFragmentCharacters = all.last?.longestFragmentCharacters ?? 0
            mean.height = all.map(\.height).reduce(0, +) / count
            mean.attachments = all.last?.attachments ?? 0
            mean.attachmentHeight = all.map(\.attachmentHeight).reduce(0, +) / count
            return mean
        }

        var line: String {
            func ms(_ value: Double) -> String { String(format: "%.1f", value) }
            return "buildMs=\(ms(buildMs)) showMs=\(ms(showMs)) viewportMs=\(ms(viewportMs)) wholeMs=\(ms(wholeMs)) "
                + "longestFragmentMs=\(ms(longestFragmentMs)) longestFragmentChars=\(longestFragmentCharacters) "
                + "attachments=\(attachments) attachmentHeight=\(Int(attachmentHeight)) height=\(Int(height))"
        }
    }

    @Test(.enabled(if: enabled()))
    @MainActor
    func measuresBuildingAndFirstLayingOutACommentaryChapter() throws {
        let clock = ContinuousClock()
        for fixture in Self.fixtures() {
            for width in Self.widths {
                var all: [Numbers] = []
                var unitCount = 0
                var characters = 0
                for run in 1...max(runs, 1) {
                    var numbers = Numbers()
                    // Fresh units: a unit keeps the references it has read.
                    let (input, count) = try fixture.input()
                    unitCount = count
                    var built: CommentaryDocument?
                    numbers.buildMs = Self.milliseconds(clock.measure {
                        built = Fixture.build(input)
                    })
                    let document = try #require(built)
                    characters = document.text.length
                    if fixture.makeFrontMatter == nil {
                        #expect(document.anchors.count >= Self.pericopes, "\(fixture.name) drew every unit")
                    }
                    var attachmentRanges: [NSRange] = []
                    document.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.text.length)) { value, range, _ in
                        if value != nil { attachmentRanges.append(range) }
                    }
                    numbers.attachments = attachmentRanges.count

                    // The first viewport, then the whole text.
                    let pane = try Pane(width: width)
                    numbers.showMs = Self.milliseconds(clock.measure { pane.coordinator.show(document) })
                    numbers.viewportMs = Self.milliseconds(clock.measure {
                        pane.scrollView.tile()
                        pane.window.contentView?.layoutSubtreeIfNeeded()
                        pane.layoutManager.textViewportLayoutController.layoutViewport()
                    })
                    #expect(pane.layoutManager.textViewportLayoutController.viewportRange != nil, "a viewport was laid out")
                    let layoutManager = pane.layoutManager
                    numbers.wholeMs = Self.milliseconds(clock.measure {
                        layoutManager.ensureLayout(for: layoutManager.documentRange)
                    })
                    var bottom: CGFloat = 0
                    layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.endLocation, options: [.reverse]) { fragment in
                        bottom = fragment.layoutFragmentFrame.maxY
                        return false
                    }
                    numbers.height = bottom
                    #expect(bottom > Self.height, "\(fixture.name) laid out")
                    for range in attachmentRanges {
                        guard let location = layoutManager.location(layoutManager.documentRange.location, offsetBy: range.location),
                              let fragment = layoutManager.textLayoutFragment(for: location) else { continue }
                        numbers.attachmentHeight += fragment.layoutFragmentFrame.height
                    }
                    #expect(pane.textView.textLayoutManager != nil, "still TextKit 2")
                    pane.close()

                    // Paragraph by paragraph from the top, in a pane laid out
                    // nowhere yet: what each paragraph took on its own. Of a
                    // chapter built afresh, so no block's height is already
                    // measured: the first measure of a table is the longest
                    // thing one paragraph does.
                    let fresh = try #require(Fixture.build(try fixture.input().0))
                    let second = try Pane(width: width)
                    second.coordinator.show(fresh)
                    let manager = second.layoutManager
                    var last = clock.now
                    var longest = Duration.zero
                    var longestCharacters = 0
                    manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
                        let now = clock.now
                        let took = now - last
                        if took > longest {
                            longest = took
                            longestCharacters = manager.offset(from: fragment.rangeInElement.location, to: fragment.rangeInElement.endLocation)
                        }
                        last = clock.now
                        return true
                    }
                    numbers.longestFragmentMs = Self.milliseconds(longest)
                    numbers.longestFragmentCharacters = longestCharacters
                    second.close()

                    all.append(numbers)
                    print("""
                        SCALE commentaryPane fixture=\(fixture.name) draws=\(fixture.draws) width=\(Int(width)) run=\(run) \
                        units=\(unitCount) characters=\(characters) \(numbers.line)
                        """)
                }
                print("""
                    SCALE commentaryPane fixture=\(fixture.name) draws=\(fixture.draws) width=\(Int(width)) mean=\(all.count) \
                    units=\(unitCount) characters=\(characters) \(Numbers.mean(all).line)
                    """)
            }
        }
    }
    /// The numbering's work beside a Septuagint reader: once a chapter, the
    /// chapters shown and the verse map; then each reader-anchor event,
    /// a reader verse to its row and a row back to the reader, which fire
    /// while scrolling. Psalm 119 is the Septuagint's 118 (176 verses, and
    /// a map at once), and its own 119 (the English 120); Genesis 1 is a
    /// chapter numbered alike, which the verse map walks whole both ways.
    @Test(.enabled(if: enabled()))
    func measuresTheReadersNumbering() {
        let clock = ContinuousClock()
        let septuagint = LampVersification.standard(.septuagint)
        let numbering = CommentaryReaderNumbering(versification: septuagint, titleVerses: [])
        let iterations = 200
        for (book, chapter) in [(19, 118), (19, 119), (1, 1)] {
            for run in 1...max(runs, 1) {
                var shown: [LampVersification.Chapter] = []
                var mapping: CommentaryVerseMapping?
                let chapterMs = Self.milliseconds(clock.measure {
                    for _ in 0..<iterations {
                        shown = numbering.chaptersShown(book: book, chapter: chapter)
                        mapping = numbering.verseMapping(book: book, chapter: chapter)
                    }
                }) / Double(iterations)
                let head = book * 1_000_000 + chapter * 1_000
                let verses = septuagint.verses(from: head, through: head + 999)
                let sync = CommentaryReaderSync(mapping: mapping, loaded: Set(verses))
                var rows: [Int] = []
                let toRowMs = Self.milliseconds(clock.measure {
                    for _ in 0..<iterations { rows = verses.compactMap(sync.rowVerse(forReader:)) }
                }) / Double(iterations * max(verses.count, 1))
                var back: [Int] = []
                let toReaderMs = Self.milliseconds(clock.measure {
                    for _ in 0..<iterations { back = rows.compactMap { sync.readerVerse(for: VerseAnchor(reference: $0)) } }
                }) / Double(iterations * max(rows.count, 1))
                #expect(!rows.isEmpty && !back.isEmpty, "the verses mapped")
                print(String(
                    format: "SCALE commentaryNumbering book=%d chapter=%d run=%d verses=%d shown=%@ mapped=%@ chapterMs=%.4f perEventToRowMs=%.5f perEventToReaderMs=%.5f",
                    book, chapter, run, verses.count, shown.map { "\($0.book):\($0.chapter)" }.joined(separator: ","),
                    mapping == nil ? "no" : "yes", chapterMs, toRowMs, toReaderMs
                ))
            }
        }
    }

    /// The pane's read and build of two pages against one: the original's
    /// Malachi 3, which shows the English 3 and 4 (each 40 notes of 900
    /// characters, one running from 3 into 4), against the English
    /// Malachi 3. Read through `CommentaryRead.read`, as the pane reads,
    /// and built as the pane builds (`CommentaryDocument.build`).
    @Test(.enabled(if: enabled()))
    @MainActor
    func measuresTwoPagesAgainstOne() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-two-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func verses(_ chapter: Int) -> String {
            (1...40).map { verse in
                let start = 39_000_000 + chapter * 1_000 + verse
                let end = chapter == 3 && verse == 40 ? #","ev":39004002"# : ""
                return #"{"sv":\#(start)\#(end),"commentary":{"text":"\#(Self.comment(length: 900).text)"}}"#
            }.joined(separator: ",")
        }
        let volume = #"""
        {"meta":{"schemaVersion":"2.3","id":"SCALE_Mal","type":"commentary","seriesAbbrev":"SCALE",
                 "seriesFull":"Scale Notes","title":"Scale Notes on Malachi"},
         "book":"Malachi","bookNumber":39,
         "chapters":[{"chapter":3,"verses":[\#(verses(3))]},{"chapter":4,"verses":[\#(verses(4))]}]}
        """#
        let archive = root.appendingPathComponent("SCALE_Mal.lamp")
        _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "SCALE_Mal.json", destinationURL: archive)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        _ = try await library.install(from: archive)

        let clock = ContinuousClock()
        for (name, scheme) in [("one", LampVersification.Scheme.english), ("two", .original)] {
            let numbering = CommentaryReaderNumbering(versification: .standard(scheme), titleVerses: [])
            let request = CommentaryChapterRequest.beside(book: 39, chapter: 3, moduleID: "SCALE_Mal", numbering: numbering)
            for run in 1...max(runs, 1) {
                var start = clock.now
                let read = try await CommentaryRead.read(request, moduleID: "SCALE_Mal", library: library, commentaryIDs: ["SCALE_Mal"])
                let readMs = Self.milliseconds(clock.now - start)
                start = clock.now
                let document = CommentaryDocument.build(
                    title: "Malachi 3", pages: read.pages, style: Self.style, media: read.media, reader: request.readerChapter
                )
                let buildMs = Self.milliseconds(clock.now - start)
                #expect(document.anchors.count == (name == "one" ? 40 : 80), "\(name) drew every note once")
                print(String(
                    format: "SCALE commentaryPages pages=%@ run=%d requested=%d units=%d rows=%d characters=%d readMs=%.2f buildMs=%.2f",
                    name, run, request.pages.count, read.pages.flatMap(\.units).count, document.anchors.count,
                    document.text.length, readMs, buildMs
                ))
            }
        }
    }

    /// A link resolved through the library (`CommentaryLinkReader.read` over
    /// `LampLibrary.resolveCommentaryLink`), on a scratch volume of John 1
    /// with 200 sections, each with a subsection below it: a unit by its
    /// passage alone, by its declared id, an anchor in its last block, an
    /// anchor in the row below it (read one row at a time), an anchor no
    /// row holds (every row below read), and a front-matter section's
    /// block. Run 1 is the library's first read of the module.
    @Test(.enabled(if: enabled()))
    func measuresResolvingALink() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-link-resolve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Typed: an untyped map of string literals is inferred as GRDB's SQL.
        let pericopae = (1...200).map { (index: Int) -> String in
            let verse = 43_001_000 + min(index, 51)
            let blocks = (0..<6).map { (block: Int) -> String in
                #"{"type":"paragraph","id":"p\#(index)-\#(block)","content":{"text":"\#(Self.comment(length: 300).text)"}}"#
            }.joined(separator: ",")
            return #"""
            {"id":"peri\#(index)","title":"Section \#(index)","sv":\#(verse),"ev":\#(verse),"blocks":[\#(blocks)],
             "subsections":[{"id":"sub\#(index)","title":"Below \#(index)","sv":\#(verse),"ev":\#(verse),
               "blocks":[{"type":"paragraph","id":"below\#(index)","content":{"text":"Below."}}]}]}
            """#
        }.joined(separator: ",")
        let volume = #"""
        {"meta":{"schemaVersion":"2.3","id":"SCALE_John","type":"commentary","seriesAbbrev":"SCALE",
                 "seriesFull":"Scale Notes","title":"Scale Notes on John"},
         "book":"John","bookNumber":43,
         "frontMatter":{"sections":[{"id":"intro","title":"Introduction","blocks":[
            {"type":"paragraph","id":"first","content":{"text":"First."}},
            {"type":"paragraph","id":"last","content":{"text":"Last."}}]}]},
         "chapters":[{"chapter":1,"sections":[\#(pericopae)]}]}
        """#
        let archive = root.appendingPathComponent("SCALE_John.lamp")
        _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "SCALE_John.json", destinationURL: archive)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        _ = try await library.install(from: archive)

        let links: [(String, LampApplicationLink)] = [
            ("passage", .commentaryPassage(moduleID: "SCALE_John", reference: 43_001_051, endReference: nil, suffix: nil, unit: nil, anchor: nil)),
            ("unit", .commentaryPassage(moduleID: "SCALE_John", reference: 43_001_051, endReference: nil, suffix: nil, unit: "peri200", anchor: nil)),
            ("ownBlock", .commentaryPassage(moduleID: "SCALE_John", reference: 43_001_051, endReference: nil, suffix: nil, unit: "peri200", anchor: "p200-5")),
            ("rowBelow", .commentaryPassage(moduleID: "SCALE_John", reference: 43_001_051, endReference: nil, suffix: nil, unit: "peri200", anchor: "below200")),
            ("noBlock", .commentaryPassage(moduleID: "SCALE_John", reference: 43_001_051, endReference: nil, suffix: nil, unit: "peri200", anchor: "nowhere")),
            ("frontMatter", .commentaryFrontMatter(moduleID: "SCALE_John", book: 43, sectionID: "intro", anchor: "last")),
        ]
        let clock = ContinuousClock()
        for run in 1...max(runs, 1) {
            var line = "SCALE commentaryLinkResolve run=\(run)"
            for (name, link) in links {
                let start = clock.now
                let destination = try await CommentaryLinkReader.read(link, installed: ["SCALE_John"]) {
                    try await library.resolveCommentaryLink($0)
                }
                let ms = Self.milliseconds(clock.now - start)
                #expect(destination != nil, "\(name) resolved")
                line += String(format: " %@Ms=%.2f", name, ms)
            }
            print(line)
        }
        // A click on a link to a note away (M4 item 3): resolved, its page
        // read as the pane reads one away, and built, to the note's place.
        for run in 1...max(runs, 1) {
            var start = clock.now
            let destination = try await CommentaryLinkReader.read(links[3].1, installed: ["SCALE_John"]) {
                try await library.resolveCommentaryLink($0)
            }
            let resolveMs = Self.milliseconds(clock.now - start)
            guard case .place(.note(let note))? = destination else {
                Issue.record("not a note")
                return
            }
            start = clock.now
            let read = try await CommentaryRead.read(page: note.page, library: library, commentaryIDs: ["SCALE_John"])
            let readMs = Self.milliseconds(clock.now - start)
            start = clock.now
            let document = await MainActor.run {
                CommentaryDocument.build(title: "John 1", pages: read.pages, style: Self.style, media: read.media, away: note.page)
            }
            let buildMs = Self.milliseconds(clock.now - start)
            #expect(document.location(of: .note(note)) != nil, "the note is in its page")
            print(String(
                format: "SCALE commentaryClickToShown run=%d units=%d characters=%d resolveMs=%.2f readMs=%.2f buildMs=%.2f totalMs=%.2f",
                run, read.pages.flatMap(\.units).count, document.text.length, resolveMs, readMs, buildMs, resolveMs + readMs + buildMs
            ))
        }
    }

    /// The three library reads a front-matter section opens with, on a
    /// scratch library: its book's 22 top-level sections, then (e)'s
    /// section, then the volume's media. Run 1 is the library's first read
    /// of the module.
    @Test(.enabled(if: enabled()))
    @MainActor
    func measuresTheFrontMatterReads() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-front-matter-reads-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let others = (1..<22).map { index in
            #"{"id":"s\#(index)","title":"Section \#(index)","blocks":[\#(Self.paragraphBlock(Self.comment(length: 1_200)))]}"#
        }
        let themes = #"{"id":"themes","title":"Key Themes","blocks":\#(Self.frontMatterBlocks())}"#
        let volume = #"""
        {"meta":{"schemaVersion":"2.3","id":"SCALE_1Chr","type":"commentary","seriesAbbrev":"SCALE",
                 "seriesFull":"Scale Notes","title":"Scale Notes on 1 Chronicles"},
         "book":"1 Chronicles","bookNumber":13,
         "media":[{"id":"map","type":"image","filename":"map.png","mimeType":"image/png","width":800,"height":500}],
         "frontMatter":{"sections":[\#(([themes] + others).joined(separator: ","))]},
         "chapters":[{"chapter":1,"verses":[{"sv":13001001,"commentary":{"text":"Adam, Seth, Enosh."}}]}]}
        """#
        let archive = root.appendingPathComponent("SCALE_1Chr.lamp")
        _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "SCALE_1Chr.json", destinationURL: archive)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        _ = try await library.install(from: archive)

        let clock = ContinuousClock()
        for run in 1...max(runs, 1) {
            var start = clock.now
            let sections = try await library.commentaryFrontMatterSections(moduleID: "SCALE_1Chr", bookNumber: 13)
            let sectionsMs = Self.milliseconds(clock.now - start)
            start = clock.now
            let page = try await library.commentaryFrontMatterSection(moduleID: "SCALE_1Chr", bookNumber: 13, sectionID: "themes")
            let sectionMs = Self.milliseconds(clock.now - start)
            start = clock.now
            let media = try await library.commentaryMedia(moduleID: "SCALE_1Chr", bookNumber: 13)
            let mediaMs = Self.milliseconds(clock.now - start)
            #expect(sections.count == 22 && page?.blocks.count == 10 && media.count == 1, "the reads found the section")
            print(String(
                format: "SCALE commentaryFrontMatterReads run=%d sections=%d blocks=%d blocksJSON=%d sectionsMs=%.2f sectionMs=%.2f mediaMs=%.2f totalMs=%.2f",
                run, sections.count, page?.blocks.count ?? 0, page?.blocksJSON?.utf8.count ?? 0,
                sectionsMs, sectionMs, mediaMs, sectionsMs + sectionMs + mediaMs
            ))
        }
        // The pane's way in, read through its entry: a fresh entry each run,
        // then the same book again, which reads nothing.
        for run in 1...max(runs, 1) {
            let entry = CommentaryFrontMatterEntry()
            let read: CommentaryFrontMatterEntry.Read = { moduleID, bookNumber in
                try await library.commentaryFrontMatterSections(moduleID: moduleID, bookNumber: bookNumber)
            }
            var start = clock.now
            await entry.show(moduleID: "SCALE_1Chr", bookNumber: 13, read: read)
            let entryMs = Self.milliseconds(clock.now - start)
            start = clock.now
            await entry.show(moduleID: "SCALE_1Chr", bookNumber: 13, read: read)
            let againMs = Self.milliseconds(clock.now - start)
            #expect(entry.way?.title == "Front Matter" && entry.reads == 1, "the entry read once")
            print(String(
                format: "SCALE commentaryFrontMatterEntry run=%d reads=%d entryMs=%.2f sameBookMs=%.3f",
                run, entry.reads, entryMs, againMs
            ))
        }
    }
    /// Search with and without front matter (core's 0109, which the Mac
    /// turns on): 27 volumes, one a New Testament book, each with 22
    /// front-matter sections and a chapter of ten notes, all in the words
    /// searched. Each search through the library as Search makes it: one
    /// kind (commentaries, 250) and the page of every kind (60).
    @Test(.enabled(if: enabled()))
    func measuresSearchingWithFrontMatter() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-front-matter-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        let books = ["Matthew", "Mark", "Luke", "John", "Acts", "Romans", "1 Corinthians", "2 Corinthians", "Galatians",
                     "Ephesians", "Philippians", "Colossians", "1 Thessalonians", "2 Thessalonians", "1 Timothy",
                     "2 Timothy", "Titus", "Philemon", "Hebrews", "James", "1 Peter", "2 Peter", "1 John", "2 John",
                     "3 John", "Jude", "Revelation"]
        for (index, book) in books.enumerated() {
            let number = 40 + index
            let id = "SCALE_\(number)"
            let sections = (0..<22).map { section in
                #"{"id":"s\#(section)","title":"Section \#(section)","blocks":[\#(Self.paragraphBlock(Self.comment(length: 1_200)))]}"#
            }
            let verses = (1...10).map { verse in
                #"{"sv":\#(number * 1_000_000 + 1_000 + verse),"commentary":{"text":"\#(Self.comment(length: 900).text)"}}"#
            }
            let volume = #"""
            {"meta":{"schemaVersion":"2.3","id":"\#(id)","type":"commentary","seriesAbbrev":"SCALE",
                     "seriesFull":"Scale Notes","title":"Scale Notes on \#(book)"},
             "book":"\#(book)","bookNumber":\#(number),
             "frontMatter":{"sections":[\#(sections.joined(separator: ","))]},
             "chapters":[{"chapter":1,"verses":[\#(verses.joined(separator: ","))]}]}
            """#
            let archive = root.appendingPathComponent("\(id).lamp")
            _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "\(id).json", destinationURL: archive)
            _ = try await library.install(from: archive)
        }

        let clock = ContinuousClock()
        for words in ["justified", "faith law"] {
            for includes in [false, true] {
                var kindMs: [Double] = []
                var pageMs: [Double] = []
                var kindHits = 0
                var frontMatterHits = 0
                for _ in 1...max(runs, 1) {
                    var start = clock.now
                    let hits = try await library.searchModules(
                        query: words, kinds: [.commentary], includesCommentaryFrontMatter: includes, limit: 250
                    )
                    kindMs.append(Self.milliseconds(clock.now - start))
                    kindHits = hits.count
                    frontMatterHits = hits.filter { CommentaryFrontMatterPlace(searchHit: $0) != nil }.count
                    start = clock.now
                    _ = try await library.searchModulesByKind(query: words, includesCommentaryFrontMatter: includes, limit: 60)
                    pageMs.append(Self.milliseconds(clock.now - start))
                }
                #expect(includes ? frontMatterHits > 0 : frontMatterHits == 0, "front matter found only when asked for")
                func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
                print(String(
                    format: "SCALE commentaryFrontMatterSearch words=\"%@\" frontMatter=%@ runs=%d kindHits=%d frontMatterHits=%d kindMs=%.2f (first %.2f) pageMs=%.2f (first %.2f)",
                    words, includes ? "on" : "off", kindMs.count, kindHits, frontMatterHits,
                    mean(kindMs), kindMs.first ?? 0, mean(pageMs), pageMs.first ?? 0
                ))
            }
        }
    }
}
