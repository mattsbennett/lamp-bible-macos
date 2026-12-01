import AppKit
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Codex's second round on M4: one request per commentary link, bound to
/// its tab; the one rule for whether the reader can show a passage; the
/// preview's numbering; home by the document drawn; a book's missing
/// section; and a chosen verse kept when a document and its sync arrive
/// together.
@MainActor
struct CommentaryLinkRequestTests {
    private static let note = CommentaryNotePlace(
        moduleID: "NIC", bookNumber: 1, chapterNumber: 1, unitID: "creation", startReference: 1_001_001, endReference: 1_001_005
    )
    private static let link = LampApplicationLink.commentaryPassage(
        moduleID: "NIC", reference: 1_001_001, endReference: 1_001_005, suffix: nil, unit: "creation", anchor: nil
    )
    private static let row = LampCommentaryReader.LinkedRow(
        id: "creation", bookNumber: 1, chapterNumber: 1, startReference: 1_001_001, endReference: 1_001_005
    )

    nonisolated private static func whole(_ scheme: LampVersification.Scheme) -> [Int: Int] {
        LampVersification.standard(scheme).verseCounts.mapValues { $0.keys.max() ?? 0 }
    }

    /// A window for the route, with the parts a test changes.
    @MainActor
    private final class Fake {
        var tab: CommentaryLinkRoute.Tab
        var current: StudyPaneState
        var installed: [String] = ["NIC"]
        var loaded = true
        var resolving: () -> Void = {}
        var chapterCounts: [Int: Int] = CommentaryLinkRequestTests.whole(.english)
        var planReadings: [ClosedRange<Int>]?
        var leftPlan = false
        var shown: [Bool] = []

        init() {
            let workspace = ReaderWorkspace()
            workspace.selectPassage(translationID: "KJV", bookNumber: 19, chapterNumber: 23)
            let pane = StudyPaneState()
            tab = CommentaryLinkRoute.Tab(workspace: workspace, pane: pane)
            current = pane
        }

        var window: CommentaryLinkRoute.Window {
            CommentaryLinkRoute.Window(
                ready: { self.loaded = true },
                currentTab: { self.tab },
                isCurrent: { $0 === self.current },
                installed: { self.loaded ? self.installed : [] },
                resolve: { _ in
                    self.resolving()
                    return .unit(CommentaryLinkRequestTests.row, block: nil)
                },
                numbering: { _ in CommentaryReaderNumbering(versification: .standard(.english), titleVerses: []) },
                chapterCounts: { _ in self.chapterCounts },
                planReadings: { self.planReadings },
                leavePlan: { self.leftPlan = true },
                show: { self.shown.append($0) }
            )
        }
    }

    // MARK: Rule A: one request, bound to its tab

    /// A link Lamp is launched with, before the library's first read: read
    /// once it is, against what is installed then, so an installed
    /// commentary's note opens as a note, not as its passage.
    @Test func aLinkBeforeTheLibraryIsReadWaitsForIt() async {
        let fake = Fake()
        fake.loaded = false
        #expect(await CommentaryLinkRoute.follow(.link(Self.link), in: fake.window))
        #expect(fake.tab.pane.commentaryPlace == .note(Self.note), "a note, not the passage")
        #expect(fake.tab.workspace.selectedVerseReference == 1_001_001)
        #expect(fake.shown == [true])
    }

    /// The tab changed while the link was read: nothing lands, in either
    /// tab.
    @Test func aTabSwitchedWhileReadingDropsIt() async {
        let fake = Fake()
        let other = StudyPaneState()
        fake.resolving = { fake.current = other }
        #expect(!(await CommentaryLinkRoute.follow(.link(Self.link), in: fake.window)))
        #expect(fake.tab.pane.commentaryPlace == nil)
        #expect(other.commentaryPlace == nil)
        #expect(fake.tab.workspace.selectedChapterNumber == 23, "the reader stayed")
        #expect(fake.shown.isEmpty)
    }

    /// Back while the link was read: it lands nowhere; so for another
    /// commentary, a verse chosen and a newer link. The reader arriving is
    /// a link's own end, and overtakes nothing.
    @Test func backWhileReadingDropsIt() async {
        for supersede in [
            { (pane: StudyPaneState) in pane.returnToReader(because: .back, installedCommentaryIDs: ["NIC"]) },
            { (pane: StudyPaneState) in pane.returnToReader(because: .commentaryPicked, installedCommentaryIDs: ["NIC"]) },
            { (pane: StudyPaneState) in pane.returnToReader(because: .verseChosen(19_023_001), installedCommentaryIDs: ["NIC"]) },
            { (pane: StudyPaneState) in _ = pane.beginLink(); return false },
        ] {
            let fake = Fake()
            fake.resolving = { _ = supersede(fake.tab.pane) }
            #expect(!(await CommentaryLinkRoute.follow(.link(Self.link), in: fake.window)))
            #expect(fake.tab.pane.commentaryPlace == nil)
            #expect(fake.tab.workspace.selectedChapterNumber == 23)
        }
        let pane = StudyPaneState()
        let lookup = pane.beginLink()
        pane.showCommentary(.note(Self.note), homeModuleID: "NIC", shown: [])
        pane.readerShows([LampVersification.Chapter(book: 1, chapter: 1)], homeModuleID: "NIC", installedCommentaryIDs: ["NIC"])
        #expect(pane.isLatestLink(lookup), "the reader arriving overtakes nothing")
        pane.returnToReader(because: .back, installedCommentaryIDs: ["NIC"])
        #expect(!pane.isLatestLink(lookup))
    }

    // MARK: Rule B: can the reader show this passage

    /// An English-numbered New Testament has no Genesis: the reader stays,
    /// and the note still opens in the pane. A plan reading that cannot show
    /// the passage is left first; one that can is moved within.
    @Test func theReaderMovesOnlyWhereItCanShowThePassage() async {
        let english = CommentaryReaderNumbering(versification: .standard(.english), titleVerses: [])
        let newTestament = Self.whole(.english).filter { $0.key >= 40 }
        #expect(english.readerMove(1_001_001, chapterCounts: newTestament) == .stay)
        #expect(english.readerMove(43_003_016, chapterCounts: newTestament) == .open(43_003_016))
        #expect(english.readerMove(43_003_016, chapterCounts: newTestament, planReadings: [19_023_001...19_023_006])
                == .leavePlanAndOpen(43_003_016))
        #expect(english.readerMove(43_003_016, chapterCounts: newTestament, planReadings: [43_003_001...43_003_036])
                == .open(43_003_016))
        // A chapter past the translation's: no move.
        #expect(english.readerMove(43_022_001, chapterCounts: newTestament) == .stay)

        let fake = Fake()
        fake.chapterCounts = newTestament
        #expect(await CommentaryLinkRoute.follow(.link(Self.link), in: fake.window))
        #expect(fake.tab.workspace.selectedChapterNumber == 23, "no Genesis to open")
        #expect(fake.tab.pane.commentaryPlace == .note(Self.note), "the note still opens")

        let plan = Fake()
        plan.planReadings = [19_023_001...19_023_006]
        #expect(await CommentaryLinkRoute.follow(.destination(.place(.note(Self.note))), in: plan.window))
        #expect(plan.leftPlan)
        #expect(plan.tab.workspace.selectedVerseReference == 1_001_001)
    }

    // MARK: Previews, home, books, and a chosen verse

    /// A passage previewed in the reader's numbering: the Septuagint shows
    /// the English Psalm 51:1 as its 50:3.
    @Test func aPreviewIsInTheReadersNumbering() {
        let septuagint = CommentaryReaderNumbering(versification: .standard(.septuagint), titleVerses: [])
        let english = CommentaryReaderNumbering(versification: .standard(.english), titleVerses: [])
        #expect(CommentaryPreview.passage(19_051_001, through: nil, in: septuagint).map { $0.start } == 19_050_003)
        #expect(CommentaryPreview.passage(19_051_001, through: nil, in: english).map { $0.start } == 19_051_001)
        #expect(CommentaryPreview.passage(19_051_001, through: nil, in: nil).map { $0.start } == 19_051_001)
        // A passage the numbering has no verse for previews nothing.
        #expect(CommentaryPreview.passage(1_035_021, through: nil, in: septuagint) == nil)
    }

    /// The Russian Romans 14 shows the English 14 and 16, read with the
    /// passages earlier chapters start: a note filed under 15 running into
    /// 16 is drawn there, so a link to it is at home.
    @Test func homeIsWhereTheDocumentDrawsTheNote() {
        func unit(_ id: String, chapter: Int, start: Int, end: Int? = nil, order: Int) -> LampCommentaryUnit {
            LampCommentaryUnit(
                unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: chapter,
                startReference: start, endReference: end, unitType: "verse", level: 2, commentary: "Words of \(id).", orderIndex: order
            )
        }
        let across = unit("across", chapter: 15, start: 45_015_030, end: 45_016_002, order: 2)
        let document = CommentaryDocument.build(title: "Romans 14", pages: [
            LampCommentaryPage(units: [unit("fourteen", chapter: 14, start: 45_014_001, order: 1)]),
            LampCommentaryPage(units: [across, unit("sixteen", chapter: 16, start: 45_016_005, order: 3)]),
        ], style: CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif))
        let shown = [LampVersification.Chapter(book: 45, chapter: 14), LampVersification.Chapter(book: 45, chapter: 16)]
        let note = CommentaryNotePlace(moduleID: "NIC", bookNumber: 45, chapterNumber: 15, unitID: "across")
        let drawn = { (note: CommentaryNotePlace) -> Bool? in document.location(of: .note(note)) != nil }
        #expect(document.location(of: .note(note)) != nil)
        let pane = StudyPaneState()
        pane.showCommentary(.note(note), homeModuleID: "NIC", shown: shown, drawn: drawn)
        #expect(pane.commentaryPlace == nil, "at home, drawn")
        #expect(pane.placeLanding?.place == .note(note))
        // A note filed under 14 the document does not draw is away.
        let missing = CommentaryNotePlace(moduleID: "NIC", bookNumber: 45, chapterNumber: 14, unitID: "gone")
        pane.showCommentary(.note(missing), homeModuleID: "NIC", shown: shown, drawn: drawn)
        #expect(pane.commentaryPlace == .note(missing))
        // Away at the note filed under 15, the document drawing it brings it
        // home.
        pane.showCommentary(.note(note), homeModuleID: "NIC", shown: shown)
        #expect(pane.commentaryPlace == .note(note), "no document up: filed under 15, away")
        #expect(pane.readerShows(shown, homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: drawn))
        #expect(pane.commentaryPlace == nil)
    }

    /// A commentary's link to a book's section opens Books only where the
    /// book still has the section; else its web address.
    @Test func aBookSectionIsReadBeforeBooksOpen() async {
        let section = LampBookSection(
            id: "ATLAS/maps", moduleID: "ATLAS", sectionID: "maps", type: "chapter", title: "Maps",
            depth: 0, orderIndex: 0, contentJSON: "[]", content: ""
        )
        func opens(_ link: LampApplicationLink, books: [String] = ["ATLAS"]) async -> Bool {
            await CommentaryBookLink.opens(link, bookIDs: books) { _ in [section] }
        }
        #expect(await opens(.book(moduleID: "ATLAS", sectionID: "maps", anchor: nil)))
        #expect(!(await opens(.book(moduleID: "ATLAS", sectionID: "renamed", anchor: nil))))
        #expect(await opens(.book(moduleID: "ATLAS", sectionID: nil, anchor: nil)), "the book alone")
        #expect(!(await opens(.book(moduleID: "ATLAS", sectionID: "maps", anchor: nil), books: [])), "not installed")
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
            scrollLink = ReaderScrollLink(defaults: try #require(UserDefaults(suiteName: "CommentaryLinkRequestTests-\(UUID().uuidString)")))
            scrollLink.isLinked = true
            coordinator.attach(to: scrollView)
            coordinator.scrollLink = scrollLink
            coordinator.pane = state
        }

        func apply(_ document: CommentaryDocument, sync: CommentaryReaderSync?) {
            coordinator.apply(document: document, readerSync: sync, focusedReference: nil, landing: state.placeLanding)
            scrollView.tile()
            window.contentView?.layoutSubtreeIfNeeded()
        }

        func topOffset() throws -> Int {
            let textView = try #require(scrollView.documentView as? NSTextView)
            let layoutManager = try #require(textView.textLayoutManager)
            let y = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y + 10
            let fragment = try #require(layoutManager.textLayoutFragment(for: CGPoint(x: 1, y: y)))
            return layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        }

        func close() {
            coordinator.detach()
            window.close()
        }
    }

    /// Back from front matter on a verse chosen, the chapter's document and
    /// a new sync arriving in one update: the pane lands on the verse chosen,
    /// and is not then placed again at the reader's top edge.
    @Test func aChosenVerseIsKeptWhenADocumentAndItsSyncArriveTogether() throws {
        let long = String(repeating: "Paul's anguish for his people. ", count: 200)
        func chapter(_ title: String) -> CommentaryDocument {
            CommentaryDocument.build(title: title, pages: [LampCommentaryPage(units: [1, 6, 15].enumerated().map { index, verse in
                LampCommentaryUnit(
                    unitID: "r\(verse)", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 9,
                    startReference: 45_009_000 + verse, endReference: nil, unitType: "verse", level: 2,
                    commentary: long, orderIndex: index + 1
                )
            })], style: CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif))
        }
        let before = chapter("Romans 9")
        let after = chapter("Romans 9 ")
        let atFifteen = try #require(after.target(for: 45_009_015).flatMap(after.location(of:)))
        let pane = try Pane()
        defer { pane.close() }
        pane.scrollLink.readerDidScroll(to: 45_009_001)
        pane.apply(before, sync: nil)
        pane.state.showCommentary(CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "intro"))
        #expect(pane.state.returnToReader(because: .verseChosen(45_009_015), installedCommentaryIDs: ["NIC"]))
        pane.apply(after, sync: CommentaryReaderSync(mapping: nil, loaded: [], source: "another"))
        #expect(try pane.topOffset() == atFifteen, "the verse chosen, not the reader's top edge")
    }
}
