import Foundation
import LampBibleMacSupport
import LampCore
import MCP
@testable import LampMCPServer
import Testing

struct LampMCPServerTests {
    /// Every prompt is one of Lamp's skills, so what Settings turns off can
    /// take it away; a prompt under a name the table does not know could not
    /// be.
    @Test func everyPromptIsABundledSkill() {
        let names = Set(LampMCPPromptCatalog.prompts.map(\.name))
        #expect(names.isSubset(of: WorkspaceSkillStore.bundledSkillNames))
        #expect(names.count == LampMCPPromptCatalog.prompts.count)
    }

    /// Every tool is read-only except the one that writes, and that one says
    /// so.
    ///
    /// `readOnlyHint` is what makes an app ask before running something, so a
    /// write tool that claimed to be read-only would be rewriting someone's
    /// prose without the prompt they are entitled to. This test used to assert
    /// that *all* tools were read-only, which stopped being true the moment
    /// `write_writing_draft` existed.
    @Test func onlyTheWriteToolsSayTheyWrite() {
        let all = LampMCPToolCatalog.tools(workspace: true)
        #expect(LampMCPToolCatalog.tools.count == 19)
        #expect(LampMCPToolCatalog.deckTools(workspace: false).count == 5)
        #expect(LampMCPToolCatalog.deckTools(workspace: true).count == 5)
        #expect(LampMCPToolCatalog.animationTools.count == 3)
        // They write into a workspace, so only a session with one is offered them.
        #expect(!LampMCPToolCatalog.tools(workspace: false).contains { $0.name == "render_animation" })
        #expect(!LampMCPToolCatalog.tools(workspace: false).contains { $0.name == "prepare_video" })
        #expect(!LampMCPToolCatalog.tools(workspace: false).contains { $0.name == "render_design" })
        #expect(LampMCPToolCatalog.tools(workspace: true).contains { $0.name == "prepare_video" })
        #expect(LampMCPToolCatalog.writingTools.count == 2)
        #expect(LampMCPToolCatalog.writeTools.count == 3)
        #expect(LampMCPToolCatalog.writingImportTools.count == 3)
        // Both read-only: chats are read, never changed.
        #expect(LampMCPToolCatalog.chatTools.count == 2)
        #expect(LampMCPToolCatalog.windowTools.map(\.name) == ["open_writing"])
        #expect(all.count == 39)
        #expect(Set(all.map(\.name)).count == all.count)

        // import_writings asks Lamp to show files for review, and what the
        // person accepts can replace a writing's text, so it says it writes.
        // render_animation and prepare_video write a video and still into the
        // workspace, and render_design a still. open_writing changes nothing
        // of the user's, but opens a window, which an app may ask about.
        let writing = Set(LampMCPToolCatalog.writeTools.map(\.name))
            .union(["import_writings", "render_animation", "prepare_video", "render_design", "open_writing"])
        #expect(writing == [
            "write_writing_draft", "add_reading_plan", "start_writing", "import_writings", "render_animation", "prepare_video",
            "render_design", "open_writing",
        ])
        // Only these take anything away; Codex asks before a destructive
        // tool unless told Lamp's are approved.
        #expect(Set(all.filter { $0.annotations.destructiveHint == true }.map(\.name))
            == ["write_writing_draft", "import_writings", "render_animation", "prepare_video", "render_design"])
        for tool in all {
            if writing.contains(tool.name) {
                #expect(
                    tool.annotations.readOnlyHint == false,
                    "\(tool.name) must declare that it writes, or no app will ask first"
                )
            } else {
                #expect(
                    tool.annotations.readOnlyHint == true,
                    "\(tool.name) is not a write tool and should say it only reads"
                )
            }
        }
        #expect(all.allSatisfy {
            $0.inputSchema.objectValue?["type"]?.stringValue == "object"
        })
    }

    /// The write tool is offered whether or not the setting is on, because the
    /// server caches its tool list and an app cannot recommend a setting it
    /// was never told about. Being refused at call time is the design.
    @Test func thewriteToolIsAlwaysOfferedAndNamesItsSetting() throws {
        let tool = try #require(
            LampMCPToolCatalog.tools(workspace: false)
                .first { $0.name == "write_writing_draft" }
        )
        let description = try #require(tool.description)
        #expect(description.contains("Allow other apps to change my writings"))
        #expect(description.contains("Settings"))
    }

    /// The same for the plan tool, and the drafting tool beside it must stay
    /// read-only: showing someone the days before anything is added is the
    /// whole shape of this feature, and it cannot need a setting to do it.
    /// A video's range sets the words to read over its greys (record 0072),
    /// and the tool says so, and that a changed video loses it.
    @Test func theAnimationToolSaysItsRangeIsUsed() throws {
        let rendering = try #require(LampMCPToolCatalog.tools(workspace: true).first { $0.name == "render_animation" })
        let description = try #require(rendering.description)
        #expect(description.contains("videoRange"))
        #expect(description.contains("removes cover only where the words read on both the poster and the video's range with no cover at all"))
        #expect(description.contains("an opacity floor lays any cover, Lamp judges every grey"))
        #expect(description.contains("judges every grey again"))
        #expect(description.contains("Only the size is"))
        #expect(!description.contains("narrower range needs less cover"))
        #expect(!description.contains("only as far as"))
    }

    @Test func theplanToolsSayWhichOneChangesSomething() throws {
        let tools = LampMCPToolCatalog.tools(workspace: false)

        let adding = try #require(tools.first { $0.name == "add_reading_plan" })
        let description = try #require(adding.description)
        #expect(description.contains("Allow other apps to add reading plans"))
        #expect(description.contains("Settings"))
        #expect(adding.annotations.readOnlyHint == false)
        // A plan is a module that was not there before: nothing of the user's
        // is replaced or removed.
        #expect(adding.annotations.destructiveHint == false)

        let drafting = try #require(tools.first { $0.name == "draft_reading_plan" })
        #expect(drafting.annotations.readOnlyHint == true)
        // Both take the same arguments, or a plan previewed by one is not the
        // plan the other adds.
        #expect(
            drafting.inputSchema.objectValue?["properties"]
                == adding.inputSchema.objectValue?["properties"]
        )
    }

    /// Charts are worked out through the *agent* library, so a key is only
    /// ever counted in a translation the policy permits.
    ///
    /// With access turned off the refusal has to be said. Swallowed, it would
    /// look like a deck whose charts are simply empty, and an agent would go
    /// hunting through its own chart sources for a fault that is a setting.
    @Test func achartIsNotQuietlyEmptiedWhenAgentAccessIsOff() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-chart-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }

        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(
                libraryRootURL: fixture,
                policy: LampAgentAccessPolicy(isEnabled: false)
            )
        )
        let deck = """
        {"schemaVersion":1,"id":"60910124-99b3-48ca-9310-11c63ed118c0",
         "title":"Living Hope","aspectRatio":"widescreen",
         "theme":{"id":"lamp-dark","accentColor":"#F59E0B","backgroundColor":"#111827",
                  "foregroundColor":"#F9FAFB","typeface":"system-serif"},
         "source":{"id":"60910124-99b3-48ca-9310-11c63ed118c1","kind":"devotional"},
         "slides":[{"id":"3b184129-31c5-48c8-962e-fe79e2862cc8","layout":"title-and-body",
           "isHidden":false,"speakerNotes":"n","blocks":[
             {"id":"b1","kind":"title","text":"Living Hope"},
             {"id":"b2","kind":"chart","text":"Where","chart":{
               "source":{"strongs":"G26","translationID":"ESVs"},
               "by":"section","measure":"occurrences"}}]}]}
        """

        let response = try await handler.call(
            name: "build_deck", arguments: ["deck": .string(deck)]
        )
        let report = try #require(response.structuredContent?.objectValue)
        let problems = report["problems"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(
            problems.contains { $0.contains("did not work out this deck's charts") },
            "the report has to say the charts were not worked out: \(problems)"
        )
    }

    /// Three cautions belong in this description, each naming a way the
    /// numbers mislead whoever takes them at face value: a book marked "more"
    /// is above *chance*, not merely above average; a count is only as good as
    /// one translation's tagging; and a rendering is a translator's choice,
    /// not the word's meaning.
    ///
    /// They are tested because the description is the last place to say so.
    /// An agent reads it once, writes a talk from the figures, and nothing
    /// downstream will catch "Mark uses it more" standing in for a
    /// log-likelihood result.
    @Test func theStrongsToolWarnsAboutItsOwnNumbers() throws {
        let tool = try #require(
            LampMCPToolCatalog.tools.first { $0.name == "analyze_strongs" }
        )
        let description = try #require(tool.description)
        #expect(description.contains("chance"), "\"more\" must be pinned to chance")
        #expect(
            description.contains("name the translation"),
            "a count that does not name its translation reads as a fact about the Bible"
        )
        #expect(
            description.contains("lexicon"),
            "renderings are translators' choices; the description must point meaning elsewhere"
        )

        let schema = try #require(tool.inputSchema.objectValue)
        #expect(schema["required"]?.arrayValue?.compactMap(\.stringValue) == ["key"])
        let properties = try #require(schema["properties"]?.objectValue)
        #expect(properties["translation_ids"] != nil)
        #expect(properties["range"] != nil)
    }

    /// Once, a session without a workspace was not offered the writing
    /// history at all, because there was nothing for it to report on. A
    /// writing can be named now, so it is offered either way — and refuses
    /// with the argument to pass when nothing names one.
    @Test func thewritingHistoryIsOfferedEitherWayAndSaysWhatItNeeds() async throws {
        for workspace in [true, false] {
            #expect(
                LampMCPToolCatalog.tools(workspace: workspace)
                    .contains { $0.name == "writing_changes" }
            )
        }
        let tool = try #require(
            LampMCPToolCatalog.workspaceTools.first { $0.name == "writing_changes" }
        )
        #expect(tool.inputSchema.objectValue?["properties"]?.objectValue?["writing_id"] != nil)

        #expect(
            LampMCPToolError.noWorkspace.localizedDescription.contains("writing_id"),
            "the refusal has to name the argument that fixes it"
        )
    }

    @Test func refusesTheWritingHistoryWithoutAWorkspace() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let handler = LampMCPToolHandler(library: LampAgentLibrary(libraryRootURL: fixture))
        await #expect(throws: LampMCPToolError.noWorkspace) {
            try await handler.call(name: "writing_changes", arguments: nil)
        }
    }

    @Test func readsTheWritingHistoryOfTheWorkspaceItWasGiven() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        let workspace = fixture.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try DevotionalAgentRevisionStore.record(
            kind: .userEdit,
            before: "So on capacity there has been no meaningful change.",
            after: "But on this question of capacity, there has been no meaningful change.",
            in: workspace
        )

        try DevotionalAgentRevisionStore.record(
            kind: .conflictAnswer, before: "unsaved", after: "chosen", in: workspace
        )

        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture),
            applicationSupportURL: nil,
            workspaceURL: workspace
        )
        let response = try await handler.call(name: "writing_changes", arguments: nil)
        #expect(response.isError == false)
        guard case .text(let text, _, _) = response.content.first else {
            Issue.record("expected text content")
            return
        }
        #expect(text.contains("\"source\" : \"editor\""))
        #expect(text.contains("+But on this question of capacity"))
        #expect(text.contains("-So on capacity there has been no meaningful change."))

        // A time has to come back in the form `since` takes. It used to be
        // seconds from Apple's 2001 epoch in the structured copy and ISO 8601
        // in the text, so neither could be handed back without knowing which
        // was which.
        #expect(text.contains("\"at\" : \"20"))
        let structured = try #require(response.structuredContent)
        let changes = try #require(structured.objectValue?["results"]?.arrayValue)
        #expect(changes.last?.objectValue?["source"]?.stringValue == "your answer to a conflict")
        #expect(changes.last?.objectValue?["diff"]?.stringValue?.contains("-unsaved") == true)
        let at = try #require(changes.first?.objectValue?["at"]?.stringValue)
        guard case .time = LampWritingChanges.since(at) else {
            Issue.record("`at` should read back as a time: \(at)")
            return
        }
    }

    @Test func dispatchesAListCallWithStructuredContent() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture)
        )
        let response = try await handler.call(name: "list_modules", arguments: nil)
        #expect(response.isError == false)
        // MCP requires an object here. A bare array makes Claude Code reject
        // the call as a schema violation, which disabled every Lamp tool.
        #expect(response.structuredContent == .object(["results": .array([])]))
        guard case .text(let text, _, _) = response.content.first else {
            Issue.record("Expected a text representation")
            return
        }
        #expect(text == "[\n\n]")
    }

    @Test(arguments: [
        ("list_modules", [String: Value]()),
        ("list_reading_plans", [:]),
        ("list_books", [:]),
        ("search_library", ["query": .string("grace")]),
        ("list_quiz_modules", [:]),
        ("analyze_strongs", ["key": .string("G3056")]),
        // Answers with one object rather than a list of days, and does it
        // from no library at all: the layout is arithmetic, not a read.
        (
            "draft_reading_plan",
            [
                "name": .string("A Week in John"),
                "tracks": .array([.object(["passages": .array([.string("John")])])]),
                "reading_days": .int(7),
            ]
        ),
    ])
    func namesEveryStructuredResultAsAnObject(tool: String, arguments: [String: Value]) async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-shape-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture)
        )
        let response = try await handler.call(name: tool, arguments: arguments)
        #expect(response.structuredContent?.objectValue != nil, "\(tool) must answer with an object")
    }

    @Test func dictionaryArticleTakesAModuleAndKeyAndAnOptionalCursor() throws {
        let tool = try #require(LampMCPToolCatalog.tools.first { $0.name == "read_dictionary_article" })
        let schema = try #require(tool.inputSchema.objectValue)
        let properties = try #require(schema["properties"]?.objectValue)
        #expect(Set(properties.keys) == ["module_id", "key", "from"])
        #expect(properties.values.allSatisfy { $0.objectValue?["type"]?.stringValue == "string" })
        #expect(schema["required"]?.arrayValue?.compactMap(\.stringValue).sorted() == ["key", "module_id"])
    }

    /// Antigravity's permission rule allows Lamp's tools by exact name, so
    /// its list must be the helper's own.
    @Test func antigravityKnowsEveryLampToolByName() {
        let catalogue = Set(LampMCPToolCatalog.tools(workspace: true).map(\.name))
        #expect(AgentACPRun.lampToolNames == catalogue)
    }

    @Test func otherChatsAreReadOnlyWithPersonalContentShared() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-chats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let closed = LampMCPToolHandler(library: LampAgentLibrary(libraryRootURL: fixture), libraryRootURL: fixture)
        await #expect(throws: (any Error).self) {
            _ = try await closed.call(name: "list_chats", arguments: nil)
        }
        let open = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture),
            libraryRootURL: fixture,
            policy: LampAgentAccessPolicy(includesPersonalContent: true)
        )
        let listed = try await open.call(name: "list_chats", arguments: nil)
        #expect(listed.isError == false)
        #expect(listed.structuredContent == .object(["chats": .array([])]))
        await #expect(throws: (any Error).self) {
            _ = try await open.call(name: "read_chat", arguments: ["chat_id": .string("writing:../../etc")])
        }
    }

    @Test func rejectsUnknownToolsAndMissingArguments() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-errors-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture)
        )
        await #expect(throws: LampMCPToolError.unknownTool("missing")) {
            try await handler.call(name: "missing", arguments: nil)
        }
        await #expect(throws: LampMCPToolError.missingArgument("reference")) {
            try await handler.call(name: "read_passage", arguments: [:])
        }
    }

    @Test func reloadsAccessPolicyBeforeEveryToolCall() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-mcp-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let policyURL = fixture.appendingPathComponent("policy.json")
        try JSONEncoder().encode(LampAgentAccessPolicy())
            .write(to: policyURL, options: .atomic)
        let handler = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: fixture.appendingPathComponent("Library")),
            policyURL: policyURL
        )

        _ = try await handler.call(name: "list_modules", arguments: nil)
        try JSONEncoder().encode(LampAgentAccessPolicy.disabled)
            .write(to: policyURL, options: .atomic)

        await #expect(throws: LampAgentError.disabled) {
            try await handler.call(name: "list_modules", arguments: nil)
        }
    }
}

struct LampMCPClientCompatibilityTests {
    // MARK: - Writing from outside Lamp

    private struct WritingFixture {
        let library: LampLibrary
        let agent: LampAgentLibrary
        let root: URL
        let support: URL
        let content: String
        let module: LampEditableModule?
        let writingID = "living-hope"
    }

    /// A real library with a real writing, because the write tool's second
    /// check reads the writing as Lamp holds it, and no test could reach that
    /// path until the descriptor's location became injectable.
    private func writingFixture(
        allowsWriting: Bool,
        inModule: Bool = false,
        allowsReadingPlans: Bool = false,
        allowsWritingStarts: Bool = false
    ) async throws -> WritingFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-write-mcp-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        let content = "# Living Hope\n\nIt asks that we hold to it.\n"
        let library = LampLibrary(rootURL: libraryRoot)
        let module = inModule ? try await library.createEditableModule(kind: .devotional, name: "Studies") : nil
        _ = try await library.savePersonalDevotional(
            LampDevotional(
                id: "living-hope",
                moduleID: module?.id ?? "personal-devotionals",
                moduleName: module?.name ?? "My Writing",
                title: "Living Hope",
                content: content
            )
        )

        let workspace = LampWritingWorkspace.url(
            libraryRootURL: libraryRoot, writingID: "living-hope"
        )
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data(content.utf8).write(
            to: workspace.appendingPathComponent(LampWritingWorkspace.draftFilename)
        )
        try LampAgentDescriptorStore.write(
            LampAgentDescriptor(
                libraryRootPath: libraryRoot.path,
                policyPath: libraryRoot.appendingPathComponent("p.json").path,
                allowsExternalApps: true,
                allowsExternalWriting: allowsWriting,
                allowsExternalReadingPlans: allowsReadingPlans,
                allowsWritingStarts: allowsWritingStarts
            ),
            inApplicationSupport: support
        )
        return WritingFixture(
            library: library,
            agent: LampAgentLibrary(
                libraryRootURL: libraryRoot,
                policy: LampAgentAccessPolicy(includesPersonalContent: true)
            ),
            root: root,
            support: support,
            content: content, module: module
        )
    }

    private func handler(_ fixture: WritingFixture, readerChatID: UUID? = nil) -> LampMCPToolHandler {
        LampMCPToolHandler(
            library: fixture.agent,
            libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true),
            applicationSupportURL: fixture.support,
            policy: LampAgentAccessPolicy(includesPersonalContent: true),
            readerChatID: readerChatID
        )
    }

    @Test func awriteIsRefusedWhileTheSettingIsOffAndSaysWhichSetting() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.writingNotAllowed) {
            try await handler(fixture).call(name: "write_writing_draft", arguments: [
                "writing_id": .string(fixture.writingID),
                "draft": .string("rewritten"),
                "based_on": .string(fixture.content),
            ])
        }
        let message = LampMCPToolError.writingNotAllowed.localizedDescription
        #expect(message.contains("Allow other apps to change my writings"))
        #expect(message.contains("Settings"))
    }

    @Test func awriteGoesToTheDraftWhenTheSettingIsOn() async throws {
        let fixture = try await writingFixture(allowsWriting: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let revised = "# Living Hope\n\nIt asks that we hold to it before anything changes.\n"

        let response = try await handler(fixture).call(
            name: "write_writing_draft",
            arguments: [
                "writing_id": .string(fixture.writingID),
                "draft": .string(revised),
                "based_on": .string(fixture.content),
            ]
        )

        #expect(response.isError == false)
        #expect(
            try LampWritingWorkspace.readDraft(
                libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true),
                writingID: fixture.writingID
            ) == revised
        )
    }

    /// Its workspace waits to be cleared up, and Lamp would never open it to
    /// take the draft in.
    @Test(arguments: [false, true])
    func awriteToADeletedWritingIsRefused(inModule: Bool) async throws {
        let fixture = try await writingFixture(allowsWriting: true, inModule: inModule)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        func write() async throws {
            _ = try await handler(fixture).call(name: "write_writing_draft", arguments: [
                "writing_id": .string(fixture.writingID),
                "draft": .string("rewritten"),
                "based_on": .string(fixture.content),
            ])
        }
        if let module = fixture.module {
            _ = try await fixture.library.deleteEditableModuleWriting(moduleID: module.id, id: fixture.writingID)
        } else {
            _ = try await fixture.library.deletePersonalDevotional(id: fixture.writingID)
        }
        await #expect(throws: LampWritingWrite.WriteError.writingDeleted) { try await write() }
        let root = fixture.root.appendingPathComponent("Library", isDirectory: true)
        #expect(try LampWritingWorkspace.readDraft(libraryRootURL: root, writingID: fixture.writingID) == fixture.content)
        #expect(LampWritingWrite.WriteError.writingDeleted.localizedDescription.contains("deleted"))
        // Stored again, it can be written to.
        _ = try await fixture.library.savePersonalDevotional(LampDevotional(
            id: fixture.writingID, moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Living Hope", content: fixture.content
        ))
        try await write()
        #expect(try LampWritingWorkspace.readDraft(libraryRootURL: root, writingID: fixture.writingID) == "rewritten")
    }

    /// "Deleted" alone would be wrong of a writing that search still finds.
    @Test func awriteToADeletedWritingLeftInAModuleSaysWhereItIs() async throws {
        let fixture = try await writingFixture(allowsWriting: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let file = fixture.root.appendingPathComponent("study.lamp")
        try LampPersonalWritingFile.archive(
            [LampDevotional(id: fixture.writingID, moduleID: "study", moduleName: "Study",
                            title: "Living Hope", content: fixture.content)],
            moduleID: "study", name: "Study"
        ).write(to: file)
        _ = try await fixture.library.install(from: file)
        _ = try await fixture.library.deletePersonalDevotional(id: fixture.writingID)
        await #expect(throws: LampWritingWrite.WriteError.writingOnlyInstalled) {
            _ = try await handler(fixture).call(name: "write_writing_draft", arguments: [
                "writing_id": .string(fixture.writingID),
                "draft": .string("rewritten"),
                "based_on": .string(fixture.content),
            ])
        }
        #expect(LampWritingWrite.WriteError.writingOnlyInstalled.localizedDescription.contains("installed module"))
        #expect(try LampWritingWorkspace.readDraft(
            libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true),
            writingID: fixture.writingID) == fixture.content)
    }

    /// The check this test exists for: the writer edited in Lamp's own editor,
    /// which never touches `draft.md`. The draft on disk still matches what the
    /// agent read, so only the library has moved — and the write must be
    /// refused on that alone.
    @Test(arguments: [false, true])
    func awriteIsRefusedWhenOnlyTheLibraryHasMoved(inModule: Bool) async throws {
        let fixture = try await writingFixture(allowsWriting: true, inModule: inModule)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.library.savePersonalDevotional(
            LampDevotional(
                id: fixture.writingID,
                moduleID: fixture.module?.id ?? "personal-devotionals",
                moduleName: fixture.module?.name ?? "My Writing",
                title: "Living Hope",
                content: fixture.content + "\nA sentence the writer added in Lamp.\n"
            )
        )

        await #expect(throws: LampWritingWrite.WriteError.writingChangedInLamp) {
            try await handler(fixture).call(name: "write_writing_draft", arguments: [
                "writing_id": .string(fixture.writingID),
                "draft": .string("rewritten"),
                "based_on": .string(fixture.content),
            ])
        }
        #expect(
            try LampWritingWorkspace.readDraft(
                libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true),
                writingID: fixture.writingID
            ) == fixture.content,
            "the draft must be left exactly as it was"
        )
    }

    /// Core's `heldWritingRevision` and this app's
    /// `LampWritingWrite.fingerprint` are two implementations of one rule, and
    /// a write is refused when they disagree. Nothing else holds them
    /// together, so this does: if either side's normalisation or digest ever
    /// moves, every write to every writing starts being refused and the
    /// message blames the writer's own editing.
    ///
    /// Both sides are also checked against a value computed from neither, so
    /// the test cannot pass by both drifting the same way.
    @Test func coresRevisionAndThisAppsFingerprintAgree() async throws {
        let fixture = try await writingFixture(allowsWriting: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let revision = try await fixture.agent.heldWritingRevision(fixture.writingID)
        #expect(revision == LampWritingWrite.fingerprint(fixture.content))
        #expect(
            revision == "50ba0fa9cd13352cd4ca22ea7216cd172d487bd7d217bf44a55e2394c6629636",
            "an independently computed SHA-256 of the NFC body"
        )

        // A writing that is not there has no revision, which is not the same
        // answer as "unchanged".
        #expect(try await fixture.agent.heldWritingRevision("never-written") == nil)
    }

    /// The body stored decomposed still fingerprints as the composed one, so a
    /// writing whose text was pasted from somewhere that decomposes accents is
    /// still writable. Without composing on both sides this is where it would
    /// break, and it would break for that writing only.
    @Test func adecomposedBodyAgreesWithItsComposedFingerprint() async throws {
        let fixture = try await writingFixture(allowsWriting: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let decomposed = "# Cafe\u{301} Hope\n\nIt asks that we hold to it.\n"
        #expect(
            Array(decomposed.utf8)
                != Array(decomposed.precomposedStringWithCanonicalMapping.utf8),
            "the fixture has to really differ in its bytes"
        )
        _ = try await fixture.library.savePersonalDevotional(
            LampDevotional(
                id: fixture.writingID,
                moduleID: "personal-devotionals",
                moduleName: "My Writing",
                title: "Living Hope",
                content: decomposed
            )
        )

        let revision = try await fixture.agent.heldWritingRevision(fixture.writingID)
        #expect(revision == LampWritingWrite.fingerprint(decomposed))
        #expect(
            revision
                == LampWritingWrite.fingerprint(decomposed.precomposedStringWithCanonicalMapping),
            "the two spellings are one writing"
        )
    }
}

extension LampMCPServerTests {
    /// Searching the way the apps do: a book range, a Strong's key, a
    /// highlight colour.
    ///
    /// An agent that can only search words has to read whole books back to
    /// narrow them itself, which is both slower and less accurate than the
    /// query the apps already run.
    @Test func thelibrarySearchTakesTheSameNarrowingTheAppsDo() throws {
        let tool = try #require(
            LampMCPToolCatalog.tools.first { $0.name == "search_library" }
        )
        let properties = try #require(
            tool.inputSchema.objectValue?["properties"]?.objectValue
        )
        for name in ["range", "strongs_key", "highlight_colors"] {
            #expect(properties[name] != nil, "search_library should take \(name)")
        }
        #expect(
            tool.inputSchema.objectValue?["anyOf"]?.arrayValue?
                .compactMap { $0.objectValue?["required"]?.arrayValue?.first?.stringValue }
                == ["query", "strongs_key"],
            "either words or a Strong's key can start a search without a dummy query"
        )
    }
}

extension LampMCPClientCompatibilityTests {
    /// Drafting a plan changes nothing, so it answers to no switch of its own.
    /// This is what lets an app show someone the days before asking to add
    /// them.
    @Test func aplanCanBeLaidOutAndShownWithTheAddingSwitchOff() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let response = try await handler(fixture).call(
            name: "draft_reading_plan",
            arguments: [
                "name": .string("The Gospels in a Month"),
                "tracks": .array([
                    .object(["passages": .array([.string("Matthew-John")])]),
                ]),
                "reading_days": .int(30),
                "start_date": .string("2026-11-01"),
            ]
        )

        #expect(response.isError == false)
        let draft = try #require(response.structuredContent?.objectValue)
        #expect(draft["readingDays"]?.intValue == 30)
        #expect(draft["days"]?.arrayValue?.count == 30)
        #expect(draft["days"]?.arrayValue?.first?.objectValue?["date"]?.stringValue == "2026-11-01")
        #expect(
            LampReadingPlanAdditions
                .pending(inApplicationSupport: fixture.support).isEmpty,
            "drafting asks Lamp for nothing"
        )
    }

    @Test func addingAPlanIsRefusedWhileTheSettingIsOffAndSaysWhichSetting() async throws {
        let fixture = try await writingFixture(allowsWriting: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.readingPlansNotAllowed) {
            try await handler(fixture).call(name: "add_reading_plan", arguments: [
                "name": .string("The Gospels in a Month"),
                "tracks": .array([.object(["passages": .array([.string("Matthew-John")])])]),
                "reading_days": .int(30),
            ])
        }
        #expect(
            LampReadingPlanAdditions.pending(inApplicationSupport: fixture.support).isEmpty
        )
        let message = LampMCPToolError.readingPlansNotAllowed.localizedDescription
        #expect(message.contains("Allow other apps to add reading plans"))
        #expect(message.contains("Settings"))
    }

    /// Letting apps change a writing must not also let them add a plan. Two
    /// switches, two answers.
    @Test func thewritingSwitchDoesNotGrantAddingPlans() async throws {
        let fixture = try await writingFixture(allowsWriting: true, allowsReadingPlans: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.readingPlansNotAllowed) {
            try await handler(fixture).call(name: "add_reading_plan", arguments: [
                "name": .string("The Gospels in a Month"),
                "tracks": .array([.object(["passages": .array([.string("Matthew-John")])])]),
                "reading_days": .int(30),
            ])
        }
    }

    /// With the switch on, the plan is written down for Lamp and *not*
    /// installed here: the helper is its own process, and the library is open
    /// in Lamp.
    @Test func anaddedPlanIsLeftForLampRatherThanInstalledHere() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsReadingPlans: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let response = try await handler(fixture).call(
            name: "add_reading_plan",
            arguments: [
                "name": .string("The Gospels in a Month"),
                "description": .string("Matthew to John over November."),
                "tracks": .array([.object(["passages": .array([.string("Matthew-John")])])]),
                "reading_days": .int(30),
                "start_date": .string("2026-11-01"),
                "rest_days": .array([.string("weekends")]),
            ]
        )

        #expect(response.isError == false)
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["queued"]?.boolValue == true)
        let id = try #require(answer["planID"]?.stringValue)
        #expect(answer["plan"]?.objectValue?["days"]?.arrayValue?.count == 30)
        let said = try #require(answer["message"]?.stringValue)
        #expect(said.contains("not in the library yet"))

        let waiting = LampReadingPlanAdditions.pending(inApplicationSupport: fixture.support)
        #expect(waiting.count == 1)
        #expect(waiting.first?.id == id)
        #expect(waiting.first?.request.restDays == ["weekends"])
        #expect(try await fixture.library.readingPlans().isEmpty, "nothing was installed")
    }

    /// A plan asked for with no start date is written down with today's, not
    /// with nothing: Lamp may install it hours later, and "today" has to mean
    /// the day it was asked for or the preview was a different plan.
    @Test func thedayItWasAskedForIsTheDayItStarts() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsReadingPlans: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        _ = try await handler(fixture).call(name: "add_reading_plan", arguments: [
            "name": .string("John a Chapter a Day"),
            "tracks": .array([.object([
                "passages": .array([.string("John")]),
                "chapters_per_day": .int(1),
            ])]),
        ])

        let waiting = try #require(
            LampReadingPlanAdditions.pending(inApplicationSupport: fixture.support).first
        )
        #expect(waiting.request.startDate == LampReadingPlanForm.dateText(Date()))
        #expect(waiting.request.readingDays == nil, "its pace is its length")
    }

    /// A request core cannot lay out is refused while the caller is still
    /// there to be told why, rather than written down to fail unseen in Lamp.
    @Test func arequestThatCannotBeLaidOutIsRefusedAtOnce() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsReadingPlans: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampReadingPlanError.unknownPassage("The Gospel of Thomas")) {
            try await handler(fixture).call(name: "add_reading_plan", arguments: [
                "name": .string("Thomas in a Week"),
                "tracks": .array([
                    .object(["passages": .array([.string("The Gospel of Thomas")])]),
                ]),
                "reading_days": .int(7),
            ])
        }
        #expect(
            LampReadingPlanAdditions.pending(inApplicationSupport: fixture.support).isEmpty,
            "nothing is left for Lamp to fail at later"
        )
    }

    @Test func atrackWithNothingToReadIsSaidSoRatherThanIgnored() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsReadingPlans: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.missingArgument("tracks")) {
            try await handler(fixture).call(name: "add_reading_plan", arguments: [
                "name": .string("Nothing"),
                "tracks": .array([]),
            ])
        }
        await #expect(throws: LampMCPToolError.self) {
            try await handler(fixture).call(name: "draft_reading_plan", arguments: [
                "name": .string("Nothing"),
                "tracks": .array([.object(["passages": .array([])])]),
            ])
        }
    }
}

extension LampMCPClientCompatibilityTests {
    /// The tool is offered whatever the switch says, and names the switch, so
    /// an agent can tell the reader what to turn on.
    @Test func thewritingStartToolNamesItsSettingAndAddsOnly() throws {
        let tool = try #require(
            LampMCPToolCatalog.tools(workspace: false).first { $0.name == "start_writing" }
        )
        let description = try #require(tool.description)
        #expect(description.contains("Allow agents to start a writing"))
        #expect(description.contains("Settings"))
        #expect(tool.annotations.readOnlyHint == false)
        #expect(tool.annotations.destructiveHint == false, "a writing that was not there before")
    }

    /// A reader chat changes no writing and imports none, whichever
    /// provider's it is and whatever the settings allow other apps.
    @Test func aReaderChatCannotChangeOrImportWritings() async throws {
        let fixture = try await writingFixture(allowsWriting: true, allowsReadingPlans: true, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for name in ["write_writing_draft", "import_writings"] {
            await #expect(throws: LampMCPToolError.readerChatCannotChangeWritings) {
                try await handler(fixture, readerChatID: UUID()).call(name: name, arguments: [:])
            }
        }
        #expect(LampMCPToolError.readerChatCannotChangeWritings.localizedDescription.contains("Nothing was changed"))
    }

    /// Refused out loud, so the agent does not tell the reader a writing
    /// exists that was never asked for.
    @Test func startingAWritingIsRefusedWhileTheSettingIsOff() async throws {
        let fixture = try await writingFixture(
            allowsWriting: true, allowsReadingPlans: true, allowsWritingStarts: false
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.writingStartsNotAllowed) {
            try await handler(fixture, readerChatID: UUID()).call(
                name: "start_writing", arguments: ["title": .string("Hebrews")]
            )
        }
        #expect(LampWritingStarts.pending(inApplicationSupport: fixture.support).isEmpty)
        let message = LampMCPToolError.writingStartsNotAllowed.localizedDescription
        #expect(message.contains("Allow agents to start a writing"))
        #expect(message.contains("Nothing was started"))
    }

    /// From a reader chat, the request names the chat, which the helper was
    /// told when it started — never something the agent supplies.
    @Test func awritingAskedForInAReaderChatCarriesThatChat() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chat = UUID()

        let response = try await handler(fixture, readerChatID: chat).call(
            name: "start_writing",
            arguments: [
                "title": .string("  Who Wrote Hebrews  "),
                "category": .string("study"),
                "draft": .string("# Who Wrote Hebrews\n\n- Paul?\n"),
            ]
        )

        #expect(response.isError == false)
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["queued"]?.boolValue == true)
        #expect(answer["carriesConversation"]?.boolValue == true)
        let said = try #require(answer["message"]?.stringValue)
        #expect(said.contains("not in the library yet"))

        let waiting = LampWritingStarts.pending(inApplicationSupport: fixture.support)
        #expect(waiting.count == 1)
        let start = try #require(waiting.first)
        #expect(start.id == answer["writingID"]?.stringValue)
        #expect(start.title == "Who Wrote Hebrews")
        #expect(start.category == "study")
        #expect(start.draft == "# Who Wrote Hebrews\n\n- Paul?\n")
        #expect(start.readerChatID == chat)
        #expect(
            try await fixture.library.devotionals().map(\.id) == ["living-hope"],
            "nothing was made here"
        )
    }

    /// From another app there is no conversation here to bring.
    @Test func awritingAskedForElsewhereCarriesNoConversation() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let response = try await handler(fixture).call(
            name: "start_writing", arguments: ["title": .string("Hebrews"), "draft": .string("  ")]
        )
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["carriesConversation"]?.boolValue == false)
        let start = try #require(LampWritingStarts.pending(inApplicationSupport: fixture.support).first)
        #expect(start.readerChatID == nil)
        #expect(start.draft == nil, "a blank draft is no draft")
        #expect(start.category == nil)

        await #expect(throws: LampMCPToolError.missingArgument("title")) {
            try await handler(fixture).call(name: "start_writing", arguments: ["title": .string(" ")])
        }
    }

    // MARK: open_writing

    private func opener(
        _ fixture: WritingFixture,
        readerChatID: UUID? = nil,
        workspaceURL: URL? = nil,
        providerID: String? = "claude",
        turn: UUID? = nil,
        policy: LampAgentAccessPolicy = LampAgentAccessPolicy(includesPersonalContent: true)
    ) -> LampMCPToolHandler {
        LampMCPToolHandler(
            library: fixture.agent,
            libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true),
            applicationSupportURL: fixture.support,
            policy: policy,
            workspaceURL: workspaceURL,
            readerChatID: readerChatID,
            providerID: providerID,
            turn: turn
        )
    }

    /// Every request written down, oldest first.
    private func requests(_ fixture: WritingFixture) -> [LampWritingOpens.Request] {
        LampWritingOpens.requests(inApplicationSupport: fixture.support)
    }

    private func workspace(_ fixture: WritingFixture, _ id: String) -> URL {
        LampWritingWorkspace.url(
            libraryRootURL: fixture.root.appendingPathComponent("Library", isDirectory: true), writingID: id
        )
    }

    @Test func openingAWritingSaysItOpensAWindowAndChangesNothing() throws {
        let tool = try #require(LampMCPToolCatalog.tools(workspace: false).first { $0.name == "open_writing" })
        #expect(tool.annotations.readOnlyHint == false)
        #expect(tool.annotations.destructiveHint == false)
        #expect(tool.annotations.idempotentHint == true)
        let schema = try #require(tool.inputSchema.objectValue)
        #expect(schema["required"]?.arrayValue?.compactMap(\.stringValue) == ["writing_id"])
        #expect(LampMCPServerFactory.instructions.contains(
            "open_writing opens one of the user's writings in a window of its own when your reply has finished; "
                + "from a Terminal session or an OpenCode chat it opens nothing, and from an app outside Lamp it gives a link to it;"
        ))
        #expect(tool.description?.contains(
            "From a Terminal session, or an OpenCode chat, nothing opens: tell the person the writing's title, to open it from Writing in Lamp."
        ) == true)
        #expect(tool.description?.contains("From an app outside Lamp, nothing opens either: the reply gives a lampbible:// link") == true)
    }

    /// From a reader chat's turn: each asked for is a request of its own,
    /// naming the chat and bearing the turn's token, which the helper was
    /// told; the last is what the turn's end opens. The answer says nothing
    /// about the writing.
    @Test func eachOpenIsARequestOfItsOwnBearingItsTurn() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chat = UUID(), turn = UUID()
        let handler = opener(fixture, readerChatID: chat, turn: turn)

        let response = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])
        #expect(response.isError == false)
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(Set(answer.keys) == ["writingID", "queued", "message"], "nothing about the writing, and no link")
        #expect(answer["queued"]?.boolValue == true)
        #expect(answer["message"]?.stringValue?.contains("once this reply has finished") == true)

        // A writing waiting to be started, by the identifier start_writing gave.
        try LampWritingStarts.write(.init(id: "not-yet", title: "Not Yet"), inApplicationSupport: fixture.support)
        _ = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("not-yet")])

        let asked = requests(fixture)
        #expect(asked.map(\.writingID) == ["living-hope", "not-yet"])
        #expect(asked.allSatisfy { $0.turn == turn && $0.asker == .readerChat(chat) })
        #expect(asked.map(\.sequence) == [0, 1])
        let taken = LampWritingOpens.take(turn: turn, by: .readerChat(chat), inApplicationSupport: fixture.support)
        #expect(taken.open?.writingID == "not-yet")
        #expect(taken.open?.requestID == asked.last?.id)
    }

    /// From a writing's chat: written down under that writing's workspace.
    /// Asked for that writing itself, it is open already: the request
    /// written opens nothing.
    @Test func aWritingsChatOpensAnotherAndIsToldItsOwnIsOpenHere() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.library.savePersonalDevotional(LampDevotional(
            id: "second", moduleID: "personal-devotionals", moduleName: "My Writing", title: "Second", content: "Two."
        ))
        let here = workspace(fixture, "living-hope")
        let turn = UUID()
        let handler = opener(fixture, workspaceURL: here, turn: turn)

        let own = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])
        let ownAnswer = try #require(own.structuredContent?.objectValue)
        #expect(ownAnswer["queued"]?.boolValue == false)
        #expect(ownAnswer["message"]?.stringValue?.contains("already open here") == true)
        #expect(requests(fixture).map(\.writingID) == [nil], "a request that opens nothing")

        let other = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("second")])
        #expect(other.structuredContent?.objectValue?["queued"]?.boolValue == true)
        let open = try #require(requests(fixture).last)
        #expect(open.writingID == "second")
        #expect(open.asker == .writing(workspace: here))
        #expect(open.turn == turn)
    }

    /// Its own writing asked for after another in the same turn: the last
    /// asked for is what opens, and that is nothing.
    @Test func askingForItsOwnWritingLastLeavesNothingToOpen() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let here = workspace(fixture, "living-hope")
        let asker = LampWritingOpens.Asker.writing(workspace: here)
        let turn = UUID()
        let handler = opener(
            fixture, workspaceURL: here, turn: turn, policy: LampAgentAccessPolicy(includesPersonalContent: false)
        )

        _ = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("second")])
        _ = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])

        let taken = LampWritingOpens.take(turn: turn, by: asker, inApplicationSupport: fixture.support)
        #expect(taken.requests.count == 2)
        #expect(taken.open == nil)
    }

    /// A helper of Lamp's with no token (a Terminal's, an OpenCode chat's,
    /// which reads its settings from a file, or a CLI run by hand) can't
    /// say which turn asked: whatever its provider, in a writing or a
    /// reader chat, for another writing or its own, it is told nothing
    /// opens and to give the writing's title, with no link, which Lamp's
    /// Terminal can't open, and nothing is written down.
    @Test(arguments: ["claude", "codex", "claude own", "openCode", "openCode own", "openCode reader chat", "claude reader chat"])
    func aHelperWithNoTokenWritesNothingDown(_ helper: String) async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let provider = String(helper.prefix { $0 != " " })
        let chat = helper.hasSuffix("reader chat") ? UUID() : nil
        let own = helper.hasSuffix("own")
        let handler = opener(
            fixture, readerChatID: chat,
            workspaceURL: chat == nil ? workspace(fixture, own ? "living-hope" : "elsewhere") : nil,
            providerID: provider
        )

        let response = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])

        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["link"] == nil, "no link: Lamp's Terminal can't open one")
        #expect(answer["queued"]?.boolValue == false)
        #expect(answer["message"]?.stringValue
            == "Nothing opens from this session. Tell the person the writing\u{2019}s title; they can open it from Writing in Lamp.")
        #expect(!FileManager.default.fileExists(
            atPath: LampWritingOpens.directoryURL(inApplicationSupport: fixture.support).path
        ))
    }

    /// A request's place among its helper's is taken when it is asked, not
    /// once it is checked: a call checked for longer can't come after one
    /// asked later. So a call refused after it was asked has had its place.
    @Test func eachRequestsPlaceIsTakenWhenItIsAsked() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chat = UUID(), turn = UUID()
        let handler = opener(fixture, readerChatID: chat, turn: turn)

        _ = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])
        await #expect(throws: LampMCPToolError.self) {
            try await handler.call(name: "open_writing", arguments: ["writing_id": .string("no-such-writing")])
        }
        _ = try await handler.call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])

        #expect(requests(fixture).map(\.sequence) == [0, 2])
    }

    /// A call its client cancelled asks for nothing: neither a writing to
    /// open nor its own writing's marker is written.
    @Test(arguments: ["another", "its own"])
    func aCancelledCallWritesNothing(_ asked: String) async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // Unshared, so nothing is read on the way that might itself stop at
        // the cancellation: what is held is the check before the write.
        let handler = opener(
            fixture, workspaceURL: workspace(fixture, "elsewhere"), turn: UUID(),
            policy: LampAgentAccessPolicy(includesPersonalContent: false)
        )
        let id = asked == "its own" ? "elsewhere" : "living-hope"

        // Cancelled before the call begins.
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await handler.call(name: "open_writing", arguments: ["writing_id": .string(id)])
        }

        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(requests(fixture).isEmpty)
    }

    /// An identifier too long for a request Lamp would read is refused,
    /// with nothing written.
    @Test func anIdentifierTooLongToOpenIsRefused() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let handler = opener(
            fixture, readerChatID: UUID(), turn: UUID(), policy: LampAgentAccessPolicy(includesPersonalContent: false)
        )
        let long = String(repeating: "x", count: LampWritingOpens.largestFile)

        await #expect(throws: LampMCPToolError.self) {
            try await handler.call(name: "open_writing", arguments: ["writing_id": .string(long)])
        }
        #expect(requests(fixture).isEmpty)
    }

    // MARK: open_writing's note

    /// The note is optional, and the agent is told where it goes: shown in
    /// that writing's chat, sent with the next message there unless the
    /// person chooses not to, and never to a Terminal.
    @Test func aNoteIsOptionalAndSaysWhereItGoes() throws {
        let tool = try #require(LampMCPToolCatalog.tools(workspace: false).first { $0.name == "open_writing" })
        let schema = try #require(tool.inputSchema.objectValue)
        #expect(schema["required"]?.arrayValue?.compactMap(\.stringValue) == ["writing_id"])
        let note = try #require(schema["properties"]?.objectValue?["note"]?.objectValue?["description"]?.stringValue)
        #expect(note.hasSuffix("A Terminal session in that writing isn't given it."))
        #expect(LampMCPServerFactory.instructions.contains(
            "From a Lamp chat it can also leave a note for that writing's chat, which the user sees there before it goes with their next message."
        ))
        #expect(!LampMCPServerFactory.instructions.contains("sends a note") && !LampMCPServerFactory.instructions.contains("send a note"))
    }

    /// From a reader chat and from a writing's chat, the note goes in the
    /// request, trimmed, and without control characters but for newlines
    /// and tabs; the answer says it is left for that writing's chat.
    @Test func aNoteReachesTheRequestFromEitherChat() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.library.savePersonalDevotional(LampDevotional(
            id: "second", moduleID: "personal-devotionals", moduleName: "My Writing", title: "Second", content: "Two."
        ))
        let reader = opener(fixture, readerChatID: UUID(), turn: UUID())
        let response = try await reader.call(name: "open_writing", arguments: [
            "writing_id": .string("living-hope"), "note": .string("  Keep\u{0007} it\tshort.\r\nThanks.\n "),
        ])
        #expect(response.structuredContent?.objectValue?["message"]?.stringValue?
            .contains("Lamp leaves your note for that writing's chat") == true)
        let writingsChat = opener(fixture, workspaceURL: workspace(fixture, "living-hope"), turn: UUID())
        _ = try await writingsChat.call(name: "open_writing", arguments: [
            "writing_id": .string("second"), "note": .string("From the first."),
        ])
        #expect(requests(fixture).map(\.note) == ["Keep it\tshort.\nThanks.", "From the first."])
    }

    /// A note of nothing but whitespace is none.
    @Test func aNoteOfWhitespaceIsNone() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let reader = opener(fixture, readerChatID: UUID(), turn: UUID())
        let response = try await reader.call(name: "open_writing", arguments: [
            "writing_id": .string("living-hope"), "note": .string(" \n\t\u{0001} "),
        ])
        #expect(requests(fixture).map(\.note) == [nil])
        #expect(response.structuredContent?.objectValue?["message"]?.stringValue?.contains("your note") == false)
    }

    /// A null note is no note, as for the other optional arguments.
    @Test func aNullNoteIsNone() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let reader = opener(fixture, readerChatID: UUID(), turn: UUID())
        let response = try await reader.call(name: "open_writing", arguments: [
            "writing_id": .string("living-hope"), "note": .null,
        ])
        #expect(response.isError == false)
        #expect(requests(fixture).map(\.note) == [nil])
    }

    /// A note past either limit, in characters or in bytes, is refused,
    /// naming `note`, and nothing is written; one at both limits is kept.
    @Test(arguments: ["characters", "bytes"])
    func aNoteOverEitherLimitIsRefused(_ limit: String) async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let reader = opener(fixture, readerChatID: UUID(), turn: UUID())
        let over = limit == "characters"
            ? String(repeating: "a", count: LampWritingHandOffs.characterLimit + 1)
            // Fewer characters than the limit, each of eight bytes.
            : String(repeating: "\u{00E9}\u{20D0}\u{20D0}", count: LampWritingHandOffs.byteLimit / 8 + 1)
        #expect(over.count <= LampWritingHandOffs.characterLimit || limit == "characters")
        do {
            _ = try await reader.call(name: "open_writing", arguments: ["writing_id": .string("living-hope"), "note": .string(over)])
            Issue.record("a note over the \(limit) limit was taken")
        } catch LampMCPToolError.invalidArgument(let name, _) {
            #expect(name == "note")
        }
        #expect(requests(fixture).isEmpty)

        // Four bytes each, at both limits at once.
        let atBoth = String(repeating: "\u{1F600}", count: LampWritingHandOffs.characterLimit)
        _ = try await reader.call(name: "open_writing", arguments: ["writing_id": .string("living-hope"), "note": .string(atBoth)])
        #expect(requests(fixture).map(\.note) == [atBoth])
    }

    /// A note with nowhere to go (for the chat's own writing, from a helper
    /// with no turn's token, or from an app outside Lamp) is said not to
    /// be kept, and isn't.
    @Test(arguments: ["own writing", "no token", "outside Lamp"])
    func aNoteWithNowhereToGoIsSaidNotKept(_ asker: String) async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let handler = switch asker {
        case "own writing": opener(fixture, workspaceURL: workspace(fixture, "living-hope"), turn: UUID())
        case "no token": opener(fixture, readerChatID: UUID())
        default: opener(fixture, providerID: nil)
        }
        let response = try await handler.call(name: "open_writing", arguments: [
            "writing_id": .string("living-hope"), "note": .string("For you."),
        ])
        #expect(response.structuredContent?.objectValue?["message"]?.stringValue?.hasSuffix("The note wasn\u{2019}t kept.") == true)
        #expect(requests(fixture).allSatisfy { $0.note == nil })
        #expect(!FileManager.default.fileExists(
            atPath: LampWritingHandOffs.directoryURL(inApplicationSupport: fixture.support).path
        ))
    }

    /// An identifier too long for a request, given with a note, is refused
    /// for the identifier, saying the note was counted with it.
    @Test func anIdentifierTooLongWithANoteIsRefusedForTheIdentifier() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let handler = opener(
            fixture, readerChatID: UUID(), turn: UUID(), policy: LampAgentAccessPolicy(includesPersonalContent: false)
        )
        let long = String(repeating: "x", count: LampWritingOpens.largestFile - 2_000)
        do {
            _ = try await handler.call(name: "open_writing", arguments: [
                "writing_id": .string(long), "note": .string(String(repeating: "n", count: 2_000)),
            ])
            Issue.record("taken")
        } catch LampMCPToolError.invalidArgument(let name, let message) {
            #expect(name == "writing_id")
            #expect(message.contains("with the note given"))
        }
        #expect(requests(fixture).isEmpty)
    }

    /// The identifier is kept as given, byte for byte, as the other writing
    /// tools keep it: trimmed, it could name another writing.
    @Test func aWritingsIdentifierIsKeptAsGiven() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chat = UUID()
        let unshared = opener(fixture, readerChatID: chat, turn: UUID(), policy: LampAgentAccessPolicy(includesPersonalContent: false))
        _ = try await unshared.call(name: "open_writing", arguments: ["writing_id": .string(" living-hope\n")])
        #expect(requests(fixture).map(\.writingID) == [" living-hope\n"])
    }

    /// An app outside Lamp is told when Lamp makes the writing it asked
    /// to start: when Lamp is next brought to the front or opened, or
    /// sooner where its Writing section shows.
    @Test func anAppOutsideLampIsToldWhenItsWritingIsMade() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let response = try await handler(fixture).call(name: "start_writing", arguments: ["title": .string("From Outside")])

        let message = try #require(response.structuredContent?.objectValue?["message"]?.stringValue)
        #expect(message.contains(
            "Lamp makes the writing the next time it is brought to the front, or opened, or sooner if its Writing section is showing."
        ))
        #expect(!message.contains("reads its library"))
    }

    /// An app outside Lamp gets the link, and no window is asked for.
    @Test func anAppOutsideLampIsGivenTheLink() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let response = try await opener(fixture, providerID: nil).call(name: "open_writing", arguments: ["writing_id": .string("living-hope")])
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["queued"]?.boolValue == false)
        #expect(answer["link"]?.stringValue == "lampbible://writing/living-hope")
        #expect(answer["link"]?.stringValue == LampApplicationLink.writingURL(id: "living-hope").absoluteString)
        #expect(!FileManager.default.fileExists(
            atPath: LampWritingOpens.directoryURL(inApplicationSupport: fixture.support).path
        ))
    }

    /// The identifier is checked only where personal writing is shared;
    /// otherwise the helper can't say, and Lamp opens nothing for one it
    /// doesn't hold. Without the library shared at all, nothing.
    @Test func anUnknownWritingIsRefusedOnlyWherePersonalWritingIsShared() async throws {
        let fixture = try await writingFixture(allowsWriting: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let chat = UUID()
        await #expect(throws: LampMCPToolError.self) {
            try await self.opener(fixture, readerChatID: chat).call(
                name: "open_writing", arguments: ["writing_id": .string("no-such-writing")]
            )
        }
        #expect(requests(fixture).isEmpty)

        let unshared = opener(fixture, readerChatID: chat, turn: UUID(), policy: LampAgentAccessPolicy(includesPersonalContent: false))
        let response = try await unshared.call(name: "open_writing", arguments: ["writing_id": .string("no-such-writing")])
        #expect(response.structuredContent?.objectValue?["queued"]?.boolValue == true)

        await #expect(throws: LampMCPToolError.accessDisabled) {
            try await self.opener(fixture, readerChatID: chat, policy: .disabled).call(
                name: "open_writing", arguments: ["writing_id": .string("living-hope")]
            )
        }
    }

    /// Asked from a writing's chat, a start names that writing, so Lamp
    /// can say where it was asked for.
    @Test func aWritingStartedFromAWritingsChatNamesThatWriting() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let here = workspace(fixture, "living-hope")
        let response = try await opener(fixture, workspaceURL: here).call(
            name: "start_writing", arguments: ["title": .string("Hebrews")]
        )
        #expect(response.structuredContent?.objectValue?["message"]?.stringValue?.contains("When this reply has finished") == true)
        let start = try #require(LampWritingStarts.pending(inApplicationSupport: fixture.support).first)
        #expect(start.writingWorkspaceFolder == here.lastPathComponent)
        #expect(start.readerChatID == nil)
    }

    /// A writing import is checked here and handed to Lamp for review; the
    /// helper never writes the library, and nothing is imported until the
    /// person ticks it.
    @Test func awritingImportIsPlannedQueuedForReviewAndReportedBack() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundle = fixture.root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try "# Watch\n\nBe ready.".write(
            to: bundle.appendingPathComponent("watch.md"), atomically: true, encoding: .utf8
        )
        try "# Map\n\n![A map](media/map.png)".write(
            to: bundle.appendingPathComponent("map.md"), atomically: true, encoding: .utf8
        )

        let planned = try await handler(fixture).call(
            name: "plan_writing_import", arguments: ["path": .string(bundle.path)]
        )
        let plan = try #require(planned.structuredContent?.objectValue)
        #expect(plan["create"]?.intValue == 1)
        #expect(plan["rejected"]?.intValue == 1)
        #expect(LampWritingImportRequests.pending(inApplicationSupport: fixture.support).isEmpty)

        let response = try await handler(fixture).call(name: "import_writings", arguments: [
            "path": .string(bundle.path), "note": .string("Two talks."),
        ])
        let answer = try #require(response.structuredContent?.objectValue)
        #expect(answer["queued"]?.boolValue == true)
        #expect(answer["message"]?.stringValue?.contains("Nothing is in the library yet") == true)
        let requestID = try #require(answer["requestID"]?.stringValue)
        let request = try #require(
            LampWritingImportRequests.pending(inApplicationSupport: fixture.support).first
        )
        #expect(request.id == requestID)
        #expect(request.note == "Two talks.")
        #expect(Set(request.files.map(\.path)) == ["bundle/watch.md", "bundle/map.md"])
        #expect(try await fixture.library.devotionals().map(\.id) == ["living-hope"])

        let waiting = try await handler(fixture).call(
            name: "writing_import_status", arguments: ["request_id": .string(requestID)]
        )
        #expect(waiting.structuredContent?.objectValue?["state"]?.stringValue == "waiting")
        try LampWritingImportRequests.decide(
            .init(requestID: requestID, imported: ["bundle/watch.md"], refused: [], cancelled: false),
            inApplicationSupport: fixture.support
        )
        #expect(LampWritingImportRequests.pending(inApplicationSupport: fixture.support).isEmpty)
        let reviewed = try await handler(fixture).call(
            name: "writing_import_status", arguments: ["request_id": .string(requestID)]
        )
        let status = try #require(reviewed.structuredContent?.objectValue)
        #expect(status["state"]?.stringValue == "reviewed")
        #expect(status["imported"]?.arrayValue?.compactMap(\.stringValue) == ["bundle/watch.md"])
    }

    /// The request carries the files a writing brings, copied, so the
    /// agent's folder can change before the person reviews it.
    @Test func awritingImportRequestCarriesItsPicturesAndDeck() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundle = fixture.root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Assets"), withIntermediateDirectories: true
        )
        try "# Map\n\n![The journeys](map.png)".write(
            to: bundle.appendingPathComponent("talk.md"), atomically: true, encoding: .utf8
        )
        try Data("picture".utf8).write(to: bundle.appendingPathComponent("map.png"))
        try Data("cover".utf8).write(to: bundle.appendingPathComponent("Assets/cover.png"))
        try Data("design".utf8).write(to: bundle.appendingPathComponent("Assets/design.png"))
        // A design's still, which no block names, travels too (core record 0125).
        let deck = LampPresentationDeck(id: "deck-talk", title: "Talk", slides: [
            LampPresentationSlide(layout: .image, blocks: [
                .init(kind: .image, assetPath: "Assets/cover.png", altText: "Cover"),
            ]),
            LampPresentationSlide(
                layout: .title, blocks: [.init(kind: .title, text: "Designed")],
                design: .init(page: "Assets/design.html", still: "Assets/design.png", drawn: .init(with: "w"))
            ),
        ])
        try JSONEncoder().encode(deck).write(to: bundle.appendingPathComponent("talk.lampdeck"))

        let response = try await handler(fixture).call(
            name: "import_writings", arguments: ["path": .string(bundle.path)]
        )
        let requestID = try #require(response.structuredContent?.objectValue?["requestID"]?.stringValue)
        let request = try #require(
            LampWritingImportRequests.pending(inApplicationSupport: fixture.support).first
        )
        // The agent's folder goes; the request still has what it needs.
        try FileManager.default.removeItem(at: bundle)
        let files = LampWritingImportRequests.importFiles(of: request, inApplicationSupport: fixture.support)
        let file = try #require(files.first)
        #expect(try Data(contentsOf: try #require(file.attachments["map.png"])) == Data("picture".utf8))
        let delivered = try #require(file.deck)
        #expect(try Data(contentsOf: try #require(delivered.assetsDirectory)
            .appendingPathComponent("Assets/cover.png")) == Data("cover".utf8))
        #expect(try Data(contentsOf: try #require(delivered.assetsDirectory)
            .appendingPathComponent("Assets/design.png")) == Data("design".utf8))
        let plan = try await fixture.library.planWritingImport(files)
        #expect(plan.items.map(\.kind) == [.writing, .deck])
        #expect(plan.items.map(\.action) == [.create, .create])

        try LampWritingImportRequests.decide(
            .init(requestID: requestID, imported: [], refused: [], cancelled: true),
            inApplicationSupport: fixture.support
        )
        #expect(!FileManager.default.fileExists(atPath: LampWritingImportRequests.folderURL(
            inApplicationSupport: fixture.support, id: requestID
        ).path), "a decided request's files go with it")
    }

    /// The real path for a writing's documents and sources: the helper
    /// plans the bundle and writes the request, copying them; the bundle can
    /// go; Lamp plans from the copies with its own workspace; nothing lands
    /// before Import; Import places them; the status reports them part by
    /// part. Made-up files throughout.
    @Test func awritingsDocumentsAndSourcesGoThroughTheRequestAndLandOnlyOnImport() async throws {
        let fixture = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundle = fixture.root.appendingPathComponent("bundle", isDirectory: true)
        func put(_ text: String, _ path: String) throws {
            let url = bundle.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try put("---\nid: noah-talk\ntitle: The Days of Noah\n---\n\nAs it was in the days of Noah.", "talks/noah.md")
        try put("# Outline\n\n1. The ark", "talks/noah/outline.md")
        try put("Flood narratives compared.", "talks/noah/research/flood.txt")
        try put("x", "talks/noah/research/.DS_Store")
        try put("Instructions.", "talks/noah/research/CLAUDE.md")
        try put("""
            {"writings": [{"file": "talks/noah.md",
              "documents": [{"file": "talks/noah/outline.md"}],
              "sources": [{"folder": "talks/noah/research"}]}]}
            """, "lamp-import.json")
        #expect(setxattr(bundle.appendingPathComponent("talks/noah/research/flood.txt").path, "com.example.lamp-test", "kept", 4, 0, 0) == 0)

        let response = try await handler(fixture).call(name: "import_writings", arguments: ["path": .string(bundle.path)])
        let answer = try #require(response.structuredContent?.objectValue)
        let rows = try #require(answer["report"]?.objectValue?["items"]?.arrayValue)
        #expect(rows.compactMap { $0.objectValue?["kind"]?.stringValue } == ["writing", "workspace"])
        #expect(rows.last?.objectValue?["action"]?.stringValue == "create")
        let requestID = try #require(answer["requestID"]?.stringValue)
        let request = try #require(LampWritingImportRequests.pending(inApplicationSupport: fixture.support).first)
        let carried = try #require(request.files.first?.workspace)
        #expect(carried.files.map(\.name) == ["outline.md", "research/flood.txt"])
        #expect(carried.skipped.count == 2)
        let staged = LampWritingImportRequests.folderURL(inApplicationSupport: fixture.support, id: requestID)
            .appendingPathComponent(try #require(carried.files.last?.stored))
        #expect(getxattr(staged.path, "com.example.lamp-test", nil, 0, 0, 0) == 4)

        // The agent's bundle goes; the review still has every file.
        try FileManager.default.removeItem(at: bundle)
        let libraryRoot = fixture.root.appendingPathComponent("Library", isDirectory: true)
        let trash = fixture.root.appendingPathComponent("Trash", isDirectory: true)
        let workspace = LampMacWritingImportWorkspace(libraryRootURL: libraryRoot, trash: { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        })
        let plan = try await LampWritingImport.plan(
            LampWritingImportRequests.importFiles(of: request, inApplicationSupport: fixture.support),
            in: fixture.library, workspace: workspace
        )
        #expect(plan.items.map(\.action) == [.create, .create])
        // Waiting for review, nothing is in the writing's workspace.
        let folder = LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: "noah-talk")
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let result = try await LampWritingImport.apply(
            plan, selecting: Set(plan.items.map(\.id)), to: LampMacWritingImportStore(library: fixture.library),
            workspace: workspace
        )
        #expect(try String(contentsOf: folder.appendingPathComponent("outline.md"), encoding: .utf8) == "# Outline\n\n1. The ark")
        #expect(try String(contentsOf: folder.appendingPathComponent("context/research/flood.txt"), encoding: .utf8) == "Flood narratives compared.")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("context/research/CLAUDE.md").path))
        try LampWritingImportRequests.decide(
            .init(requestID: requestID, result: result, libraryRoot: libraryRoot), inApplicationSupport: fixture.support
        )

        let reviewed = try await handler(fixture).call(name: "writing_import_status", arguments: ["request_id": .string(requestID)])
        let status = try #require(reviewed.structuredContent?.objectValue)
        #expect(status["imported"]?.arrayValue?.compactMap(\.stringValue) == ["bundle/talks/noah.md"])
        let writing = try #require(status["writings"]?.arrayValue?.first?.objectValue)
        #expect(writing["complete"]?.boolValue == true)
        let part = try #require(writing["workspace"]?.objectValue)
        #expect(part["state"]?.stringValue == "imported")
        #expect(part["documents"]?.objectValue?["added"]?.intValue == 1)
        #expect(part["sources"]?.objectValue?["sent"]?.intValue == 3)
        #expect(part["sources"]?.objectValue?["added"]?.intValue == 1)
        #expect(part["sources"]?.objectValue?["notAdded"]?.intValue == 2)
        let left = try #require(part["notInLamp"]?.arrayValue)
        #expect(left.compactMap { $0.objectValue?["state"]?.stringValue } == ["skipped", "skipped"])
        #expect(status["message"]?.stringValue?.contains("list_writings once it has been opened in Lamp") == true)
    }

    /// The status says, in its sentences, when a writing's documents and
    /// sources are not all in Lamp, and where each file's reason is.
    @Test func theStatusSaysWhenAWritingsFilesAreNotAllInLamp() {
        let outcome = LampWritingImportRequests.Outcome(
            requestID: "r", imported: ["b/noah.md"], refused: [], cancelled: false,
            items: [
                .init(kind: .writing, path: "b/noah.md", writingID: "noah", writingItemID: "b/noah.md",
                      title: "Noah", state: .imported, reason: "New in Lamp."),
                .init(kind: .workspace, path: "b/noah.md", writingID: "noah", writingItemID: "b/noah.md",
                      title: "Noah", state: .imported, reason: "Added 1 source.", workspace: [
                        .init(kind: .source, path: "b/a.pdf", name: "a.pdf", bytes: 3, state: .added, reason: nil),
                        .init(kind: .document, path: "b/outline.md", name: "outline.md", bytes: 3, state: .nameTaken, reason: "Held."),
                      ]),
            ]
        )
        let message = LampMCPToolHandler.reviewedMessage(outcome.writings)
        #expect(message.contains("In Lamp only in part, so not complete: Noah."))
        #expect(message.contains("Documents and sources not all in Lamp for: Noah."))
        #expect(message.contains("never replaces a file already in a writing\u{2019}s workspace"))
    }

    @Test func theUndoHistoryKeepsTheNewestTen() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-undo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        for index in 0..<12 {
            let undo = LampWritingImportUndo(
                id: "import-\(index)", importedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                writings: [.init(id: "w\(index)", title: "W", written: "{}", previous: nil, addedMedia: [])],
                decks: []
            )
            try LampWritingImportUndoHistory.record(undo, sourceName: "talks", inApplicationSupport: support)
        }
        let entries = LampWritingImportUndoHistory.entries(inApplicationSupport: support)
        #expect(entries.count == 10)
        #expect(entries.first?.id == "import-11")
        #expect(entries.last?.id == "import-2")
    }

    @Test func awritingImportIsRefusedWithoutTheSwitchInAReaderChatAndWhenNothingImports() async throws {
        let off = try await writingFixture(allowsWriting: true, allowsWritingStarts: false)
        defer { try? FileManager.default.removeItem(at: off.root) }
        let document: [String: Value] = ["documents": .array([.object([
            "path": .string("talks/watch.md"), "markdown": .string("# Watch\n\nBe ready."),
        ])])]
        await #expect(throws: LampMCPToolError.writingImportsNotAllowed) {
            try await handler(off).call(name: "import_writings", arguments: document)
        }
        // Checking needs no switch: it writes nothing.
        let planned = try await handler(off).call(name: "plan_writing_import", arguments: document)
        #expect(planned.structuredContent?.objectValue?["create"]?.intValue == 1)

        let on = try await writingFixture(allowsWriting: false, allowsWritingStarts: true)
        defer { try? FileManager.default.removeItem(at: on.root) }
        await #expect(throws: LampMCPToolError.writingImportNotHere) {
            try await handler(on, readerChatID: UUID()).call(name: "plan_writing_import", arguments: document)
        }
        let empty: [String: Value] = ["documents": .array([.object([
            "path": .string("talks/empty.md"), "markdown": .string("# Empty\n"),
        ])])]
        await #expect(throws: LampMCPToolError.self) {
            try await handler(on).call(name: "import_writings", arguments: empty)
        }
        #expect(LampWritingImportRequests.pending(inApplicationSupport: on.support).isEmpty)
        await #expect(throws: LampMCPToolError.invalidArgument("path", "Give the folder or file as an absolute path.")) {
            try await handler(on).call(name: "plan_writing_import", arguments: ["path": .string("bundle")])
        }
    }

    /// Letting apps add plans or change writings does not let an agent start
    /// one. Each switch answers for itself.
    @Test func theOtherSwitchesDoNotGrantStartingWritings() async throws {
        let fixture = try await writingFixture(allowsWriting: true, allowsReadingPlans: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: LampMCPToolError.writingStartsNotAllowed) {
            try await handler(fixture).call(name: "start_writing", arguments: ["title": .string("X")])
        }
    }
}
