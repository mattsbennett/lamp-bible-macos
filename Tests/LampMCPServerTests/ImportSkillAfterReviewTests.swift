import Foundation
@testable import LampBibleMacSupport
import LampCore
@testable import LampMCPServer
import MCP
import Testing

/// The import skill's "After the review", run against what
/// what Lamp's import status tool returns.
///
/// The skill tells an agent to report each writing part by part from the
/// status's lists, and what each list, and a path in none of them, means.
/// Those meanings are claims about Lamp, so each is produced here the way
/// the Mac produces it: a request written as the import tool writes it,
/// planned from the request's own copies, applied, and decided through the
/// same outcome the Mac records.
struct ImportSkillAfterReviewTests {
    private let saved = "2026-01-18T11:30:00Z"

    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap {
            if case .text(let value) = $0 { value.text } else { nil }
        }.joined()
    }

    private func status(_ handler: LampMCPToolHandler, _ id: String) async throws -> [String: Value] {
        let reply = try await handler.call(name: "writing_import_status", arguments: ["request_id": .string(id)])
        return try #require(reply.structuredContent?.objectValue, "\(text(reply))")
    }

    private func paths(_ value: Value?) -> [String] {
        value?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    private func skill() throws -> String {
        try LampBundledSkills.read(name: "import-lamp-writing")
    }

    private func writing(_ title: String, body: String = "Text.", lastModified: String? = nil) -> String {
        """
        ---
        title: "\(title)"
        lastModified: "\(lastModified ?? saved)"
        ---

        \(body)
        """
    }

    @Test func eachPartIsReportedFromTheListItIsIn() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-after-review-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let folder = root.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Assets", isDirectory: true), withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("images", isDirectory: true), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: library.rootURL), applicationSupportURL: support
        )

        // Already in Lamp, so that an edit made there while the person
        // chooses refuses it.
        try writing("The Ark").write(to: folder.appendingPathComponent("ark.md"), atomically: true, encoding: .utf8)
        let earlier = try await library.planWritingImport(LampWritingImport.files(at: folder))
        try await library.applyWritingImport(earlier, selecting: Set(earlier.items.map(\.id)))

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try writing("The Ark", body: "Text, revised.", lastModified: "2026-02-01T09:00:00Z")
            .write(to: folder.appendingPathComponent("ark.md"), atomically: true, encoding: .utf8)
        try writing("The Days of Noah", body: "![The ark on the water](images/ark.png)")
            .write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try png.write(to: folder.appendingPathComponent("images/ark.png"))
        try """
            {"schemaVersion": 1, "id": "noah-deck", "title": "The Days of Noah",
             "source": {"kind": "writing", "id": "talks/noah"}, "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [{"id": "s1", "layout": "title", "speakerNotes": "", "isHidden": false,
               "blocks": [{"id": "b1", "kind": "title", "text": "The Days of Noah"}]}]}
            """.write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        try writing("The Days of Lot", body: "![Sodom](images/sodom.png)")
            .write(to: folder.appendingPathComponent("lot.md"), atomically: true, encoding: .utf8)
        try png.write(to: folder.appendingPathComponent("images/sodom.png"))
        try writing("The Flood").write(to: folder.appendingPathComponent("flood.md"), atomically: true, encoding: .utf8)

        let request = try LampWritingImportRequests.write(
            sourceName: "talks", files: LampWritingImport.files(at: folder), note: nil, inApplicationSupport: support
        )
        let waiting = try await status(handler, request.id)
        #expect(waiting["state"]?.stringValue == "waiting")
        #expect(paths(waiting["imported"]).isEmpty)

        let copies = LampWritingImportRequests.folderURL(inApplicationSupport: support, id: request.id)
        let plan = try await library.planWritingImport(request.files.map { $0.importFile(in: copies) })
        let byPath = Dictionary(plan.items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(byPath["talks/noah.lampdeck"]?.kind == .deck, "\(plan.items.map(\.path))")

        // While the person chooses: the Ark is edited in Lamp, and the
        // picture Lot brings is not the one planned.
        let arkID = try #require(byPath["talks/ark.md"]).writingID
        let lotID = try #require(byPath["talks/lot.md"]).writingID
        let ark = try #require(try await library.personalDevotional(id: arkID))
        let edited = try #require(ISO8601DateFormatter().date(from: "2026-01-20T08:00:00Z"))
        try await library.savePersonalDevotional(LampDevotional(
            id: ark.id, moduleID: ark.moduleID, moduleName: ark.moduleName, title: ark.title,
            content: "Edited in Lamp.", created: ark.created,
            lastModified: edited
        ))
        let sodom = try #require(
            request.files.first { $0.path == "talks/lot.md" }?.attachments?.values.first
        )
        try Data("not the picture planned".utf8).write(to: copies.appendingPathComponent(sodom))

        let chosen = Set(plan.items.filter { $0.path != "talks/flood.md" }.map(\.id))
        let result = try await library.applyWritingImport(plan, selecting: chosen)
        try LampWritingImportRequests.decide(
            .init(requestID: request.id, result: result, libraryRoot: library.rootURL), inApplicationSupport: support
        )

        let reviewed = try await status(handler, request.id)
        #expect(reviewed["state"]?.stringValue == "reviewed")
        // The writing and its deck each by its own path; the picture it
        // brought has no line of its own.
        #expect(paths(reviewed["imported"]).sorted() == ["talks/noah.lampdeck", "talks/noah.md"])
        #expect(paths(reviewed["refused"]) == ["talks/ark.md"])
        let failed = reviewed["failed"]?.objectValue ?? [:]
        #expect(Array(failed.keys) == ["talks/lot.md"])
        let reason = failed["talks/lot.md"]?.stringValue ?? ""
        #expect(reason.contains("changed after the plan"), "a failure gives its reason")
        #expect(try await library.personalDevotional(id: lotID) == nil)
        // Left unticked: in none of the lists.
        let listed = paths(reviewed["imported"]) + paths(reviewed["refused"]) + Array(failed.keys)
        #expect(!listed.contains("talks/flood.md"))

        // Each writing with its parts, in the review's order.
        let writings = reviewed["writings"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let byTitle = Dictionary(
            writings.compactMap { writing in writing["title"]?.stringValue.map { ($0, writing) } },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(writings.compactMap { $0["title"]?.stringValue }
            == ["The Ark", "The Flood", "The Days of Lot", "The Days of Noah"], "\(writings)")
        func part(_ title: String, _ name: String) -> [String: Value] {
            byTitle[title]?[name]?.objectValue ?? [:]
        }
        let noah = try #require(byTitle["The Days of Noah"])
        #expect(part("The Days of Noah", "manuscript")["state"]?.stringValue == "imported")
        #expect(part("The Days of Noah", "manuscript")["media"]?.intValue == 1)
        #expect(part("The Days of Noah", "deck")["state"]?.stringValue == "imported")
        #expect(part("The Days of Noah", "deck")["slides"]?.intValue == 1)
        #expect(noah["deckAssets"]?.objectValue?["expected"]?.intValue == 0)
        #expect(noah["complete"]?.boolValue == true)
        // The link opens the writing: the Mac reads it as that writing's.
        let noahID = try #require(byPath["talks/noah.md"]).writingID
        let link = try #require(noah["link"]?.stringValue.flatMap(URL.init(string:)))
        #expect(link.absoluteString == "lampbible://writing/\(noahID)")
        #expect(LampMacLink(url: link) == .writing(noahID))

        #expect(part("The Ark", "manuscript")["state"]?.stringValue == "refused")
        #expect(part("The Ark", "manuscript")["reason"]?.stringValue?
            .hasPrefix("Changed in Lamp after this import was planned") == true)
        #expect(byTitle["The Ark"]?["complete"]?.boolValue == false)
        #expect(byTitle["The Ark"]?["link"] == nil)
        #expect(part("The Days of Lot", "manuscript")["state"]?.stringValue == "failed")
        #expect(part("The Flood", "manuscript")["state"]?.stringValue == "notChosen")
        #expect(part("The Flood", "manuscript")["reason"]?.stringValue == "Left unticked in the review.")
        #expect(reviewed["message"]?.stringValue?.hasPrefix("Reviewed. In Lamp with every part: 1 of 4 writings.") == true)

        let skill = try skill()
        #expect(skill.contains("`imported`: it arrived."))
        #expect(skill.contains("`unchanged`: Lamp already had it as the file has it."))
        #expect(skill.contains("`notChosen`: the person left it unticked."))
        #expect(skill.contains("`failed`: chosen and not imported; Lamp's copy, if it had one, is as it was. Give the reason Lamp gives."))
        #expect(skill.contains("`refused`: chosen, and Lamp left it as it was. The `reason` says why: Lamp's copy changed after the import was planned"))
        #expect(skill.contains("`manuscript`: the writing's text, from its `.md`, with `media`, the pictures and recordings it brought"))
        #expect(skill.contains("`link`: opens the writing in Lamp (`lampbible://writing/<id>`), given when its text is in Lamp as the file has it."))
        #expect(skill.contains("its deck, which is a part of its own with its own path"))
        #expect(skill.contains("Pictures and recordings come with their writing and have no line of their own."))
        #expect(skill.contains("`state` `waiting`: not reviewed yet."))
        #expect(skill.contains("Never call a writing imported unless it is `complete`"))
    }

    private func deck(_ id: String, picture: String) -> String {
        """
        {"schemaVersion": 1, "id": "\(id)", "title": "\(id)",
         "aspectRatio": "widescreen",
         "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
         "slides": [{"id": "s1", "layout": "image", "speakerNotes": "", "isHidden": false,
           "blocks": [{"id": "b1", "kind": "title", "text": "\(id)"},
                      {"id": "b2", "kind": "image", "text": "", "assetPath": "Assets/\(picture)", "altText": "A picture"}]},
           {"id": "s2", "layout": "title", "speakerNotes": "", "isHidden": true,
           "blocks": [{"id": "b3", "kind": "title", "text": "Hidden"}]}]}
        """
    }

    /// A deck's own part: refused for its writing left unticked, read back
    /// for the pictures the library holds, and brought in on its own by
    /// importing the same folder again after it failed.
    @Test func adeckIsReportedAsAPartOfItsWritingAndReadBackFromTheLibrary() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-deck-parts-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let folder = root.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Assets", isDirectory: true), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: library.rootURL), applicationSupportURL: support
        )
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for (name, title) in [("jonah", "Jonah"), ("micah", "Micah"), ("ruth", "Ruth")] {
            try writing(title).write(to: folder.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
            try deck("\(name)-deck", picture: "\(name).png")
                .write(to: folder.appendingPathComponent("\(name).lampdeck"), atomically: true, encoding: .utf8)
            try png.write(to: folder.appendingPathComponent("Assets/\(name).png"))
        }

        let request = try LampWritingImportRequests.write(
            sourceName: "talks", files: LampWritingImport.files(at: folder), note: nil, inApplicationSupport: support
        )
        let copies = LampWritingImportRequests.folderURL(inApplicationSupport: support, id: request.id)
        let plan = try await library.planWritingImport(request.files.map { $0.importFile(in: copies) })
        let byPath = Dictionary(plan.items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        // Micah's deck picture is not the one planned, so its deck fails.
        let micahDeck = try #require(request.files.first { $0.path == "talks/micah.md" }?.deck)
        try Data("not the picture planned".utf8)
            .write(to: copies.appendingPathComponent(micahDeck.assets).appendingPathComponent("Assets/micah.png"))
        // Ruth left unticked, her deck ticked.
        let chosen = Set(plan.items.map(\.id)).subtracting([try #require(byPath["talks/ruth.md"]).id])
        let result = try await library.applyWritingImport(plan, selecting: chosen)
        // Jonah's picture gone from the library after it went in.
        let decks = LampPresentationDeckStore(rootURL: library.rootURL)
        let jonah = try #require(try decks.deck(id: "jonah-deck"))
        for path in jonah.slides.flatMap(\.assetPaths) {
            try FileManager.default.removeItem(at: decks.decksDirectoryURL.appendingPathComponent(path))
        }
        try LampWritingImportRequests.decide(
            .init(requestID: request.id, result: result, libraryRoot: library.rootURL), inApplicationSupport: support
        )

        let reviewed = try await status(handler, request.id)
        let writings = reviewed["writings"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let byTitle = Dictionary(
            writings.compactMap { writing in writing["title"]?.stringValue.map { ($0, writing) } },
            uniquingKeysWith: { first, _ in first }
        )
        func part(_ title: String, _ name: String) -> [String: Value] {
            byTitle[title]?[name]?.objectValue ?? [:]
        }

        #expect(part("Jonah", "deck")["state"]?.stringValue == "imported")
        #expect(part("Jonah", "deck")["slides"]?.intValue == 2)
        #expect(part("Jonah", "deck")["hiddenSlides"]?.intValue == 1)
        let assets = byTitle["Jonah"]?["deckAssets"]?.objectValue ?? [:]
        #expect(assets["expected"]?.intValue == 1)
        #expect(assets["present"]?.intValue == 0)
        #expect(paths(assets["missing"]) == ["jonah.png"])
        #expect(byTitle["Jonah"]?["complete"]?.boolValue == false)

        #expect(part("Micah", "manuscript")["state"]?.stringValue == "imported")
        #expect(part("Micah", "deck")["state"]?.stringValue == "failed")
        #expect(part("Micah", "deck")["reason"]?.stringValue?.contains("changed after the plan") == true)
        #expect(byTitle["Micah"]?["deckAssets"] == nil, "only a deck in Lamp is read back")

        #expect(part("Ruth", "manuscript")["state"]?.stringValue == "notChosen")
        #expect(part("Ruth", "deck")["state"]?.stringValue == "refused")
        #expect(part("Ruth", "deck")["reason"]?.stringValue?
            .hasPrefix("Its writing was left unticked and is not in Lamp") == true)

        let message = reviewed["message"]?.stringValue ?? ""
        #expect(message.contains("In Lamp only in part, so not complete: Jonah; Micah."), "\(message)")
        #expect(message.contains("Not imported: Ruth."), "\(message)")
        #expect(message.contains("import the same folder again"), "\(message)")

        // Importing the same folder again: Micah's writing is unchanged, and
        // its deck, which Lamp does not have, is ticked.
        let again = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let micah = again.items.filter { $0.path.hasPrefix("talks/micah") }
        #expect(micah.map(\.action) == [.unchanged, .create])
        #expect(micah.map(\.importsByDefault) == [false, true])

        let skill = try skill()
        #expect(skill.contains("`deckAssets`: for a deck now in Lamp, the pictures it names (`expected`) and how many Lamp holds (`present`), naming any `missing`."))
        #expect(skill.contains("for a deck, its writing was not imported with it."))
        #expect(skill.contains("A deck that `failed` or was `refused`, beside a writing that arrived, comes in on its own when the same folder is imported again: the writing reads as `unchanged`, and a deck Lamp does not have yet is ticked."))
        #expect(skill.contains("A `rejected` deck is rejected again until its file is fixed"))
    }

    @Test func acancelledReviewImportsNothingAndSaysSo() async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-cancelled-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support.appendingPathComponent("Library")),
            applicationSupportURL: support
        )
        let request = try LampWritingImportRequests.write(
            sourceName: "talk",
            files: [LampWritingImportFile(path: "talk.md", markdown: writing("Talk"))],
            note: nil, inApplicationSupport: support
        )
        try LampWritingImportRequests.decide(
            .init(requestID: request.id, imported: [], refused: [], cancelled: true), inApplicationSupport: support
        )
        let cancelled = try await status(handler, request.id)
        #expect(cancelled["state"]?.stringValue == "cancelled")
        #expect(paths(cancelled["imported"]).isEmpty)
        #expect(try skill().contains("`state` `cancelled`: the person cancelled the review, and nothing was imported."))
    }

    /// A talk whose text Lamp already has and whose deck the plan rejected
    /// is in Lamp without its deck: listed, not complete, and not told to
    /// import again, which would reject the deck again.
    @Test func anUnchangedWritingWithARejectedDeckIsNotComplete() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-rejected-deck-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let folder = root.appendingPathComponent("talks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: library.rootURL), applicationSupportURL: support
        )
        try writing("Ruth").write(to: folder.appendingPathComponent("ruth.md"), atomically: true, encoding: .utf8)
        let earlier = try await library.planWritingImport(LampWritingImport.files(at: folder))
        try await library.applyWritingImport(earlier, selecting: Set(earlier.items.map(\.id)))

        // Its deck names a picture the folder does not hold.
        try deck("ruth-deck", picture: "gleaning.png")
            .write(to: folder.appendingPathComponent("ruth.lampdeck"), atomically: true, encoding: .utf8)
        try writing("Naomi").write(to: folder.appendingPathComponent("naomi.md"), atomically: true, encoding: .utf8)
        let request = try LampWritingImportRequests.write(
            sourceName: "talks", files: LampWritingImport.files(at: folder), note: nil, inApplicationSupport: support
        )
        let copies = LampWritingImportRequests.folderURL(inApplicationSupport: support, id: request.id)
        let plan = try await library.planWritingImport(request.files.map { $0.importFile(in: copies) })
        let result = try await library.applyWritingImport(plan, selecting: Set(plan.items.filter(\.canImport).map(\.id)))
        let outcome = LampWritingImportRequests.Outcome(requestID: request.id, result: result, libraryRoot: library.rootURL)
        try LampWritingImportRequests.decide(outcome, inApplicationSupport: support)

        let ruth = try #require(outcome.writings.first { $0.title == "Ruth" })
        #expect(ruth.manuscript.state == .unchanged)
        #expect(ruth.deck?.state == .rejected)
        #expect(!ruth.complete && ruth.isPartial && ruth.isWorthListing)
        #expect(!ruth.deckComesInAgain)
        let naomi = try #require(outcome.writings.first { $0.title == "Naomi" })
        #expect(naomi.complete && naomi.isWorthListing)

        let message = try await status(handler, request.id)["message"]?.stringValue ?? ""
        #expect(message.contains("In Lamp only in part, so not complete: Ruth."), "\(message)")
        #expect(!message.contains("import the same folder again"), "\(message)")
        #expect(message.contains("A rejected deck needs its file fixed first, as its reason says."), "\(message)")
    }

    /// An import an older Lamp reviewed has no rows: the lists alone, read
    /// as before, with nothing made up for `writings`.
    @Test func anOutcomeRecordedBeforeRowsIsReadByItsLists() async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-older-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: support.appendingPathComponent("Library")),
            applicationSupportURL: support
        )
        let request = try LampWritingImportRequests.write(
            sourceName: "talk",
            files: [LampWritingImportFile(path: "talk.md", markdown: writing("Talk"))],
            note: nil, inApplicationSupport: support
        )
        try LampWritingImportRequests.decide(
            .init(requestID: request.id, imported: ["talk.md"], refused: [], cancelled: false),
            inApplicationSupport: support
        )
        let reviewed = try await status(handler, request.id)
        #expect(paths(reviewed["imported"]) == ["talk.md"])
        #expect(reviewed["writings"] == nil)
        #expect(reviewed["message"]?.stringValue?.hasPrefix("Reviewed. The writings from the files in `imported` are in the library") == true)
        #expect(try skill().contains("`imported`, `refused` and `failed` list the same parts by path, for an import reviewed before Lamp gave `writings`."))
    }
}
