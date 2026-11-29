import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct BookAnchorSupportTests {
    private func paragraph(_ id: String?) -> LampBookContentBlock {
        LampBookContentBlock(type: "paragraph", content: LampBookAnnotatedText(text: "Words"), id: id)
    }

    private func figure(_ id: String?, children: [String?]) -> LampBookContentBlock {
        LampBookContentBlock(
            type: "figure", id: id,
            children: children.map { LampBookContentBlock(type: "image", mediaID: "m", id: $0) }
        )
    }

    @Test func findsATopLevelBlockByItsID() {
        let blocks = BookAnchorIDs.of([paragraph(nil), paragraph("intro"), paragraph("fig-2")])
        #expect(BookAnchor.find("fig-2", in: blocks) == .block(2))
        #expect(BookAnchor.find("intro", in: blocks) == .block(1))
    }

    @Test func findsAFiguresChildInItsFigure() {
        let blocks = BookAnchorIDs.of([
            paragraph("p1"),
            figure("fig-1", children: [nil, "map-1", "chart-1"]),
        ])
        #expect(blocks[1].childIDs == [nil, "map-1", "chart-1"])
        #expect(BookAnchor.find("map-1", in: blocks) == .child(block: 1, child: 1))
        #expect(BookAnchor.find("map-1", in: blocks)?.blockIndex == 1)
        // The figure itself is a block like any other.
        #expect(BookAnchor.find("fig-1", in: blocks) == .block(1))
    }

    @Test func findsNothingWhereNoBlockHasTheAnchor() {
        let blocks = BookAnchorIDs.of([paragraph(nil), figure(nil, children: [nil])])
        #expect(BookAnchor.find("missing", in: blocks) == nil)
        // An empty anchor is none, not a match for a block with no id.
        #expect(BookAnchor.find("", in: blocks) == nil)
        #expect(BookAnchor.find("x", in: []) == nil)
        // By bytes: the same word spelled with a combining accent is
        // another anchor.
        #expect(BookAnchor.find("Cafe\u{301}", in: [BookAnchorIDs(id: "Caf\u{E9}")]) == nil)
    }

    @Test func aDuplicatedAnchorFindsTheFirstInTheOrderDrawn() {
        #expect(BookAnchor.find("x", in: [
            BookAnchorIDs(id: "a"), BookAnchorIDs(id: "x"), BookAnchorIDs(id: "x"),
        ]) == .block(1))
        // A figure before its own children.
        #expect(BookAnchor.find("x", in: [BookAnchorIDs(id: "x", childIDs: ["x"])]) == .block(0))
        // An earlier figure's child before a later block.
        #expect(BookAnchor.find("x", in: [
            BookAnchorIDs(id: "f", childIDs: ["y", "x", "x"]), BookAnchorIDs(id: "x"),
        ]) == .child(block: 0, child: 1))
    }

    @Test func aRequestLandsOnlyInItsOwnSection() {
        let blocks = BookAnchorIDs.of([paragraph("p1"), figure("fig-1", children: ["map-1"])])
        let request = BookAnchorRequest(sectionRowID: "row-2", anchor: "p1", serial: 1)
        // Another section's reader leaves it for that section's.
        #expect(request.landing(inSection: "row-1", blocks: blocks) == nil)
        #expect(request.landing(inSection: "row-2", blocks: blocks)
            == BookAnchorLanding(blockIndex: 0, child: nil))
        // No block has it: the section's top.
        #expect(BookAnchorRequest(sectionRowID: "row-2", anchor: "gone", serial: 2)
            .landing(inSection: "row-2", blocks: blocks) == BookAnchorLanding(blockIndex: -1, child: nil))
        // A figure's child: the figure, then the child within it.
        #expect(BookAnchorRequest(sectionRowID: "row-2", anchor: "map-1", serial: 3)
            .landing(inSection: "row-2", blocks: blocks)
            == BookAnchorLanding(blockIndex: 1, child: BookAnchorChildScrollID(block: 1, child: 0)))
    }

    /// Two children whose ids are the two spellings of "Café" are two
    /// anchors, as `find` tells them apart, so each scrolls to its own: a
    /// scroll id keyed by the `String` took them as one.
    @Test func childrenSpelledAlikeScrollToTheirOwnPlaces() {
        let blocks = BookAnchorIDs.of([
            figure("fig-1", children: ["Caf\u{E9}"]),
            figure("fig-2", children: [nil, "Cafe\u{301}"]),
        ])
        func child(_ anchor: String) -> BookAnchorChildScrollID? {
            BookAnchorRequest(sectionRowID: "row", anchor: anchor, serial: 1)
                .landing(inSection: "row", blocks: blocks)?.child
        }
        let first = child("Caf\u{E9}"), second = child("Cafe\u{301}")
        #expect(first != nil && second != nil)
        #expect(first != second)
        #expect(first == child("Caf\u{E9}"))
    }

    @Test func aLinkToABookGoesToTheInstalledBook() {
        let books = ["NAVE", "Caf\u{E9} Book"]
        #expect(BookPlaceRoute(
            link: .book(moduleID: "NAVE", sectionID: "ch-2", anchor: "fig-2"),
            bookIDs: books, commentaryIDs: []
        ) == .book(moduleID: "NAVE", sectionID: "ch-2", anchor: "fig-2"))
        // A book that is not installed is not this view's to open.
        #expect(BookPlaceRoute(
            link: .book(moduleID: "OTHER", sectionID: "ch-2", anchor: nil),
            bookIDs: books, commentaryIDs: ["OTHER"]
        ) == nil)
        // Nor one spelled otherwise, which SQLite would not find.
        #expect(BookPlaceRoute(
            link: .book(moduleID: "Cafe\u{301} Book", sectionID: nil, anchor: nil),
            bookIDs: books, commentaryIDs: []
        ) == nil)
        // A passage is the reader's.
        #expect(BookPlaceRoute(
            link: .verse(reference: 43_003_016, endReference: nil, translationID: nil),
            bookIDs: books, commentaryIDs: []
        ) == nil)
    }

    @Test func aLinkToANoteGoesToAnInstalledCommentary() {
        #expect(BookPlaceRoute(
            link: .commentaryPassage(
                moduleID: "ESVSB", reference: 43_003_016, endReference: 43_003_018,
                suffix: nil, unit: "jn-3-16", anchor: nil
            ),
            bookIDs: ["ESVSB"], commentaryIDs: ["ESVSB"]
        ) == .commentary(moduleID: "ESVSB", reference: 43_003_016))
        #expect(BookPlaceRoute(
            link: .commentaryPassage(
                moduleID: "NIC", reference: 43_003_016, endReference: nil,
                suffix: nil, unit: nil, anchor: nil
            ),
            bookIDs: ["NIC"], commentaryIDs: ["ESVSB"]
        ) == nil)
        // Front matter opens nothing yet.
        #expect(BookPlaceRoute(
            link: .commentaryFrontMatter(moduleID: "ESVSB", book: 43, sectionID: "intro", anchor: nil),
            bookIDs: [], commentaryIDs: ["ESVSB"]
        ) == nil)
    }

    /// A note on a psalm's title is on verse 0, which the reader opens at
    /// verse 1, whether the note is a link Lamp is opened with or one
    /// followed in a book: one rule, so the two cannot drift apart.
    @Test func aNoteOnVerseZeroOpensVerseOneByEitherRoute() throws {
        for (reference, expected) in [(19_003_000, 19_003_001), (43_003_016, 43_003_016)] {
            let url = try #require(URL(string: "lampbible://commentary?module=ESVSB&sv=\(reference)"))
            #expect(LampDeepLink(url: url) == .reader(reference: expected, translationID: nil))
            let link = try #require(LampApplicationLink(url: url))
            #expect(BookPlaceRoute(link: link, bookIDs: [], commentaryIDs: ["ESVSB"])
                == .commentary(moduleID: "ESVSB", reference: expected))
            #expect(LampDeepLink.readerReference(forNoteAt: reference) == expected)
        }
    }

    private func section(_ sectionID: String, row: String? = nil, in moduleID: String) -> LampBookSection {
        LampBookSection(
            id: row ?? "\(moduleID)/\(sectionID)", moduleID: moduleID, sectionID: sectionID,
            type: "chapter", title: sectionID, depth: 0, orderIndex: 0, contentJSON: "[]", content: ""
        )
    }

    private struct Unreadable: Error {}

    /// A link to a section is looked for in its book before the reader
    /// moves: one the book no longer has opens nothing, so the link opens at
    /// its web address instead of the book at some other section.
    @Test @MainActor func aLinkToASectionTheBookLacksOpensNothing() async {
        let nave = [section("ch-1", in: "NAVE"), section("ch-2", in: "NAVE")]
        var read: [String] = []
        func opening(_ route: BookPlaceRoute) async -> BookPlaceOpening? {
            await route.opening(
                sections: { read.append($0); return $0 == "NAVE" ? nave : [] },
                hasNotes: { _, _, _ in Issue.record("no commentary asked"); return false }
            )
        }
        #expect(await opening(.book(moduleID: "NAVE", sectionID: "ch-2", anchor: "fig-2"))
            == .section(moduleID: "NAVE", section: nave[1], sections: nave, anchor: "fig-2"))
        #expect(await opening(.book(moduleID: "NAVE", sectionID: "ch-9", anchor: "fig-2")) == nil)
        // By bytes: a section spelled otherwise is another section.
        let cafe = [section("Caf\u{E9}", in: "CAFE")]
        #expect(await BookPlaceRoute.book(moduleID: "CAFE", sectionID: "Cafe\u{301}", anchor: nil).opening(
            sections: { _ in cafe }, hasNotes: { _, _, _ in false }
        ) == nil)
        // A book that cannot be read opens nothing.
        #expect(await BookPlaceRoute.book(moduleID: "NAVE", sectionID: "ch-1", anchor: nil).opening(
            sections: { _ in throw Unreadable() }, hasNotes: { _, _, _ in false }
        ) == nil)
        // A link to the book alone opens it without reading it.
        read = []
        #expect(await opening(.book(moduleID: "NAVE", sectionID: nil, anchor: nil)) == .book(moduleID: "NAVE"))
        #expect(read.isEmpty)
    }

    /// A note's link opens the study pane only where the commentary has
    /// notes on the passage's chapter; on a chapter it is silent on, the
    /// pane says "No Commentary Here", so the passage is previewed instead.
    @Test @MainActor func aLinkToANoteOpensOnlyWhereTheCommentaryHasNotes() async {
        var asked: [String] = []
        func opening(_ reference: Int, notesOn chapters: Set<Int>) async -> BookPlaceOpening? {
            await BookPlaceRoute.commentary(moduleID: "ESVSB", reference: reference).opening(
                sections: { _ in Issue.record("no book asked"); return [] },
                hasNotes: { moduleID, book, chapter in
                    asked.append("\(moduleID) \(book):\(chapter)")
                    return chapters.contains(book * 1_000 + chapter)
                }
            )
        }
        #expect(await opening(43_003_016, notesOn: [43_003]) == .commentary(moduleID: "ESVSB", reference: 43_003_016))
        #expect(await opening(43_003_016, notesOn: [43_004]) == nil)
        #expect(asked == ["ESVSB 43:3", "ESVSB 43:3"])
        #expect(await BookPlaceRoute.commentary(moduleID: "ESVSB", reference: 43_003_016).opening(
            sections: { _ in [] }, hasNotes: { _, _, _ in throw Unreadable() }
        ) == nil)
    }

    /// A link to another book, still reading that book's sections when a
    /// link into the open book lands, lands nowhere after it: neither in
    /// the other book nor, had it found nothing, at its web address.
    @Test @MainActor func anOlderLookupLandsNowhereAfterANewerLink() async {
        let nave = [section("ch-1", in: "NAVE"), section("ch-2", in: "NAVE")]
        let open = [section("intro", in: "OPEN")]
        var lookups = BookPlaceLookups()
        var naveRead: CheckedContinuation<[LampBookSection], Never>?
        let first = lookups.begin()
        let older = Task { @MainActor in
            await BookPlaceRoute.book(moduleID: "NAVE", sectionID: "ch-2", anchor: nil).opening(
                sections: { _ in await withCheckedContinuation { naveRead = $0 } },
                hasNotes: { _, _, _ in false }
            )
        }
        while naveRead == nil { await Task.yield() }
        // The open book's sections are read already: this lands first.
        let second = lookups.begin()
        let newer = await BookPlaceRoute.book(moduleID: "OPEN", sectionID: "intro", anchor: nil).opening(
            sections: { _ in open }, hasNotes: { _, _, _ in false }
        )
        #expect(lookups.outcome(of: second, found: newer) == .open(.section(
            moduleID: "OPEN", section: open[0], sections: open, anchor: nil
        )))
        naveRead?.resume(returning: nave)
        let found = await older.value
        #expect(found == .section(moduleID: "NAVE", section: nave[1], sections: nave, anchor: nil))
        #expect(lookups.outcome(of: first, found: found) == .superseded)
        #expect(lookups.outcome(of: first, found: nil) == .superseded)
        // The latest lookup finding nothing opens the link its own way.
        #expect(lookups.outcome(of: second, found: nil) == .otherwise)
        // Moving by hand overtakes the latest too.
        lookups.supersede()
        #expect(lookups.outcome(of: second, found: newer) == .superseded)
    }

    /// A section asked for from outside the reader is its own book's: in
    /// another book with a section of that ID it waits, and in its own book
    /// without one it is used up, so its anchor cannot reach another book.
    @Test func aRequestedSectionIsOnlyItsOwnBooks() {
        let a = [section("intro", in: "A")]
        let b = [section("ch-1", in: "B"), section("ch-2", in: "B")]
        let request = BookSectionRequest(bookID: "A", sectionID: "ch-2")
        // A has lost ch-2: used up there, never taken in B.
        #expect(request.outcome(in: a, openBookID: "A") == .missing)
        #expect(request.outcome(in: b, openBookID: "B") == .notHere)
        // Sections still the last book's as A opens.
        #expect(request.outcome(in: b, openBookID: "A") == .notHere)
        // Found by declared ID or by row.
        #expect(BookSectionRequest(bookID: "B", sectionID: "ch-2").outcome(in: b, openBookID: "B") == .section(b[1]))
        #expect(BookSectionRequest(bookID: "B", sectionID: "B/ch-1").outcome(in: b, openBookID: "B") == .section(b[0]))
        // Naming no book, it is the open book's.
        #expect(BookSectionRequest(bookID: nil, sectionID: "ch-1").outcome(in: b, openBookID: "B") == .section(b[0]))
        #expect(BookSectionRequest(bookID: "B", sectionID: nil).outcome(in: b, openBookID: "B") == .notHere)
        // By bytes.
        #expect(BookSectionRequest(bookID: "C", sectionID: "Cafe\u{301}")
            .outcome(in: [section("Caf\u{E9}", in: "C")], openBookID: "C") == .missing)
    }
}
