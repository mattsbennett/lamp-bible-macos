import Foundation
import LampCore
import LampModuleKit
import MCP
@testable import LampMCPServer
import Testing

/// Exercise the tool responses the language skill tells an agent to follow,
/// not a second copy of the instructions or assertions about their wording.
struct StudyLanguageEvidenceTests {
    private func install(_ json: String, id: String, root: URL, library: LampLibrary) async throws {
        let archive = root.appendingPathComponent(id + ".lamp")
        _ = try LampModuleCompiler().compile(
            data: Data(json.utf8), sourceFilename: id + ".json", destinationURL: archive
        )
        _ = try await library.install(from: archive)
    }

    private func translation(id: String, tagged: Bool) -> String {
        let annotations = tagged ? #", "annotations":[{"type":"strongs","start":0,"end":5,"data":{"strongs":"G6001"}}]"# : ""
        return """
            {"meta":{"schemaVersion":"1.0","id":"\(id)","type":"translation",
                     "name":"\(id) fixture","abbreviation":"\(id)","language":"el",
                     "features":{"strongs":\(tagged)}},
             "books":[{"id":"Matt","name":"Matthew","number":40,"testament":"NT",
               "chapters":[{"chapter":13,"verses":[{"v":48,
                 "content":{"text":"ἄγγος"\(annotations)}}]}]}]}
            """
    }

    private func rows(
        _ tool: String, _ arguments: [String: Value], handler: LampMCPToolHandler
    ) async throws -> [[String: Value]] {
        let response = try await handler.call(name: tool, arguments: arguments)
        #expect(response.isError != true)
        return try #require(response.structuredContent?.objectValue?["results"]?.arrayValue)
            .map { try #require($0.objectValue) }
    }

    private func articleHandler(in root: URL) async throws -> LampMCPToolHandler {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("../lamp-bible-core/Schemas/lexicon_article_example.json")
        let json = try String(contentsOf: source, encoding: .utf8)
            .replacingOccurrences(of: "A. Writer\"", with: String(repeating: "Writer ", count: 90) + "\"")
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        try await install(json, id: "example-articles", root: root, library: library)
        let agent = LampAgentLibrary(library: library, policy: .init(maximumItemCharacters: 1_000))
        return LampMCPToolHandler(library: agent, applicationSupportURL: nil)
    }

    @Test(arguments: [Value.null, .string(""), .string(" \t\n")])
    func blankArticleCursorReturnsTheFirstPage(from: Value) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let handler = try await articleHandler(in: root)
        let response = try await handler.call(name: "read_dictionary_article", arguments: [
            "module_id": .string("example-articles"), "key": .string("synagogue"), "from": from,
        ])
        let page = try #require(response.structuredContent?.objectValue)
        #expect(page["headings"] != nil && page["next"] != nil)
    }

    @Test func aLibraryHitOpensAndContinuesItsArticle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let handler = try await articleHandler(in: root)
        let hits = try await rows("search_library", ["query": .string("Nazareth")], handler: handler)
        let hit = try #require(hits.first)
        var arguments = ["module_id": try #require(hit["moduleID"]), "key": try #require(hit["entryKey"])]
        let first = try await handler.call(name: "read_dictionary_article", arguments: arguments)
        guard case .text(let text, _, _) = first.content.first else {
            Issue.record("Expected the article as text")
            return
        }
        #expect(text.utf16.count <= 1_000)
        let page = try #require(first.structuredContent?.objectValue)
        #expect(page["title"]?.stringValue == "Synagogue")
        #expect(page["headings"]?.arrayValue?.first?.objectValue?["title"]?.stringValue == "Reading and Teaching")
        arguments["from"] = try #require(page["next"])
        let second = try await handler.call(name: "read_dictionary_article", arguments: arguments)
        let end = try #require(second.structuredContent?.objectValue)
        #expect(end["parts"]?.arrayValue?.last?.objectValue?["text"]?.stringValue?.contains("Writer Writer") == true)
        #expect(end["headings"] == nil && end["next"] == nil)
    }

    @Test func extendedKeysAndUnnumberedHebrewRemainReachableThroughTheStudyTools() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-evidence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        try await install(#"""
            {"meta":{"schemaVersion":"2.0","id":"tbesg","type":"dictionary",
                     "name":"Greek fixture","language":"el","keyType":"strongs-greek"},
             "entries":[{"key":"G6001","lemma":"ἄγγος","senses":[{
               "definition":"A fixture definition, not a claim about scripture.",
               "septuagintHebrew":[{"text":"כתב","stem":"pi."},
                                   {"text":"אַהֲבָה","strongs":"H0160"}]}]}]}
            """#, id: "tbesg", root: root, library: library)
        try await install(#"""
            {"meta":{"schemaVersion":"2.0","id":"bdb","type":"dictionary",
                     "name":"Hebrew fixture","language":"he","keyType":"bdb"},
             "entries":[{"key":"BDB1","lemma":"כתב","senses":[{
               "definition":"A fixture Hebrew entry discoverable without a Strong's key."}]}]}
            """#, id: "bdb", root: root, library: library)
        for (id, tagged) in [("TAGGED", true), ("UNTAGGED", false)] {
            try await install(translation(id: id, tagged: tagged), id: id, root: root, library: library)
        }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(library: library), applicationSupportURL: nil
        )

        let modules = try await rows("list_modules", [:], handler: handler)
        #expect(modules.first { $0["id"]?.stringValue == "TAGGED" }?["tagsStrongs"]?.boolValue == true)
        #expect(modules.first { $0["id"]?.stringValue == "UNTAGGED" }?["tagsStrongs"]?.boolValue == false)

        let exact = try await rows("lookup_dictionary_keys", [
            "keys": .array([.string("G6001")]), "module_ids": .array([.string("tbesg")]),
        ], handler: handler)
        let sense = try #require(exact.first?["senses"]?.arrayValue?.first?.objectValue)
        let hebrew = try #require(sense["septuagintHebrew"]?.arrayValue)
        #expect(hebrew.first?.objectValue?["text"]?.stringValue == "כתב")
        #expect(hebrew.first?.objectValue?["stem"]?.stringValue == "pi.")
        #expect(hebrew.first?.objectValue?["strongs"] == nil)
        #expect(hebrew.last?.objectValue?["strongs"]?.stringValue == "H160")

        for (query, module, key) in [("כתב", "bdb", "BDB1"), ("ἄγγος", "tbesg", "G6001")] {
            let found = try await rows("search_dictionary", [
                "query": .string(query), "module_ids": .array([.string(module)]),
            ], handler: handler)
            #expect(found.map { $0["key"]?.stringValue } == [key])
        }

        let passage = try await rows("read_passage", [
            "reference": .string("Matthew 13:48"),
            "translation_ids": .array([.string("TAGGED")]), "include_annotations": .bool(true),
        ], handler: handler)
        let verse = try #require(passage.first?["verses"]?.arrayValue?.first?.objectValue)
        #expect(verse["annotations"]?.arrayValue?.first?.objectValue?["strongs"]?.stringValue == "G6001")

        let counted = try await rows("analyze_strongs", [
            "key": .string("G6001"),
            "translation_ids": .array([.string("TAGGED"), .string("UNTAGGED")]),
        ], handler: handler)
        #expect(counted.map { $0["translationID"]?.stringValue } == ["TAGGED"])
        #expect(counted.first?["occurrences"]?.intValue == 1)
    }

    /// One key gives one entry from each Greek lexicon. Louw–Nida's meanings
    /// each carry the verses filed under them, with their number and domain,
    /// so a verse filed under the second meaning is listed there alone;
    /// Abbott-Smith, whose text cites every verse it files, lists none.
    @Test func eachMeaningCarriesTheVersesFiledUnderIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-filed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        // A meaning filing 250 verses (Psalms 1:1 onward, six to a chapter)
        // shows 200 of them and counts the 50 left out.
        let many = (0..<250).map { #"{"sv":\#(19_000_000 + (1 + $0 / 6) * 1000 + 1 + $0 % 6)}"# }
            .joined(separator: ",")
        try await install(#"""
            {"meta":{"schemaVersion":"2.0","id":"ubs_greek","type":"dictionary",
                     "name":"Louw-Nida fixture","language":"el","keyType":"strongs-greek"},
             "entries":[{"key":"G4561","lemma":"σάρξ","senses":[
               {"id":1,"gloss":"flesh","louwNida":"8.63",
                "domain":"Body, Body Parts, and Body Products","subdomain":"Parts of the Body",
                "definition":{"text":"As in Rev 19:18.","annotations":[
                  {"type":"scripture","start":6,"end":15,"text":"Rev 19:18","data":{"sv":66019018}}]},
                "references":[{"sv":42024039},{"sv":66019018}]},
               {"id":2,"gloss":"body","louwNida":"8.4",
                "domain":"Body, Body Parts, and Body Products","subdomain":"Body",
                "references":[{"sv":45012001}]}]},
              {"key":"G3588","lemma":"ὁ","senses":[
               {"id":1,"gloss":"the","louwNida":"92.24","domain":"Discourse Referentials",
                "references":[\#(many)]}]}]}
            """#, id: "ubs_greek", root: root, library: library)
        try await install(#"""
            {"meta":{"schemaVersion":"2.0","id":"tbesg","type":"dictionary",
                     "name":"Abbott-Smith fixture","language":"el","keyType":"strongs-greek"},
             "entries":[{"key":"G4561","lemma":"σάρξ","senses":[{"id":1,"gloss":"flesh",
               "definition":{"text":"flesh: Luk.24:39","annotations":[
                 {"type":"scripture","start":7,"end":16,"text":"Luk.24:39","data":{"sv":42024039}}]},
               "references":[{"sv":42024039}]}]}]}
            """#, id: "tbesg", root: root, library: library)
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(library: library), applicationSupportURL: nil
        )

        let entries = try await rows("lookup_dictionary_keys", ["keys": .array([.string("G4561")])], handler: handler)
        #expect(entries.compactMap { $0["moduleID"]?.stringValue }.sorted() == ["tbesg", "ubs_greek"])

        let louwNida = try #require(entries.first { $0["moduleID"]?.stringValue == "ubs_greek" }?["senses"]?.arrayValue)
            .compactMap(\.objectValue)
        #expect(louwNida.count == 2)
        func filed(_ sense: [String: Value]?) -> [String]? {
            sense?["references"]?.arrayValue?.compactMap(\.stringValue)
        }
        #expect(filed(louwNida.first) == ["Luke 24:39", "Revelation 19:18"])
        #expect(filed(louwNida.last) == ["Romans 12:1"])
        #expect(louwNida.first?["louwNida"]?.stringValue == "8.63")
        #expect(louwNida.last?["louwNida"]?.stringValue == "8.4")
        #expect(louwNida.last?["domain"]?.stringValue == "Body, Body Parts, and Body Products")
        #expect(louwNida.last?["subdomain"]?.stringValue == "Body")
        #expect(louwNida.allSatisfy { $0["referencesOmitted"] == nil })

        let article = try await rows(
            "lookup_dictionary_keys",
            ["keys": .array([.string("G3588")]), "module_ids": .array([.string("ubs_greek")])],
            handler: handler
        )
        let capped = try #require(article.first?["senses"]?.arrayValue?.first?.objectValue)
        #expect(filed(capped)?.count == 200)
        #expect(filed(capped)?.first?.hasSuffix(" 1:1") == true)
        #expect(capped["referencesOmitted"]?.intValue == 50)

        let abbottSmith = try #require(
            entries.first { $0["moduleID"]?.stringValue == "tbesg" }?["senses"]?.arrayValue?.first?.objectValue
        )
        for key in ["references", "referencesOmitted", "louwNida", "domain", "subdomain"] {
            #expect(abbottSmith[key] == nil, "\(key)")
        }
    }
}
