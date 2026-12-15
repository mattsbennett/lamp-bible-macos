import AppKit
import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The commentary pane beside a reader numbered otherwise than English
/// (M4 item 1, core's 0097): it reads the English chapters the reader's
/// chapter covers, draws them as one document, and syncs verses across the
/// two numberings.
@MainActor
struct CommentaryNumberingTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)
    private static let long = String(repeating: "The psalmist pleads for mercy and a clean heart. ", count: 120)

    private static func numbering(_ scheme: LampVersification.Scheme, titles: Set<Int> = []) -> CommentaryReaderNumbering {
        CommentaryReaderNumbering(versification: .standard(scheme), titleVerses: titles)
    }

    private static func chapters(_ pairs: [(Int, Int)]) -> [LampVersification.Chapter] {
        pairs.map { LampVersification.Chapter(book: $0.0, chapter: $0.1) }
    }

    // MARK: The chapters shown

    @Test func theChaptersShownAreTheEnglishOnesTheReadersChapterCovers() {
        let lxx = Self.numbering(.septuagint)
        #expect(lxx.chaptersShown(book: 19, chapter: 50) == Self.chapters([(19, 51)]))
        #expect(Self.numbering(.original).chaptersShown(book: 39, chapter: 3) == Self.chapters([(39, 3), (39, 4)]))
        // The Septuagint numbers Nehemiah as Ezra 11–23.
        #expect(lxx.chaptersShown(book: 15, chapter: 13) == Self.chapters([(16, 3), (16, 4)]))
        // In no English psalm.
        #expect(lxx.chaptersShown(book: 19, chapter: 151) == [])
        // An English reader's own chapter.
        #expect(Self.numbering(.english).chaptersShown(book: 19, chapter: 50) == Self.chapters([(19, 50)]))
    }

    /// An English reader's request is what it always was: its own book and
    /// chapter, nothing covered, read without earlier passages.
    @Test func anEnglishReadersRequestIsTodays() {
        let english = CommentaryChapterRequest.beside(book: 45, chapter: 8, moduleID: "NIC", numbering: Self.numbering(.english))
        #expect(english == CommentaryChapterRequest(bookNumber: 45, chapterNumber: 8, moduleID: "NIC"))
        #expect(english.pages == Self.chapters([(45, 8)]))
        #expect(!english.includesEarlierPassages)
        #expect(english.readerChapter == nil)
        // A Septuagint reader at Genesis 35, which lacks 35:21, still reads
        // its own chapter, but syncs by the map.
        let genesis = CommentaryChapterRequest.beside(book: 1, chapter: 35, moduleID: "NIC", numbering: Self.numbering(.septuagint))
        #expect(genesis == CommentaryChapterRequest(bookNumber: 1, chapterNumber: 35, moduleID: "NIC"))
        #expect(Self.numbering(.septuagint).verseMapping(book: 1, chapter: 35) != nil)
        #expect(Self.numbering(.english).verseMapping(book: 1, chapter: 35) == nil)

        // While the numbering is read, nothing is: never the raw Psalm 50.
        let waiting = CommentaryChapterRequest.beside(book: 19, chapter: 50, moduleID: "NIC", numbering: nil)
        #expect(waiting.awaitsNumbering)
        #expect(waiting.pages.isEmpty)
        let lxx = CommentaryChapterRequest.beside(book: 19, chapter: 50, moduleID: "NIC", numbering: Self.numbering(.septuagint))
        #expect(lxx.pages == Self.chapters([(19, 51)]))
        #expect(lxx.includesEarlierPassages)
        #expect(lxx.readerChapter == LampVersification.Chapter(book: 19, chapter: 50))
        #expect(lxx != CommentaryChapterRequest(bookNumber: 19, chapterNumber: 50, moduleID: "NIC"))
        let ezra = CommentaryChapterRequest.beside(book: 15, chapter: 13, moduleID: "NIC", numbering: Self.numbering(.septuagint))
        #expect(ezra.books == [16])
    }

    // MARK: The document

    private func unit(
        _ id: String, book: Int = 19, chapter: Int, start: Int, end: Int? = nil, order: Int, text: String? = nil
    ) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: book, chapterNumber: chapter,
            startReference: start, endReference: end, unitType: "verse", level: 2,
            commentary: text ?? Self.long, orderIndex: order
        )
    }

    /// An English reader's document key is today's: nothing names a reader.
    @Test func anEnglishReadersDocumentKeyIsTodays() {
        let pages = [LampCommentaryPage(units: [unit("a", chapter: 50, start: 19_050_001, order: 1)])]
        let document = CommentaryDocument.build(title: "Psalms 50", pages: pages, style: style)
        #expect(document.key == CommentaryDocument.Key(
            title: "Psalms 50", unitIDs: ["NIC:a"], content: CommentaryDocument.contentFingerprint(of: pages), style: style
        ))
        let covered = CommentaryDocument.build(
            title: "Psalms 50", pages: pages, style: style, reader: LampVersification.Chapter(book: 19, chapter: 50)
        )
        #expect(covered.key != document.key, "a covered chapter's document is another")
    }

    /// A unit read on two pages, its own chapter's and the next's as a
    /// passage running into it, is drawn once, under one outline.
    @Test func aUnitOnTwoPagesIsDrawnOnce() {
        let across = unit("across", book: 39, chapter: 3, start: 39_003_018, end: 39_004_002, order: 2, text: "Across the chapters.")
        let pages = [
            LampCommentaryPage(units: [unit("three", book: 39, chapter: 3, start: 39_003_001, order: 1, text: "Chapter three."), across]),
            LampCommentaryPage(units: [across, unit("four", book: 39, chapter: 4, start: 39_004_004, order: 3, text: "Chapter four.")]),
        ]
        let document = CommentaryDocument.build(
            title: "Malachi 3", pages: pages, style: style, reader: LampVersification.Chapter(book: 39, chapter: 3)
        )
        let string = document.text.string
        #expect(string.components(separatedBy: "Across the chapters.").count == 2, "drawn once")
        #expect(string.contains("Chapter three.") && string.contains("Chapter four."))
        #expect(document.anchors.map(\.reference) == [39_003_001, 39_003_018, 39_004_004])
    }

    // MARK: Verse sync

    private static func loaded(_ numbering: LampVersification, _ first: Int, _ last: Int) -> (Int) -> Bool {
        let verses = Set(numbering.verses(from: first, through: last))
        return { verses.contains($0) }
    }

    /// 0097's three cases, and the rest the phone's Codex found: a row goes
    /// to the first counterpart, in its passage's order, of any of its
    /// verses that the reader has loaded; else nowhere.
    @Test func aRowTakesTheReaderToItsFirstLoadedCounterpart() throws {
        let russianScheme = LampVersification.standard(.russianOrthodox)
        let isaiah = try #require(CommentaryReaderNumbering(versification: russianScheme, titleVerses: []).verseMapping(book: 23, chapter: 64))
        // The English Isaiah 63:19 is the Russian 63:19 and 64:1.
        #expect(isaiah.readerVerse(forRow: 23_063_019, loaded: Self.loaded(russianScheme, 23_064_000, 23_064_999)) == 23_064_001)

        let septuagint = LampVersification.standard(.septuagint)
        let lxx = Self.numbering(.septuagint)
        let joel = try #require(lxx.verseMapping(book: 29, chapter: 3))
        let joel3 = Self.loaded(septuagint, 29_003_000, 29_003_999)
        #expect(joel.readerVerse(forRow: 29_002_018, through: 29_002_032, loaded: joel3) == 29_003_001, "a note starting before the chapter")
        #expect(joel.readerVerse(forRow: 29_002_018, loaded: joel3) == nil)

        let doxology = LampVersification.standard(.english).departing(by: ["ROM 14:24-26 = ROM 16:25-27"])
        let web = CommentaryReaderNumbering(versification: doxology, titleVerses: [])
        #expect(web.chaptersShown(book: 45, chapter: 14) == Self.chapters([(45, 14), (45, 16)]))
        let romans = try #require(web.verseMapping(book: 45, chapter: 14))
        let reading = Self.loaded(doxology, 45_014_001, 45_014_023)
        #expect(romans.readerVerse(forRow: 45_016_025, loaded: reading) == nil, "Romans 16:25 not loaded")
        #expect(romans.readerVerse(forRow: 45_014_005, loaded: reading) == 45_014_005)

        // A title kept as a row, left out of a reading, stays left out.
        let orthodox = LampVersification.standard(.russianOrthodox)
        func psalm115(_ verse: Int) -> Bool { verse >= 19_115_001 && verse <= 19_115_009 }
        let headingOnly = try #require(CommentaryReaderNumbering(versification: orthodox, titleVerses: []).verseMapping(book: 19, chapter: 115))
        #expect(headingOnly.readerVerse(forRow: 19_116_010, loaded: psalm115) == 19_115_001)
        let keepsTitle = try #require(
            CommentaryReaderNumbering(versification: orthodox, titleVerses: [19_115_000]).verseMapping(book: 19, chapter: 115)
        )
        #expect(keepsTitle.readerVerse(forRow: 19_116_010, loaded: psalm115) == nil)

        // The reader's side: a Septuagint verse is followed at its English
        // counterpart; one with none follows nothing.
        let psalm = CommentaryReaderSync(mapping: lxx.verseMapping(book: 19, chapter: 50), loaded: [])
        #expect(psalm.rowVerse(forReader: 19_050_003) == septuagint.counterparts(of: 19_050_003, in: .standard(.english)).first)
        #expect(psalm.rowVerse(forReader: 19_050_003).map { $0 / 1_000 } == 19_051)
        // English: the same ids both ways.
        let english = CommentaryReaderSync(mapping: nil, loaded: [])
        #expect(english.rowVerse(forReader: 19_050_003) == 19_050_003)
        #expect(english.readerVerse(for: VerseAnchor(reference: 19_050_003, endReference: 19_050_005)) == 19_050_003)
    }

    // MARK: The pane beside a Septuagint reader

    /// The pane in a window never put on screen.
    @MainActor
    private final class Pane {
        let window: NSWindow
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView: CommentaryScrollView
        private let temporary = TemporaryDefaults("CommentaryNumberingTests-")
        let scrollLink: ReaderScrollLink
        let state = StudyPaneState()

        init() throws {
            window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 410, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
            window.contentView?.addSubview(scrollView)
            scrollLink = ReaderScrollLink(defaults: temporary.defaults)
            scrollLink.isLinked = true
            coordinator.attach(to: scrollView)
            coordinator.scrollLink = scrollLink
            coordinator.pane = state
        }

        func show(_ document: CommentaryDocument) {
            coordinator.show(document)
            scrollView.tile()
            window.contentView?.layoutSubtreeIfNeeded()
        }

        var top: CGFloat { scrollView.contentView.bounds.minY }

        /// The text at the top edge, from its start.
        func topOffset() throws -> Int {
            let textView = try #require(scrollView.documentView as? NSTextView)
            let layoutManager = try #require(textView.textLayoutManager)
            let y = top - textView.textContainerOrigin.y + 10
            let fragment = try #require(layoutManager.textLayoutFragment(for: CGPoint(x: 1, y: y)))
            return layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        }

        /// A person's wheel, then the view moved as it would move it.
        func scroll(to y: CGFloat) throws {
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
            scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        func close() {
            defer { temporary.remove() }
            coordinator.detach()
            window.close()
        }
    }

    /// Beside the Septuagint's Psalm 50, the pane shows the English
    /// Psalm 51. The reader's verses are followed at their English
    /// counterparts, and what the pane reports is always a verse the reader
    /// has, never a raw English id. Hosted: the coordinator, not the
    /// SwiftUI view that hands it the sync.
    @Test func aPaneBesideASeptuagintReaderReportsItsVerses() throws {
        let septuagint = LampVersification.standard(.septuagint)
        let english = LampVersification.standard(.english)
        let rows = [19_051_001, 19_051_007, 19_051_014]
        let document = CommentaryDocument.build(
            title: "Psalms 50",
            pages: [LampCommentaryPage(units: rows.enumerated().map { index, verse in
                unit("r\(verse % 1_000)", chapter: 51, start: verse, order: index + 1)
            })],
            style: style, reader: LampVersification.Chapter(book: 19, chapter: 50)
        )
        let verses = Set(septuagint.verses(from: 19_050_000, through: 19_050_999))
        let sync = CommentaryReaderSync(mapping: Self.numbering(.septuagint).verseMapping(book: 19, chapter: 50), loaded: verses)
        #expect(sync.mapping != nil)
        func reader(_ english: Int) throws -> Int {
            try #require(sync.readerVerse(for: VerseAnchor(reference: english)))
        }
        let atSeven = try #require(document.target(for: 19_051_007).flatMap(document.location(of:)))
        let atFourteen = try #require(document.target(for: 19_051_014).flatMap(document.location(of:)))
        // The Septuagint's verse that is the English 51:7.
        let seven = try reader(19_051_007)
        #expect(septuagint.counterparts(of: seven, in: english) == [19_051_007])

        let pane = try Pane()
        defer { pane.close() }
        pane.coordinator.readerSync = sync
        var sent: [Int] = []
        let watch = pane.scrollLink.toolAnchors.sink { sent.append($0) }
        defer { watch.cancel() }

        // Opened where the reader is: its 51:7, by the map.
        pane.scrollLink.readerDidScroll(to: seven)
        pane.coordinator.follow(nil)
        pane.show(document)
        #expect(try pane.topOffset() == atSeven)

        // The reader moves on to the verse that is 51:14.
        let fourteen = try reader(19_051_014)
        pane.scrollLink.readerAnchors.send(fourteen)
        #expect(try pane.topOffset() == atFourteen)

        // A person scrolls the pane up to the 51:7 row: it reports the
        // reader's verse for it.
        let textView = try #require(pane.scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let location = try #require(layoutManager.location(layoutManager.documentRange.location, offsetBy: atSeven))
        layoutManager.ensureLayout(for: NSTextRange(location: location))
        let fragment = try #require(layoutManager.textLayoutFragment(for: location))
        try pane.scroll(to: fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y + 20)
        #expect(sent.contains(seven), "the row reported in the reader's numbering")
        #expect(!sent.isEmpty && sent.allSatisfy(verses.contains), "only verses the reader has: \(sent)")
        #expect(!sent.contains { $0 / 1_000 == 19_051 }, "never a raw English id")
    }

    /// A verse chosen beside the Septuagint's Psalm 50, which brought the
    /// pane back from front matter, is landed on by the English Psalm 51's
    /// document drawn for that reader chapter: the landing is asked by the
    /// reader's chapter (`Key.reader`), not by the rows', which are 51's.
    @Test func aLandingBesideASeptuagintReaderIsTakenByItsReadersChapter() throws {
        let septuagint = LampVersification.standard(.septuagint)
        let rows = [19_051_001, 19_051_007, 19_051_014]
        let document = CommentaryDocument.build(
            title: "Psalms 50",
            pages: [LampCommentaryPage(units: rows.enumerated().map { index, verse in
                unit("r\(verse % 1_000)", chapter: 51, start: verse, order: index + 1)
            })],
            style: style, reader: LampVersification.Chapter(book: 19, chapter: 50)
        )
        let sync = CommentaryReaderSync(
            mapping: Self.numbering(.septuagint).verseMapping(book: 19, chapter: 50),
            loaded: Set(septuagint.verses(from: 19_050_000, through: 19_050_999))
        )
        let seven = try #require(sync.readerVerse(for: VerseAnchor(reference: 19_051_007)))
        let fourteen = try #require(sync.readerVerse(for: VerseAnchor(reference: 19_051_014)))
        let atFourteen = try #require(document.target(for: 19_051_014).flatMap(document.location(of:)))

        let pane = try Pane()
        defer { pane.close() }
        pane.coordinator.readerSync = sync
        pane.scrollLink.readerDidScroll(to: seven)
        pane.state.showCommentary(CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 19, sectionID: "intro"))
        #expect(pane.state.returnToReader(because: .verseChosen(fourteen), installedCommentaryIDs: ["NIC"]))
        pane.coordinator.follow(nil)
        pane.show(document)
        #expect(try pane.topOffset() == atFourteen, "landed on the verse chosen, not the reader's top edge")
        #expect(pane.state.takeCommentaryLanding(inChapterOf: 19_050_001) == nil, "taken")
    }

    // MARK: Codex, round 1

    private func document(_ title: String, book: Int, chapter: Int, rows: [Int], reader: LampVersification.Chapter? = nil) -> CommentaryDocument {
        CommentaryDocument.build(
            title: title,
            pages: [LampCommentaryPage(units: rows.enumerated().map { index, verse in
                unit("r\(verse % 1_000)", book: book, chapter: chapter, start: verse, order: index + 1)
            })],
            style: style, reader: reader
        )
    }

    /// An English reader switched to the Septuagint at Exodus 8, the same
    /// commentary document up: the reader's place, reported before the
    /// numbering was read, is placed again by the map once it is.
    @Test func aSyncArrivingForTheSameDocumentPlacesThePaneAgain() throws {
        let septuagint = LampVersification.standard(.septuagint)
        let sync = CommentaryReaderSync(
            mapping: Self.numbering(.septuagint).verseMapping(book: 2, chapter: 8),
            loaded: Set(septuagint.verses(from: 2_008_000, through: 2_008_999)), source: "LXX|2|8"
        )
        #expect(sync.rowVerses(forReader: 2_008_001).contains(2_008_005), "the Septuagint's 8:1 is the English 8:5")
        let document = document("Exodus 8", book: 2, chapter: 8, rows: [2_008_001, 2_008_005, 2_008_015])
        let atOne = try #require(document.target(for: 2_008_001).flatMap(document.location(of:)))
        let atFive = try #require(document.target(for: 2_008_005).flatMap(document.location(of:)))

        let pane = try Pane()
        defer { pane.close() }
        pane.scrollLink.readerDidScroll(to: 2_008_001)
        pane.coordinator.follow(nil)
        pane.show(document)
        #expect(try pane.topOffset() == atOne, "by raw ids before the map")
        #expect(pane.coordinator.update(readerSync: sync))
        pane.coordinator.readerSyncDidChange()
        #expect(try pane.topOffset() == atFive, "placed again by the map")
        #expect(!pane.coordinator.update(readerSync: sync), "the same sync is no change")
    }

    /// A plan reading of the Septuagint's Psalm 50:10–15 shows only those
    /// verses: a note on the English 51:5–12 goes to 50:10, the first
    /// counterpart shown, not 50:7, which the reading leaves out.
    @Test func aPlanReadingsVersesAreTheOnesLoaded() throws {
        let workspace = ReaderWorkspace()
        workspace.selectPassage(translationID: "LXX", bookNumber: 19, chapterNumber: 50)
        let verses = (10...15).map { LampVerse(id: 19_050_000 + $0, number: $0, text: "", beginsParagraph: false) }
        workspace.planReadingChapters = [LampChapter(
            translationID: "LXX",
            book: LampTranslationBook(id: 19, osisID: "Ps", name: "Psalms", testament: "OT", chapterCount: 151),
            number: 50, verses: verses, headings: []
        )]
        workspace.loadedPlanReadingRequest = PlanReadingChapterRequest(
            translationID: "LXX", readingID: 1, startReference: 19_050_010, endReference: 19_050_015
        )
        #expect(workspace.displayedVerseIDs == verses.map(\.id))
        let sync = CommentaryReaderSync(
            mapping: Self.numbering(.septuagint).verseMapping(book: 19, chapter: 50), loaded: Set(workspace.displayedVerseIDs)
        )
        #expect(sync.readerVerse(for: VerseAnchor(reference: 19_051_005, endReference: 19_051_012)) == 19_050_010)
        // Another translation's reading is not this reader's.
        workspace.loadedPlanReadingRequest = PlanReadingChapterRequest(
            translationID: "KJV", readingID: 1, startReference: 19_050_010, endReference: 19_050_015
        )
        #expect(workspace.displayedVerseIDs.isEmpty)
    }

    /// The Vulgate's Isaiah 9:20 is the English 9:20 and 9:21: with notes on
    /// 9:19 and 9:21 and none covering 9:20, the pane shows 9:21's.
    @Test func everyCounterpartIsTriedBeforeTheRowBefore() throws {
        let vulgate = LampVersification.standard(.vulgate)
        let sync = CommentaryReaderSync(
            mapping: Self.numbering(.vulgate).verseMapping(book: 23, chapter: 9),
            loaded: Set(vulgate.verses(from: 23_009_000, through: 23_009_999))
        )
        #expect(sync.rowVerses(forReader: 23_009_020) == [23_009_020, 23_009_021])
        let document = document("Isaiah 9", book: 23, chapter: 9, rows: [23_009_001, 23_009_019, 23_009_021])
        let atTwentyOne = try #require(document.target(for: 23_009_021).flatMap(document.location(of:)))
        #expect(document.target(forAny: [23_009_020, 23_009_021]) == document.target(for: 23_009_021))

        let pane = try Pane()
        defer { pane.close() }
        _ = pane.coordinator.update(readerSync: sync)
        pane.coordinator.follow(nil)
        pane.show(document)
        pane.scrollLink.readerAnchors.send(23_009_020)
        #expect(try pane.topOffset() == atTwentyOne)
    }

    /// The front-matter entry is the mapped book's where the chapters shown
    /// are in one book: the Septuagint's Ezra 13 offers Nehemiah's.
    @Test func theEntryIsTheMappedBooks() {
        func entry(_ scheme: LampVersification.Scheme, _ book: Int, _ chapter: Int) -> Int? {
            CommentaryChapterRequest.beside(book: book, chapter: chapter, moduleID: "NIC", numbering: Self.numbering(scheme)).entryBook
        }
        #expect(entry(.septuagint, 15, 13) == 16)
        #expect(entry(.septuagint, 19, 50) == 19)
        #expect(entry(.english, 15, 10) == nil, "the reader's own book")
        #expect(entry(.septuagint, 19, 151) == nil, "no chapter shown")
    }

    // MARK: Reading

    /// The pane's read on a scratch library: an English reader's chapter is
    /// its own page, as `commentaryPages` always gave it; a Septuagint
    /// reader at Psalm 50 reads the English 51; the original's Malachi 3
    /// reads 3 and 4 with the passage running between them.
    @Test func theReadIsByTheChaptersShown() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-commentary-numbering-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        for (id, book, name, chapters) in [
            ("SCALE_Ps", 19, "Psalms", #"""
             [{"chapter":50,"verses":[{"sv":19050001,"commentary":{"text":"English fifty."}}]},
              {"chapter":51,"verses":[{"sv":19051001,"commentary":{"text":"English fifty-one."}}]}]
             """#),
            ("SCALE_Mal", 39, "Malachi", #"""
             [{"chapter":3,"verses":[{"sv":39003001,"commentary":{"text":"Three one."}},
                                     {"sv":39003018,"ev":39004002,"commentary":{"text":"Across."}}]},
              {"chapter":4,"verses":[{"sv":39004004,"commentary":{"text":"Four four."}}]}]
             """#),
        ] {
            let volume = #"""
            {"meta":{"schemaVersion":"2.3","id":"\#(id)","type":"commentary","seriesAbbrev":"SCALE",
                     "seriesFull":"Scale Notes","title":"Scale Notes on \#(name)"},
             "book":"\#(name)","bookNumber":\#(book),"chapters":\#(chapters)}
            """#
            let archive = root.appendingPathComponent("\(id).lamp")
            _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "\(id).json", destinationURL: archive)
            _ = try await library.install(from: archive)
        }
        func texts(_ read: CommentaryRead) -> [String] {
            CommentaryDocument.modulesDrawn(read.pages).flatMap(\.units).compactMap(\.commentary)
        }

        let english = CommentaryChapterRequest.beside(book: 19, chapter: 50, moduleID: "SCALE_Ps", numbering: Self.numbering(.english))
        let englishRead = try await CommentaryRead.read(english, moduleID: "SCALE_Ps", library: library, commentaryIDs: ["SCALE_Ps", "SCALE_Mal"])
        let direct = try await library.commentaryPages(bookNumber: 19, chapterNumber: 50, moduleIDs: ["SCALE_Ps"])
        #expect(englishRead.pages == direct, "an English reader's read is today's")
        #expect(texts(englishRead) == ["English fifty."])

        let lxx = CommentaryChapterRequest.beside(book: 19, chapter: 50, moduleID: "SCALE_Ps", numbering: Self.numbering(.septuagint))
        #expect(texts(try await CommentaryRead.read(lxx, moduleID: "SCALE_Ps", library: library, commentaryIDs: ["SCALE_Ps"])) == ["English fifty-one."])

        let hebrew = CommentaryChapterRequest.beside(book: 39, chapter: 3, moduleID: "SCALE_Mal", numbering: Self.numbering(.original))
        let malachi = try await CommentaryRead.read(hebrew, moduleID: "SCALE_Mal", library: library, commentaryIDs: ["SCALE_Mal"])
        #expect(malachi.pages.count == 2)
        #expect(malachi.pages.last?.units.contains { $0.commentary == "Across." } == true, "the passage running into 4 is on its page")
        #expect(texts(malachi) == ["Three one.", "Across.", "Four four."])
    }
}
