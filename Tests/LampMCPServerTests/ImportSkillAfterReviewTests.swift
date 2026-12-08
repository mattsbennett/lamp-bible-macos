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
            .init(requestID: request.id, result: result), inApplicationSupport: support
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

        let skill = try skill()
        #expect(skill.contains("in `imported`: it arrived."))
        #expect(skill.contains("in `failed`: it was chosen and not imported; Lamp's copy, if it had one, is as it was. Give the reason Lamp gives."))
        #expect(skill.contains("in `refused`: Lamp left it as it was, because it changed in Lamp while the person was choosing"))
        #expect(skill.contains("in none of them: the person left it unticked, it could not be imported, or Lamp already had it as the file has it (`unchanged`)."))
        #expect(skill.contains("its deck, which is a part of its own with its own path"))
        #expect(skill.contains("Pictures and recordings come with their writing and have no line of their own."))
        #expect(skill.contains("`state` `waiting`: not reviewed yet."))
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
}
