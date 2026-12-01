import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A commentary link read as the place the pane opens (M4 item 2): core's
/// resolver through `CommentaryLinkReader`, and where each place is in the
/// document the pane draws. On a 2.3 volume compiled into a scratch library.
@MainActor
struct CommentaryPlaceTests {
    private static let module = "PLC_John"
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private static func text(_ words: String) -> String {
        #"{"text":"\#(words)"}"#
    }

    /// John 1–2: two pericopes on 1:19–28 told apart by their ids, two
    /// verses on 1:5 by their suffixes, two pericopes whose ids differ only
    /// in their Unicode form, a prologue section whose subsection, filed in
    /// chapter 2, holds a block `first-sign`, and a verse whose blocks are
    /// a paragraph, one that draws nothing and another. Front matter: an
    /// introduction (a heading, a paragraph that draws nothing, a paragraph)
    /// and an outline nested in it, holding `plan`.
    private static let volume = #"""
    {"meta":{"schemaVersion":"2.3","id":"PLC_John","type":"commentary","seriesAbbrev":"PLC",
             "seriesFull":"Place Notes","title":"Place Notes on John"},
     "book":"John","bookNumber":43,
     "frontMatter":{"sections":[
       {"id":"intro","title":"Introduction","blocks":[
          {"type":"heading","level":2,"id":"author","content":{"text":"Author"}},
          {"type":"paragraph","id":"blank","content":{"text":""}},
          {"type":"paragraph","id":"authorship","content":{"text":"The disciple whom Jesus loved."}}],
        "sections":[{"id":"outline","title":"Outline","blocks":[
          {"type":"paragraph","id":"plan","content":{"text":"The prologue, the signs, the passion."}}]}]}]},
     "chapters":[
      {"chapter":1,
       "sections":[{"id":"prologue","title":"Prologue","sv":43001001,"ev":43002025,
          "blocks":[{"type":"paragraph","content":{"text":"The prologue opens the Gospel."}}],
          "subsections":[{"id":"sign","title":"The First Sign","sv":43002001,"ev":43002011,
             "blocks":[{"type":"paragraph","id":"first-sign","content":{"text":"Water becomes wine."}}]}]}],
       "pericopae":[
          {"id":"witness-one","title":"Witness","sv":43001019,"ev":43001028,"commentary":{"text":"The first note on the witness."}},
          {"id":"witness-two","title":"Witness","sv":43001019,"ev":43001028,"commentary":{"text":"The second note on the witness."}},
          {"id":"caf\#u{E9}","title":"Composed","sv":43001035,"ev":43001036,"commentary":{"text":"Composed."}},
          {"id":"cafe\#u{301}","title":"Decomposed","sv":43001035,"ev":43001036,"commentary":{"text":"Decomposed."}}],
       "verses":[
          {"sv":43001005,"suffix":"a","commentary":{"text":"The light, the first half."}},
          {"sv":43001005,"suffix":"b","commentary":{"text":"The light, the second half."}},
          {"sv":43001014,"blocks":[
             {"type":"paragraph","id":"flesh","content":{"text":"The Word became flesh."}},
             {"type":"paragraph","id":"nothing","content":{"text":""}},
             {"type":"paragraph","id":"glory","content":{"text":"We have seen his glory."}}]}]},
      {"chapter":2,"verses":[{"sv":43002013,"commentary":{"text":"The temple cleansed."}}]}]}
    """#

    private final class Library {
        let root: URL
        let library: LampLibrary

        init() async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-commentary-places-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let archive = root.appendingPathComponent("\(CommentaryPlaceTests.module).lamp")
            _ = try LampModuleCompiler().compile(
                data: Data(CommentaryPlaceTests.volume.utf8), sourceFilename: "\(CommentaryPlaceTests.module).json",
                destinationURL: archive
            )
            library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
            _ = try await library.install(from: archive)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func read(_ link: LampApplicationLink, installed: [String] = [CommentaryPlaceTests.module]) async throws -> CommentaryLinkDestination? {
            try await CommentaryLinkReader.read(link, installed: installed) { [library] in
                try await library.resolveCommentaryLink($0)
            }
        }

        /// The note `link` opens, or a failure naming what it opened.
        func note(_ link: LampApplicationLink) async throws -> CommentaryNotePlace {
            let read = try await read(link)
            guard case .place(.note(let note))? = read else {
                Issue.record("not a note: \(String(describing: read))")
                throw CancellationError()
            }
            return note
        }

        /// The chapter's document, as the pane reads and builds it.
        func chapter(_ number: Int, style: CommentaryTextStyle) async throws -> CommentaryDocument {
            let request = CommentaryChapterRequest(bookNumber: 43, chapterNumber: number, moduleID: CommentaryPlaceTests.module)
            let read = try await CommentaryRead.read(
                request, moduleID: CommentaryPlaceTests.module, library: library, commentaryIDs: [CommentaryPlaceTests.module]
            )
            return CommentaryDocument.build(title: "John \(number)", pages: read.pages, style: style, media: read.media)
        }
    }

    private static func passage(
        _ reference: Int, _ end: Int? = nil, suffix: String? = nil, unit: String? = nil, anchor: String? = nil,
        module: String = module
    ) -> LampApplicationLink {
        .commentaryPassage(moduleID: module, reference: reference, endReference: end, suffix: suffix, unit: unit, anchor: anchor)
    }

    /// Two units on one passage are told apart by `unit`, and by suffix;
    /// a link naming neither opens the first; each lands on its own row,
    /// the second of two rows at one verse too, which landing by the verse
    /// cannot reach.
    @Test func twoUnitsOnOnePassageAreTwoPlaces() async throws {
        let library = try await Library()
        let first = try await library.note(Self.passage(43_001_019, 43_001_028, unit: "witness-one"))
        let second = try await library.note(Self.passage(43_001_019, 43_001_028, unit: "witness-two"))
        let unnamed = try await library.note(Self.passage(43_001_019, 43_001_028))
        #expect(first != second)
        #expect(unnamed == first, "the first in the module's order")
        #expect(first.chapterNumber == 1 && first.startReference == 43_001_019 && first.endReference == 43_001_028)
        let a = try await library.note(Self.passage(43_001_005, suffix: "a"))
        let b = try await library.note(Self.passage(43_001_005, suffix: "b"))
        #expect(a != b)

        let document = try await library.chapter(1, style: style)
        let string = document.text.string as NSString
        let firstAt = try #require(document.location(of: .note(first)))
        let secondAt = try #require(document.location(of: .note(second)))
        #expect(firstAt < string.range(of: "The first note on the witness.").location)
        #expect(secondAt > string.range(of: "The first note on the witness.").location)
        #expect(secondAt < string.range(of: "The second note on the witness.").location)
        // By the verse, the pane reaches the first only.
        let byVerse = try #require(document.target(for: 43_001_019).flatMap(document.location(of:)))
        #expect(byVerse != secondAt, "landing by verse fails the second")
        #expect(document.location(of: .note(a)) != document.location(of: .note(b)))
    }

    /// An anchor in a row below the one linked, filed under the next
    /// chapter, lands there: the note is that row, in chapter 2, at its
    /// block. The chapter 1 document does not hold it.
    @Test func anAnchorInAChildRowFiledUnderTheNextChapter() async throws {
        let library = try await Library()
        let note = try await library.note(Self.passage(43_001_001, 43_002_025, unit: "prologue", anchor: "first-sign"))
        #expect(note.chapterNumber == 2)
        #expect(note.block == LampBlockAnchor(block: 0))
        #expect(note.startReference == 43_002_001)
        let chapter1 = try await library.chapter(1, style: style)
        #expect(chapter1.location(of: .note(note)) == nil)
        let chapter2 = try await library.chapter(2, style: style)
        let at = try #require(chapter2.location(of: .note(note)))
        #expect(at == (chapter2.text.string as NSString).range(of: "Water becomes wine.").location)
        // Without the anchor, the prologue itself, in chapter 1.
        let prologue = try await library.note(Self.passage(43_001_001, 43_002_025, unit: "prologue"))
        #expect(prologue.chapterNumber == 1 && prologue.block == nil)
        #expect(chapter1.location(of: .note(prologue)) != nil)
    }

    /// A block lands where its first piece is drawn; one that draws nothing
    /// lands on the next.
    @Test func aBlockLandsWhereItIsDrawn() async throws {
        let library = try await Library()
        let document = try await library.chapter(1, style: style)
        let string = document.text.string as NSString
        func at(_ anchor: String) async throws -> Int? {
            document.location(of: .note(try await library.note(Self.passage(43_001_014, anchor: anchor))))
        }
        #expect(try await at("flesh") == string.range(of: "The Word became flesh.").location)
        #expect(try await at("glory") == string.range(of: "We have seen his glory.").location)
        #expect(try await at("nothing") == string.range(of: "We have seen his glory.").location, "the next piece")
    }

    /// Ids composed and decomposed are two units, and two places.
    @Test func composedAndDecomposedIdsAreTwo() async throws {
        let library = try await Library()
        let composed = try await library.note(Self.passage(43_001_035, 43_001_036, unit: "caf\u{E9}"))
        let decomposed = try await library.note(Self.passage(43_001_035, 43_001_036, unit: "cafe\u{301}"))
        #expect(composed != decomposed)
        #expect(Set([composed, decomposed]).count == 2)
        // By the bytes of the ids, whatever ids the compiler stored: Swift
        // takes the two spellings for one string.
        for (one, other) in [
            (CommentaryNotePlace(moduleID: "M", bookNumber: 43, chapterNumber: 1, unitID: "caf\u{E9}"),
             CommentaryNotePlace(moduleID: "M", bookNumber: 43, chapterNumber: 1, unitID: "cafe\u{301}")),
            (CommentaryNotePlace(moduleID: "Caf\u{E9}", bookNumber: 43, chapterNumber: 1, unitID: "u"),
             CommentaryNotePlace(moduleID: "Cafe\u{301}", bookNumber: 43, chapterNumber: 1, unitID: "u")),
        ] {
            #expect(one != other)
            #expect(Set([one, other]).count == 2)
        }
        let document = try await library.chapter(1, style: style)
        let string = document.text.string as NSString
        let composedAt = try #require(document.location(of: .note(composed)))
        let decomposedAt = try #require(document.location(of: .note(decomposed)))
        #expect(composedAt < string.range(of: "Composed.").location)
        #expect(decomposedAt > string.range(of: "Composed.").location)
    }

    /// A commentary not installed opens the passage; front matter there
    /// opens nothing; a section the volume lacks is missing; a NUL in a key
    /// is nothing; a link to no commentary is nothing.
    @Test func notInstalledMissingAndNUL() async throws {
        let library = try await Library()
        #expect(try await library.read(Self.passage(43_001_019, 43_001_028, unit: "witness-one", module: "NOPE"))
                == .passage(reference: 43_001_019, endReference: 43_001_028))
        // Installed in another spelling only: not installed.
        #expect(try await library.read(Self.passage(43_001_019), installed: ["plc_john"]) == .passage(reference: 43_001_019, endReference: nil))
        #expect(try await library.read(.commentaryFrontMatter(moduleID: "NOPE", book: 43, sectionID: "intro", anchor: nil)) == nil)
        #expect(try await library.read(.commentaryFrontMatter(moduleID: Self.module, book: 43, sectionID: "nosuch", anchor: nil))
                == .missingSection(CommentaryFrontMatterPlace(moduleID: Self.module, bookNumber: 43, sectionID: "nosuch")))
        #expect(try await library.read(Self.passage(43_001_019, unit: "witness\u{0}one")) == nil)
        #expect(try await library.read(Self.passage(43_001_019, module: "PLC\u{0}John")) == nil)
        #expect(try await library.read(.commentaryFrontMatter(moduleID: Self.module, book: 43, sectionID: "in\u{0}tro", anchor: nil)) == nil)
        #expect(try await library.read(.book(moduleID: "B", sectionID: "s", anchor: nil)) == nil)
        // No unit at the passage: the passage.
        #expect(try await library.read(Self.passage(43_001_050)) == .passage(reference: 43_001_050, endReference: nil))
    }

    /// A unit filed under no chapter is a note of no chapter; the block's
    /// row is landed on, with its passage.
    @Test func anUnfiledUnitAndABlocksRow() {
        let row = LampCommentaryReader.LinkedRow(id: "top", bookNumber: 43, chapterNumber: nil, startReference: 43_021_001, endReference: 43_021_025)
        let below = LampCommentaryReader.LinkedRow(id: "below", bookNumber: 43, chapterNumber: nil, startReference: 43_021_015, endReference: 43_021_017)
        #expect(CommentaryLinkReader.destination(of: .unit(row, block: nil), in: "LOOSE") == .place(.note(CommentaryNotePlace(
            moduleID: "LOOSE", bookNumber: 43, chapterNumber: nil, unitID: "top", startReference: 43_021_001, endReference: 43_021_025
        ))))
        let anchored = CommentaryLinkReader.destination(
            of: .unit(row, block: LampCommentaryReader.LinkedBlock(row: below, anchor: LampBlockAnchor(block: 2, child: 1))), in: "LOOSE"
        )
        guard case .place(.note(let note)) = anchored else {
            Issue.record("not a note")
            return
        }
        #expect(note.unitID == "below" && note.chapterNumber == nil && note.block == LampBlockAnchor(block: 2, child: 1))
        #expect(note.startReference == 43_021_015 && note.endReference == 43_021_017)
    }

    /// Front matter: a section's block, in a section nested below the one
    /// linked, opens that section at the block; a block that draws nothing
    /// lands on the next; a section's link alone opens its top.
    @Test func frontMatterBlocks() async throws {
        let library = try await Library()
        let plan = try await library.read(.commentaryFrontMatter(moduleID: Self.module, book: 43, sectionID: "intro", anchor: "plan"))
        let outline = CommentaryFrontMatterPlace(moduleID: Self.module, bookNumber: 43, sectionID: "outline")
        #expect(plan == .place(.frontMatter(outline, block: LampBlockAnchor(block: 0))))

        func document(_ place: CommentaryFrontMatterPlace) async throws -> CommentaryDocument {
            let load = try await CommentaryFrontMatterReader.load(place, library: library.library, commentaryIDs: [Self.module])
            return try #require(CommentaryDocument.build(frontMatter: load, style: style))
        }
        let outlineDocument = try await document(outline)
        let planAt = try #require(outlineDocument.location(of: .frontMatter(outline, block: LampBlockAnchor(block: 0))))
        #expect(planAt == (outlineDocument.text.string as NSString).range(of: "The prologue, the signs").location)

        let intro = CommentaryFrontMatterPlace(moduleID: Self.module, bookNumber: 43, sectionID: "intro")
        let introDocument = try await document(intro)
        let string = introDocument.text.string as NSString
        let blank = try await library.read(.commentaryFrontMatter(moduleID: Self.module, book: 43, sectionID: "intro", anchor: "blank"))
        #expect(blank == .place(.frontMatter(intro, block: LampBlockAnchor(block: 1))))
        #expect(introDocument.location(of: .frontMatter(intro, block: LampBlockAnchor(block: 1)))
                == string.range(of: "The disciple whom").location, "the next piece")
        #expect(introDocument.location(of: .frontMatter(intro, block: LampBlockAnchor(block: 0)))
                == string.range(of: "Author").location)
        #expect(introDocument.location(of: .frontMatter(intro, block: nil)) == 0)
        // Another section of the same book, the one before still up while it
        // is read, is no landing (Codex, M4 item 1); nor the book's top.
        #expect(introDocument.location(of: .frontMatter(outline, block: LampBlockAnchor(block: 0))) == nil)
        #expect(introDocument.location(of: .frontMatter(outline, block: nil)) == nil)
        #expect(introDocument.location(of: .frontMatter(intro.at(nil), block: nil)) == nil)
        #expect(outlineDocument.location(of: .frontMatter(intro, block: LampBlockAnchor(block: 1))) == nil)
        // Another book's front matter, or a note, is not in it.
        #expect(introDocument.location(of: .frontMatter(CommentaryFrontMatterPlace(moduleID: Self.module, bookNumber: 44, sectionID: "intro"), block: nil)) == nil)
        #expect(introDocument.location(of: .note(CommentaryNotePlace(moduleID: Self.module, bookNumber: 43, chapterNumber: 1, unitID: "x"))) == nil)
    }

    /// A unit folded into a row's outline path lands on that row.
    @Test func aFoldedUnitLandsOnItsRow() throws {
        func unit(_ id: String, parent: String? = nil, title: String? = nil, text: String? = nil, order: Int, start: Int) -> LampCommentaryUnit {
            LampCommentaryUnit(
                unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
                startReference: start, endReference: 45_008_039, unitType: text == nil ? "section" : "verse", level: 2,
                parentID: parent, title: title, commentary: text, orderIndex: order, hasChildren: text == nil
            )
        }
        let document = CommentaryDocument.build(title: "Romans 8", pages: [LampCommentaryPage(units: [
            unit("section", title: "Life in the Spirit", order: 1, start: 45_008_001),
            unit("sub", parent: "section", title: "No Condemnation", order: 2, start: 45_008_001),
            unit("note", parent: "sub", text: "There is therefore now no condemnation.", order: 3, start: 45_008_001),
        ])], style: style)
        func at(_ id: String) -> Int? {
            document.location(of: .note(CommentaryNotePlace(moduleID: "NIC", bookNumber: 45, chapterNumber: 8, unitID: id)))
        }
        let string = document.text.string as NSString
        let row = at("sub")
        #expect(row != nil)
        #expect(at("section") == row, "folded into the path")
        #expect(row.map { $0 <= string.range(of: "Life in the Spirit").location } == true)
        #expect(at("note").map { $0 > string.range(of: "No Condemnation").location } == true)
    }
}
