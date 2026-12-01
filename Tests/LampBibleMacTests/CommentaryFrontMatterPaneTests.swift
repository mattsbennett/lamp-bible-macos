import AppKit
import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The commentary pane sent to a front-matter section (M3, item 2): it
/// stands apart from the reader, comes back to the reader's chapter on Back,
/// another commentary or a verse selected, and reads the way in once a
/// commentary and book.
@MainActor
struct CommentaryFrontMatterPaneTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)
    private static let long = String(repeating: "Paul now contrasts the situation he has just described. ", count: 300)

    // MARK: What the pane shows

    @Test func thePaneShowsThePlaceInTheActiveCommentary() {
        let place = CommentaryFrontMatterPlace(moduleID: "ESVSB", bookNumber: 45, sectionID: "intro")
        func resolve(_ place: CommentaryFrontMatterPlace?, active: String? = "ESVSB", installed: [String] = ["ESVSB", "NIC"],
                     chapter: Bool = true) -> CommentaryPaneContent {
            .resolve(place: place, activeModuleID: active, installedModuleIDs: installed, hasChapter: chapter)
        }
        #expect(resolve(place) == .frontMatter(place))
        // Whichever chapter the reader has, or none.
        #expect(resolve(place, chapter: false) == .frontMatter(place))
        // Following the reader.
        #expect(resolve(nil) == .chapter)
        #expect(resolve(nil, chapter: false) == .noChapter)
        // Another commentary in the pane: its chapter.
        #expect(resolve(place, active: "NIC") == .chapter)
        // The commentary removed: the chapter, or nothing to show.
        #expect(resolve(place, installed: ["NIC"], chapter: true) == .chapter)
        #expect(resolve(place, installed: []) == .noCommentary)
        // Ids by their bytes: a module spelled another way is another.
        let composed = CommentaryFrontMatterPlace(moduleID: "Caf\u{E9}", bookNumber: 45)
        let both = ["Caf\u{E9}", "Cafe\u{301}"]
        #expect(resolve(composed, active: "Cafe\u{301}", installed: both) == .chapter)
        #expect(resolve(composed, active: "Caf\u{E9}", installed: both) == .frontMatter(composed))
        // Not installed in its own spelling: the chapter.
        #expect(resolve(composed, active: "Caf\u{E9}", installed: ["Cafe\u{301}"]) == .chapter)
    }

    /// Each reason ends "away"; only a verse chosen names where the
    /// chapter lands, and only once. Not away, a reason does nothing.
    @Test func eachReasonReturnsThePaneAndAChosenVerseIsWhereItLands() {
        let place = CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes")
        for reason in [CommentaryReturnReason.back, .commentaryPicked, .verseChosen(45_008_020)] {
            let pane = StudyPaneState()
            #expect(!pane.returnToReader(because: reason), "not away")
            #expect(pane.takeCommentaryLanding() == nil)
            pane.showCommentary(place)
            #expect(pane.returnToReader(because: reason))
            #expect(pane.commentaryPlace == nil)
            #expect(pane.takeCommentaryLanding() == reason.landingVerse)
            #expect(pane.takeCommentaryLanding() == nil, "taken once")
        }
        #expect(CommentaryReturnReason.verseChosen(45_008_020).landingVerse == 45_008_020)
        #expect(CommentaryReturnReason.back.landingVerse == nil)
        // Sent away again, the landing of a return before is gone.
        let pane = StudyPaneState()
        pane.showCommentary(place)
        pane.returnToReader(because: .verseChosen(45_008_001))
        pane.showCommentary(place)
        #expect(pane.takeCommentaryLanding() == nil)
    }

    /// A verse's number that takes the pane back from front matter keeps
    /// Commentary up, to show the chapter; otherwise it opens Notes or
    /// Verse as before, and Notes or Verse stays.
    @Test func aVerseNumberEndingAwayKeepsCommentary() {
        #expect(TranslationReaderView.verseStudyTool(current: "commentary", endedCommentaryAway: true, hasNotes: true, hasVerseDetail: true) == "commentary")
        #expect(TranslationReaderView.verseStudyTool(current: "commentary", endedCommentaryAway: false, hasNotes: true, hasVerseDetail: true) == "notes")
        #expect(TranslationReaderView.verseStudyTool(current: "commentary", endedCommentaryAway: false, hasNotes: false, hasVerseDetail: true) == "verse")
        #expect(TranslationReaderView.verseStudyTool(current: "commentary", endedCommentaryAway: false, hasNotes: false, hasVerseDetail: false) == "commentary")
        #expect(TranslationReaderView.verseStudyTool(current: "dictionary", endedCommentaryAway: true, hasNotes: true, hasVerseDetail: false) == "notes")
        #expect(TranslationReaderView.verseStudyTool(current: "verse", endedCommentaryAway: false, hasNotes: true, hasVerseDetail: true) == "verse")
    }

    // MARK: The pane

    private func unit(_ id: String, start: Int, order: Int) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
            startReference: start, endReference: nil, unitType: "block", level: 2,
            commentary: Self.long, orderIndex: order
        )
    }

    private func chapter() -> CommentaryDocument {
        CommentaryDocument.build(title: "Romans 8", pages: [LampCommentaryPage(units: [
            unit("a", start: 45_008_001, order: 1),
            unit("b", start: 45_008_010, order: 2),
            unit("c", start: 45_008_020, order: 3),
        ])], style: style)
    }

    /// A long section, an outline of three, the second shown.
    private func frontMatter() throws -> CommentaryDocument {
        let sections = [
            LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "intro", parentSectionID: nil,
                                             title: "Introduction", depth: 0, orderIndex: 0),
            LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "themes", parentSectionID: "intro",
                                             title: "Themes", depth: 1, orderIndex: 1),
            LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "law", parentSectionID: "themes",
                                             title: "The Law", depth: 2, orderIndex: 2),
        ]
        let json = "[" + (0..<4).map { _ in #"{"type":"paragraph","content":{"text":"\#(Self.long)"}}"# }.joined(separator: ",") + "]"
        let root = URL(fileURLWithPath: "/nonexistent-library")
        let load = CommentaryFrontMatterLoad.page(CommentaryFrontMatterPage(
            place: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes"),
            contents: LampCommentaryFrontMatterContents(sections: sections),
            page: LampCommentaryFrontMatterPage(
                section: sections[1],
                blocks: LampPortableBookJSON.decodeArray(json, as: LampBookContentBlock.self).items,
                blocksJSON: json
            ),
            media: CommentaryModuleMedia(
                items: [],
                folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "NIC", kind: .commentary, otherModulesOfKind: ["NIC"]),
                libraryRootURL: root
            )
        ))
        return try #require(CommentaryDocument.build(frontMatter: load, style: style))
    }

    /// The pane in a window never put on screen.
    @MainActor
    private final class Pane {
        let window: NSWindow
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView: CommentaryScrollView
        let scrollLink: ReaderScrollLink
        let state = StudyPaneState()

        init() throws {
            window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 410, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
            window.contentView?.addSubview(scrollView)
            scrollLink = ReaderScrollLink(defaults: try #require(UserDefaults(suiteName: "CommentaryFrontMatterPaneTests-\(UUID().uuidString)")))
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
            coordinator.detach()
            window.close()
        }
    }

    /// Front matter neither follows the reader nor leads it: the reader's
    /// verse does not move it, a person scrolling it reports nothing and
    /// takes no lead from the reader, and selecting a verse does not move it.
    @Test func frontMatterStandsApartFromTheScrollLink() throws {
        let pane = try Pane()
        defer { pane.close() }
        pane.scrollLink.readerDidScroll(to: 45_008_010)
        pane.show(try frontMatter())
        // At its top: the text's first line, or the inset above it, as a
        // resize while the window lays out puts the first line at the edge.
        let opened = pane.top
        #expect(opened <= StudyPaneMetrics.contentInset, "front matter opens at its top")
        #expect(try pane.topOffset() == 0)

        var sent: [Int] = []
        let watch = pane.scrollLink.toolAnchors.sink { sent.append($0) }
        defer { watch.cancel() }
        pane.scrollLink.readerAnchors.send(45_008_020)
        #expect(pane.top == opened)
        pane.coordinator.follow(45_008_001)
        pane.coordinator.follow(45_008_020)
        #expect(pane.top == opened)

        try pane.scroll(to: 1_500)
        let scrolled = pane.top
        #expect(scrolled > 100)
        pane.scrollLink.readerAnchors.send(45_008_001)
        #expect(pane.top == scrolled)
        #expect(sent.isEmpty, "nothing reported to the reader")

        // The reader still leads: scrolling front matter took no lead.
        var received: [Int] = []
        let reader = pane.scrollLink.readerAnchors.sink { received.append($0) }
        defer { reader.cancel() }
        pane.scrollLink.readerDidScroll(to: 45_008_005)
        #expect(received == [45_008_005])
    }

    /// Back from front matter, the chapter opens where the reader is, even
    /// after Read Aloud moved the focus verse while away, which is no
    /// reason to return; a verse chosen, the one already selected too, is
    /// where it lands.
    @Test func returningShowsTheChapterAtTheReadersVerse() throws {
        let chapter = chapter()
        let atTen = try #require(chapter.target(for: 45_008_010).flatMap(chapter.location(of:)))
        let atTwenty = try #require(chapter.target(for: 45_008_020).flatMap(chapter.location(of:)))
        let place = CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes")

        let pane = try Pane()
        defer { pane.close() }
        pane.coordinator.follow(nil)
        pane.show(chapter)
        pane.state.showCommentary(place)
        pane.show(try frontMatter())
        #expect(try pane.topOffset() == 0)
        pane.scrollLink.readerDidScroll(to: 45_008_010)
        // Read Aloud's focus, verse by verse: the pane stays away.
        pane.coordinator.follow(45_008_020)
        #expect(pane.state.commentaryPlace == place)
        #expect(try pane.topOffset() == 0)
        pane.state.returnToReader(because: .back)
        pane.show(chapter)
        #expect(try pane.topOffset() == atTen)

        // 8:20 is the selected verse; the reader's top edge is at 8:10.
        // Chosen again while away, which changes no selection, the chapter
        // lands on it, not on the top edge (found by Codex).
        pane.state.showCommentary(place)
        pane.show(try frontMatter())
        pane.coordinator.follow(45_008_020)
        #expect(pane.state.returnToReader(because: .verseChosen(45_008_020)))
        pane.show(chapter)
        #expect(try pane.topOffset() == atTwenty)
    }

    /// A section's link opens its place, through the pane's own attribute.
    @Test func aSectionLinkOpensThatPlace() throws {
        let document = try frontMatter()
        let pane = try Pane()
        defer { pane.close() }
        var opened: [CommentaryFrontMatterPlace] = []
        pane.coordinator.openSection = { opened.append($0) }
        pane.show(document)
        let textView = try #require(pane.scrollView.documentView as? NSTextView)
        let string = document.text.string as NSString
        let law = string.range(of: "The Law")
        #expect(pane.coordinator.textView(textView, clickedOnLink: CommentarySectionMark.url, at: law.location))
        let trail = string.range(of: "Introduction")
        #expect(pane.coordinator.textView(textView, clickedOnLink: CommentarySectionMark.url, at: trail.location))
        #expect(opened == [
            CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "law"),
            CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "intro"),
        ])
        // The address alone, as a module's own link could give it, opens
        // nothing.
        let words = string.range(of: "Paul now")
        #expect(pane.coordinator.textView(textView, clickedOnLink: CommentarySectionMark.url, at: words.location))
        #expect(opened.count == 2)
    }

    // MARK: The way in

    /// The entry reads a book's outline once a commentary and book: another
    /// chapter of the same book, or the pane shown again, reads nothing.
    @Test func theEntryIsReadOnceACommentaryAndBook() async throws {
        let entry = CommentaryFrontMatterEntry()
        let section = LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "intro", parentSectionID: nil,
                                                       title: "Introduction to Romans", depth: 0, orderIndex: 0)
        let read: CommentaryFrontMatterEntry.Read = { _, book in book == 45 ? [section] : [] }
        await entry.show(moduleID: "NIC", bookNumber: 45, read: read)
        #expect(entry.reads == 1)
        #expect(entry.way?.title == "Introduction to Romans")
        #expect(entry.way?.place == CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "intro"))
        // Romans 9, the same book.
        await entry.show(moduleID: "NIC", bookNumber: 45, read: read)
        #expect(entry.reads == 1)
        // 1 Corinthians: no front matter, no way in.
        await entry.show(moduleID: "NIC", bookNumber: 46, read: read)
        #expect(entry.reads == 2)
        #expect(entry.way == nil)
        // Another commentary.
        await entry.show(moduleID: "ESVSB", bookNumber: 46, read: read)
        #expect(entry.reads == 3)
        // No book: no read, no way in.
        await entry.show(moduleID: "ESVSB", bookNumber: nil, read: read)
        #expect(entry.reads == 3)
        #expect(entry.way == nil)
    }
    // MARK: Review round 2

    /// Choosing a verse brings the pane back though it is the verse already
    /// selected, which changes no verse number.
    @Test func reselectingTheSelectedVerseReturnsThePane() {
        let pane = StudyPaneState()
        let place = CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes")
        pane.showCommentary(place)
        pane.returnToReader(because: .verseChosen(45_008_001))
        #expect(pane.commentaryPlace == nil)
        // Again, on the same verse.
        pane.showCommentary(place)
        pane.returnToReader(because: .verseChosen(45_008_001))
        #expect(pane.commentaryPlace == nil)
        #expect(pane.takeCommentaryLanding() == 45_008_001)
    }

    /// A read held until released.
    private actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var arrived = 0
        func wait() async {
            arrived += 1
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// A, then B, then A again before the first A's read answers: the
    /// first read, let go of, neither clears nor overwrites the entry the
    /// second A read.
    @Test func onlyTheLatestEntryReadPublishes() async throws {
        let entry = CommentaryFrontMatterEntry()
        let gate = Gate()
        func section(_ title: String) -> LampCommentaryFrontMatterSection {
            LampCommentaryFrontMatterSection(moduleID: "A", bookNumber: 45, sectionID: "intro", parentSectionID: nil,
                                             title: title, depth: 0, orderIndex: 0)
        }
        let stale = [section("Stale")]
        let found = [section("Fresh")]
        let slow: CommentaryFrontMatterEntry.Read = { _, _ in
            await gate.wait()
            return stale
        }
        let fresh: CommentaryFrontMatterEntry.Read = { moduleID, _ in
            moduleID == "A" ? found : []
        }
        let first = Task { await entry.show(moduleID: "A", bookNumber: 45, read: slow) }
        while await gate.arrived == 0 { await Task.yield() }
        first.cancel()
        await entry.show(moduleID: "B", bookNumber: 45, read: fresh)
        await entry.show(moduleID: "A", bookNumber: 45, read: fresh)
        #expect(entry.way?.title == "Fresh")
        await gate.open()
        await first.value
        #expect(entry.way?.title == "Fresh", "the read let go of changed nothing")
        #expect(entry.book == CommentaryFrontMatterPlace(moduleID: "A", bookNumber: 45))

        // A read let go of while it was the latest is read again.
        let other = CommentaryFrontMatterEntry()
        let held = Task { await other.show(moduleID: "A", bookNumber: 45, read: slow) }
        while await gate.arrived < 2 { await Task.yield() }
        held.cancel()
        await gate.open()
        await held.value
        #expect(other.way == nil)
        await other.show(moduleID: "A", bookNumber: 45, read: fresh)
        #expect(other.way?.title == "Fresh")
    }

    /// The bar steps through an outline only of the book asked for, by
    /// bytes: while another book's place is read, it has none.
    @Test func theBarStepsOnlyThroughTheBookAskedFor() throws {
        let sections = [
            LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "intro", parentSectionID: nil,
                                             title: "Introduction", depth: 0, orderIndex: 0),
            LampCommentaryFrontMatterSection(moduleID: "NIC", bookNumber: 45, sectionID: "themes", parentSectionID: "intro",
                                             title: "Themes", depth: 1, orderIndex: 1),
        ]
        let root = URL(fileURLWithPath: "/nonexistent-library")
        let load = CommentaryFrontMatterLoad.page(CommentaryFrontMatterPage(
            place: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes"),
            contents: LampCommentaryFrontMatterContents(sections: sections),
            page: LampCommentaryFrontMatterPage(section: sections[1], blocks: [], blocksJSON: "[]"),
            media: CommentaryModuleMedia(
                items: [],
                folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "NIC", kind: .commentary, otherModulesOfKind: ["NIC"]),
                libraryRootURL: root
            )
        ))
        // Another section of the same book: the outline steps on.
        let same = try #require(load.navigation(toward: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "intro")))
        #expect(same.shownSectionID == "themes")
        #expect(same.previous?.sectionID == "intro" && same.next == nil)
        // Another book, or another commentary: none.
        #expect(load.navigation(toward: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 46, sectionID: "intro")) == nil)
        #expect(load.navigation(toward: CommentaryFrontMatterPlace(moduleID: "ESVSB", bookNumber: 45, sectionID: "intro")) == nil)
        let missing = CommentaryFrontMatterLoad.missing(
            CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "gone"),
            LampCommentaryFrontMatterContents(sections: sections)
        )
        let lost = try #require(missing.navigation(toward: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "gone")))
        #expect(lost.shownSectionID == nil && lost.contents.sections.count == 2)
    }

    // MARK: Review round 3

    /// One read identity for the entry: two commentary ids Swift takes for
    /// one are two reads, and a commentary installed again is read again.
    @Test func theEntryIsReadAgainForAnotherIdentity() async throws {
        let entry = CommentaryFrontMatterEntry()
        let read: CommentaryFrontMatterEntry.Read = { moduleID, book in
            [LampCommentaryFrontMatterSection(moduleID: moduleID, bookNumber: book, sectionID: "intro", parentSectionID: nil,
                                              title: "Intro in \(Array(moduleID.utf8).count) bytes", depth: 0, orderIndex: 0)]
        }
        await entry.show(moduleID: "Caf\u{E9}", bookNumber: 45, read: read)
        await entry.show(moduleID: "Cafe\u{301}", bookNumber: 45, read: read)
        #expect(entry.reads == 2, "canonically equivalent ids are two commentaries")
        #expect(entry.way?.place.moduleID.utf8.elementsEqual("Cafe\u{301}".utf8) == true)
        #expect(entry.way?.title == "Intro in 6 bytes")

        let first = CommentaryModuleRevision(size: 10, modified: Date(timeIntervalSince1970: 1), fileNumber: 7)
        let second = CommentaryModuleRevision(size: 10, modified: Date(timeIntervalSince1970: 2), fileNumber: 8)
        await entry.show(moduleID: "NIC", bookNumber: 45, revision: first, read: read)
        await entry.show(moduleID: "NIC", bookNumber: 45, revision: first, read: read)
        #expect(entry.reads == 3)
        await entry.show(moduleID: "NIC", bookNumber: 45, revision: second, read: read)
        #expect(entry.reads == 4, "installed again: read again")
    }

    /// A load stands in, live, while another place is read only in its own
    /// commentary and book, by bytes.
    @Test func aDocumentStandsInOnlyForItsOwnCommentaryAndBook() {
        let load = CommentaryFrontMatterLoad.missing(
            CommentaryFrontMatterPlace(moduleID: "Caf\u{E9}", bookNumber: 45, sectionID: "intro"),
            LampCommentaryFrontMatterContents(sections: [])
        )
        #expect(load.standsIn(for: CommentaryFrontMatterPlace(moduleID: "Caf\u{E9}", bookNumber: 45, sectionID: "themes")))
        #expect(load.standsIn(for: CommentaryFrontMatterPlace(moduleID: "Caf\u{E9}", bookNumber: 45)))
        #expect(!load.standsIn(for: CommentaryFrontMatterPlace(moduleID: "Caf\u{E9}", bookNumber: 46, sectionID: "intro")))
        #expect(!load.standsIn(for: CommentaryFrontMatterPlace(moduleID: "Cafe\u{301}", bookNumber: 45, sectionID: "intro")))
        #expect(!load.standsIn(for: CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "intro")))
    }
}

extension CommentaryFrontMatterEntry {
    /// `show` of a commentary and book, at `revision`.
    func show(moduleID: String, bookNumber: Int?, revision: CommentaryModuleRevision? = nil, read: Read) async {
        await show(bookNumber.map {
            CommentaryFrontMatterReadKey(place: CommentaryFrontMatterPlace(moduleID: moduleID, bookNumber: $0), revision: revision)
        }, read: read)
    }
}
