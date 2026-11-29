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
            == BookAnchorLanding(blockIndex: 1, child: BookAnchorChildScrollID(anchor: "map-1")))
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
}
