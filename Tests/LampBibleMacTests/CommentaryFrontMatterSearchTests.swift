import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// Search finds a commentary's front matter and opens it at its section in
/// the commentary pane (M3, item 3), through the library model on a library
/// of its own.
@MainActor
struct CommentaryFrontMatterSearchTests {
    private func model() async throws -> (LibraryModel, CommentaryFrontMatterTests.Fixture, TemporaryDefaults) {
        let fixture = try await CommentaryFrontMatterTests.Fixture()
        let temporary = TemporaryDefaults("lamp.front-matter-search.")
        let defaults = temporary.defaults
        let model = LibraryModel(library: fixture.library, defaults: defaults, agentApplicationSupportURL: nil)
        await model.refresh().value
        await model.restOfTheLibraryRead?.value
        return (model, fixture, temporary)
    }

    /// The commentary results of a search through the model, once it has
    /// answered: the search the model runs is awaited, not a clock, which a
    /// loaded full run outlasted (it failed once so, 2026-12-03).
    private func search(_ words: String, kind: LampModuleKind?, in model: LibraryModel) async throws -> [LampModuleSearchResult] {
        let search = try #require(model.searchModules(words, kind: kind))
        await search.value
        #expect(!model.isModuleSearching, "the search answered")
        return model.moduleSearchResults.filter { $0.kind == .commentary }
    }

    private static let intro = CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "intro")

    /// A word only the introduction holds is found, on the page of every
    /// kind and on the commentaries' own, and opens at its section.
    @Test func aWordOnlyFrontMatterHoldsIsFound() async throws {
        let (model, fixture, temporary) = try await model()
        defer { temporary.remove() }
        _ = fixture
        for kind in [nil, LampModuleKind.commentary] {
            let hits = try await search("beloved", kind: kind, in: model)
            #expect(hits.count == 1, "\(String(describing: kind))")
            let hit = try #require(hits.first)
            #expect(hit.startReference == nil)
            #expect(CommentaryFrontMatterPlace(searchHit: hit) == Self.intro)
            #expect(hit.title == "Introduction to John")
        }
    }

    /// A unit's hit opens as it always has, at its passage: it has no
    /// front-matter place.
    @Test func aUnitHitOpensAsBefore() async throws {
        let (model, fixture, temporary) = try await model()
        defer { temporary.remove() }
        _ = fixture
        let hits = try await search("beginning", kind: .commentary, in: model)
        let hit = try #require(hits.first)
        #expect(hits.count == 1)
        #expect(hit.startReference == 43_001_001)
        #expect(CommentaryFrontMatterPlace(searchHit: hit) == nil)
    }

    /// Where a hit opens is read from its place, never its id: a section
    /// named composed opens that section, not the decomposed one.
    @Test func aHitOpensByItsPlace() async throws {
        let (model, fixture, temporary) = try await model()
        defer { temporary.remove() }
        _ = fixture
        let composed = try #require(try await search("composed", kind: .commentary, in: model).first)
        let decomposed = try #require(try await search("decomposed", kind: .commentary, in: model).first)
        #expect(CommentaryFrontMatterPlace(searchHit: composed)
            == CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "caf\u{E9}"))
        #expect(CommentaryFrontMatterPlace(searchHit: decomposed)
            == CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "cafe\u{301}"))
    }

    /// A commentary installed again over its own id is another revision,
    /// so the entry and a page, keyed by it, are read again and show what
    /// the new file holds (found by Codex: neither key changed).
    @Test func aCommentaryInstalledAgainIsReadAgain() async throws {
        let (model, fixture, temporary) = try await model()
        defer { temporary.remove() }
        let before = try #require(model.commentaryRevision(of: "FMX_John"))
        let entry = CommentaryFrontMatterEntry()
        let library = fixture.library
        let read: CommentaryFrontMatterEntry.Read = { moduleID, book in
            try await library.commentaryFrontMatterSections(moduleID: moduleID, bookNumber: book)
        }
        func key(_ revision: CommentaryModuleRevision?) -> CommentaryFrontMatterReadKey {
            CommentaryFrontMatterReadKey(place: CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43), revision: revision)
        }
        await entry.show(key(before), read: read)
        #expect(entry.way?.title == "Front Matter")

        // The same id, one top-level section now, under another title.
        let volume = CommentaryFrontMatterTests.volume
            .replacingOccurrences(of: "Introduction to John", with: "The Fourth Gospel")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(volume.utf8)) as? [String: Any])
        var frontMatter = try #require(object["frontMatter"] as? [String: Any])
        frontMatter["sections"] = Array(try #require(frontMatter["sections"] as? [Any]).prefix(1))
        var rewritten = object
        rewritten["frontMatter"] = frontMatter
        let folder = fixture.root.appendingPathComponent("again-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("FMX_John.lamp")
        _ = try LampModuleCompiler().compile(
            data: try JSONSerialization.data(withJSONObject: rewritten), sourceFilename: "FMX_John.json", destinationURL: archive
        )
        _ = try await library.install(from: archive)
        await model.refreshNow()
        let after = try #require(model.commentaryRevision(of: "FMX_John"))
        #expect(after != before)

        await entry.show(key(after), read: read)
        #expect(entry.reads == 2)
        #expect(entry.way?.title == "The Fourth Gospel")
        let load = try await CommentaryFrontMatterReader.load(
            key(after).place.at("intro"), library: library, commentaryIDs: ["FMX_John"]
        )
        guard case .page(let page) = load else { Issue.record("a page"); return }
        #expect(page.page.section.title == "The Fourth Gospel")
    }
}
