import AppKit
import Combine
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Links in a commentary open in the pane (M4 item 3): the policy that makes
/// a place of a link or a see-note citation, the pane at home or away at a
/// note, what ends away, and a landing made once.
@MainActor
struct CommentaryAwayTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)
    private static let long = String(repeating: "The prophet looks to the day of the Lord. ", count: 120)

    private static func chapters(_ pairs: [(Int, Int)]) -> [LampVersification.Chapter] {
        pairs.map { LampVersification.Chapter(book: $0.0, chapter: $0.1) }
    }

    private static func note(_ id: String = "n", module: String = "NIC", book: Int, chapter: Int?) -> CommentaryNotePlace {
        CommentaryNotePlace(moduleID: module, bookNumber: book, chapterNumber: chapter, unitID: id)
    }

    // MARK: The policy

    /// A footnote, then a place (a link's target, or a citation's note),
    /// then a passage, then a web address.
    @Test func theLinkPolicyTable() throws {
        let web = try #require(URL(string: "https://example.com/n"))
        let footnote = LampBookFootnoteMark(id: "n1", number: 1, isMarker: false)
        let passage = LampBookPassage(start: 39_004_001)
        let noteTarget = LampLinkTarget(startReference: 39_004_001, unit: "day")
        let noteLink = LampApplicationLink.commentaryPassage(
            moduleID: "NIC", reference: 39_004_001, endReference: nil, suffix: nil, unit: "day", anchor: nil
        )
        func link(passage: LampBookPassage? = nil, footnote: LampBookFootnoteMark? = nil, target: LampLinkTarget? = nil,
                  scripture: LampLinkTarget? = nil, web: URL? = nil) -> CommentaryLink? {
            CommentaryLink(passage: passage, footnote: footnote, linkTarget: target, scriptureTarget: scripture, web: web, moduleID: "NIC")
        }
        #expect(link(passage: passage, footnote: footnote, target: noteTarget, scripture: noteTarget, web: web) == .note(id: "n1"))
        #expect(link(passage: passage, target: noteTarget, web: web) == .place(noteLink, web: web))
        // A see-note citation opens the note (the owner's call), carrying
        // its own passage as the fallback (Codex, round 3).
        let cited = try #require(ScriptureAnnotationLink(startReference: 39_004_001))
        #expect(link(passage: passage, scripture: noteTarget) == .place(noteLink, web: BookTextLink.passage(cited).url))
        // A citation's note target without its passage is no citation.
        #expect(link(scripture: noteTarget) == nil)
        #expect(link(passage: passage, web: web) == .passage(start: 39_004_001, end: nil))
        #expect(link(web: web) == .web(web))
        // A target naming no place: the address, or nothing.
        #expect(link(target: LampLinkTarget(section: "maps"), web: web) == .web(web))
        #expect(link(target: LampLinkTarget(section: "maps")) == nil)
        // A book's section is a place too (decision 7: Books).
        #expect(link(target: LampLinkTarget(kind: "book", module: "Atlas", section: "maps"))
                == .place(.book(moduleID: "Atlas", sectionID: "maps", anchor: nil), web: nil))
        // Front matter of this commentary.
        #expect(link(target: LampLinkTarget(book: 39, section: "intro", anchor: "a"))
                == .place(.commentaryFrontMatter(moduleID: "NIC", book: 39, sectionID: "intro", anchor: "a"), web: nil))
        // One encoding: what the pane writes reads back as the place.
        let url = try #require(BookTextLink.place(noteLink, web: web).url)
        #expect(BookTextLink(url: url) == .place(noteLink, web: web))
    }

    // MARK: Home and away

    /// The phone's cases: the original's Malachi 3 shows the English 3 and
    /// 4, so a Malachi 4 note is at home; the Septuagint's Psalm 50 shows
    /// the English 51, so 51's note is at home and 50's is away. Another
    /// commentary, or a note filed under no chapter, is away.
    @Test func homeAgainstAway() {
        // The chapter rule a link is first judged by, before a document
        // is up (`isHome`), as the content resolves once the home document
        // agrees (Codex, round 5: a place away waits for the document).
        func resolve(_ note: CommentaryNotePlace, shown: [LampVersification.Chapter], home: String = "NIC") -> CommentaryPaneContent {
            .resolve(
                place: .note(note), homeModuleID: home, installedModuleIDs: ["NIC", "ESVSB"], hasChapter: true, shown: shown,
                drawn: CommentaryPaneContent.isHome(note, homeModuleID: home, shown: shown)
            )
        }
        let malachi = CommentaryReaderNumbering(versification: .standard(.original), titleVerses: []).chaptersShown(book: 39, chapter: 3)
        #expect(resolve(Self.note(book: 39, chapter: 4), shown: malachi) == .chapter)
        let psalm = CommentaryReaderNumbering(versification: .standard(.septuagint), titleVerses: []).chaptersShown(book: 19, chapter: 50)
        #expect(resolve(Self.note(book: 19, chapter: 51), shown: psalm) == .chapter)
        #expect(resolve(Self.note(book: 19, chapter: 50), shown: psalm) == .away(Self.note(book: 19, chapter: 50)))
        #expect(resolve(Self.note(module: "ESVSB", book: 19, chapter: 51), shown: psalm) == .away(Self.note(module: "ESVSB", book: 19, chapter: 51)))
        #expect(resolve(Self.note(book: 19, chapter: nil), shown: psalm) == .away(Self.note(book: 19, chapter: nil)))
        // By bytes: a home commentary spelled otherwise is another.
        #expect(resolve(Self.note(module: "Caf\u{E9}", book: 19, chapter: 51), shown: psalm, home: "Cafe\u{301}")
                == .chapter, "not installed in its own spelling: the reader's chapter")

        // A link's note at home lands there and the pane stays home; one
        // away goes away, and lands there.
        let pane = StudyPaneState()
        pane.showCommentary(.note(Self.note(book: 19, chapter: 51)), homeModuleID: "NIC", shown: psalm)
        #expect(pane.commentaryPlace == nil)
        #expect(pane.placeLanding?.place == .note(Self.note(book: 19, chapter: 51)))
        pane.showCommentary(.note(Self.note(book: 19, chapter: 50)), homeModuleID: "NIC", shown: psalm)
        #expect(pane.commentaryPlace == .note(Self.note(book: 19, chapter: 50)))
        #expect(pane.placeLanding?.place == .note(Self.note(book: 19, chapter: 50)))
        #expect(pane.isAway(installedCommentaryIDs: ["NIC"]))
    }

    /// M3's reasons end away at a note, and the reader arriving at a
    /// chapter that shows it does too, landing on it; moving to a chapter
    /// that does not show it is no reason.
    @Test func theEventsThatEndAway() {
        let malachi4 = CommentaryPlace.note(Self.note(book: 39, chapter: 4))
        for reason in [CommentaryReturnReason.back, .commentaryPicked, .verseChosen(39_003_001)] {
            let pane = StudyPaneState()
            pane.showCommentary(malachi4, homeModuleID: "NIC", shown: Self.chapters([(39, 3)]))
            #expect(pane.commentaryPlace == malachi4)
            #expect(pane.returnToReader(because: reason, installedCommentaryIDs: ["NIC"]))
            #expect(pane.commentaryPlace == nil)
            #expect(pane.placeLanding == nil, "not landed on again on return")
            #expect(pane.commentaryLanding == reason.landingVerse)
        }
        let pane = StudyPaneState()
        pane.showCommentary(malachi4, homeModuleID: "NIC", shown: Self.chapters([(39, 3)]))
        // Malachi 2: nothing.
        #expect(!pane.readerShows(Self.chapters([(39, 2)]), homeModuleID: "NIC", installedCommentaryIDs: ["NIC"]))
        #expect(pane.commentaryPlace == malachi4)
        // Another commentary at home: the note is still away.
        #expect(!pane.readerShows(Self.chapters([(39, 4)]), homeModuleID: "ESVSB", installedCommentaryIDs: ["NIC", "ESVSB"]))
        // The original's Malachi 3, which shows 4: home, landed on the note.
        // No home document up yet: still away (Codex, round 5).
        #expect(!pane.readerShows(Self.chapters([(39, 3), (39, 4)]), homeModuleID: "NIC", installedCommentaryIDs: ["NIC"]))
        #expect(pane.readerShows(Self.chapters([(39, 3), (39, 4)]), homeModuleID: "NIC", installedCommentaryIDs: ["NIC"], drawn: { _ in true }))
        #expect(pane.commentaryPlace == nil)
        #expect(pane.placeLanding?.place == malachi4)
        #expect(pane.commentaryLanding == nil)
        // Front matter is not ended by the reader's chapter.
        pane.showCommentary(CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 39, sectionID: "intro"))
        #expect(!pane.readerShows(Self.chapters([(39, 3), (39, 4)]), homeModuleID: "NIC", installedCommentaryIDs: ["NIC"]))
        #expect(pane.isAway(installedCommentaryIDs: ["NIC"]))
    }

    // MARK: The pane

    private func unit(_ id: String, chapter: Int, start: Int, order: Int, text: String? = nil) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 39, chapterNumber: chapter,
            startReference: start, endReference: nil, unitType: "verse", level: 2,
            commentary: text ?? Self.long, orderIndex: order
        )
    }

    /// Malachi 4 as the pane draws it: two notes on 4:1, then 4:2 and 4:5.
    private func malachi4(away: Bool = false) -> CommentaryDocument {
        let page = LampCommentaryPage(units: [
            unit("one", chapter: 4, start: 39_004_001, order: 1),
            unit("two", chapter: 4, start: 39_004_001, order: 2),
            unit("sun", chapter: 4, start: 39_004_002, order: 3),
            unit("elijah", chapter: 4, start: 39_004_005, order: 4),
        ])
        return CommentaryDocument.build(
            title: "Malachi 4", pages: [page], style: style,
            away: away ? CommentaryUnitPage(moduleID: "NIC", bookNumber: 39, chapterNumber: 4) : nil
        )
    }

    @Test func chatKeepsCommentaryMountedAndAtItsScrollPosition() throws {
        let temporary = TemporaryDefaults("lamp.chat.scroll.")
        defer { temporary.remove() }
        let link = ReaderScrollLink(defaults: temporary.defaults)
        let pane = StudyPaneState(defaults: temporary.defaults, scrollDefaults: temporary.defaults)
        let document = malachi4()
        func content() -> AnyView {
            AnyView(ReaderSidebarContent(showsChat: pane.column == .chat) {
                CommentaryTextPane(document: document, focusedReference: nil, scrollLink: link,
                                   pane: pane, openLink: { _, _ in })
            } chat: {
                Text("Chat")
            })
        }
        func commentary(in view: NSView) -> CommentaryScrollView? {
            if let scroll = view as? CommentaryScrollView { return scroll }
            for child in view.subviews {
                if let scroll = commentary(in: child) { return scroll }
            }
            return nil
        }

        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 410, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        pane.column = .chat
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(commentary(in: host) == nil)

        pane.closeChat()
        host.rootView = content()
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(commentary(in: host))
        link.readerDidScroll(to: 39_004_002)
        let top = scroll.contentView.bounds.minY
        try #require(top > 0)

        // Leave a particular line at the top, not a verse heading.
        scroll.userScrollDidBegin?()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top + 83))
        let line = scroll.contentView.bounds.minY
        try #require(line > top)
        func showChat(_ open: Bool) {
            pane.column = open ? .chat : .study
            host.rootView = content()
            host.layoutSubtreeIfNeeded()
            #expect(commentary(in: host) === scroll)
        }
        let text = try #require(scroll.documentView as? NSTextView)
        try #require(window.makeFirstResponder(text))
        showChat(true)
        #expect(window.firstResponder !== text)
        showChat(false)
        #expect(scroll.contentView.bounds.minY == line)

        showChat(true)
        link.readerUserScrollDidBegin()
        link.readerDidScroll(to: 39_004_005)
        #expect(scroll.contentView.bounds.minY == line)
        showChat(false)
        #expect(scroll.contentView.bounds.minY > line)
    }

    @Test func commentaryOpensANewChapterAtTheReadersVerseAfterChat() throws {
        let pane = try Pane()
        defer { pane.close() }
        let previous = CommentaryDocument.build(
            title: "Malachi 3", pages: [LampCommentaryPage(units: [
                unit("three", chapter: 3, start: 39_003_001, order: 1)
            ])], style: style
        )
        let chapter = malachi4()
        func update(_ document: CommentaryDocument) {
            pane.coordinator.apply(document: document, readerSync: nil, focusedReference: nil, landing: nil)
        }
        pane.scrollLink.readerDidScroll(to: 39_003_001)
        update(previous)
        pane.state.column = .chat
        update(previous)
        pane.scrollLink.readerDidScroll(to: 39_004_005)
        update(chapter)
        let text = try #require(pane.scrollView.documentView as? NSTextView)
        #expect(text.string.hasPrefix(previous.text.string))
        pane.state.closeChat()
        update(chapter)
        #expect(text.string.hasPrefix(chapter.text.string))
        let atFive = try #require(chapter.target(for: 39_004_005).flatMap(chapter.location(of:)))
        #expect(try pane.topOffset() == atFive)
    }

    /// The pane in a window never put on screen.
    @MainActor
    private final class Pane {
        let window: NSWindow
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView: CommentaryScrollView
        private let temporary = TemporaryDefaults("CommentaryAwayTests-")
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

        func topOffset() throws -> Int {
            let textView = try #require(scrollView.documentView as? NSTextView)
            let layoutManager = try #require(textView.textLayoutManager)
            let y = top - textView.textContainerOrigin.y + 10
            let fragment = try #require(layoutManager.textLayoutFragment(for: CGPoint(x: 1, y: y)))
            return layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        }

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

    /// A landing on the second of two notes at 4:1, in the document up:
    /// made at once, made once, and kept against the reader at that verse;
    /// the reader at another verse moves the pane, which follows it again.
    @Test func aLandingIsMadeOnceAndHeldAgainstItsOwnVerse() throws {
        let document = malachi4()
        let two = CommentaryPlace.note(CommentaryNotePlace(moduleID: "NIC", bookNumber: 39, chapterNumber: 4, unitID: "two"))
        let atTwo = try #require(document.location(of: two))
        let atOne = try #require(document.target(for: 39_004_001).flatMap(document.location(of:)))
        let atFive = try #require(document.target(for: 39_004_005).flatMap(document.location(of:)))
        #expect(atTwo != atOne, "by verse the pane reaches the first")

        let pane = try Pane()
        defer { pane.close() }
        pane.scrollLink.readerDidScroll(to: 39_004_005)
        pane.coordinator.follow(nil)
        pane.show(document)
        #expect(try pane.topOffset() == atFive)

        pane.state.showCommentary(two, homeModuleID: "NIC", shown: Self.chapters([(39, 4)]))
        let landing = try #require(pane.state.placeLanding)
        pane.coordinator.land(landing)
        #expect(try pane.topOffset() == atTwo)
        // The reader at 4:1, the note's own verse, does not take it off.
        pane.scrollLink.readerAnchors.send(39_004_001)
        #expect(try pane.topOffset() == atTwo)
        // Made once: the same landing again after the pane moved is not.
        pane.scrollLink.readerAnchors.send(39_004_005)
        #expect(try pane.topOffset() == atFive)
        pane.coordinator.land(landing)
        #expect(try pane.topOffset() == atFive)
    }

    /// A landing waits for a document that draws its place: the chapter up
    /// does not take a note in another, and the away page, when up, does.
    @Test func aLandingWaitsForItsOwnDocument() throws {
        let pane = try Pane()
        defer { pane.close() }
        let chapter3 = CommentaryDocument.build(title: "Malachi 3", pages: [LampCommentaryPage(units: [
            unit("three", chapter: 3, start: 39_003_001, order: 1),
        ])], style: style)
        pane.coordinator.follow(nil)
        pane.show(chapter3)
        let elijah = CommentaryPlace.note(CommentaryNotePlace(moduleID: "NIC", bookNumber: 39, chapterNumber: 4, unitID: "elijah"))
        pane.state.showCommentary(elijah, homeModuleID: "NIC", shown: Self.chapters([(39, 3)]))
        #expect(pane.state.commentaryPlace == elijah, "away")
        let landing = try #require(pane.state.placeLanding)
        pane.coordinator.land(landing)
        #expect(try pane.topOffset() == 0, "not in Malachi 3")
        let away = malachi4(away: true)
        pane.show(away)
        pane.coordinator.land(landing)
        #expect(try pane.topOffset() == away.location(of: elijah))
    }

    /// An away page stands apart: the reader's verse does not move it, and
    /// a person scrolling it reports nothing.
    @Test func anAwayPageNeitherFollowsNorReports() throws {
        let document = malachi4(away: true)
        #expect(document.key.standsApart)
        #expect(!malachi4().key.standsApart)
        let pane = try Pane()
        defer { pane.close() }
        var sent: [Int] = []
        let watch = pane.scrollLink.toolAnchors.sink { sent.append($0) }
        defer { watch.cancel() }
        pane.scrollLink.readerDidScroll(to: 39_004_005)
        pane.coordinator.follow(nil)
        pane.show(document)
        let opened = pane.top
        pane.scrollLink.readerAnchors.send(39_004_005)
        pane.coordinator.follow(39_004_005)
        #expect(pane.top == opened)
        try pane.scroll(to: 1_500)
        #expect(pane.top > 100)
        #expect(sent.isEmpty)
    }

    /// The pane's text opens a place it wrote; a `lamp-book://place` naming
    /// no real place opens nothing, and is handled, not passed to the
    /// system.
    @Test func aForgedPlaceOpensNothing() throws {
        let noteLink = LampApplicationLink.commentaryPassage(
            moduleID: "NIC", reference: 39_004_001, endReference: nil, suffix: nil, unit: nil, anchor: nil
        )
        let json = #"""
        [{"type":"paragraph","content":{"text":"See the day of the Lord.","annotations":[
          {"type":"scripture","start":8,"end":23,"data":{"sv":39004001,"target":{"sv":39004001}}}]}}]
        """#
        let document = CommentaryDocument.build(title: "Malachi 4", pages: [LampCommentaryPage(units: [LampCommentaryUnit(
            unitID: "u", moduleID: "NIC", moduleName: "NIC", bookNumber: 39, chapterNumber: 4,
            startReference: 39_004_001, endReference: nil, unitType: "verse", level: 2, commentary: "See the day of the Lord.",
            orderIndex: 1, blocksJSON: json
        )])], style: style)
        let pane = try Pane()
        defer { pane.close() }
        var opened: [LampApplicationLink] = []
        var cited: [Bool] = []
        var previewed: [URL] = []
        pane.coordinator.openLink = { url, _ in previewed.append(url) }
        pane.coordinator.openPlace = { link, _, isCited, otherwise in
            opened.append(link)
            cited.append(isCited != nil)
            otherwise()
        }
        pane.show(document)
        let textView = try #require(pane.scrollView.documentView as? NSTextView)
        let string = document.text.string as NSString
        let day = string.range(of: "day of the Lord")
        let written = try #require(document.text.attribute(.link, at: day.location, effectiveRange: nil) as? URL)
        let citedPassage = try #require(ScriptureAnnotationLink(startReference: 39_004_001))
        #expect(BookTextLink(url: written) == .place(noteLink, web: BookTextLink.passage(citedPassage).url),
                "the see-note citation is a place carrying its own passage")
        #expect(pane.coordinator.textView(textView, clickedOnLink: written, at: day.location))
        #expect(opened == [noteLink])
        #expect(cited == [true])
        // Where no note opens, its own passage is previewed.
        #expect(previewed.compactMap { LampScriptureLink(previewURL: $0)?.startReference } == [39_004_001])
        // A place that is no place.
        let verse = try #require("lampbible://verse/1001001".addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let forged = try #require(URL(string: "lamp-book://place?to=\(verse)"))
        #expect(pane.coordinator.textView(textView, clickedOnLink: forged, at: day.location))
        #expect(opened == [noteLink])
    }
}
