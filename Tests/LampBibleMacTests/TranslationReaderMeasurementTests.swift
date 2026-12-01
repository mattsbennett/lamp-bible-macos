import AppKit
import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// What the translation reader spends reading a chapter's apparatus and
/// laying out its verses the first time. The translation reader's; the book
/// pane's is `BookPaneMeasurementTests`, the commentary pane's
/// `CommentaryPaneMeasurementTests`.
///
/// Skipped unless `LAMP_SCALE=1`:
///
///     LAMP_SCALE=1 swift test --filter TranslationReaderMeasurementTests
///
/// A made-up chapter of 176 verses, Psalm 119's length, with a translator's
/// note on every verse, compiled and installed into a temporary library.
/// Two versions of it: `prose`, verses with no poetry, and `lines`, each
/// verse poetry of two lines (its second at indent 2), its note marked at
/// the second line's start.
///
/// - `apparatus`: the chapter's notes read as the reader read them before
///   record 0090's reader work, `verseStudyData` once for each verse with
///   notes, against one `chapterApparatus` read.
/// - `rows`: each verse's text built as the reader draws a verse on its own
///   (Verse per Line), its number and its notes' numerals, and the verses
///   hosted as `ReaderSelectableText` rows in a `VStack` 760 points wide.
///   The layout is asked for directly — `fittingSize`, then
///   `layoutSubtreeIfNeeded` — so nothing here runs the run loop. One
///   layout a process, of one fixture: in one process every layout after
///   the first took about 35 ms longer than the one before, whatever the
///   width or the reader's height cache, so a second fixture or run there
///   measures what the first left behind. Repeat the invocation instead:
///
///       for i in 1 2 3 4 5; do for f in prose lines; do
///         LAMP_SCALE=1 LAMP_SCALE_READER_FIXTURE=$f swift test \
///           --filter TranslationReaderMeasurementTests/measuresFirst
///       done; done
///
/// `LAMP_SCALE_READER_FIXTURE` is `prose` (the default) or `lines`;
/// `LAMP_SCALE_READER_RUNS` repeats the apparatus reads (default 5). Every
/// line of output begins `SCALE translationReader`. Nothing asserts a
/// timing.
///
/// The tests run one at a time: run together, each timed the others.
@Suite(.serialized)
struct TranslationReaderMeasurementTests {
    private static func enabled() -> Bool {
        ProcessInfo.processInfo.environment["LAMP_SCALE"] == "1"
    }

    private static let width: CGFloat = 760
    private static let verseCount = 176
    private static let fontSize: CGFloat = 17

    private var runs: Int {
        ProcessInfo.processInfo.environment["LAMP_SCALE_READER_RUNS"].flatMap(Int.init) ?? 5
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000
            + Double(duration.components.attoseconds) / 1e15
    }

    // MARK: Fixture

    /// A verse of two halves, which `lines` breaks at the second.
    private static let firstHalf = "Blessed are those whose way is blameless in the sight of the LORD, "
    private static let secondHalf = "who walk in the law and keep his testimonies with their whole heart."

    private static func source(lines: Bool) -> String {
        let secondLine = firstHalf.unicodeScalars.count
        let verses = (1...verseCount).map { number -> String in
            let poetry = lines
                ? #","poetry":{"indent":1,"lines":[{"offset":0,"indent":1},{"offset":\#(secondLine),"indent":2}]}"#
                : ""
            return #"""
                {"v":\#(number),"ref":\#(19_119_000 + number),\#
                "content":{"text":"\#(firstHalf + secondHalf)","footnote_refs":[{"id":"n\#(number)","offset":\#(secondLine)}]},\#
                "footnotes":[{"id":"n\#(number)","content":"Or the path, as in verse \#(number)."}]\#(poetry)}
                """#
        }.joined(separator: ",")
        return #"""
            {"meta":{"schemaVersion":"1.0","id":"SCALE","type":"translation","name":"Scale","abbreviation":"SCL","language":"en"},
             "books":[{"id":"Ps","name":"Psalms","number":19,"testament":"OT",
               "chapters":[{"chapter":119,"verses":[\#(verses)]}]}]}
            """#
    }

    private struct Installed {
        let root: URL
        let library: LampLibrary
        let chapter: LampChapter
    }

    private static func install(lines: Bool) async throws -> Installed {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-translation-reader-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = root.appendingPathComponent("SCALE.lamp")
        _ = try LampModuleCompiler().compile(
            data: Data(source(lines: lines).utf8), sourceFilename: "SCALE.json", destinationURL: archive
        )
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        _ = try await library.install(from: archive)
        let chapter = try await library.chapter(moduleID: "SCALE", bookNumber: 19, chapterNumber: 119)
        return Installed(root: root, library: library, chapter: chapter)
    }

    // MARK: Reading the apparatus

    @Test(.enabled(if: enabled()))
    func measuresReadingAChaptersApparatus() async throws {
        let installed = try await Self.install(lines: false)
        defer { try? FileManager.default.removeItem(at: installed.root) }
        let clock = ContinuousClock()
        #expect(installed.chapter.verses.count == Self.verseCount)

        for run in 1...max(runs, 1) {
            var perVerse = 0
            let perVerseTime = try await clock.measure {
                for verse in installed.chapter.verses where verse.hasFootnotes {
                    if let data = try await installed.library.verseStudyData(moduleID: "SCALE", reference: verse.id),
                       !data.footnotes.isEmpty {
                        perVerse += 1
                    }
                }
            }
            var chapter: [Int: LampVerseApparatus] = [:]
            let chapterTime = try await clock.measure {
                chapter = try await ReaderApparatusLoader.apparatus(
                    in: [ReaderApparatusLoader.Chapter(book: 19, number: 119)],
                    translationID: "SCALE", library: installed.library
                )
            }
            #expect(perVerse == Self.verseCount && chapter.count == Self.verseCount, "every verse's note read")
            print("""
                SCALE translationReader apparatus run=\(run) verses=\(Self.verseCount) \
                verseStudyDataMs=\(String(format: "%.2f", Self.milliseconds(perVerseTime))) \
                chapterApparatusMs=\(String(format: "%.2f", Self.milliseconds(chapterTime)))
                """)
        }
    }

    // MARK: Laying out the rows

    /// Each verse as the reader draws it on its own row.
    private static func rows(
        for chapter: LampChapter, apparatus: [Int: LampVerseApparatus]
    ) -> [NSAttributedString] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "New York", size: fontSize) ?? NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        var marker = body
        marker[.font] = NSFont.monospacedDigitSystemFont(ofSize: max(fontSize * 0.64, 11), weight: .bold)
        marker[.foregroundColor] = NSColor.linkColor
        marker[.baselineOffset] = max(fontSize * 0.32, 5)
        marker[ReaderTextMarks.apparatus] = true
        return chapter.verses.map { verse in
            let text = NSMutableAttributedString(string: verse.text, attributes: body)
            text.addAttribute(ReaderTextMarks.verse, value: NSNumber(value: verse.id), range: NSRange(location: 0, length: text.length))
            text.addAttribute(ReaderHighlightMarks.offset, value: NSNumber(value: 0), range: NSRange(location: 0, length: text.length))
            let offsets = LampVerseOffsets(verse.text)
            let marks = ReaderFootnoteNumbering.marks(of: apparatus[verse.id], taggedBy: verse.annotations, in: offsets)
            let insertions = LampReaderFootnoteMarks.insertions(
                in: offsets, fromCharacter: 0, toCharacter: offsets.characterCount, markedAt: marks.map(\.offset)
            )
            LampReaderFootnoteMarks.insert(insertions, into: text) { insertion, _ in
                NSAttributedString(string: String(insertion.index + 1), attributes: marker)
            }
            var number = marker
            number[.foregroundColor] = NSColor.secondaryLabelColor
            let result = NSMutableAttributedString(string: "\(verse.number) ", attributes: number)
            result.append(text)
            return result
        }
    }

    private struct Rows: View {
        let texts: [NSAttributedString]
        let indent: CGFloat
        let width: CGFloat

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(texts.indices, id: \.self) { index in
                    ReaderSelectableText(attributedText: texts[index], indent: indent, openLink: { _ in })
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, indent)
                        .padding(.horizontal, ReaderTextInset.horizontal)
                        .padding(.vertical, 3)
                }
            }
            .frame(width: width, alignment: .leading)
        }
    }

    @Test(.enabled(if: enabled()))
    @MainActor
    func measuresFirstLayingOutAChaptersRows() async throws {
        let lines = ProcessInfo.processInfo.environment["LAMP_SCALE_READER_FIXTURE"] == "lines"
        let installed = try await Self.install(lines: lines)
        defer { try? FileManager.default.removeItem(at: installed.root) }
        let apparatus = try await ReaderApparatusLoader.apparatus(
            in: [ReaderApparatusLoader.Chapter(book: 19, number: 119)], translationID: "SCALE", library: installed.library
        )
        let clock = ContinuousClock()
        do {
            var texts: [NSAttributedString] = []
            let build = clock.measure {
                texts = Self.rows(for: installed.chapter, apparatus: apparatus)
            }
            // As the reader sets a whole verse of poetry in: by its indent.
            let indent = CGFloat(max(installed.chapter.verses.first?.poetry?.indent ?? 0, 0)) * 22
            var size = CGSize.zero
            let width = Self.width
            let hosting = NSHostingView(rootView: Rows(texts: texts, indent: indent, width: width))
            let layout = clock.measure {
                size = hosting.fittingSize
                hosting.frame = NSRect(origin: .zero, size: size)
                hosting.layoutSubtreeIfNeeded()
            }
            #expect(size.height > 0, "the rows were laid out")
            print("""
                SCALE translationReader rows fixture=\(lines ? "lines" : "prose") \
                verses=\(texts.count) width=\(Int(Self.width)) \
                buildMs=\(String(format: "%.2f", Self.milliseconds(build))) \
                firstLayoutMs=\(String(format: "%.1f", Self.milliseconds(layout))) \
                height=\(Int(size.height))
                """)
        }
    }
}
