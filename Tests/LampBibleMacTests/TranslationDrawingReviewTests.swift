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
    /// A translation with footnotes and cross-references, as core's
    /// `LampReaderApparatusTests` compiles one.
    static let apparatusSource = #"""
        {
          "meta": {
            "schemaVersion": "1.0", "id": "APP", "type": "translation",
            "name": "Apparatus", "abbreviation": "APP", "language": "en"
          },
          "books": [{
            "id": "John", "name": "John", "number": 43, "testament": "NT",
            "chapters": [
              {"chapter": 1, "verses": [
                {"v": 1, "ref": 43001001,
                 "content": {"text": "In the beginning was the Word", "footnote_refs": [{"id": "f1", "offset": 16}]},
                 "footnotes": [{"id": "f1", "content": "Or at the first"}]},
                {"v": 2, "ref": 43001002, "content": {"text": "He was in the beginning with God"},
                 "crossReferences": [{"label": "a", "offset": 23, "refs": [{"sv": 1001001}]}]},
                {"v": 3, "ref": 43001003, "content": {"text": "בְּרֵאשִׁית בָּרָא אֱלֹהִים"},
                 "footnotes": [{"id": "f3", "content": "Hebrew: in a beginning"}]},
                {"v": 4, "ref": 43001004,
                 "content": {"text": "In him was life, and the life was light", "footnote_refs": [
                   {"id": "missing", "offset": 6}, {"id": "f4", "offset": 15}
                 ]},
                 "footnotes": [{"id": "f4", "content": "Or in it"}]},
                {"v": 5, "ref": 43001005, "content": {"text": "The light shines in the darkness"}}
              ]},
              {"chapter": 2, "verses": [
                {"v": 1, "ref": 43002001,
                 "content": {"text": "On the third day there was a wedding", "footnote_refs": [{"id": "g1", "offset": 17}]},
                 "footnotes": [{"id": "g1", "content": "That is, the Tuesday"}]}
              ]}
            ]
          }]
        }
        """#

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
    /// keyed by its file's revision, so it is read again; and what was read
    /// is drawn only over a verse whose text is the text it was read
    /// beside, so neither edition's markers stand on the other's words —
    /// a plan reading's copy of the old text included, which is read again
    /// by its own request, keyed by the revision too.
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
        try Self.compile(Self.apparatusSource, to: first)
        // The second edition words verse 1 otherwise, and marks its note
        // after "In".
        try Self.compile(Self.apparatusSource
            .replacingOccurrences(of: #""In the beginning was the Word""#, with: #""In the beginning was the Word of life""#)
            .replacingOccurrences(of: #"{"id": "f1", "offset": 16}"#, with: #"{"id": "f1", "offset": 2}"#),
            to: second)

        _ = try await library.install(from: first)
        let oldRevision = try await revision()
        let oldChapter = try await library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
        let oldVerse = try #require(oldChapter.verses.first)
        let held = try await ReaderApparatusLoader.apparatus(of: [oldChapter], revision: oldRevision, library: library)
        #expect(held.apparatus(for: oldVerse, in: "APP", revision: oldRevision)?.footnoteReferences.map(\.offset) == [16])

        _ = try await library.install(from: second)
        let newRevision = try await revision()
        #expect(newRevision != oldRevision, "a new edition's file")
        let newChapter = try await library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
        let newVerse = try #require(newChapter.verses.first)
        #expect(ReaderHeldApparatus.key(for: [newChapter], revision: newRevision)
            != ReaderHeldApparatus.key(for: [oldChapter], revision: oldRevision), "read again")
        #expect(held.apparatus(for: newVerse, in: "APP", revision: newRevision) == nil, "the old edition's not drawn")
        let reread = try await ReaderApparatusLoader.apparatus(of: [newChapter], revision: newRevision, library: library)
        #expect(reread.apparatus(for: newVerse, in: "APP", revision: newRevision)?.footnoteReferences.map(\.offset) == [2])
        // The old text still on screen — a plan reading's copy, or a reload
        // not yet in — takes none of the new edition's markers.
        #expect(reread.apparatus(for: oldVerse, in: "APP", revision: newRevision) == nil, "not over the old words")
        // A plan reading's request is another once the edition is.
        let request = PlanReadingChapterRequest(
            translationID: "APP", readingID: 1, startReference: 43_001_001, endReference: 43_001_005, revision: oldRevision
        )
        var replaced = request
        replaced.revision = newRevision
        #expect(request != replaced)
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

// MARK: - Codex round 3

/// Codex's confirming round: a Verse inspector note's passage outside the
/// plan reading; a note's book link checked by its section; a selection
/// across a marker shown or hidden; a guessed quotation touching the words
/// before it. (Its first finding, the edition a verse's markers come
/// from, is in `aTranslationReplacedUnderItsIdIsReadAgain` above.)
///
/// Seams again: the window's plan-aware actions as the study pane is given
/// them, the link check, the selection's remapping, the layout and the
/// drawn text. The panes and the text view's update are not run.
@MainActor
struct TranslationDrawingConfirmingRoundTests {
    /// The study pane is given the window's actions through the plan, by
    /// the window's plan reading: a passage outside every reading leaves it.
    @Test func theStudyPanesPreviewsLeaveThePlanToo() {
        var opened: [Int] = []
        var mode: PlanReadingMode? = PlanReadingMode(
            planID: "p", planName: "Plan", day: 1, year: 2026,
            readings: [LampPlanReading(id: 1, startReference: 1_001_001, endReference: 1_001_031)],
            activeReadingID: 1
        )
        let window = ReaderReferenceActions(
            owner: ObjectIdentifier(NSObject.self), openInCurrent: { opened.append($0) }, openInNewTab: { opened.append($0) }
        )
        let pane = window.leavingPlan({ mode }, leavePlan: { mode = nil })
        pane.openInNewTab(1_001_010)
        #expect(mode != nil && opened == [1_001_010], "in the reading")
        pane.openInCurrent(43_001_001)
        #expect(mode == nil && opened == [1_001_010, 43_001_001], "outside: the plan left, then opened")
    }

    /// A note's link to a book opens only where the book still has the
    /// section, read as a commentary's link to a book is; an unresolved
    /// section, and a book not installed, stay plain.
    @Test func aNotesBookLinkIsCheckedByItsSection() async {
        let section = LampBookSection(
            id: "STUDY/intro", moduleID: "STUDY", sectionID: "intro", type: "chapter", title: "Introduction",
            depth: 0, orderIndex: 0, contentJSON: "[]", content: ""
        )
        let kept = LampApplicationLink.book(moduleID: "STUDY", sectionID: "intro", anchor: nil)
        let renamed = LampApplicationLink.book(moduleID: "STUDY", sectionID: "preface", anchor: nil)
        let absent = LampApplicationLink.book(moduleID: "ATLAS", sectionID: "maps", anchor: nil)
        let opens = await ReaderFootnoteStyling.opening(
            [kept, renamed, absent], bookIDs: ["STUDY"], sections: { _ in [section] }, commentary: { _ in true }
        )
        #expect(opens == [kept])
    }

    private func verseText(_ text: String, notes: [Int], crossReferences: [Int], shows: Bool) -> NSAttributedString {
        let verse = LampVerse(id: 43_001_001, number: 1, text: text, beginsParagraph: false)
        let apparatus = LampVerseApparatus(
            translationID: "T", reference: verse.id,
            footnotes: notes.indices.map { LampVerseFootnote(id: "n\($0)", content: "Note") },
            footnoteReferences: notes.enumerated().map { LampVerseFootnoteReference(footnoteID: "n\($0.offset)", offset: $0.element) },
            crossReferences: crossReferences.map {
                LampVerseCrossReference(label: "a", offset: $0, references: [LampTranslationPassage(translationID: "T", startReference: 1_001_001)])
            }
        )
        return ReaderVerseText(
            fontSize: 17, lineSpacing: 5, typeface: .serif, selectedVerse: nil,
            highlights: { _, _ in [] }, apparatus: { _, _ in apparatus }, showsCrossReferences: shows
        ).verses([verse]).text
    }

    /// Cross-references shown or hidden move the words after them: a
    /// selection is carried onto the same words by their verse offsets, and
    /// one that cannot be is dropped, never put on other words.
    @Test func aSelectionKeepsItsWordsWhenMarkersComeAndGo() throws {
        let text = "In the beginning was the Word"
        let shown = verseText(text, notes: [3], crossReferences: [2], shows: true)
        let hidden = verseText(text, notes: [3], crossReferences: [2], shows: false)
        #expect(shown.length == hidden.length + 1)
        // "beginning", after both markers.
        let selected = (shown.string as NSString).range(of: "beginning")
        let moved = try #require(ReaderHighlightMarks.remapped(selected, from: shown, to: hidden))
        #expect((hidden.string as NSString).substring(with: moved) == "beginning")
        #expect(moved.location == selected.location - 1)
        // And back.
        let back = try #require(ReaderHighlightMarks.remapped(moved, from: hidden, to: shown))
        #expect(back == selected)
        // A selection of a marker alone holds no words: dropped.
        #expect((shown.string as NSString).substring(with: NSRange(location: 4, length: 1)) == "a")
        #expect(ReaderHighlightMarks.remapped(NSRange(location: 4, length: 1), from: shown, to: hidden) == nil)
        // Words the new text lacks: dropped.
        let other = verseText("In the end was the Word", notes: [], crossReferences: [], shows: true)
        #expect(ReaderHighlightMarks.remapped(selected, from: shown, to: other) == nil)
    }

    /// A guessed quotation whose opening quote touches the words before it
    /// keeps its own line at the verse's indent, on a break the reader puts
    /// in, which no count into the verse includes.
    @Test func aGuessedQuoteTouchingItsLeadInKeepsItsLine() throws {
        let text = "He said:\u{201C}The LORD is my rock.\u{201D}"
        let verse = LampVerse(id: 19_018_002, number: 2, text: text, beginsParagraph: false, poetry: LampVersePoetry(indent: 1))
        let layout = ReaderVerseLayout(verse: verse, apparatus: nil)
        #expect(layout.lines == [ReaderVerseLayout.Line(
            start: ("He said:" as NSString).length, replacesJoiningSpace: false, indent: 1, stanzaBreak: false, insertsBreak: true
        )])
        let drawn = ReaderVerseText(
            fontSize: 17, lineSpacing: 5, typeface: .serif, selectedVerse: nil,
            highlights: { _, _ in [] }, apparatus: { _, _ in nil }
        ).verses([verse]).text
        #expect(drawn.string == "2 He said:\n\u{201C}The LORD is my rock.\u{201D}")
        let quote = (drawn.string as NSString).range(of: "\u{201C}").location
        let style = try #require(drawn.attribute(.paragraphStyle, at: quote, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.firstLineHeadIndent == ReaderVerseLayout.indentStep)
        // The break is the reader's: the quotation and the counts are the
        // stored words.
        let whole = NSRange(location: 0, length: drawn.length)
        #expect(ReaderTextMarks.passage(in: drawn, range: whole)?.text == text)
        #expect(ReaderHighlightMarks.position(in: drawn, at: quote)?.offset == "He said:".count)
        // A note at the quotation's start stands at the line before's end.
        let noted = ReaderVerseLayout(
            offsets: LampVerseOffsets(text), poetry: LampVersePoetry(indent: 1), footnoteOffsets: ["He said:".unicodeScalars.count]
        )
        let body = NSMutableAttributedString(string: text)
        noted.draw(into: body, base: NSParagraphStyle.default)
        LampReaderFootnoteMarks.insert(noted.insertions(), into: body) { insertion, _ in
            NSAttributedString(string: insertion.label)
        }
        #expect(body.string == "He said:1\n\u{201C}The LORD is my rock.\u{201D}")
    }
}
