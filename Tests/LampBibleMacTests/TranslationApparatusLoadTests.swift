import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// What the translation reader reads of what a translation prints beside
/// its verses: one `chapterApparatus` read a chapter
/// (`ReaderApparatusLoader`), where it read `verseStudyData` once for each
/// verse that advertised footnotes. A verse with only cross-references
/// advertises none, and was never read.
///
/// These run the loader and the numbering the reader draws from; the
/// reader's `.task` that calls the loader, and the SwiftUI rows, are not run.
struct TranslationApparatusLoadTests {
    /// John 1: verse 1 a note with its mark; verse 2 only a cross-reference;
    /// verse 3 a note no mark names, in pointed Hebrew, so its code points
    /// outnumber its Characters; verse 4 a mark naming no note, beside one
    /// that does; verse 5 nothing. John 2: one note.
    static let source = #"""
        {
          "meta": {
            "schemaVersion": "1.0", "id": "APP", "type": "translation",
            "name": "Apparatus", "abbreviation": "APP", "language": "en"
          },
          "books": [{
            "id": "John", "name": "John", "number": 43, "testament": "NT",
            "chapters": [
              {"chapter": 1, "verses": [
                {"v": 1, "ref": 43001001,
                 "content": {"text": "In the beginning was the Word", "footnote_refs": [{"id": "f1", "offset": 16}]},
                 "footnotes": [{"id": "f1", "content": "Or at the first"}]},
                {"v": 2, "ref": 43001002, "content": {"text": "He was in the beginning with God"},
                 "crossReferences": [{"label": "a", "offset": 23, "refs": [{"sv": 1001001}]}]},
                {"v": 3, "ref": 43001003, "content": {"text": "בְּרֵאשִׁית בָּרָא אֱלֹהִים"},
                 "footnotes": [{"id": "f3", "content": "Hebrew: in a beginning"}]},
                {"v": 4, "ref": 43001004,
                 "content": {"text": "In him was life, and the life was light", "footnote_refs": [
                   {"id": "missing", "offset": 6}, {"id": "f4", "offset": 15}
                 ]},
                 "footnotes": [{"id": "f4", "content": "Or in it"}]},
                {"v": 5, "ref": 43001005, "content": {"text": "The light shines in the darkness"}}
              ]},
              {"chapter": 2, "verses": [
                {"v": 1, "ref": 43002001,
                 "content": {"text": "On the third day there was a wedding", "footnote_refs": [{"id": "g1", "offset": 17}]},
                 "footnotes": [{"id": "g1", "content": "That is, the Tuesday"}]}
              ]}
            ]
          }]
        }
        """#

    struct Fixture {
        let url: URL
        let library: LampLibrary

        init() async throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-apparatus-load-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let moduleURL = url.appendingPathComponent("APP.lamp")
            _ = try LampModuleCompiler().compile(
                data: Data(TranslationApparatusLoadTests.source.utf8),
                sourceFilename: "APP.json",
                destinationURL: moduleURL
            )
            library = LampLibrary(rootURL: url.appendingPathComponent("Library"))
            _ = try await library.install(from: moduleURL)
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private static let john1 = ReaderApparatusLoader.Chapter(book: 43, number: 1)
    private static let john2 = ReaderApparatusLoader.Chapter(book: 43, number: 2)

    /// Red on main: verse 2 has no footnotes, so `hasFootnotes` is false and
    /// the reader never asked for it; its cross-reference was never read.
    @Test func aVerseWithOnlyCrossReferencesIsLoaded() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let verses = try await fixture.library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1).verses
        #expect(verses.map(\.hasFootnotes) == [true, false, true, true, false])
        #expect(verses.map(\.hasCrossReferences) == [false, true, false, false, false])

        let loaded = try await ReaderApparatusLoader.apparatus(
            in: [Self.john1], translationID: "APP", library: fixture.library
        )
        #expect(loaded.keys.sorted() == [43_001_001, 43_001_002, 43_001_003, 43_001_004])
        let second = try #require(loaded[43_001_002])
        #expect(second.footnotes.isEmpty)
        #expect(second.crossReferences.map(\.label) == ["a"])
        #expect(second.crossReferences.first?.references.first?.translationID == "APP")
    }

    /// A note no mark names is given one at the verse's code-point length
    /// by core, kept as given: numbered, and drawn after the verse's last
    /// word, where in Characters it would be past the end.
    @Test func aVerseWhoseNotesHaveNoMarksKeepsCoresEndMark() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let loaded = try await ReaderApparatusLoader.apparatus(
            in: [Self.john1], translationID: "APP", library: fixture.library
        )
        let verse = try #require(try await fixture.library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
            .verses.first { $0.id == 43_001_003 })
        let offsets = LampVerseOffsets(verse.text)
        #expect(offsets.scalarCount > offsets.characterCount)
        let third = try #require(loaded[43_001_003])
        #expect(third.footnoteReferences.map(\.offset) == [offsets.scalarCount])

        let layout = ReaderVerseLayout(verse: verse, apparatus: third, offsets: offsets)
        #expect(layout.footnotes == [ReaderVerseLayout.Marker(location: verse.text.utf16.count, index: 0)])
    }

    /// A mark naming no note the verse has is neither drawn nor numbered,
    /// as on the phone; the note after it is 1, and keeps its stored index.
    @Test func aMarkNamingNoNoteIsNotNumbered() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let loaded = try await ReaderApparatusLoader.apparatus(
            in: [Self.john1], translationID: "APP", library: fixture.library
        )
        let fourth = try #require(loaded[43_001_004])
        let verse = LampVerse(id: 43_001_004, number: 4, text: "In him was life, and the life was light", beginsParagraph: false)
        let layout = ReaderVerseLayout(verse: verse, apparatus: fourth)
        #expect(layout.footnotes == [ReaderVerseLayout.Marker(location: 15, index: 1)])
        #expect(layout.insertions().map(\.label) == ["1"], "numbered 1")
    }

    /// Each chapter is read once, however many times it is named, as a
    /// companion's chapters are when several on screen pair with one; and
    /// one read gives every verse of it.
    @Test func eachChapterIsReadOnce() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        var reads: [ReaderApparatusLoader.Chapter] = []
        let loaded = try await ReaderApparatusLoader.apparatus(in: [Self.john1, Self.john2, Self.john1]) { chapter in
            reads.append(chapter)
            return try await fixture.library.chapterApparatus(
                moduleID: "APP", bookNumber: chapter.book, chapterNumber: chapter.number
            )
        }
        #expect(reads == [Self.john1, Self.john2])
        #expect(loaded.keys.sorted() == [43_001_001, 43_001_002, 43_001_003, 43_001_004, 43_002_001])
    }

    /// The apparatus is read for the translation the chapters on screen are
    /// drawn in, and drawn only over text in that translation. On a switch
    /// the selected translation changes before the chapter does: a read for
    /// the new translation finishing first must put none of its markers on
    /// the old text (found by Codex). The reader's `.task` and the moment
    /// between the two changes are not run; this runs what each reads.
    @Test func apparatusIsDrawnOnlyOverTheTranslationItWasReadIn() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        // A second translation, the same verses under another id.
        let other = fixture.url.appendingPathComponent("NEW.lamp")
        _ = try LampModuleCompiler().compile(
            data: Data(Self.source.replacingOccurrences(of: #""id": "APP""#, with: #""id": "NEW""#).utf8),
            sourceFilename: "NEW.json", destinationURL: other
        )
        _ = try await fixture.library.install(from: other)
        let old = try await fixture.library.chapter(moduleID: "APP", bookNumber: 43, chapterNumber: 1)
        let new = try await fixture.library.chapter(moduleID: "NEW", bookNumber: 43, chapterNumber: 1)

        // Read for the chapters drawn: the old text's own.
        let forOld = try await ReaderApparatusLoader.apparatus(of: [old], revision: nil, library: fixture.library)
        #expect(forOld.translationID == "APP")
        let oldFirst = try #require(old.verses.first)
        #expect(forOld.apparatus(for: oldFirst, in: "APP", revision: nil)?.translationID == "APP")

        // The new translation's, read before its text arrives: none of it
        // over the old text, all of it over the new.
        let forNew = try await ReaderApparatusLoader.apparatus(of: [new], revision: nil, library: fixture.library)
        #expect(forNew.translationID == "NEW")
        for verse in old.verses {
            #expect(forNew.apparatus(for: verse, in: old.translationID, revision: nil) == nil, "\(verse.id)")
        }
        let newFirst = try #require(new.verses.first)
        #expect(forNew.apparatus(for: newFirst, in: new.translationID, revision: nil)?.translationID == "NEW")
        #expect(ReaderHeldApparatus().apparatus(for: newFirst, in: nil, revision: nil) == nil)
    }

    /// A chapter that fails to read has none; the others are kept.
    @Test func aChapterThatFailsToReadHasNone() async throws {
        struct Unreadable: Error {}
        let loaded = try await ReaderApparatusLoader.apparatus(in: [Self.john1, Self.john2]) { chapter in
            guard chapter == Self.john2 else { throw Unreadable() }
            return [LampVerseApparatus(
                translationID: "APP", reference: 43_002_001,
                footnotes: [LampVerseFootnote(id: "g1", content: "That is, the Tuesday")],
                footnoteReferences: [LampVerseFootnoteReference(footnoteID: "g1", offset: 17)],
                crossReferences: []
            )]
        }
        #expect(loaded.keys.sorted() == [43_002_001])
    }
}
