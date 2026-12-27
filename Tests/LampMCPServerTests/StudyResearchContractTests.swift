import Foundation
import LampCore
import LampModuleKit
@testable import LampMCPServer
import MCP
import Testing

/// Real module/tool interactions for the research recipes in the study skills.
/// These test retrieval behaviour, not the presence of particular prompt words.
struct StudyResearchContractTests {
    private struct Fixture {
        let root: URL
        let handler: LampMCPToolHandler
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-research-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for (id, book, number, testament, words) in [
            ("STUDY_NT", "John", 43, "NT", ["The Word was in the beginning", "The Word was with God", "The Word was God"]),
            ("STUDY_OT", "Genesis", 1, "OT", ["In the beginning"]),
        ] {
            let verses: [[String: Any]] = words.enumerated().map { index, text in
                ["v": index + 1, "ref": number * 1_000_000 + 1_000 + index + 1,
                 "content": ["text": text, "annotations": [
                    ["type": "strongs", "start": 4, "end": 8, "data": ["strongs": "G3056"]],
                 ]]]
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "meta": ["schemaVersion": "1.0", "id": id, "type": "translation",
                         "name": id, "abbreviation": id, "language": "en"],
                "books": [["id": book, "name": book, "number": number,
                           "testament": testament, "chapters": [["chapter": 1, "verses": verses]]]],
            ])
            let url = root.appendingPathComponent(id + ".lamp")
            _ = try LampModuleCompiler().compile(
                data: data, sourceFilename: id + ".json", destinationURL: url
            )
            _ = try await library.install(from: url)
        }
        let policy = LampAgentAccessPolicy(maximumSearchResults: 1, maximumPassageVerses: 1)
        return Fixture(root: root, handler: LampMCPToolHandler(
            library: LampAgentLibrary(library: library, policy: policy), policy: policy
        ))
    }

    @Test func keyOnlyAndTextSearchesWorkWithoutDummyArgumentsAndRespectTheCap() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for search: [String: Value] in [
            ["strongs_key": .string("G3056")], ["query": .string("Word")],
        ] {
            let result = try await fixture.handler.call(name: "search_library", arguments: search.merging([
                "kinds": .array([.string("translation")]),
                "module_ids": .array([.string("STUDY_NT")]),
                "limit": .int(50),
            ]) { _, value in value })
            let results = try #require(result.structuredContent?.objectValue?["results"]?.arrayValue)
            #expect(results.count == 1, "a requested limit cannot bypass the reader's cap")
            #expect(results.first?.objectValue?["moduleID"]?.stringValue == "STUDY_NT")
        }
        for arguments: [String: Value] in [[:], ["query": .string(" \n")], ["strongs_key": .string(" ")]] {
            await #expect(throws: LampMCPToolError.self) {
                try await fixture.handler.call(name: "search_library", arguments: arguments)
            }
        }
    }

    @Test func incompatibleCoverageCanBeRetriedWithOnlyTheRelevantModule() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await #expect(throws: LampAgentError.bookNotInModule(book: "John", moduleID: "STUDY_OT")) {
            try await fixture.handler.call(name: "read_passage", arguments: [
                "reference": .string("John 1:1"),
                "translation_ids": .array([.string("STUDY_NT"), .string("STUDY_OT")]),
            ])
        }
        let result = try await fixture.handler.call(name: "read_passage", arguments: [
            "reference": .string("John 1:1"),
            "translation_ids": .array([.string("STUDY_NT")]),
        ])
        let passages = try #require(result.structuredContent?.objectValue?["results"]?.arrayValue)
        #expect(passages.count == 1)
        #expect(passages.first?.objectValue?["reference"]?.stringValue == "John 1:1")
    }

    @Test func aTruncatedPassageCanBeCompletedWithSmallerRanges() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for (reference, truncated) in [("John 1:1-3", true), ("John 1:2", false), ("John 1:3", false)] {
            let result = try await fixture.handler.call(name: "read_passage", arguments: [
                "reference": .string(reference),
                "translation_ids": .array([.string("STUDY_NT")]),
            ])
            let passage = try #require(result.structuredContent?.objectValue?["results"]?.arrayValue?.first?.objectValue)
            #expect(passage["wasTruncated"]?.boolValue == truncated)
            #expect(passage["verses"]?.arrayValue?.count == 1)
            if !truncated { #expect(passage["reference"]?.stringValue == reference) }
        }
    }
}

/// Two modules can file one word under different keys: `TAGNT` tags ἅπτω at
/// Matthew 8:3 as G681, and `ubs_greek` files it under G680; it tags ὄψονται
/// at Matthew 5:8 as G3700 with the dictionary form ὁράω, which the lexicons
/// give as ὀπτάνομαι, filing ὁράω under G3708. The skills send an agent from
/// an empty lookup, or one with another headword, to a search by the word,
/// and have it reconcile each lexicon of a combined lookup on its own.
struct StudyLexiconKeyTests {
    @Test func aKeyALexiconLacksIsFoundByTheWord() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let abbottSmith = root.appendingPathComponent("tbesg.lamp")
        _ = try LampModuleCompiler().compile(data: Data(#"""
            {"meta":{"schemaVersion":"2.0","id":"tbesg","type":"dictionary",
                     "name":"Greek usage fixture","language":"el","keyType":"strongs-greek"},
             "entries":[{"key":"G681","lemma":"ἅπτω","senses":[{
               "gloss":"to fasten to","definition":"A fixture definition, not a claim about scripture."}]}]}
            """#.utf8), sourceFilename: "tbesg.json", destinationURL: abbottSmith)
        _ = try await library.install(from: abbottSmith)
        let url = root.appendingPathComponent("ubs_greek.lamp")
        _ = try LampModuleCompiler().compile(data: Data(#"""
            {"meta":{"schemaVersion":"2.0","id":"ubs_greek","type":"dictionary",
                     "name":"Greek fixture","language":"el","keyType":"strongs-greek"},
             "entries":[{"key":"G680","lemma":"ἅπτω","senses":[{
               "gloss":"to touch","definition":"A fixture definition, not a claim about scripture."}]},
               {"key":"G3700","lemma":"ὀπτάνομαι","senses":[{
               "gloss":"to be seen by","definition":"A fixture definition, not a claim about scripture."}]},
               {"key":"G3708","lemma":"ὁράω","senses":[{
               "gloss":"to see","definition":"A fixture definition, not a claim about scripture."}]},
               {"key":"G730a","lemma":"ἄρσην","senses":[{
               "gloss":"male","definition":"A fixture definition, not a claim about scripture."}]}]}
            """#.utf8), sourceFilename: "ubs_greek.json", destinationURL: url)
        _ = try await library.install(from: url)
        let handler = LampMCPToolHandler(library: LampAgentLibrary(library: library), applicationSupportURL: nil)
        func entries(_ tool: String, _ arguments: [String: Value]) async throws -> [[String: Value]] {
            let response = try await handler.call(name: tool, arguments: arguments)
            return (response.structuredContent?.objectValue?["results"]?.arrayValue ?? []).compactMap(\.objectValue)
        }
        func keys(_ tool: String, _ arguments: [String: Value]) async throws -> [String] {
            try await entries(tool, arguments).compactMap { $0["key"]?.stringValue }
        }

        let byKey = try await keys("lookup_dictionary_keys", [
            "keys": .array([.string("G681")]), "module_ids": .array([.string("ubs_greek")]),
        ])
        #expect(byKey.isEmpty, "the occurrence's key finds nothing in this lexicon")
        // Asked of both lexicons at once, the key still answers, from the
        // other alone: each lexicon asked for is reconciled separately.
        let combined = try await entries("lookup_dictionary_keys", [
            "keys": .array([.string("G681")]), "module_ids": .array([.string("ubs_greek"), .string("tbesg")]),
        ])
        #expect(combined.map { $0["moduleID"]?.stringValue } == ["tbesg"])
        let byWord = try await keys("search_dictionary", [
            "query": .string("ἅπτω"), "module_ids": .array([.string("ubs_greek")]),
        ])
        #expect(byWord == ["G680"])

        // A key that finds an entry can still find another word: the
        // headword, not the key, says which.
        let tagged = try await entries("lookup_dictionary_keys", [
            "keys": .array([.string("G3700")]), "module_ids": .array([.string("ubs_greek")]),
        ])
        #expect(tagged.map { $0["lemma"]?.stringValue } == ["ὀπτάνομαι"])
        #expect(try await keys("search_dictionary", [
            "query": .string("ὁράω"), "module_ids": .array([.string("ubs_greek")]),
        ]) == ["G3708"])

        // A dictionary form listing two spellings finds nothing whole, since
        // every word of a search must match; each spelling alone is searched.
        #expect(try await keys("search_dictionary", [
            "query": .string("ἄρρην, ἄρσην"), "module_ids": .array([.string("ubs_greek")]),
        ]).isEmpty)
        #expect(try await keys("search_dictionary", [
            "query": .string("ἄρσην"), "module_ids": .array([.string("ubs_greek")]),
        ]) == ["G730a"])
    }
}

/// The way `sola-scriptura` sends an agent into Bible Teaching and the
/// background sources, run against article dictionaries installed under those
/// ids: a headword through `search_dictionary`, a word in the body through
/// `search_library`, the article read to its end, and a module the reader left
/// out neither listed nor read.
struct StudyDictionaryArticleTests {
    private static let ending = "The last paragraph of the article."

    /// An article dictionary whose one entry runs to several pages at the
    /// smallest page Lamp allows, with `bodyWord` only in its text.
    private func articles(id: String, key: String, lemma: String, bodyWord: String) throws -> Data {
        let filler = String(repeating: "Read the passages for yourself. ", count: 12)
        var blocks: [[String: Any]] = [
            ["type": "paragraph", "content": ["text": "An opening paragraph that mentions \(bodyWord)."]],
            ["type": "heading", "level": 2, "id": "\(key)-1", "content": ["text": "The Passages"]],
        ]
        for index in 1...4 {
            blocks.append(["type": "paragraph", "content": ["text": "Paragraph \(index). \(filler)"]])
        }
        blocks.append(["type": "paragraph", "content": ["text": Self.ending]])
        return try JSONSerialization.data(withJSONObject: [
            "meta": ["schemaVersion": "3.1", "id": id, "type": "dictionary", "name": id,
                     "keyType": "headword", "language": "english"],
            "entries": [["key": key, "lemma": lemma, "division": String(lemma.prefix(1)), "blocks": blocks]],
        ])
    }

    private func installedLibrary(root: URL) async throws -> LampLibrary {
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for (id, key, lemma, word) in [
            ("bible_teaching", "justification", "Justification", "Bereans"),
            ("ubs_fauna", "3.17", "Ostrich, eagle-owl", "Lachish"),
        ] {
            let url = root.appendingPathComponent(id + ".lamp")
            _ = try LampModuleCompiler().compile(
                data: try articles(id: id, key: key, lemma: lemma, bodyWord: word),
                sourceFilename: id + ".json", destinationURL: url
            )
            _ = try await library.install(from: url)
        }
        return library
    }

    private func agent(_ library: LampLibrary, allowed: Set<String>? = nil) -> LampMCPToolHandler {
        let policy = LampAgentAccessPolicy(allowedModuleIDs: allowed, maximumItemCharacters: 1_000)
        return LampMCPToolHandler(library: LampAgentLibrary(library: library, policy: policy), policy: policy)
    }

    private func results(
        _ handler: LampMCPToolHandler, _ tool: String, _ arguments: [String: Value]
    ) async throws -> [[String: Value]] {
        let response = try await handler.call(name: tool, arguments: arguments)
        return try #require(response.structuredContent?.objectValue?["results"]?.arrayValue).compactMap(\.objectValue)
    }

    @Test(arguments: [
        ("bible_teaching", "Justification", "justification", "Bereans"),
        ("ubs_fauna", "Ostrich", "3.17", "Lachish"),
    ])
    func aHeadwordOrABodyWordFindsTheArticleAndItReadsToItsEnd(
        module: String, headword: String, key: String, bodyWord: String
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-articles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let handler = agent(try await installedLibrary(root: root))

        let byHeadword = try await results(handler, "search_dictionary", [
            "query": .string(headword), "module_ids": .array([.string(module)]),
        ])
        #expect(byHeadword.map { $0["key"]?.stringValue } == [key])
        #expect(byHeadword.first?["hasArticle"]?.boolValue == true)
        // `search_dictionary` matches headwords, not an article's text.
        let notInHeadword = try await results(handler, "search_dictionary", [
            "query": .string(bodyWord), "module_ids": .array([.string(module)]),
        ])
        #expect(notInHeadword.isEmpty)

        let byBody = try await results(handler, "search_library", [
            "query": .string(bodyWord), "kinds": .array([.string("dictionary")]),
            "module_ids": .array([.string(module)]),
        ])
        let hit = try #require(byBody.first)
        #expect(hit["moduleID"]?.stringValue == module)
        #expect(hit["entryKey"]?.stringValue == key)

        var arguments: [String: Value] = ["module_id": .string(module), "key": try #require(hit["entryKey"])]
        var pages = 0
        var last: [String: Value] = [:]
        repeat {
            let response = try await handler.call(name: "read_dictionary_article", arguments: arguments)
            last = try #require(response.structuredContent?.objectValue)
            pages += 1
            if let next = last["next"] { arguments["from"] = next }
        } while last["next"] != nil && pages < 20
        #expect(pages > 1, "the fixture should need more than one page")
        #expect(last["next"] == nil)
        // A page joins a run of paragraphs into one part, so the article's
        // last words end its last part.
        #expect(last["parts"]?.arrayValue?.last?.objectValue?["text"]?.stringValue?.hasSuffix(Self.ending) == true)
    }

    @Test func aModuleTheReaderLeftOutIsNeitherListedNorRead() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-articles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let handler = agent(try await installedLibrary(root: root), allowed: ["ubs_fauna"])

        let listed = try await results(handler, "list_modules", [:]).compactMap { $0["id"]?.stringValue }
        #expect(listed.contains("ubs_fauna"))
        #expect(!listed.contains("bible_teaching"))
        await #expect(throws: LampAgentError.moduleNotAllowed("bible_teaching")) {
            try await handler.call(name: "read_dictionary_article", arguments: [
                "module_id": .string("bible_teaching"), "key": .string("justification"),
            ])
        }
        let found = try await results(handler, "search_library", [
            "query": .string("Bereans"), "kinds": .array([.string("dictionary")]),
        ])
        #expect(found.allSatisfy { $0["moduleID"]?.stringValue != "bible_teaching" })
    }
}
