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
        var released = true
        var defaultTranslation: String?
        let arrivals = CommentaryLinkArrivals()

        init() {
            let workspace = ReaderWorkspace()
            workspace.selectPassage(translationID: "KJV", bookNumber: 19, chapterNumber: 23)
            let pane = StudyPaneState()
            tab = CommentaryLinkRoute.Tab(workspace: workspace, pane: pane)
            current = pane
        }

        var window: CommentaryLinkRoute.Window {
            CommentaryLinkRoute.Window(
                ready: {
                    while !self.released { await Task.yield() }
                    self.loaded = true
                },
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
                show: { self.shown.append($0) },
                defaultTranslation: { self.defaultTranslation },
                arrivals: arrivals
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
        pane.readerShows([LampVersification.Chapter(book: 1, chapter: 1)], homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: { _ in true })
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

    // MARK: Codex, round 3

    /// A book's link, read in Books, comes with its destination and its
    /// lookup: another link followed in Books, or Books left, while the
    /// request reads the translation drops it.
    @Test func aBooksLookupStaysTheRequestsToken() async {
        let fake = Fake()
        var booksLookupLatest = true
        let counts = fake.chapterCounts
        let window = { () -> CommentaryLinkRoute.Window in
            var window = fake.window
            window.chapterCounts = { _ in
                booksLookupLatest = false
                return counts
            }
            return window
        }()
        #expect(!(await CommentaryLinkRoute.follow(.destination(.place(.note(Self.note))), in: window, origin: { booksLookupLatest })))
        #expect(fake.tab.pane.commentaryPlace == nil)
        #expect(fake.tab.workspace.selectedChapterNumber == 23)
    }

    /// A pane's link lands only while its tab is on screen.
    @Test func aPanesLinkNeedsItsTabOnScreen() {
        let pane = StudyPaneState()
        let lookup = pane.beginLink()
        #expect(pane.isLinkWanted(lookup))
        pane.isOnScreen = false
        #expect(!pane.isLinkWanted(lookup))
        pane.isOnScreen = true
        #expect(pane.isLinkWanted(lookup))
    }

    /// Coverage is read for the translation the request captured, and a
    /// switch of translation while it was read is not undone: the reader
    /// stays, the note still opens in the pane.
    @Test func coverageIsTheCapturedTranslations() async {
        let fake = Fake()
        var asked: [String] = []
        let counts = fake.chapterCounts
        let window = { () -> CommentaryLinkRoute.Window in
            var window = fake.window
            window.chapterCounts = { id in
                asked.append(id)
                fake.tab.workspace.selectPassage(translationID: "WEB", bookNumber: 40, chapterNumber: 5)
                return counts
            }
            return window
        }()
        #expect(await CommentaryLinkRoute.follow(.link(Self.link), in: window))
        #expect(asked == ["KJV"])
        #expect(fake.tab.workspace.selectedTranslationID == "WEB")
        #expect(fake.tab.workspace.selectedChapterNumber == 5, "the switch stands")
        #expect(fake.tab.pane.commentaryPlace == .note(Self.note))
    }

    /// A see-note citation carries its own passage: the address read back
    /// gives it, so a reference drawn as a note's place counts as drawn.
    @Test func aSeeNoteCitationCarriesItsPassage() throws {
        let passage = LampBookPassage(start: 45_008_003, end: 45_008_004)
        let target = LampLinkTarget(startReference: 45_008_001, unit: "flesh")
        let link = try #require(CommentaryLink(passage: passage, footnote: nil, linkTarget: nil, scriptureTarget: target, web: nil, moduleID: "NIC"))
        guard case .place(let note, let web?) = link else {
            Issue.record("not a place with its passage: \(link)")
            return
        }
        let url = try #require(BookTextLink.place(note, web: web).url)
        #expect(BookTextLink.citedPassage(of: url) == ScriptureAnnotationLink(startReference: 45_008_003, endReference: 45_008_004))
        // A link's web address is no cited passage.
        let away = try #require(BookTextLink.place(note, web: URL(string: "https://example.com")).url)
        #expect(BookTextLink.citedPassage(of: away) == nil)

        // Drawn as a note's place in a unit's blocks, the same reference in
        // the unit's stored links is not appended again.
        let json = #"""
        [{"type":"paragraph","content":{"text":"As Rom 8:3 says.","annotations":[
          {"type":"scripture","start":3,"end":10,"data":{"sv":45008003,"ev":45008004,"target":{"sv":45008001,"unit":"flesh"}}}]}}]
        """#
        let document = CommentaryDocument.build(title: "Romans 8", pages: [LampCommentaryPage(units: [LampCommentaryUnit(
            unitID: "u", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
            startReference: 45_008_003, endReference: nil, unitType: "verse", level: 2, commentary: "As Rom 8:3 says.",
            scriptureLinks: [LampScriptureLink(text: "Rom 8:3", startReference: 45_008_003, endReference: 45_008_004)],
            orderIndex: 1, blocksJSON: json
        )])], style: CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif))
        #expect(document.text.string.components(separatedBy: "Rom 8:3").count == 2, "drawn once: \(document.text.string)")
    }

    /// The fallback preview carries its mapped passage and its translation
    /// together, and the preview reads that translation, not the one
    /// selected apart from it.
    @Test func aPreviewCarriesItsTranslation() {
        let septuagint = CommentaryReaderNumbering(versification: .standard(.septuagint), titleVerses: [])
        #expect(CommentaryPreview.target(19_051_001, through: nil, in: septuagint, translationID: "LXX")
                == CommentaryPreviewTarget(start: 19_050_003, end: nil, translationID: "LXX"))
        let kjv = LampInstalledModule(id: "KJV", kind: .translation, name: "KJV")
        let lxx = LampInstalledModule(id: "LXX", kind: .translation, name: "LXX")
        #expect(ScriptureReferencePopover.translation("LXX", installed: [kjv, lxx], selected: kjv)?.id == "LXX")
        #expect(ScriptureReferencePopover.translation(nil, installed: [kjv, lxx], selected: lxx)?.id == "LXX")
        #expect(ScriptureReferencePopover.translation("GONE", installed: [kjv, lxx], selected: kjv) == nil, "never the selected one")
    }

    /// Reinstalled under the same id, a commentary's new note filed in the
    /// chapter shown, which the cached home document does not draw, is away,
    /// as the pane's state holds it, so its page is read and landed on.
    @Test func aNoteTheHomeDocumentLacksIsAway() {
        let note = CommentaryNotePlace(moduleID: "NIC", bookNumber: 39, chapterNumber: 4, unitID: "new")
        let shown = [LampVersification.Chapter(book: 39, chapter: 4)]
        func resolve(_ drawn: Bool?) -> CommentaryPaneContent {
            .resolve(place: .note(note), homeModuleID: "NIC", installedModuleIDs: ["NIC"], hasChapter: true, shown: shown, drawn: drawn)
        }
        #expect(resolve(false) == .away(note))
        #expect(resolve(true) == .chapter)
        #expect(resolve(nil) == .away(note), "no document up: away until one draws it (Codex, round 5)")
        let pane = StudyPaneState()
        pane.showCommentary(.note(note), homeModuleID: "NIC", shown: shown, drawn: { _ in false })
        #expect(pane.commentaryPlace == .note(note))
        #expect(pane.placeLanding?.place == .note(note))
    }

    // MARK: Codex, round 4

    /// A see-note citation with no note to open previews its own passage in
    /// the reader's numbering and translation: beside the Septuagint, the
    /// English Psalm 51:1 is its 50:3. The resolver's passage only where no
    /// citation gives one.
    @Test func aCitationsFallbackIsMapped() {
        let septuagint = CommentaryReaderNumbering(versification: .standard(.septuagint), titleVerses: [])
        #expect(CommentaryPreview.fallback(cited: (19_051_001, nil), resolved: (19_052_001, nil), in: septuagint, translationID: "LXX")
                == CommentaryPreviewTarget(start: 19_050_003, end: nil, translationID: "LXX"))
        #expect(CommentaryPreview.fallback(cited: nil, resolved: (19_051_001, nil), in: septuagint, translationID: "LXX")
                == CommentaryPreviewTarget(start: 19_050_003, end: nil, translationID: "LXX"))
        #expect(CommentaryPreview.fallback(cited: nil, resolved: nil, in: septuagint, translationID: "LXX") == nil)
    }

    /// Books takes the reader tab and its token at the click: a newer link
    /// begun while Books read the first wins, and the first, handed on
    /// after, lands nowhere.
    @Test func booksTakesItsTokenAtTheClick() async {
        let fake = Fake()
        let pending = CommentaryLinkRoute.begin(in: fake.window)
        let newer = CommentaryNotePlace(moduleID: "NIC", bookNumber: 43, chapterNumber: 3, unitID: "love", startReference: 43_003_016)
        #expect(await CommentaryLinkRoute.follow(.destination(.place(.note(newer))), in: fake.window))
        #expect(!(await CommentaryLinkRoute.follow(.destination(.place(.note(Self.note))), in: fake.window, pending: pending)))
        #expect(fake.tab.pane.commentaryPlace == .note(newer), "the newer link stands")
        // Begun with no link after it, it lands in its own tab.
        let alone = Fake()
        let first = CommentaryLinkRoute.begin(in: alone.window)
        #expect(await CommentaryLinkRoute.follow(.destination(.place(.note(Self.note))), in: alone.window, pending: first))
        #expect(alone.tab.pane.commentaryPlace == .note(Self.note))
    }

    /// Every section chosen in the pane, by the contents menu, Previous and
    /// Next as by an inline link, overtakes a link still being read.
    @Test func aSectionChosenOvertakesALink() {
        let pane = StudyPaneState()
        let lookup = pane.beginLink()
        pane.showCommentary(CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 45, sectionID: "themes"))
        #expect(!pane.isLinkWanted(lookup))
    }

    /// A link to the last child of a tall figure lands on that child, where
    /// the figure's view says it stands, not at the figure's top. Hosted:
    /// the child's top is set as the view reports it.
    @Test func aFigureChildIsLandedOn() throws {
        let long = String(repeating: "The figure shows the temple courts. ", count: 200)
        let figure = #"""
        [{"type":"paragraph","content":{"text":"Before the figure."}},
         {"type":"figure","id":"temple","title":{"text":"The Temple"},"children":[
           {"type":"paragraph","id":"court","content":{"text":"The court."}},
           {"type":"paragraph","id":"porch","content":{"text":"The porch."}},
           {"type":"paragraph","id":"holy","content":{"text":"The holy place."}}]},
         {"type":"paragraph","content":{"text":"\#(long)"}}]
        """#
        let document = CommentaryDocument.build(title: "Ezekiel 40", pages: [LampCommentaryPage(units: [LampCommentaryUnit(
            unitID: "u", moduleID: "NIC", moduleName: "NIC", bookNumber: 26, chapterNumber: 40,
            startReference: 26_040_001, endReference: nil, unitType: "verse", level: 2, commentary: "Before the figure.",
            orderIndex: 1, blocksJSON: figure
        )])], style: CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif))
        let holy = CommentaryPlace.note(CommentaryNotePlace(
            moduleID: "NIC", bookNumber: 26, chapterNumber: 40, unitID: "u", block: LampBlockAnchor(block: 1, child: 2)
        ))
        let whole = CommentaryPlace.note(CommentaryNotePlace(
            moduleID: "NIC", bookNumber: 26, chapterNumber: 40, unitID: "u", block: LampBlockAnchor(block: 1)
        ))
        #expect(document.child(of: holy) == 2)
        #expect(document.child(of: whole) == nil)
        let offset = try #require(document.location(of: holy))
        let attachment = try #require(document.text.attribute(.attachment, at: offset, effectiveRange: nil) as? CommentaryBlockAttachment)

        let pane = try Pane()
        defer { pane.close() }
        pane.apply(document, sync: nil)
        let textView = try #require(pane.scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let location = try #require(layoutManager.location(layoutManager.documentRange.location, offsetBy: offset))
        layoutManager.ensureLayout(for: NSTextRange(location: location))
        // The figure's own top, under the space above its paragraph.
        let fragment = try #require(layoutManager.textLayoutFragment(for: location))
        let line = try #require(fragment.textLineFragments.first)
        #expect(line.typographicBounds.minY > 1, "there is a space above to tell apart")
        let figureTop = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + textView.textContainerOrigin.y

        // A link to the figure shows it from its top: placed by its line's
        // baseline, which it stands on, only its bottom edge showed.
        pane.state.showCommentary(whole, homeModuleID: "NIC", shown: [LampVersification.Chapter(book: 26, chapter: 40)])
        pane.coordinator.land(try #require(pane.state.placeLanding))
        #expect(attachment.height(at: textView.textContainer?.size.width ?? 0, in: layoutManager) > 40)
        #expect(abs(pane.scrollView.contentView.bounds.minY - (figureTop - 6)) < 1, "the figure's top")

        attachment.setChildTop(400, of: 2, in: layoutManager)
        pane.state.showCommentary(holy, homeModuleID: "NIC", shown: [LampVersification.Chapter(book: 26, chapter: 40)])
        pane.coordinator.land(try #require(pane.state.placeLanding))
        #expect(abs(pane.scrollView.contentView.bounds.minY - (figureTop + 400 - 6)) < 1, "the child's top, not the figure's")

        // The child's top reported later, as a view reports it once drawn:
        // the pin moves to it.
        attachment.setChildTop(520, of: 2, in: layoutManager)
        pane.coordinator.pinNeedsPlacing()
        #expect(abs(pane.scrollView.contentView.bounds.minY - (figureTop + 520 - 6)) < 1)
    }

    // MARK: Codex, round 5

    /// A blank tab has no translation: the passage opens in the one a
    /// passage opens in by default, as the ordinary passage route takes it.
    @Test func aBlankTabOpensThePassageInTheDefaultTranslation() async {
        let fake = Fake()
        fake.tab = CommentaryLinkRoute.Tab(workspace: ReaderWorkspace(), pane: fake.current)
        fake.defaultTranslation = "KJV"
        #expect(fake.tab.workspace.selectedTranslationID == nil)
        #expect(await CommentaryLinkRoute.follow(.link(Self.link), in: fake.window))
        #expect(fake.tab.workspace.selectedTranslationID == "KJV")
        #expect(fake.tab.workspace.selectedVerseReference == 1_001_001)
        #expect(fake.tab.pane.commentaryPlace == .note(Self.note))
    }

    /// Away at a note whose chapter the reader arrived at, the pane stays
    /// away until the home document says it draws the note: a chapter cached
    /// before the commentary was installed again may not.
    @Test func anAwayNoteWaitsForTheHomeDocument() {
        let note = CommentaryNotePlace(moduleID: "NIC", bookNumber: 39, chapterNumber: 4, unitID: "new")
        let shown = [LampVersification.Chapter(book: 39, chapter: 4)]
        let pane = StudyPaneState()
        pane.showCommentary(.note(note), homeModuleID: "NIC", shown: [])
        #expect(!pane.readerShows(shown, homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: { _ in nil }))
        #expect(pane.commentaryPlace == .note(note), "not yet adopted: away")
        #expect(!pane.readerShows(shown, homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: { _ in false }))
        #expect(pane.commentaryPlace == .note(note), "the cached chapter lacks it: away")
        #expect(pane.readerShows(shown, homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: { _ in true }))
        #expect(pane.commentaryPlace == nil)
    }

    /// A citation the reader's numbering has no verse for previews nothing:
    /// the Septuagint omits Genesis 35:21. A passage the resolver gave goes
    /// the link's own way.
    @Test func anUnmappableCitationPreviewsNothing() {
        let septuagint = CommentaryReaderNumbering(versification: .standard(.septuagint), titleVerses: [])
        #expect(CommentaryPreview.fallbackAction(cited: (1_035_021, nil), resolved: nil, in: septuagint, translationID: "LXX") == .nothing)
        #expect(CommentaryPreview.fallbackAction(cited: nil, resolved: (1_035_021, nil), in: septuagint, translationID: "LXX") == .linkOwnWay)
        #expect(CommentaryPreview.fallbackAction(cited: (19_051_001, nil), resolved: nil, in: septuagint, translationID: "LXX")
                == .preview(CommentaryPreviewTarget(start: 19_050_003, end: nil, translationID: "LXX")))
    }

    /// Two panes at two widths keep their own figure children's tops.
    @Test func childTopsArePerPane() throws {
        let document = CommentaryDocument.build(title: "Ezekiel 40", pages: [LampCommentaryPage(units: [LampCommentaryUnit(
            unitID: "u", moduleID: "NIC", moduleName: "NIC", bookNumber: 26, chapterNumber: 40,
            startReference: 26_040_001, endReference: nil, unitType: "verse", level: 2, commentary: "Figure.", orderIndex: 1,
            blocksJSON: #"[{"type":"figure","title":{"text":"The Temple"},"children":[{"type":"paragraph","content":{"text":"Court."}}]}]"#
        )])], style: CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif))
        var found: CommentaryBlockAttachment?
        document.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.text.length)) { value, _, _ in
            if let attachment = value as? CommentaryBlockAttachment { found = attachment }
        }
        let attachment = try #require(found)
        let narrow = NSTextLayoutManager(), wide = NSTextLayoutManager()
        #expect(attachment.setChildTop(400, of: 0, in: narrow))
        #expect(attachment.setChildTop(250, of: 0, in: wide))
        #expect(!attachment.setChildTop(250, of: 0, in: wide), "unchanged")
        #expect(attachment.childTop(of: 0, in: narrow) == 400)
        #expect(attachment.childTop(of: 0, in: wide) == 250)
    }

    /// A launch link waiting for the window is overtaken by one that arrived
    /// after it, which lands; the first takes no token when it wakes.
    @Test func linksLandInTheOrderTheyArrived() async {
        let fake = Fake()
        fake.released = false
        let later = CommentaryNotePlace(moduleID: "NIC", bookNumber: 43, chapterNumber: 3, unitID: "love", startReference: 43_003_016)
        let first = Task { await CommentaryLinkRoute.follow(.destination(.place(.note(Self.note))), in: fake.window) }
        await Task.yield()
        fake.released = true
        #expect(await CommentaryLinkRoute.follow(.destination(.place(.note(later))), in: fake.window))
        #expect(!(await first.value), "the launch link arrived first")
        #expect(fake.tab.pane.commentaryPlace == .note(later))
    }

    /// The pane in a window never put on screen.
    @MainActor
    private final class Pane {
        let window: NSWindow
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView: CommentaryScrollView
        private let temporary = TemporaryDefaults("CommentaryLinkRequestTests-")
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
            defer { temporary.remove() }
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
