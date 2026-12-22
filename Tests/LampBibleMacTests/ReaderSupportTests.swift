import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

struct ReaderSupportTests {
    @Test func lexiconLinksPreserveAllKeysAndTheirVerse() throws {
        let link = try #require(LexiconLookupLink(
            keys: [" h7225 ", "H1254", "h7225"],
            reference: 1_001_001
        ))
        let url = try #require(link.url)

        #expect(link.keys == ["H7225", "H1254"])
        #expect(LexiconLookupLink(url: url) == link)
        #expect(LexiconLookupLink(url: try #require(URL(string: "https://example.com"))) == nil)
        #expect(LexiconLookupLink(keys: [], reference: 1_001_001) == nil)
        #expect(LexiconLookupLink(keys: ["G3056"], reference: 0) == nil)
    }

    @Test func lexiconLinksCarryTheClickedWord() throws {
        let link = try #require(LexiconLookupLink(
            keys: ["H7225"],
            reference: 1_001_001,
            word: "  beginning  "
        ))
        let url = try #require(link.url)

        #expect(link.word == "beginning")
        #expect(LexiconLookupLink(url: url) == link)
        // A word is optional, and blank is the same as absent.
        #expect(LexiconLookupLink(keys: ["H7225"], reference: 1_001_001, word: "   ")?.word == nil)
        #expect(LexiconLookupLink(keys: ["H7225"], reference: 1_001_001)?.word == nil)
    }

    @Test func scriptureAnnotationLinksPreserveTheirRange() throws {
        let link = try #require(ScriptureAnnotationLink(
            startReference: 1_001_003,
            endReference: 1_001_005
        ))
        #expect(ScriptureAnnotationLink(url: try #require(link.url)) == link)
        #expect(ScriptureAnnotationLink(startReference: 0) == nil)
        #expect(ScriptureAnnotationLink(startReference: 1_001_005, endReference: 1_001_003) == nil)
        #expect(ScriptureAnnotationLink(url: try #require(URL(string: "https://example.com"))) == nil)
    }

    @Test func readerLinkActivationCoalescesNativeAndFallbackCallbacks() throws {
        let first = try #require(URL(string: "lamp-lexicon://lookup?key=H1254&reference=1001001"))
        let second = try #require(URL(string: "lamp-lexicon://lookup?key=H776&reference=1001001"))
        var gate = ReaderLinkActivationGate()

        let firstActivation = gate.shouldActivate(first, at: 10)
        let nativeDuplicate = gate.shouldActivate(first, at: 10.1)
        let differentLink = gate.shouldActivate(second, at: 10.2)
        let returnToFirstLink = gate.shouldActivate(first, at: 10.3)
        let laterActivation = gate.shouldActivate(first, at: 10.8)

        #expect(firstActivation)
        #expect(!nativeDuplicate)
        #expect(differentLink)
        #expect(returnToFirstLink)
        #expect(laterActivation)
    }

    @Test func readerScrollTailExposesTheFinalAnchorWithoutDelayingCompletion() {
        #expect(ReaderScrollTail.height(for: 600) == 599)
        #expect(ReaderScrollTail.height(for: 0) == 0)

        let totalHeight: CGFloat = 1_599
        #expect(!ReaderScrollTail.hasReachedContentBottom(
            visibleMaxY: 991,
            totalContentHeight: totalHeight,
            viewportHeight: 600
        ))
        #expect(ReaderScrollTail.hasReachedContentBottom(
            visibleMaxY: 992,
            totalContentHeight: totalHeight,
            viewportHeight: 600
        ))
    }

    @Test func scripturePreviewContextIncludesAndMarksNeighboringVerses() {
        let chapter = (1...10).map { 43_001_000 + $0 }

        #expect(ScripturePreviewContextResolver.references(
            in: chapter,
            from: 43_001_005,
            to: 43_001_006,
            contextAmount: .oneVerse
        ) == [
            ScripturePreviewReference(reference: 43_001_004, isContext: true),
            ScripturePreviewReference(reference: 43_001_005, isContext: false),
            ScripturePreviewReference(reference: 43_001_006, isContext: false),
            ScripturePreviewReference(reference: 43_001_007, isContext: true),
        ])

        #expect(ScripturePreviewContextResolver.references(
            in: chapter,
            from: 43_001_002,
            to: 43_001_002,
            contextAmount: .threeVerses
        ).map(\.reference) == Array(chapter[0...4]))
    }

    @Test func scripturePreviewChapterContextKeepsPrimaryVersesDistinct() {
        let chapter = (1...5).map { 43_001_000 + $0 }
        let preview = ScripturePreviewContextResolver.references(
            in: chapter,
            from: 43_001_003,
            to: 43_001_003,
            contextAmount: .chapter
        )

        #expect(preview.map(\.reference) == chapter)
        #expect(preview.filter { !$0.isContext }.map(\.reference) == [43_001_003])
        #expect(ScripturePreviewContextResolver.references(
            in: chapter,
            from: 43_002_001,
            to: 43_002_001,
            contextAmount: .oneVerse
        ).isEmpty)
    }

    @Test @MainActor func appKitTextLinksCanBeHitTested() throws {
        let url = try #require(URL(string: "lamp-lexicon://lookup?key=H1254&reference=1001001"))
        let attributedString = NSMutableAttributedString(
            string: "created the heavens",
            attributes: [.font: NSFont.systemFont(ofSize: 20)]
        )
        attributedString.addAttribute(
            .languageIdentifier,
            value: url.absoluteString,
            range: NSRange(location: 0, length: "created".count)
        )

        let textField = NSTextField(labelWithAttributedString: attributedString)
        textField.frame = NSRect(
            x: 0,
            y: 0,
            width: 300,
            height: textField.intrinsicContentSize.height
        )
        textField.lineBreakMode = .byClipping
        textField.maximumNumberOfLines = 1

        let linkedPoint = NSPoint(x: 4, y: textField.bounds.midY)
        let unlinkedWordPoint = NSPoint(x: 130, y: textField.bounds.midY)
        let unlinkedPoint = NSPoint(x: textField.bounds.maxX - 4, y: textField.bounds.midY)
        #expect(textField.attributedStringValue.attribute(.link, at: 0, effectiveRange: nil) == nil)
        #expect(ReaderTextLinkHitTester.link(at: linkedPoint, in: textField) == url)
        #expect(ReaderTextLinkHitTester.link(at: unlinkedPoint, in: textField) == nil)
        #expect(ReaderTextLinkHitTester.hit(at: linkedPoint, in: textField)?.word == "created")
        let unlinkedWordHit = try #require(
            ReaderTextLinkHitTester.hit(at: unlinkedWordPoint, in: textField)
        )
        #expect(unlinkedWordHit.link == nil)
        #expect(unlinkedWordHit.word == "heavens")
    }

    @Test func readAloudQueueStartsAtReferenceAndAdvances() {
        let items = [
            ReadAloudItem(reference: 1_001_001, verseNumber: 1, text: "In the beginning"),
            ReadAloudItem(reference: 1_001_002, verseNumber: 2, text: "The earth was formless"),
            ReadAloudItem(reference: 1_001_003, verseNumber: 3, text: "Let there be light"),
        ]
        var queue = ReadAloudQueue(items: items, startingAt: 1_001_002)

        #expect(queue.current == items[1])
        #expect(Array(queue.remainingItems) == Array(items[1...]))
        #expect(queue.advance() == items[2])
        #expect(queue.advance() == nil)
        #expect(queue.current == nil)

        queue = ReadAloudQueue(items: items, startingAt: 99)
        #expect(queue.current == items[0])
        queue.stop()
        #expect(queue.remainingItems.isEmpty)
    }

    @Test func textRangesMapBetweenAppKitAndCharacterOffsets() throws {
        let text = "Grace 🙏🏽 and truth"
        let selected = try #require(text.range(of: "🙏🏽 and"))
        let appKitRange = NSRange(selected, in: text)
        let characterRange = try #require(
            ReaderTextRangeMapper.characterRange(in: text, utf16Range: appKitRange)
        )

        #expect(characterRange.startOffset == 6)
        #expect(characterRange.endOffset == 11)
        #expect(ReaderTextRangeMapper.utf16Range(in: text, characterRange: characterRange) == appKitRange)
    }

    @Test func continuousParagraphProgressResolvesItsVisibleVerse() {
        let segments = [
            ReaderParagraphSegment(reference: 1_001_001, characterCount: 10),
            ReaderParagraphSegment(reference: 1_001_002, characterCount: 20),
            ReaderParagraphSegment(reference: 1_001_003, characterCount: 10),
        ]

        #expect(ReaderParagraphAnchorResolver.reference(at: 0, in: segments) == 1_001_001)
        #expect(ReaderParagraphAnchorResolver.reference(at: 0.3, in: segments) == 1_001_002)
        #expect(ReaderParagraphAnchorResolver.reference(at: 0.9, in: segments) == 1_001_003)
        #expect(ReaderParagraphAnchorResolver.reference(at: 2, in: segments) == 1_001_003)
        #expect(ReaderParagraphAnchorResolver.reference(at: 0.5, in: []) == nil)
    }

    @Test func expandsPassageRangesAcrossEveryCoveredChapter() {
        let books = [
            ReaderBookStructure(bookNumber: 1, chapterCount: 50),
            ReaderBookStructure(bookNumber: 2, chapterCount: 40),
        ]

        #expect(ReaderPassageChapterPlanner.locations(
            from: 1_049_020,
            to: 2_002_003,
            books: books
        ) == [
            ReaderChapterLocation(bookNumber: 1, chapterNumber: 49),
            ReaderChapterLocation(bookNumber: 1, chapterNumber: 50),
            ReaderChapterLocation(bookNumber: 2, chapterNumber: 1),
            ReaderChapterLocation(bookNumber: 2, chapterNumber: 2),
        ])

        #expect(ReaderPassageChapterPlanner.locations(
            from: 1_001_001,
            to: 1_003_010,
            books: books
        ).map(\.chapterNumber) == [1, 2, 3])
        #expect(ReaderPassageChapterPlanner.locations(
            from: 1_003_001,
            to: 1_002_010,
            books: books
        ).isEmpty)
    }

    @MainActor @Test func aPlaceKeptByAnEarlierLampIsTakenUpOnce() throws {
        let oldSuite = TemporaryDefaults("reader-location-old-")
        let newSuite = TemporaryDefaults("reader-location-new-")
        let old = oldSuite.defaults
        let new = newSuite.defaults
        defer {
            oldSuite.remove()
            newSuite.remove()
        }
        old.set("WEB", forKey: "reader.translationID")
        old.set(43, forKey: "reader.bookNumber")
        old.set(3, forKey: "reader.chapterNumber")

        LibraryModel.adoptEarlierLocation(from: old, into: new)
        #expect(new.string(forKey: "reader.translationID") == "WEB")
        #expect(new.integer(forKey: "reader.bookNumber") == 43)
        #expect(new.integer(forKey: "reader.chapterNumber") == 3)

        // A place the new store already holds is not overwritten.
        new.set(1, forKey: "reader.chapterNumber")
        old.set(5, forKey: "reader.chapterNumber")
        LibraryModel.adoptEarlierLocation(from: old, into: new)
        #expect(new.integer(forKey: "reader.chapterNumber") == 1)
    }

    /// What the window shares — a word looked up, the reader's scrolling —
    /// belongs to the tab on screen, and its reader and pane are told so
    /// live, since a tab out of sight is never handed a new view.
    @MainActor @Test func onlyTheTabShownCountsAsOnScreen() throws {
        let pool = ReaderTabPool()
        let first = pool.currentID
        let firstReader = pool.current
        let firstPane = try #require(pool.studyPane(for: first))
        let second = UUID()
        let (secondReader, isNew) = pool.show(second)
        let secondPane = try #require(pool.studyPane(for: second))
        #expect(isNew)
        #expect(!firstReader.isOnScreen && !firstPane.isOnScreen)
        #expect(secondReader.isOnScreen && secondPane.isOnScreen)

        let (shownAgain, isNewAgain) = pool.show(first)
        #expect(!isNewAgain && shownAgain === firstReader)
        #expect(firstReader.isOnScreen && firstPane.isOnScreen)
        #expect(!secondReader.isOnScreen && !secondPane.isOnScreen)
    }

    @MainActor @Test func aTabLetGoKeepsUnsavedNotes() throws {
        let temporary = TemporaryDefaults("lamp.reader.unsaved.")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(library: LampLibrary(rootURL: root), defaults: temporary.defaults,
                                 agentApplicationSupportURL: nil)
        let verse = 65_001_024
        let pool = ReaderTabPool()
        let tab = pool.currentID, clean = UUID()
        weak var pane = pool.studyPane(for: tab)
        try #require(pane).closeNoteDraft(try #require(pane).typeNote("Typed", at: verse, in: model))
        let now = Date()
        pool.show(clean, now: now)
        // Past the cap, the longest unseen without unsaved notes goes.
        for _ in 0..<ReaderTabPool.capacity { pool.show(UUID(), now: now) }
        #expect(pool.keptIDs.contains(tab) && !pool.keptIDs.contains(clean))
        #expect(pool.keptIDs.count == ReaderTabPool.capacity)
        // Unseen for days.
        let last = UUID()
        pool.show(last, now: now + 3 * ReaderTabPool.unseenLimit)
        #expect(Set(pool.keptIDs) == [tab, last])
        // Memory pressure, or a change of translations.
        pool.show(UUID(), now: now + 3 * ReaderTabPool.unseenLimit)
        pool.releaseHidden()
        #expect(Set(pool.keptIDs) == [tab, pool.currentID])
        #expect(pane != nil && pool.studyPane(for: tab) === pane)
        #expect(pane?.unsavedNotes == [NoteDraftKey(verse, LampPersonalModule.notes.id)])
        #expect(OpenNoteEditors.verses.contains(verse))
        pool.close(tab)
        #expect(pool.keptIDs == [pool.currentID])
        #expect(pane == nil && !OpenNoteEditors.verses.contains(verse))
    }

    @MainActor @Test func verseAndNotesCatchUpOnlyWhenTheirPlaceChanges() {
        let temporary = TemporaryDefaults("lamp.verse.cover.")
        defer { temporary.remove() }
        let link = ReaderScrollLink(defaults: temporary.defaults)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let verse = [VerseAnchor(reference: 10), VerseAnchor(reference: 11), VerseAnchor(reference: 12)]
        let notes = [VerseAnchor(reference: 10), VerseAnchor(reference: 11, endReference: 13)]
        for rows in [verse, notes] {
            var position = VersePanePosition.new
            func show(_ column: ReaderSidebar, focus: Int? = nil, anchors: [VerseAnchor]? = nil) -> Int? {
                pane.column = column
                return position.update(isOnScreen: pane.isStudyOnScreen, anchors: anchors ?? rows, focus: focus, link: link)
            }
            link.isLinked = true
            link.readerDidScroll(to: 10)
            #expect(show(.chat) == nil)
            #expect(show(.study) == 10)
            #expect(show(.chat) == nil)
            #expect(show(.study) == nil)
            #expect(show(.chat) == nil)
            link.readerDidScroll(to: 12)
            #expect(show(.study) == rows.last?.reference)
            #expect(show(.chat) == nil)
            link.isLinked = false
            link.readerDidScroll(to: 11)
            #expect(show(.study) == nil)
            #expect(show(.chat) == nil)
            #expect(show(.study, focus: 10) == 10)
            #expect(show(.chat, focus: 10) == nil)
            #expect(show(.study, focus: 10, anchors: [VerseAnchor(reference: 11)]) == 11)
        }
    }

    @MainActor @Test func switchingReadersKeepsEachAnchorAndOnlyAnnouncesArrival() throws {
        let temporary = TemporaryDefaults("lamp.reader.switch.")
        defer { temporary.remove() }
        let link = ReaderScrollLink(defaults: temporary.defaults)
        let pool = ReaderTabPool()
        let first = pool.currentID
        let reader = pool.current
        let pane = pool.currentStudyPane
        let appearance = try #require(pane.studyAppearance)
        final class Changes { var count = 0 }
        let changes = Changes()
        withObservationTracking { _ = pane.isStudyOnScreen } onChange: { changes.count += 1 }
        link.readerDidScroll(to: 43_011_001)
        let other = pool.show(UUID()).workspace
        link.switchReader(from: reader, to: other)
        #expect(changes.count == 0)
        #expect(pane.studyAppearance == nil)
        #expect(link.currentReaderAnchor == nil)
        link.readerDidScroll(to: 43_011_035)
        link.switchReader(from: other, to: pool.show(first).workspace)
        #expect(pane.studyAppearance != appearance)
        #expect(changes.count == 1)
        #expect(link.currentReaderAnchor == 43_011_001)
    }

    @Test func normalizesReminderTime() {

        let reminder = ReadingReminderConfiguration(isEnabled: true, hour: 26, minute: -2)
        #expect(reminder.hour == 23)
        #expect(reminder.minute == 0)
        #expect(reminder.dateComponents.hour == 23)
    }

    @Test func parsesDeepLinksAndOpenableDocuments() throws {
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://read?reference=43003016&translation=KJV")))
            == .reader(reference: 43_003_016, translationID: "KJV"))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://plans"))) == .section(.plans))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://books"))) == .section(.books))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://books?module=TEST_BOOK&section=chapter-one")))
            == .book(moduleID: "TEST_BOOK", sectionID: "chapter-one", anchor: nil))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://reference/john3:16-18")))
            == .reader(reference: 43_003_016, translationID: nil))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://reading/43003016/43003018?external=1")))
            == .reading(reference: 43_003_016, endReference: 43_003_018,
                        openExternal: true))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://strongs/G1234")))
            == .strongs("G1234"))
        #expect(LampDeepLink(url: URL(fileURLWithPath: "/tmp/test.lamp"))
            == .moduleFile(URL(fileURLWithPath: "/tmp/test.lamp")))
        #expect(LampDeepLink(url: URL(fileURLWithPath: "/tmp/notes.json"))
            == .dataFile(URL(fileURLWithPath: "/tmp/notes.json")))
        #expect(LampDeepLink(url: try #require(URL(string: "https://example.com"))) == nil)
        // A book's block: its section, and the anchor the reader scrolls to.
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://books?module=TEST_BOOK&section=chapter-one&anchor=fig-2")))
            == .book(moduleID: "TEST_BOOK", sectionID: "chapter-one", anchor: "fig-2"))
        // A commentary's note, or its front matter, opens by core's resolver
        // (M4): the reader by `readerOpens`, the pane at the place.
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://commentary?module=ESVSB&sv=43003016&ev=43003018&unit=jn-3-16")))
            == .commentary(.commentaryPassage(
                moduleID: "ESVSB", reference: 43_003_016, endReference: 43_003_018, suffix: nil, unit: "jn-3-16", anchor: nil
            )))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://commentary?module=ESVSB&book=43&section=intro-author")))
            == .commentary(.commentaryFrontMatter(moduleID: "ESVSB", book: 43, sectionID: "intro-author", anchor: nil)))
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://commentary?module=ESVSB&sv=19003000")))
            == .commentary(.commentaryPassage(
                moduleID: "ESVSB", reference: 19_003_000, endReference: nil, suffix: nil, unit: nil, anchor: nil
            )))
        // A malformed one is not opened.
        #expect(LampDeepLink(url: try #require(URL(string: "lampbible://commentary?sv=43003016"))) == nil)
        let entry = try #require(URL(string: "lampbible://dictionary?module=DNTB&entry=temple"))
        #expect(LampApplicationLink(url: entry) == .dictionaryEntry(moduleID: "DNTB", key: "temple", anchor: nil))
        #expect(LampDeepLink(url: entry) == .dictionaryArticle(.dictionaryEntry(moduleID: "DNTB", key: "temple", anchor: nil)))
    }

    @Test func parsesDevotionalMarkdownMediaBlocks() throws {
        let markdown = """
        # Morning

        A reflection.

        ![Sunrise](lamp-media://dev-1/sunrise.jpg)
        [▶︎ Prayer](lamp-media://dev-1/prayer.m4a)
        """
        let blocks = DevotionalMarkdownParser.parse(markdown)

        #expect(blocks.count == 3)
        #expect(blocks[0] == .text("# Morning\n\nA reflection."))
        #expect(blocks[1] == .image(
            caption: "Sunrise",
            url: try #require(URL(string: "lamp-media://dev-1/sunrise.jpg"))
        ))
        #expect(blocks[2] == .audio(
            label: "Prayer",
            url: try #require(URL(string: "lamp-media://dev-1/prayer.m4a"))
        ))
        #expect(DevotionalMarkdownParser.parse("[Prayer](media/audio-id)") == [
            .audio(label: "Prayer", url: try #require(URL(string: "media/audio-id"))),
        ])
    }

    /// A picture inside a sentence, which is how a note carries one.
    ///
    /// A note's media is an *annotation*: it marks a run of words, so it is
    /// written `![those words](media/<id>)` with prose either side. Both
    /// patterns above are anchored to a whole line, so a note's picture was
    /// parsed into the paragraph and silently never drawn — the words were
    /// there and the picture was not. The words stay where they were written
    /// and the picture follows the line, as the phone draws it.
    @Test func aPictureInsideASentenceIsStillDrawn() throws {
        let blocks = DevotionalMarkdownParser.parse(
            "He wept at the ![the tomb](media/TOMB), and then called "
                + "[Lazarus](lampbible://verse/43011043) out."
        )

        #expect(blocks.count == 2)
        #expect(blocks[0] == .text(
            "He wept at the the tomb, and then called "
                + "[Lazarus](lampbible://verse/43011043) out."
        ), "the sentence still reads, and the ordinary link is left a link")
        #expect(blocks[1] == .image(
            caption: "", url: try #require(URL(string: "media/TOMB"))
        ), "no caption: the words above it are the caption")
    }

    /// Two pictures in a line keep the order they were written in, and a
    /// recording in a sentence comes out the same way a picture does.
    @Test func inlineMediaKeepsItsOrder() throws {
        let blocks = DevotionalMarkdownParser.parse(
            "First ![one](media/A) then ![two](media/B) and [a prayer](media/C)."
        )

        #expect(blocks[0] == .text("First one then two and a prayer."))
        #expect(blocks.dropFirst() == [
            .image(caption: "", url: try #require(URL(string: "media/A"))),
            .image(caption: "", url: try #require(URL(string: "media/B"))),
            .audio(label: "a prayer", url: try #require(URL(string: "media/C"))),
        ])
    }

    /// Markdown shown *as* Markdown is left alone.
    ///
    /// A writing explaining how a picture is written would have had its own
    /// example turned into a picture, and the flush that puts a picture
    /// after its line cut the fence in half besides.
    @Test func mediaWrittenInsideCodeIsLeftAsWritten() {
        let fenced = """
            Write it like this:

            ```markdown
            ![the tomb](media/TOMB)
            He wept at the ![tomb](media/TOMB), and then left.
            ```

            Then it draws.
            """
        let blocks = DevotionalMarkdownParser.parse(fenced)
        #expect(blocks.count == 1, "one run of prose, no pictures")
        guard case .text(let text)? = blocks.first else {
            Issue.record("expected one text block")
            return
        }
        #expect(text.contains("```markdown"))
        #expect(text.contains("![the tomb](media/TOMB)"), "the example survives verbatim")
        #expect(text.hasSuffix("Then it draws."), "and the fence still closes")

        // The same in the small: a code span inside a sentence.
        #expect(DevotionalMarkdownParser.parse(
            "Write `![tomb](media/TOMB)` to place one."
        ) == [.text("Write `![tomb](media/TOMB)` to place one.")])
    }

    /// A line that is nothing but a picture is still one block, not a block
    /// and an empty paragraph: that is how a writing carries its pictures and
    /// it must not change.
    @Test func aPictureOnItsOwnLineIsUnchanged() throws {
        #expect(DevotionalMarkdownParser.parse("![Sunrise](media/S)") == [
            .image(caption: "Sunrise", url: try #require(URL(string: "media/S"))),
        ])
    }

    @Test func navigationHistoryMovesBackForwardAndBranches() {
        let first = ReaderLocation(translationID: "A", bookNumber: 1, chapterNumber: 1)
        let second = ReaderLocation(translationID: "A", bookNumber: 1, chapterNumber: 2)
        let third = ReaderLocation(translationID: "B", bookNumber: 43, chapterNumber: 3, verseReference: 43_003_016)
        var history = ReaderNavigationHistory(capacity: 3)

        history.visit(first)
        history.visit(second)
        history.visit(third)
        #expect(history.goBack() == second)
        #expect(history.canGoForward)
        #expect(history.goBack() == first)
        #expect(history.goForward() == second)

        let branch = ReaderLocation(translationID: "A", bookNumber: 19, chapterNumber: 23)
        history.visit(branch)
        #expect(!history.canGoForward)
        #expect(history.current == branch)
    }


    @Test func buildsExternalBibleLinks() {
        let start = 43_003_016
        let end = 43_003_018

        // USFM, which is how YouVersion names a book. The others take OSIS.
        #expect(ExternalBibleApplication.youVersion.url(
            startReference: start,
            endReference: end
        )?.absoluteString == "youversion://bible?reference=JHN.3.16-18")
        #expect(ExternalBibleApplication.logos.url(
            startReference: start
        )?.absoluteString == "https://ref.ly/john3:16")
        #expect(ExternalBibleApplication.accordance.url(
            startReference: start,
            endReference: end
        )?.absoluteString == "accord://read/John_3:16-John_3:18")
    }

    // MARK: - Margin marks

    private final class RecordingMargin: ReaderMarginView {
        var toolTips: [(rect: NSRect, tag: NSView.ToolTipTag, ownsToolTip: Bool)] = []

        override func addToolTip(_ rect: NSRect, owner: Any, userData data: UnsafeMutableRawPointer?) -> NSView.ToolTipTag {
            let tag = super.addToolTip(rect, owner: owner, userData: data)
            toolTips.append((rect, tag, owner as AnyObject === self))
            return tag
        }
    }

    @MainActor
    @Test func marginToolTipsAreOwnedByTheMargin() throws {
        let reader = ReaderTextView(usingTextLayoutManager: false)
        reader.setFrameSize(NSSize(width: 400, height: 100))
        reader.string = "For God so loved"
        reader.marks = ReaderMarginMarks(notes: [
            .init(location: 0, reference: 43_003_016, kinds: [.personal, .module])
        ])
        let margin = RecordingMargin(frame: reader.bounds)
        reader.addSubview(margin)
        autoreleasepool { margin.resetCursorRects() }

        let owner: NSViewToolTipOwner = margin
        let expected = ["Your note on verse 16", "Study notes on verse 16"]
        try #require(margin.toolTips.count == expected.count)
        for (tip, help) in zip(margin.toolTips, expected) {
            #expect(tip.ownsToolTip)
            let point = NSPoint(x: tip.rect.midX, y: tip.rect.midY)
            #expect(owner.view(margin, stringForToolTip: tip.tag, point: point, userData: nil) == help)
        }
    }

    /// Verses 9 and 10 begin on one line, both with notes of their own: the
    /// line shows each kind once, for the first verse with a note of that
    /// kind, so the reader's own goes to verse 10 and the module's to verse 9.
    /// Verse 12, on a later line, keeps its own icon.
    @Test func showsEachKindOfNoteOnceALine() {
        let icons = ReaderMarginMarks.icons(for: [
            (line: 3, note: .init(location: 40, reference: 43014009, kinds: [.module])),
            (line: 3, note: .init(location: 92, reference: 43014010, kinds: [.personal, .module])),
            (line: 5, note: .init(location: 160, reference: 43014012, kinds: [.personal])),
        ])

        #expect(icons == [
            .init(line: 3, kind: .personal, reference: 43014010),
            .init(line: 3, kind: .module, reference: 43014009),
            .init(line: 5, kind: .personal, reference: 43014012),
        ])
    }

    @Test func marksNothingWhenNoVerseIsSelectedOrNoted() {
        #expect(ReaderMarginMarks.none.isEmpty)
        #expect(!ReaderMarginMarks(selectedRange: NSRange(location: 0, length: 4)).isEmpty)
        #expect(ReaderMarginMarks.icons(for: []).isEmpty)
    }
}

struct ReaderTextMarksTests {
    /// Verses as the reader draws them: each verse's number marked as not
    /// scripture, its words tagged with its verse, and a plain space between.
    private func paragraph(_ verses: [(reference: Int, number: String, words: String)], translation: String? = nil) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, verse) in verses.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: " ")) }
            var tagged: [NSAttributedString.Key: Any] = [ReaderTextMarks.verse: NSNumber(value: verse.reference)]
            if let translation { tagged[ReaderTextMarks.translation] = translation }
            var number = tagged
            number[ReaderTextMarks.apparatus] = true
            text.append(NSAttributedString(string: verse.number, attributes: number))
            text.append(NSAttributedString(string: " " + verse.words, attributes: tagged))
        }
        return text
    }

    @Test func aSelectionAcrossVersesIsTheirWordsAndTheirReference() throws {
        let text = paragraph([
            (43_003_016, "16", "For God so loved the world."),
            (43_003_017, "17", "For God did not send his Son."),
        ])
        let start = (text.string as NSString).range(of: "loved").location
        let end = NSMaxRange((text.string as NSString).range(of: "send"))
        let passage = try #require(ReaderTextMarks.passage(in: text, range: NSRange(location: start, length: end - start)))
        #expect(passage.text == "loved the world. For God did not send")
        #expect(passage.reference == "John 3:16–17")
        #expect(passage.translationID == nil)
    }

    @Test func noteLettersAreLeftOut() throws {
        let text = NSMutableAttributedString(attributedString: paragraph([(43_003_016, "16", "For God so loved")]))
        let at = (text.string as NSString).range(of: "loved").location
        text.insert(NSAttributedString(string: "a", attributes: [
            ReaderTextMarks.verse: NSNumber(value: 43_003_016), ReaderTextMarks.apparatus: true,
        ]), at: at - 1)
        let passage = try #require(ReaderTextMarks.passage(in: text, range: NSRange(location: 0, length: text.length)))
        #expect(passage.text == "For God so loved")
        #expect(passage.reference == "John 3:16")
    }

    @Test func aCompanionSaysWhichTranslationItIs() throws {
        let text = paragraph([(43_003_016, "16", "Car Dieu a tant aimé le monde")], translation: "LSG")
        let passage = try #require(ReaderTextMarks.passage(in: text, range: NSRange(location: 0, length: text.length)))
        #expect(passage.translationID == "LSG")
    }

    @Test func aSelectionOfNoScriptureIsNone() {
        let text = NSMutableAttributedString(string: "LSG  ")
        text.append(paragraph([(43_003_016, "16", "Car Dieu")]))
        #expect(ReaderTextMarks.passage(in: text, range: NSRange(location: 0, length: 3)) == nil)
        #expect(ReaderTextMarks.passage(in: text, range: NSRange(location: 5, length: 2)) == nil)
        #expect(ReaderTextMarks.passage(in: text, range: NSRange(location: 2, length: 0)) == nil)
    }
}

/// The word study showed each sense's opening twice: a preview cut off with
/// an ellipsis, then the full definition beginning with the same words.
struct DictionarySenseTextTests {
    @Test func previewOfTheDefinitionIsNotShownBesideIt() {
        #expect(!LampDictionarySenseText.showsShortDefinition(
            "Generally, love as in 1 Cor. 4:21, “Shall I come unto you with a rod, or in love,” means full of...",
            beside: "Generally, love as in 1 Cor. 4:21, “Shall I come unto you with a rod, or in love,” means full of love, all love."
        ))
        #expect(!LampDictionarySenseText.showsShortDefinition(
            "Hē agápē toú Theoú, specifically “the love of God.” Here the…",
            beside: "Hē agápē toú Theoú, specifically “the love of God.” Here the gen. is sometimes subj."
        ))
    }

    @Test func identicalTextIsShownOnce() {
        #expect(!LampDictionarySenseText.showsShortDefinition("love", beside: "love"))
        #expect(!LampDictionarySenseText.showsShortDefinition("love,  affection", beside: "love, affection"))
    }

    @Test func aSummaryThatSaysSomethingElseStays() {
        #expect(LampDictionarySenseText.showsShortDefinition("love, goodwill", beside: "From agapáō; affection or benevolence."))
        #expect(LampDictionarySenseText.showsShortDefinition("love", beside: nil))
    }

    @Test func nothingToShowIsNotShown() {
        #expect(!LampDictionarySenseText.showsShortDefinition(nil, beside: "love"))
        #expect(!LampDictionarySenseText.showsShortDefinition("  ", beside: "love"))
        #expect(!LampDictionarySenseText.showsShortDefinition("…", beside: "love"))
    }
}

/// Dictionary styles counted from core's field text, drawn on a string that
/// may put a label before it.
struct LampDictionaryStylingTests {
    @Test func stylesLandAfterTheLabelAndCombine() {
        // "כָּפַר cover" — six scalars of pointed Hebrew, then the gloss.
        let field = "כָּפַר cover"
        var value = AttributedString("Derivation: " + field)
        let prefix = "Derivation: ".unicodeScalars.count
        let hebrew = LampDictionaryStyling.apply([
            LampDictionaryStyle(field: .derivation, kind: .hebrew, start: 0, end: 6),
            LampDictionaryStyle(field: .derivation, kind: .italic, start: 7, end: 12),
            LampDictionaryStyle(field: .derivation, kind: .bold, start: 7, end: 12),
            LampDictionaryStyle(field: .derivation, kind: .bold, start: 7, end: 40),
        ], after: prefix, to: &value)

        #expect(hebrew.map { String(value[$0].characters) } == ["כָּפַר"])
        let cover = value.runs.filter { String(value[$0.range].characters) == "cover" }
        #expect(cover.first?.inlinePresentationIntent == [.emphasized, .stronglyEmphasized])
        let label = value.runs.first { String(value[$0.range].characters).hasPrefix("Derivation") }
        #expect(label?.inlinePresentationIntent == nil, "a style past the text is left off, not cut")
    }

    /// Only a paragraph whose first letter is Hebrew or Arabic gets the mark;
    /// leading digits and punctuation don't decide it.
    @Test func aParagraphOpeningInHebrewIsHeldLeftToRight() {
        var hebrew = AttributedString("1. כָּפַר verb: cover over")
        LampDictionaryStyling.holdLeftToRight(&hebrew)
        #expect(String(hebrew.characters).hasPrefix("\u{200E}1. כָּפַר"))

        var english = AttributedString("verb: cover over, כָּפַר")
        LampDictionaryStyling.holdLeftToRight(&english)
        #expect(String(english.characters) == "verb: cover over, כָּפַר")
    }

    /// The reader's link cursor and context menu look under the pointer in
    /// any text view in the window, the study pane's TextKit 2 commentary
    /// among them. Asking such a view for `layoutManager` switches it to
    /// TextKit 1 for good, so the character is found through TextKit 2. A
    /// point inside the view but on no glyph answers nothing, or the
    /// overlay's walk stops at this view instead of the one under it.
    @Test @MainActor func aTextKit2ViewIsHitTestedWithoutLeavingTextKit2() throws {
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        textView.textContainerInset = NSSize(width: 16, height: 16)
        let url = try #require(URL(string: "lampbible://read?reference=45008003"))
        // Long enough to wrap, with the link well past the first line.
        let text = NSMutableAttributedString(
            string: "Paul now contrasts the situation he has just described, and the sending of the Son is in Rom 8:3 at the end.\nShort.\nA third paragraph cites Gal 5:17 here.",
            attributes: [.font: NSFont.systemFont(ofSize: 15)]
        )
        let linkRange = (text.string as NSString).range(of: "Rom 8:3")
        text.addAttribute(.link, value: url, range: linkRange)
        // In a later paragraph too, which only a right paragraph offset finds.
        let laterURL = try #require(URL(string: "lampbible://read?reference=48005017"))
        let laterRange = (text.string as NSString).range(of: "Gal 5:17")
        text.addAttribute(.link, value: laterURL, range: laterRange)
        textView.textStorage?.setAttributedString(text)
        let layoutManager = try #require(textView.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)

        func segment(_ range: NSRange) throws -> CGRect {
            let start = try #require(layoutManager.location(layoutManager.documentRange.location, offsetBy: range.location))
            let end = try #require(layoutManager.location(start, offsetBy: range.length))
            var frame = CGRect.zero
            layoutManager.enumerateTextSegments(in: try #require(NSTextRange(location: start, end: end)), type: .standard, options: []) { _, segment, _, _ in
                frame = segment
                return false
            }
            return frame
        }
        let origin = textView.textContainerOrigin
        let link = try segment(linkRange)
        #expect(link.minY > 20, "the link should be on a later line")

        let hit = ReaderTextLinkHitTester.hit(at: NSPoint(x: link.midX + origin.x, y: link.midY + origin.y), in: textView)
        #expect(hit?.link == url)
        #expect(hit?.word == "Rom 8:3")

        let later = try segment(laterRange)
        let laterHit = ReaderTextLinkHitTester.hit(at: NSPoint(x: later.midX + origin.x, y: later.midY + origin.y), in: textView)
        #expect(laterHit?.link == laterURL)
        #expect(laterHit?.word == "Gal 5:17")

        // Past the end of a short line, and below the last line: no glyph.
        let short = try segment((text.string as NSString).range(of: "Short."))
        #expect(ReaderTextLinkHitTester.hit(at: NSPoint(x: short.maxX + origin.x + 40, y: short.midY + origin.y), in: textView) == nil)
        let last = try segment((text.string as NSString).range(of: "here."))
        #expect(ReaderTextLinkHitTester.hit(at: NSPoint(x: last.midX + origin.x, y: last.maxY + origin.y + 60), in: textView) == nil)
        #expect(textView.textLayoutManager != nil)
    }

    /// Commentary quotes pointed Hebrew in English lines. Its combining marks
    /// and right-to-left run put a character's edges out of order, so a glyph
    /// is found by its own segments: pointing at the Hebrew finds the word.
    @Test @MainActor func pointedHebrewInATextKit2ViewIsFound() throws {
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let text = NSAttributedString(
            string: "See \u{05D0}\u{05B5}\u{05DC}\u{05B4}\u{05D9} (Ps 22:1).",
            attributes: [.font: NSFont.systemFont(ofSize: 15)]
        )
        textView.textStorage?.setAttributedString(text)
        let layoutManager = try #require(textView.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        let hebrew = (text.string as NSString).range(of: "\u{05D0}\u{05B5}\u{05DC}\u{05B4}\u{05D9}")
        let start = try #require(layoutManager.location(layoutManager.documentRange.location, offsetBy: hebrew.location))
        let end = try #require(layoutManager.location(start, offsetBy: hebrew.length))
        var segments: [CGRect] = []
        layoutManager.enumerateTextSegments(in: try #require(NSTextRange(location: start, end: end)), type: .standard, options: []) { _, segment, _, _ in
            segments.append(segment)
            return true
        }
        let word = try #require(segments.first)
        let origin = textView.textContainerOrigin
        // Across the word, not only at its middle.
        for fraction in [0.2, 0.5, 0.8] {
            let point = NSPoint(x: word.minX + word.width * fraction + origin.x, y: word.midY + origin.y)
            let hit = ReaderTextLinkHitTester.hit(at: point, in: textView)
            #expect(hit?.word == "\u{05D0}\u{05B5}\u{05DC}\u{05B4}\u{05D9}", "at \(fraction)")
        }
        #expect(textView.textLayoutManager != nil)
    }

    /// The word under the pointer is found in its paragraph, not by reading
    /// a whole chapter from its start on every move, and is the word the
    /// whole text would give: in Chinese and Japanese, too, and for a token
    /// longer than any window.
    @Test @MainActor func aWordIsFoundNearTheEndOfAChapterLongText() {
        let filler = String(repeating: "and the word of the Lord.\n", count: 20_000)
        let text = filler + "Melchizedek priest"
        let offset = (text as NSString).range(of: "Melchizedek").location + 3
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: offset, in: text) == "Melchizedek")
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: 2, in: "a word") == "word")
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: 1, in: "a word") == nil)
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: 2, in: "\u{05D0}\u{05B5}\u{05DC}\u{05B4}\u{05D9} x") == "\u{05D0}\u{05B5}\u{05DC}\u{05B4}\u{05D9}")

        // Where a window around the offset split words differently.
        let cjk = String(repeating: "有一些经文我们需要在这里解释，然后查找正确的词。これは日本語の文章です。 ", count: 12)
        for offset in [315, 316] {
            var whole: String?
            (cjk as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (cjk as NSString).length), options: .byWords) { word, range, _, stop in
                if NSLocationInRange(offset, range) { whole = word; stop.pointee = true }
            }
            #expect(ReaderTextLinkHitTester.word(atUTF16Offset: offset, in: cjk) == whole)
        }
        // Read from its paragraph alone: the whole text would carry the
        // dictionary's state from the Japanese into the Greek and split it.
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: 10, in: "これは日本語です。\u{2029}Ἐν") == "Ἐν")
        let token = String(repeating: "x", count: 300)
        #expect(ReaderTextLinkHitTester.word(atUTF16Offset: 10, in: token + " end") == token)
    }
}
