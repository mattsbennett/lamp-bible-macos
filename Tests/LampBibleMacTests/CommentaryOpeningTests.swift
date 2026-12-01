import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A commentary link followed from outside the pane (M4 item 4): a link
/// Lamp is opened with, Search's Open in Commentary, a book's link. The
/// reader moves to the passage by `readerOpens` in its translation, or stays
/// where it has no verse for it; the pane goes to the place.
struct CommentaryOpeningTests {
    private static func numbering(_ scheme: LampVersification.Scheme, titles: Set<Int> = []) -> CommentaryReaderNumbering {
        CommentaryReaderNumbering(versification: .standard(scheme), titleVerses: titles)
    }

    /// Every chapter `scheme` numbers: a translation holding the whole
    /// Bible.
    static func whole(_ scheme: LampVersification.Scheme) -> [Int: Int] {
        LampVersification.standard(scheme).verseCounts.mapValues { $0.keys.max() ?? 0 }
    }

    private static func open(
        _ destination: CommentaryLinkDestination, _ scheme: LampVersification.Scheme, titles: Set<Int> = []
    ) -> CommentaryLinkOpening {
        CommentaryLinkOpening.opening(for: destination, numbering: numbering(scheme, titles: titles), chapterCounts: whole(scheme))
    }

    private static func note(start: Int, end: Int? = nil, chapter: Int) -> CommentaryNotePlace {
        CommentaryNotePlace(
            moduleID: "NIC", bookNumber: start / 1_000_000, chapterNumber: chapter, unitID: "n",
            startReference: start, endReference: end
        )
    }

    /// A note on a psalm's title, verse 0: the title row where the
    /// translation keeps one (the ESV), else verse 1, under which it keeps
    /// the title as a heading. The Septuagint numbers the English Psalm
    /// 51's title as its 50:1–2.
    @Test func aPsalmTitleOpensItsRowOrItsFirstVerse() {
        let title = CommentaryLinkDestination.place(.note(Self.note(start: 19_003_000, chapter: 3)))
        #expect(Self.open(title, .english, titles: [19_003_000])
                == CommentaryLinkOpening(move: .open(19_003_000), place: .note(Self.note(start: 19_003_000, chapter: 3))))
        #expect(Self.open(title, .english).readerAt == 19_003_001)
        let fiftyOne = CommentaryLinkDestination.place(.note(Self.note(start: 19_051_000, chapter: 51)))
        #expect(Self.open(fiftyOne, .septuagint).readerAt == 19_050_001)
        // A passage alone opens the same way, and moves no pane.
        #expect(Self.open(.passage(reference: 19_003_000, endReference: nil), .english)
                == CommentaryLinkOpening(move: .open(19_003_001), place: nil))
    }

    /// A passage the translation lacks moves the reader nowhere: the
    /// Septuagint has no Genesis 35:21. The note still opens in the pane.
    @Test func aPassageTheTranslationLacksStaysPut() {
        let lacking = CommentaryLinkDestination.place(.note(Self.note(start: 1_035_021, chapter: 35)))
        let opening = Self.open(lacking, .septuagint)
        #expect(opening.readerAt == nil)
        #expect(opening.place == .note(Self.note(start: 1_035_021, chapter: 35)))
        #expect(Self.open(.passage(reference: 1_035_021, endReference: nil), .septuagint) == CommentaryLinkOpening(move: .stay, place: nil))
        // Front matter and a missing section move no reader.
        let section = CommentaryFrontMatterPlace(moduleID: "NIC", bookNumber: 43, sectionID: "intro")
        #expect(Self.open(.missingSection(section), .english) == CommentaryLinkOpening(move: .stay, place: .frontMatter(section, block: nil)))
    }

    /// Outside links, read as Lamp is opened with them, on a scratch
    /// library: a note (the reader at its passage, the pane at it), front
    /// matter (the pane there), and a commentary not installed (the reader
    /// at the passage). Search's hit names the note by its place.
    @Test func outsideLinksOpenByTheResolver() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-commentary-opening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let volume = #"""
        {"meta":{"schemaVersion":"2.3","id":"OPN_John","type":"commentary","seriesAbbrev":"OPN",
                 "seriesFull":"Opening Notes","title":"Opening Notes on John"},
         "book":"John","bookNumber":43,
         "frontMatter":{"sections":[{"id":"intro","title":"Introduction","blocks":[
            {"type":"paragraph","content":{"text":"The beloved disciple."}}]}]},
         "chapters":[{"chapter":3,"pericopae":[
            {"id":"love","title":"God's Love","sv":43003016,"ev":43003018,"commentary":{"text":"For God so loved the world."}}]}]}
        """#
        let archive = root.appendingPathComponent("OPN_John.lamp")
        _ = try LampModuleCompiler().compile(data: Data(volume.utf8), sourceFilename: "OPN_John.json", destinationURL: archive)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        _ = try await library.install(from: archive)

        func open(_ address: String) async throws -> CommentaryLinkOpening? {
            guard case .commentary(let link)? = LampDeepLink(url: try #require(URL(string: address))) else {
                Issue.record("not a commentary link: \(address)")
                return nil
            }
            guard let destination = try await CommentaryLinkReader.read(link, installed: ["OPN_John"], resolve: {
                try await library.resolveCommentaryLink($0)
            }) else { return nil }
            return CommentaryLinkOpening.opening(for: destination, numbering: Self.numbering(.english), chapterCounts: Self.whole(.english))
        }
        let note = try #require(try await open("lampbible://commentary?module=OPN_John&sv=43003016&ev=43003018&unit=love"))
        #expect(note.readerAt == 43_003_016)
        guard case .note(let place)? = note.place else {
            Issue.record("not a note")
            return
        }
        #expect(place.chapterNumber == 3 && place.startReference == 43_003_016)
        let front = try #require(try await open("lampbible://commentary?module=OPN_John&book=43&section=intro"))
        #expect(front == CommentaryLinkOpening(
            move: .stay, place: .frontMatter(CommentaryFrontMatterPlace(moduleID: "OPN_John", bookNumber: 43, sectionID: "intro"), block: nil)
        ))
        #expect(try await open("lampbible://commentary?module=GONE&sv=43003016&ev=43003018")
                == CommentaryLinkOpening(move: .open(43_003_016), place: nil))
        #expect(try await open("lampbible://commentary?module=GONE&book=43&section=intro") == nil)

        // Search's hit on the note opens it by its place.
        let hits = try await library.searchModules(
            query: "loved", kinds: [.commentary], includesCommentaryFrontMatter: true, limit: 10
        )
        let hit = try #require(hits.first)
        let link = try #require(CommentaryLinkOpening.link(ofSearchHit: hit))
        let destination = try await CommentaryLinkReader.read(link, installed: ["OPN_John"]) { try await library.resolveCommentaryLink($0) }
        #expect(destination == .place(.note(place)))
    }
}
