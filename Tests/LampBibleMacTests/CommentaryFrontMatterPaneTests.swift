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

    @Test func backAnotherCommentaryOrAVerseReturnsButNotScrollingOrAChapter() {
        #expect(CommentaryPaneContent.returnsToReader(on: .back))
        #expect(CommentaryPaneContent.returnsToReader(on: .commentaryChosen))
        #expect(CommentaryPaneContent.returnsToReader(on: .verseSelected(45_008_001)))
        // A chapter change clears the selected verse: not a selection.
        #expect(!CommentaryPaneContent.returnsToReader(on: .verseSelected(nil)))
        #expect(!CommentaryPaneContent.returnsToReader(on: .chapterChanged))
        #expect(!CommentaryPaneContent.returnsToReader(on: .scrolled))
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
        #expect(pane.top == 0, "front matter opens at its top")

        var sent: [Int] = []
        let watch = pane.scrollLink.toolAnchors.sink { sent.append($0) }
        defer { watch.cancel() }
        pane.scrollLink.readerAnchors.send(45_008_020)
        #expect(pane.top == 0)
        pane.coordinator.follow(45_008_001)
        pane.coordinator.follow(45_008_020)
        #expect(pane.top == 0)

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

    /// Back from front matter, the chapter opens where the reader is; with a
    /// verse selected while away, at that verse.
    @Test func returningShowsTheChapterAtTheReadersVerse() throws {
        let chapter = chapter()
        let atTen = try #require(chapter.target(for: 45_008_010).flatMap(chapter.location(of:)))
        let atTwenty = try #require(chapter.target(for: 45_008_020).flatMap(chapter.location(of:)))

        let pane = try Pane()
        defer { pane.close() }
        pane.coordinator.follow(nil)
        pane.show(chapter)
        pane.show(try frontMatter())
        #expect(pane.top == 0)
        pane.scrollLink.readerDidScroll(to: 45_008_010)
        pane.show(chapter)
        #expect(try pane.topOffset() == atTen)

        // A verse selected while away: the chapter opens there.
        pane.show(try frontMatter())
        pane.coordinator.follow(45_008_020)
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
}
