import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

struct VerseInspectorTests {
    /// The groups the Mac's Verse pane produced before assembly moved to core.
    @Test func theSelectedVerseKeepsItsNotesWordsAndReferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("VERSE.lamp")
        _ = try LampModuleCompiler().compile(
            data: Data(Self.translation.utf8), sourceFilename: "VERSE.json", destinationURL: archive
        )
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.install(from: archive)
        let chapter = try await library.chapter(moduleID: "VERSE", bookNumber: 1, chapterNumber: 1)

        func request(_ reference: Int?, canonical: Bool = false) -> VerseStudyRequest {
            VerseStudyRequest(
                translationID: "VERSE", chapter: chapter, reference: reference,
                canonicalCrossReferenceOrder: canonical
            )
        }

        let word = LampVerseAnnotation(
            kind: "strongs", startOffset: 0, endOffset: 2, text: "In", strongs: "H7225",
            morphology: "N-fs", lemma: "רֵאשִׁית", gloss: "in beginning", subKey: "H7225G"
        )
        let gloss = LampVerseAnnotation(kind: "word", startOffset: 3, endOffset: 6, text: "the", gloss: "the")
        let john = LampVerseAnnotation(
            kind: "scripture", startOffset: 0, endOffset: 2, text: "In",
            startReference: 43_001_001, endReference: 43_001_003
        )
        let psalm = LampVerseAnnotation(
            kind: "scripture", startOffset: 7, endOffset: 16, text: "beginning", startReference: 19_033_006
        )
        for canonical in [false, true] {
            let groups = try await request(1_001_001, canonical: canonical).groups(library: library)
            try #require(groups.count == 1)
            let group = groups[0]
            #expect(group.id == 1_001_001)
            #expect(group.title == "Genesis 1:1")
            #expect(group.footnotes == [
                LampVerseFootnote(id: "b", kind: "alternate", content: "At first"),
                LampVerseFootnote(id: "a", content: "Another reading")
            ])
            #expect(group.lexical == [word, gloss])
            #expect(group.scripture == (canonical ? [psalm, john] : [john, psalm]))
        }
        let notesOnly = try await request(1_001_002).groups(library: library)
        #expect(notesOnly.map(\.title) == ["Genesis 1:2"])
        #expect(notesOnly.first?.footnotes == [LampVerseFootnote(id: "c", content: "Or land")])
        #expect(notesOnly.first?.lexical == [])
        #expect(notesOnly.first?.scripture == [])
        for reference in [1_001_003, 1_001_004, nil] {
            let groups = try await request(reference).groups(library: library)
            #expect(groups.isEmpty)
        }
    }

    private static let translation = #"""
    {"meta":{"schemaVersion":"1.0","id":"VERSE","type":"translation","name":"Verse","abbreviation":"V","language":"en"},
     "books":[{"id":"Gen","name":"Genesis","number":1,"testament":"OT","chapters":[{"chapter":1,"verses":[
       {"v":1,"ref":1001001,"content":{"text":"In the beginning","annotations":[
         {"type":"strongs","start":0,"end":2,"text":"In",
          "data":{"strongs":"H7225","lemma":"רֵאשִׁית","morphology":"N-fs","gloss":"in beginning","subKey":"H7225G"}},
         {"type":"scripture","start":0,"end":2,"text":"In","data":{"sv":43001001,"ev":43001003}},
         {"type":"word","start":3,"end":6,"text":"the","data":{"gloss":"the"}},
         {"type":"scripture","start":7,"end":16,"text":"beginning","data":{"sv":19033006}}
       ]},"footnotes":[{"id":"b","type":"alternate","content":"At first"},{"id":"a","content":"Another reading"}]},
       {"v":2,"ref":1001002,"content":{"text":"The earth"},"footnotes":[{"id":"c","content":"Or land"}]},
       {"v":3,"ref":1001003,"content":{"text":"And","annotations":[{"type":"added","start":0,"end":3}]}}
     ]}]}]}
    """#
}
