import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Codex's round on the translation-drawing branch: a passage opened from a
/// note's or a cross-reference's preview outside the plan reading on
/// screen; an apparatus held across a translation replaced under its id;
/// two notes sharing an id; a stanza on a verse's first line; the separator
/// a line break stands for.
///
/// These run the seams the reader draws from — the plan rule and the
/// preview's actions, the held apparatus and its key, the note's lookup
/// identity, the layout and the row spacing, the passage read back. The
/// SwiftUI panel, popovers and `.task`s are not run.
@MainActor
struct TranslationDrawingReviewTests {
    // MARK: A plan reading

    /// One plan rule for every link that moves the reader: a verse in no
    /// reading leaves plan mode first; one in a reading, or with no plan on
    /// screen, opens where it is.
    @Test func aPassageOutsideThePlanLeavesItFirst() {
        let readings = [1_001_001...1_001_031, 19_001_001...19_001_006]
        #expect(CommentaryReaderMove.opening(43_001_001, planReadings: readings) == .leavePlanAndOpen(43_001_001))
        #expect(CommentaryReaderMove.opening(19_001_003, planReadings: readings) == .open(19_001_003))
        #expect(CommentaryReaderMove.opening(43_001_001, planReadings: nil) == .open(43_001_001))
    }

    /// The preview's Open buttons, here and in a new tab, leave the plan for
    /// a passage outside it, then open it through the window's own actions.
    @Test func thePreviewsOpenButtonsLeaveThePlanForAPassageOutsideIt() {
        var opened: [String] = []
        var left = 0
        var plan: [ClosedRange<Int>]? = [1_001_001...1_001_031]
        let window = ReaderReferenceActions(
            owner: ObjectIdentifier(NSObject.self),
            openInCurrent: { opened.append("here \($0)") },
            openInNewTab: { opened.append("tab \($0)") }
        )
        let actions = window.leavingPlan(planReadings: { plan }, leavePlan: { left += 1; plan = nil })
        actions.openInCurrent(1_001_005)
        #expect(left == 0 && opened == ["here 1001005"], "in the reading: the plan stays")
        actions.openInNewTab(43_001_001)
        #expect(left == 1 && opened.last == "tab 43001001", "outside it: left, then opened")
        actions.openInCurrent(43_003_016)
        #expect(left == 1 && opened.last == "here 43003016", "no plan now: nothing to leave")
        #expect(actions.owner == window.owner && actions.opensTabs == window.opensTabs)
    }

    // MARK: A translation replaced

    private static func compile(_ json: String, to url: URL) throws {
        _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "APP.json", destinationURL: url)
    }

    /// A translation replaced under its id is another edition: the read is
    /// keyed by its file's revision, so it is read again, and what was held
    /// for the old edition is not drawn over the new one's text.
    @Test func aTranslationReplacedUnderItsIdIsReadAgain() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-apparatus-edition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LampLibrary(rootURL: folder.appendingPathComponent("Library"))

        func revision() async throws -> CommentaryModuleRevision? {
            let file = try await library.installedModuleFiles().first { $0.module.id == "APP" }
            return file.flatMap { CommentaryModuleRevision(fileAt: $0.fileURL) }
        }
        let first = folder.appendingPathComponent("first").appendingPathComponent("APP.lamp")
        let second = folder.appendingPathComponent("second").appendingPathComponent("APP.lamp")
        for url in [first, second] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Self.compile(TranslationApparatusLoadTests.source, to: first)
        // The second edition marks verse 1's note after "In", not "beginning".
        try Self.compile(TranslationApparatusLoadTests.source.replacingOccurrences(
            of: #"{"id": "f1", "offset": 16}"#, with: #"{"id": "f1", "offset": 2}"#
        ), to: second)

        _ = try await library.install(from: first)
        let oldRevision = try await revision()
        let oldChapter = try await library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
        let held = try await ReaderApparatusLoader.apparatus(of: [oldChapter], revision: oldRevision, library: library)
        #expect(held.apparatus(for: 43_001_001, in: "APP", revision: oldRevision)?.footnoteReferences.map(\.offset) == [16])

        _ = try await library.install(from: second)
        let newRevision = try await revision()
        #expect(newRevision != oldRevision, "a new edition's file")
        let newChapter = try await library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
        #expect(ReaderHeldApparatus.key(for: [newChapter], revision: newRevision)
            != ReaderHeldApparatus.key(for: [oldChapter], revision: oldRevision), "read again")
        #expect(held.apparatus(for: 43_001_001, in: "APP", revision: newRevision) == nil, "the old edition's not drawn")
        let reread = try await ReaderApparatusLoader.apparatus(of: [newChapter], revision: newRevision, library: library)
        #expect(reread.apparatus(for: 43_001_001, in: "APP", revision: newRevision)?.footnoteReferences.map(\.offset) == [2])
    }

    // MARK: Two notes with one id

    /// Two verses' notes with one id are two notes to the panel's link
    /// check: moving from one to the other checks the second's links.
    @Test func notesSharingAnIdInTwoVersesAreTwoLookups() {
        let first = ReaderNoteLink(verse: 43_001_001, kind: .footnote, index: 0)
        let second = ReaderNoteLink(verse: 43_001_002, kind: .footnote, index: 0)
        #expect(ReaderFootnoteText.lookupID(for: first) != ReaderFootnoteText.lookupID(for: second))
        let companion = ReaderNoteLink(verse: 43_001_001, kind: .footnote, index: 0, companionID: "BSB")
        #expect(ReaderFootnoteText.lookupID(for: first) != ReaderFootnoteText.lookupID(for: companion))
        #expect(ReaderFootnoteText.lookupID(for: first) == ReaderFootnoteText.lookupID(for: first))
    }

    // MARK: A stanza on the first line

    /// A stanza set on a verse's first line, at offset 0, and not on the
    /// verse: core gives it the first run, and the row and the paragraph
    /// leave a stanza's room above it.
    @Test func aStanzaOnTheFirstLineIsTheVerses() {
        let text = "Why do the nations rage and the peoples plot in vain?"
        let lines = [
            LampVerseLine(offset: 0, indent: 1, stanzaBreak: true),
            LampVerseLine(offset: "Why do the nations rage ".unicodeScalars.count, indent: 2),
        ]
        let verse = LampVerse(id: 19_002_001, number: 1, text: text, beginsParagraph: false,
                              poetry: LampVersePoetry(indent: 1, stanzaBreak: false, lines: lines))
        #expect(ReaderVerseLayout(verse: verse, apparatus: nil).stanzaBreak)
        #expect(ReaderVerseLayout.beginsStanza(verse))
        let plain = LampVerse(id: 19_002_002, number: 2, text: text, beginsParagraph: false,
                              poetry: LampVersePoetry(indent: 1, lines: [lines[0].withoutStanza, lines[1]]))
        #expect(!ReaderVerseLayout.beginsStanza(plain))
        #expect(ReaderTextInset.rowTop(for: verse) == 22 && ReaderTextInset.rowTop(for: plain) == 5)
        #expect(ReaderTextInset.paragraphTop(for: verse) == 18 && ReaderTextInset.paragraphTop(for: plain) == 13)
        // And starts a paragraph of its own in Continuous Paragraph Flow.
        let book = LampTranslationBook(id: 19, osisID: "Ps", name: "Psalms", testament: "OT", chapterCount: 150)
        let prose = LampVerse(id: 19_002_000, number: 0, text: "A psalm.", beginsParagraph: false)
        let carried = LampVerse(id: 19_002_001, number: 1, text: "And he said, " + text, beginsParagraph: false,
                                poetry: LampVersePoetry(indent: 0, lines: [LampVerseLine(offset: 13, indent: 1, stanzaBreak: true)]))
        #expect(!ReaderVerseLayout.beginsStanza(carried), "a stanza on a later line is the line's")
        let chapter = LampChapter(translationID: "T", book: book, number: 2, verses: [prose, verse], headings: [])
        #expect(ReaderParagraphPlanner.paragraphs(in: chapter, carriesOnLines: true).count == 2)
    }

    // MARK: The separator

    /// A line break drawn on a no-break space or a tab is read back as that
    /// separator, so a quotation is the stored words.
    @Test func aBreakIsReadBackAsTheSeparatorStored() {
        for separator in ["\u{00A0}", "\t", " "] {
            let text = "Why do the nations rage" + separator + "and the peoples plot"
            let start = ("Why do the nations rage" + separator).unicodeScalars.count
            let layout = ReaderVerseLayout(
                offsets: LampVerseOffsets(text),
                poetry: LampVersePoetry(indent: 1, lines: [LampVerseLine(offset: 0, indent: 1), LampVerseLine(offset: start, indent: 2)])
            )
            let body = NSMutableAttributedString(string: text)
            layout.draw(into: body, base: NSParagraphStyle.default)
            #expect(body.string == "Why do the nations rage\nand the peoples plot", "\(separator.debugDescription)")
            let whole = NSRange(location: 0, length: body.length)
            body.addAttribute(ReaderTextMarks.verse, value: NSNumber(value: 19_002_001), range: whole)
            #expect(ReaderTextMarks.passage(in: body, range: whole)?.text == text, "\(separator.debugDescription)")
        }
    }
}

private extension LampVerseLine {
    var withoutStanza: LampVerseLine { LampVerseLine(offset: offset, indent: indent) }
}
