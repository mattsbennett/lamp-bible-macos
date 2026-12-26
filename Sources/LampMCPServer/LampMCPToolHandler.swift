import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import MCP

public actor LampMCPToolHandler {
    private let library: LampAgentLibrary
    /// Where the library is, for the one tool that needs the path rather than
    /// the library's own API: drawing a deck checks its quotations against the
    /// installed translations. `LampAgentLibrary` does not publish its root,
    /// and this is not reason enough to make it.
    private let libraryRootURL: URL?
    /// Where the descriptor is, which carries the writing switch. Injected
    /// rather than looked up, so the check can be tested without reading the
    /// machine's own Application Support — an untestable permission check is
    /// one nobody can be sure of.
    private let applicationSupportURL: URL?
    private let policyURL: URL?
    /// The agent workspace this session serves, when it has one. Only the
    /// writing's own history is reachable, and only to read.
    private let workspaceURL: URL?
    /// The design session `render_design` draws with, made on its first
    /// call and kept, so later designs draw warm.
    private var designSession: LampDesignRenderer?
    /// Where `read_skill` finds the session's skills when it has no
    /// workspace: a reader chat's own folder.
    private let skillsURL: URL?
    /// The reader chat this session answers in, whose conversation a writing
    /// started from it takes along. Nil for any other session.
    private let readerChatID: UUID?
    /// Whose conversation in the reader chat this session serves, as Lamp
    /// started it. Nil for any other session.
    private let providerID: String?
    /// The token of the one turn of Lamp's this helper was started for,
    /// which every writing it asks Lamp to open bears, so that turn's end
    /// takes it and no other's. Nil for a helper started from a settings
    /// file, and for an app outside Lamp.
    private let turn: UUID?
    /// How many writings this helper has asked Lamp to open: the order of
    /// two asked in the same millisecond.
    private var opensAsked = 0
    private let encoder: JSONEncoder
    /// The policy as last read, kept because some tools have to ask about it
    /// rather than let the library enforce it.
    ///
    /// Starts at the default, where personal content is *not* included, so a
    /// session with no policy file to read denies it. Failing closed is the
    /// only safe direction for a permission: a missing answer must not read as
    /// yes.
    /// The policy as last read.
    ///
    /// Given at startup rather than left at the default, so it cannot
    /// disagree with the library it was handed: a session started without a
    /// policy file to re-read would otherwise deny personal content that the
    /// library itself permits. Still defaults to the policy where personal
    /// content is *not* included, because a missing answer must not read as
    /// yes.
    private var policy: LampAgentAccessPolicy

    /// Whether outside apps may change a writing, read from the descriptor at
    /// each call rather than held from startup: the setting can be turned off
    /// while an app is connected, and the next write should see that.
    private var allowsExternalWriting: Bool {
        guard let applicationSupportURL else { return false }
        return (try? LampAgentDescriptorStore.read(inApplicationSupport: applicationSupportURL))?
            .allowsExternalWriting ?? false
    }

    /// Whether outside apps may add a reading plan, read at each call for the
    /// same reason as the writing switch: it can be turned off while an app is
    /// connected, and the next call should see that.
    private var allowsExternalReadingPlans: Bool {
        guard let applicationSupportURL else { return false }
        return (try? LampAgentDescriptorStore.read(inApplicationSupport: applicationSupportURL))?
            .allowsExternalReadingPlans ?? false
    }

    /// Lamp's skills turned off in Settings, read at each call for the same
    /// reason as the switches: one turned off while an app is connected is
    /// refused on its next read.
    var skillsTurnedOff: Set<String> {
        guard let applicationSupportURL else { return [] }
        return Set((try? LampAgentDescriptorStore.read(inApplicationSupport: applicationSupportURL))?
            .skillsTurnedOff ?? [])
    }

    /// The prompts this session offers: none turned off, and in a session
    /// with skills of its own — a writing or a reader chat — only those it
    /// holds. A reader chat's study skill set to writings only is taken out
    /// of its folder, and its prompt would otherwise still hand the agent the
    /// whole skill.
    var offeredPromptNames: Set<String> {
        var names = Set(LampMCPPromptCatalog.prompts.map(\.name)).subtracting(skillsTurnedOff)
        if let root = skillsURL ?? workspaceURL {
            let held = [".claude/skills", ".agents/skills"].flatMap {
                (try? FileManager.default.contentsOfDirectory(
                    atPath: root.appendingPathComponent($0, isDirectory: true).path
                )) ?? []
            }
            names.formIntersection(held)
        }
        return names
    }

    /// Whether an agent may start a writing, read at each call for the same
    /// reason as the other switches.
    private var allowsWritingStarts: Bool {
        guard let applicationSupportURL else { return false }
        return (try? LampAgentDescriptorStore.read(inApplicationSupport: applicationSupportURL))?
            .allowsWritingStarts ?? false
    }

    public init(
        library: LampAgentLibrary,
        libraryRootURL: URL? = nil,
        applicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL(),
        policy: LampAgentAccessPolicy = LampAgentAccessPolicy(),
        policyURL: URL? = nil,
        workspaceURL: URL? = nil,
        skillsURL: URL? = nil,
        readerChatID: UUID? = nil,
        providerID: String? = nil,
        turn: UUID? = nil
    ) {
        self.library = library
        self.libraryRootURL = libraryRootURL
        self.applicationSupportURL = applicationSupportURL
        self.policy = policy
        self.policyURL = policyURL
        self.workspaceURL = workspaceURL
        self.skillsURL = skillsURL
        self.readerChatID = readerChatID
        self.providerID = providerID
        self.turn = turn
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
    }

    public func call(name: String, arguments: [String: Value]?) async throws -> CallTool.Result {
        try await refreshPolicy()
        let arguments = arguments ?? [:]
        switch name {
        case "list_modules":
            return try result(try await library.listModules(kinds: try kinds(arguments["kinds"])))

        case "read_skill":
            return try result(try readSkill(
                named: arguments["name"]?.stringValue,
                file: arguments["file"]?.stringValue
            ))

        case "search_library":
            let query = arguments["query"]?.stringValue ?? ""
            let key = arguments["strongs_key"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || key?.isEmpty == false else {
                throw LampMCPToolError.missingArgument("query or strongs_key")
            }
            return try result(try await library.searchLibrary(
                query: query,
                kinds: try kinds(arguments["kinds"]),
                moduleIDs: stringSet(arguments["module_ids"]),
                range: arguments["range"]?.stringValue,
                strongsKey: key,
                highlightColors: stringSet(arguments["highlight_colors"]),
                limit: arguments["limit"]?.intValue ?? 20
            ))

        case "read_passage":
            return try result(try await library.readPassage(
                reference: try requiredString("reference", in: arguments),
                translationIDs: strings(arguments["translation_ids"]),
                includeHeadings: arguments["include_headings"]?.boolValue ?? true,
                includeAnnotations: arguments["include_annotations"]?.boolValue ?? false
            ))

        case "read_commentary":
            return try result(try await library.readCommentary(
                reference: try requiredString("reference", in: arguments),
                moduleIDs: stringSet(arguments["module_ids"]),
                limit: arguments["limit"]?.intValue ?? 30,
                offset: arguments["offset"]?.intValue ?? 0
            ))

        case "search_dictionary":
            return try result(try await library.searchDictionary(
                query: try requiredString("query", in: arguments),
                moduleIDs: stringSet(arguments["module_ids"]),
                limit: arguments["limit"]?.intValue ?? 20
            ))

        case "lookup_dictionary_keys":
            return try result(try await library.lookupDictionaryKeys(
                try requiredStrings("keys", in: arguments),
                moduleIDs: stringSet(arguments["module_ids"])
            ))

        case "read_dictionary_article":
            return try result(try await library.readDictionaryArticle(
                moduleID: try requiredString("module_id", in: arguments),
                key: try requiredString("key", in: arguments),
                from: arguments["from"]?.stringValue.flatMap {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
                }
            ))

        case "analyze_strongs":
            return try result(try await library.analyzeStrongs(
                key: try requiredString("key", in: arguments),
                translationIDs: strings(arguments["translation_ids"]),
                range: arguments["range"]?.stringValue
            ))

        case "list_reading_plans":
            return try result(try await library.listReadingPlans())

        case "read_plan_day":
            return try result(try await library.readPlanDay(
                moduleID: try requiredString("module_id", in: arguments),
                day: try requiredInt("day", in: arguments)
            ))

        case "draft_reading_plan":
            return try result(try await library.draftReadingPlan(
                try readingPlanRequest(arguments)
            ))

        case "add_reading_plan":
            return try await addReadingPlan(arguments)

        case "start_writing":
            return try startWriting(arguments)

        case "open_writing":
            return try await openWriting(arguments)

        case "plan_writing_import":
            let files = try writingImportFiles(arguments)
            return try result(try await planWritingImport(files.files).report)

        case "import_writings":
            try refuseInAReaderChat()
            return try await importWritings(arguments)

        case "writing_import_status":
            return try writingImportStatus(arguments)

        case "list_books":
            return try result(try await library.listBooks())

        case "list_book_sections":
            return try result(try await library.listBookSections(
                moduleID: try requiredString("module_id", in: arguments)
            ))

        case "read_book_section":
            return try result(try await library.readBookSection(
                moduleID: try requiredString("module_id", in: arguments),
                sectionID: try requiredString("section_id", in: arguments)
            ))

        case "read_devotional":
            return try result(try await library.readDevotional(
                moduleID: try requiredString("module_id", in: arguments),
                devotionalID: try requiredString("devotional_id", in: arguments)
            ))

        case "list_quiz_modules":
            return try result(try await library.listQuizModules(
                planID: arguments["plan_id"]?.stringValue
            ))

        case "read_quiz_questions":
            return try result(try await library.readQuizQuestions(
                moduleID: try requiredString("module_id", in: arguments),
                day: try requiredInt("day", in: arguments),
                reference: arguments["reference"]?.stringValue,
                ageGroup: arguments["age_group"]?.stringValue
            ))

        case "read_study_material":
            return try result(try await library.readStudyMaterial(
                reference: try requiredString("reference", in: arguments),
                translationID: try requiredString("translation_id", in: arguments)
            ))

        case "writing_changes":
            return try result(try writingChanges(arguments))

        case "validate_deck":
            // In a writing's workspace, the deck stands there, and its
            // files are looked for beside it.
            return try result(LampDeckTools.validate(
                deckJSON: try deckJSON(arguments), workspace: workspaceURL, folder: deckFolder(arguments)
            ))

        case "build_deck":
            // Charts are worked out through the agent library, not the plain
            // one: it reads only translations the access policy permits, and
            // withholds the rest with their values intact. The plain
            // `LampLibrary.workingOutCharts` would have counted a translation
            // `list_modules` never showed this caller.
            let built = try await LampDeckTools.build(
                deckJSON: try deckJSON(arguments),
                manuscript: arguments["manuscript"]?.stringValue,
                charts: LampAgentDeckLibrary.charts(from: library)
            )
            // The deck itself goes back as text beside the report, since a
            // caller with no folder cannot read it off disk afterwards.
            return CallTool.Result(
                content: [
                    .text(String(decoding: built.reportJSON, as: UTF8.self)),
                    .text(String(decoding: built.deckJSON, as: UTF8.self)),
                ],
                structuredContent: Value?.some(
                    try structuredContent(from: built.reportJSON)
                ),
                isError: !built.resolved
            )

        case "render_deck":
            return try await renderDeck(arguments)

        case "survey_backdrop":
            guard let slide = arguments["slide"]?.intValue else { throw LampMCPToolError.missingArgument("slide") }
            let json = try deckJSON(arguments)
            let library = libraryRootURL, workspace = workspaceURL
            return try result(try await LampDeckTools.surveyBackdrop(
                deckJSON: json, slideNumber: slide, libraryRoot: library, workspace: workspace,
                folder: deckFolder(arguments)
            ))

        case "render_animation":
            return try await renderAnimation(arguments)

        case "render_design":
            return try await renderDesign(arguments)

        case "prepare_video":
            return try await prepareVideo(arguments)

        case "find_place":
            guard let names = strings(arguments["names"]), !names.isEmpty else {
                throw LampMCPToolError.missingArgument("names")
            }
            return try result(LampDeckTools.findPlaces(names))

        case "list_writings":
            try requirePersonalContent()
            return try result(LampWritingWorkspace.listed(
                libraryRootURL: try writingLibraryRoot()
            ))

        case "read_writing":
            try requirePersonalContent()
            return try result(try readWriting(arguments))

        case "list_chats":
            try requirePersonalContent()
            return try result(ChatList(chats: LampAgentChatHistory.list(
                libraryRootURL: try writingLibraryRoot(),
                thisReaderChat: readerChatID,
                thisWorkspace: workspaceURL,
                kind: arguments["kind"]?.stringValue,
                limit: arguments["limit"]?.intValue ?? 30
            )))

        case "read_chat":
            try requirePersonalContent()
            let chatID = try requiredString("chat_id", in: arguments)
            do {
                return try result(try LampAgentChatHistory.read(
                    chatID: chatID,
                    provider: arguments["provider"]?.stringValue,
                    libraryRootURL: try writingLibraryRoot(),
                    offset: arguments["offset"]?.intValue,
                    limit: arguments["limit"]?.intValue ?? 30
                ))
            } catch LampAgentChatHistory.Failure.unknownChat {
                throw LampMCPToolError.invalidArgument("chat_id", "no chat \(chatID); see list_chats")
            } catch LampAgentChatHistory.Failure.noSuchProvider(let provider) {
                throw LampMCPToolError.invalidArgument("provider", "\(chatID) has no conversation with \(provider)")
            }

        case "write_writing_draft":
            try refuseInAReaderChat()
            return try await writeWritingDraft(arguments)

        default:
            throw LampMCPToolError.unknownTool(name)
        }
    }

    /// A deck's JSON from the arguments: its text, as `deck`, for an app
    /// with no folder to put a file in; or, in a session opened on a
    /// writing's workspace, its file there, as `path` (record 0102), since a
    /// deck of a hundred kilobytes is too much to paste into a call. The file
    /// is read only from inside the workspace, never through a link or from
    /// a file with a second name.
    private func deckJSON(_ arguments: [String: Value]) throws -> Data {
        switch (arguments["deck"]?.stringValue, arguments["path"]?.stringValue) {
        case let (text?, nil):
            return Data(text.utf8)
        case let (nil, path?):
            guard let workspaceURL else { throw LampMCPToolError.deckPathNeedsWorkspace }
            do {
                return try LampDeckTools.deckFile(path, in: workspaceURL)
            } catch let refusal as LampDeckTools.DeckFileRefusal {
                throw LampMCPToolError.invalidArgument("path", refusal.localizedDescription)
            }
        case (_?, _?):
            throw LampMCPToolError.invalidArgument("path", "Pass the deck as its text in ‘deck’ or as its file in ‘path’, not both.")
        case (nil, nil):
            throw LampMCPToolError.noDeck
        }
    }

    /// The folder in the workspace the deck stands in, whose files are found
    /// beside it: its file's, given as `path`, or the workspace's top for a
    /// deck given as its text. Read once `deckJSON` has taken the arguments,
    /// and as it reads them: a `deck` that is no text, `null` say, isn't one.
    private func deckFolder(_ arguments: [String: Value]) -> String {
        guard arguments["deck"]?.stringValue == nil, let path = arguments["path"]?.stringValue else { return "" }
        return LampWorkspaceFiles.folder(ofDeckAt: path)
    }

    /// Draws the slides and sends the pictures back with the report.
    ///
    /// Each image is its own content item, titled, because a client shows them
    /// in order and the reader needs to know which slide they are looking at.
    private func renderDeck(_ arguments: [String: Value]) async throws -> CallTool.Result {
        let slides = strings(arguments["slides"])?.compactMap(Int.init)
        let rendered = try await LampDeckTools.render(
            deckJSON: try deckJSON(arguments),
            manuscript: arguments["manuscript"]?.stringValue,
            libraryRoot: libraryRootURL,
            // Quotations are read as `read_passage` reads them.
            scripture: library,
            slideNumbers: slides?.isEmpty == true ? nil : slides,
            width: Double(arguments["width"]?.intValue ?? 1_600),
            workspace: workspaceURL,
            folder: deckFolder(arguments),
            plain: arguments["plain"]?.boolValue ?? false,
            // Asked for only where a design is checked (core record 0130).
            designSession: { [self] in try await self.designRenderer() }
        )
        var content: [Tool.Content] = [
            .text(String(decoding: rendered.reportJSON, as: UTF8.self)),
        ]
        if !rendered.unreadable.isEmpty {
            content.append(.text("These slides were drawn but their pictures could not be read back: "
                    + rendered.unreadable.map(String.init).joined(separator: ", ")
                    + "."))
        }
        for image in rendered.images {
            content.append(.text("Slide \(image.slideNumber): \(image.title)"))
            content.append(.image(image.pngData, mimeType: "image/png"))
        }
        return CallTool.Result(
            content: content,
            structuredContent: Value?.some(
                try structuredContent(from: rendered.reportJSON)
            ),
            isError: false
        )
    }

    /// Draws a design page as a slide's background, writes its still beside
    /// the page, and returns its frames and what to paste into the deck
    /// (record 0115), through `LampDesignTool`, as `--render-design` does.
    private func renderDesign(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard let workspaceURL else { throw LampMCPToolError.animationNeedsWorkspace }
        let page = try requiredString("page", in: arguments)
        let source: LampDesignTool.Source
        switch (arguments["deck"]?.stringValue, arguments["theme"]) {
        case let (deck?, nil):
            // A slide given is a whole number, or refused; only one not
            // given draws the deck's own theme (Codex, round 3 on item 6).
            var slide: Int?
            switch arguments["slide"] {
            case nil, .null?: slide = nil
            case .int(let number)?: slide = number
            case .double(let number)? where number.rounded() == number && abs(number) < 1e15: slide = Int(number)
            default:
                throw LampMCPToolError.invalidArgument("slide", "A slide is its number in the deck, a whole number from 1.")
            }
            source = .deck(path: deck, slide: slide)
        case let (nil, theme?):
            guard arguments["slide"] == nil else {
                throw LampMCPToolError.invalidArgument("slide", "A slide is chosen from a deck; give deck with it, or no slide.")
            }
            guard case .object = theme else {
                throw LampMCPToolError.invalidArgument("theme", "Give the theme as an object, as a deck writes one.")
            }
            source = .theme(try LampDesignTool.theme(fromJSON: try JSONEncoder().encode(theme)))
        case (_?, _?):
            throw LampMCPToolError.invalidArgument("theme", "Give a deck or a theme to draw in, not both.")
        case (nil, nil):
            throw LampMCPToolError.invalidArgument("deck", "Give a deck, the deck file in the workspace, or a theme to draw in.")
        }
        var settings: [String: LampDesignRenderer.Value] = [:]
        if let given = arguments["settings"] {
            guard case .object(let fields) = given else {
                throw LampMCPToolError.invalidArgument("settings", "Give settings as an object of names and values.")
            }
            for (name, value) in fields {
                switch value {
                case .bool(let flag): settings[name] = .bool(flag)
                case .int(let number): settings[name] = .number(Double(number))
                case .double(let number): settings[name] = .number(number)
                // A data URL too arrives as the text it was, and is held to
                // the same bounds as any text (`LampDesignTool`).
                case .string(let text): settings[name] = .text(text)
                default:
                    throw LampMCPToolError.invalidArgument("settings", "‘\(name.prefix(40))’ is to be true or false, a number or text.")
                }
            }
        }
        let session = try await designRenderer()
        let request = LampDesignTool.Request(page: page, source: source, settings: settings)
        let drawn = try await LampDesignTool.render(request, in: workspaceURL, session: session)
        return CallTool.Result(content: [
            .text(String(decoding: drawn.json, as: UTF8.self)),
            .image(drawn.sample, mimeType: "image/jpeg"),
        ], structuredContent: Value?.some(try structuredContent(from: drawn.json)), isError: false)
    }

    /// The design renderer, one for the helper's life, so a second design
    /// draws warm: `render_design`'s, and `render_deck`'s for its stale note.
    private func designRenderer() async throws -> LampDesignRenderer {
        guard let three = LampAnimationRuntime.threeFolderURL else { throw LampMCPToolError.noAnimationRuntime }
        if let designSession { return designSession }
        let made = await MainActor.run { LampDesignRenderer(three: three) }
        // Another call may have stored one while this one hopped to the
        // main actor: that one is used, so there is one session (Codex,
        // round 5 on item 6).
        if let designSession { return designSession }
        designSession = made
        return made
    }

    /// Draws an agent's animation page to a looping video and its still,
    /// beside the page in this session's workspace, and sends back frames
    /// from across the loop to look at.
    ///
    /// Only a session opened on a workspace: what is written lands in the
    /// folder the agent already writes its deck in, and nowhere else.
    private func renderAnimation(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard let workspaceURL else { throw LampMCPToolError.animationNeedsWorkspace }
        let page = try requiredString("page", in: arguments)
        let folder = workspaceURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolved = folder.appendingPathComponent(page).standardizedFileURL.resolvingSymlinksInPath()
        guard LampPresentationDeckValidator.isSafeAssetPath(page),
              ["html", "htm"].contains((page as NSString).pathExtension.lowercased()),
              resolved.path.hasPrefix(folder.path + "/")
        else {
            throw LampMCPToolError.invalidArgument(
                "page", "an .html page inside the workspace, such as Assets/scene.html"
            )
        }
        guard let three = LampAnimationRuntime.threeFolderURL else { throw LampMCPToolError.noAnimationRuntime }
        // The page by its own name, unresolved, in its folder: the renderer
        // opens it through the folder held open, so a page that is a link is
        // refused there (record 0114; Codex, round 1 on item 6).
        let pageURL = resolved.deletingLastPathComponent().appendingPathComponent((page as NSString).lastPathComponent)
        let base = pageURL.deletingPathExtension()
        let relativeTo = { (url: URL) in String(url.path.dropFirst(folder.path.count + 1)) }
        // The page's folder reached from the workspace, following no link
        // (record 0114).
        let within = { (options: LampAnimationRenderer.Options) -> LampAnimationRenderer.Options in
            var options = options
            options.workspace = (workspaceURL, (page as NSString).deletingLastPathComponent)
            return options
        }
        if arguments["still"]?.boolValue == true {
            // One frame, as a still alone, and no video (record 0072).
            let at = arguments["at"].flatMap { value -> Double? in
                if case .double(let seconds) = value { return seconds }
                return value.intValue.map(Double.init)
            } ?? 0
            let drawn = try await LampAnimationRenderer.renderStill(
                page: pageURL, three: three, stillURL: base.appendingPathExtension("jpg"), at: at,
                options: within(.init(
                    width: arguments["width"]?.intValue ?? 1_920,
                    height: arguments["height"]?.intValue ?? 1_080,
                    duration: arguments["duration"]?.intValue.map(Double.init),
                    fingerprintsNames: true
                ))
            )
            let report: [String: Value] = [
                "still": .string(relativeTo(drawn.stillURL)),
                "at": .double(drawn.at),
                "seconds": .double(drawn.duration),
                "drewWith": drawn.drewWith.map(Value.string) ?? .null,
                "use": .string(
                    "On an image block: \"assetPath\": \"\(relativeTo(drawn.stillURL))\". The name changes whenever "
                        + "the picture does: write it into the deck again after each render. Look at it before using it."
                ),
            ]
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return CallTool.Result(content: [
                .text(String(decoding: try encoder.encode(report), as: UTF8.self)),
                .image(drawn.sample, mimeType: "image/jpeg"),
            ], structuredContent: .object(report), isError: false)
        }
        let rendered = try await LampAnimationRenderer.render(
            page: pageURL,
            three: three,
            videoURL: base.appendingPathExtension("mp4"),
            stillURL: base.appendingPathExtension("jpg"),
            options: within(.init(
                width: arguments["width"]?.intValue ?? 1_920,
                height: arguments["height"]?.intValue ?? 1_080,
                framesPerSecond: arguments["fps"]?.intValue ?? 30,
                duration: arguments["duration"]?.intValue.map(Double.init),
                fingerprintsNames: true
            ))
        )
        let relative = relativeTo
        let range = Self.videoRangeValue(rendered.videoRange)
        let report: [String: Value] = [
            "videoRange": range.value,
            "video": .string(relative(rendered.videoURL)),
            "still": .string(relative(rendered.stillURL)),
            "seconds": .double(rendered.duration),
            "frames": .int(rendered.frameCount),
            "bytes": .int(Int(rendered.videoBytes)),
            // Which drew it: a WebGPU page falls back to WebGL on a Mac
            // without WebGPU, and may look a little different there.
            "drewWith": rendered.drewWith.map(Value.string) ?? .null,
            "use": .string(
                "On an image block: \"assetPath\": \"\(relative(rendered.stillURL))\", "
                    + "\"video\": \"\(relative(rendered.videoURL))\"\(range.use). These names change whenever the animation does: write them "
                    + "into the deck again after each render. Look at the frames before using it."
            ),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var content: [Tool.Content] = [
            .text(String(decoding: try encoder.encode(report), as: UTF8.self)),
        ]
        for sample in rendered.samples {
            content.append(.text(String(format: "At %.1f s", sample.seconds)))
            content.append(.image(sample.jpeg, mimeType: "image/jpeg"))
        }
        return CallTool.Result(content: content, structuredContent: .object(report), isError: false)
    }

    /// A measured range as a tool reports it, and the words that put it on
    /// the image block beside its video (record 0072); null and nothing
    /// where no frame could be read.
    static func videoRangeValue(_ range: LampPresentationVideoRange?) -> (value: Value, use: String) {
        guard let range, let low = range.low, let high = range.high, let bytes = range.bytes else { return (.null, "") }
        let text = "{ \"low\": \(low), \"high\": \(high), \"bytes\": \(bytes) }"
        return (
            .object(["low": .double(low), "high": .double(high), "bytes": .int(Int(bytes))]),
            ", \"videoRange\": \(text)"
        )
    }

    /// A reader chat is read-only but for starting a writing the reader asks
    /// for (`ReaderChatContext`). Refused here, where every provider's
    /// reader chat reaches, rather than left to each one's tool list:
    /// Claude's allowed every Lamp tool, and Codex's are approved.
    private func refuseInAReaderChat() throws {
        if readerChatID != nil { throw LampMCPToolError.readerChatCannotChangeWritings }
    }

    /// A video the agent made, brought in as a deck can carry it.
    private func prepareVideo(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard let workspaceURL else { throw LampMCPToolError.animationNeedsWorkspace }
        // A video, or a folder of numbered frames with their rate: one.
        let source: LampVideoPreparation.Source
        switch (arguments["video"]?.stringValue, arguments["frames"]?.stringValue) {
        case (let video?, nil):
            source = .video(video)
        case (nil, let folder?):
            let fps = arguments["fps"].flatMap { value -> Double? in
                if case .double(let rate) = value { return rate }
                return value.intValue.map(Double.init)
            }
            guard let fps else { throw LampMCPToolError.missingArgument("fps") }
            source = .frames(folder: folder, framesPerSecond: fps)
        default:
            throw LampMCPToolError.invalidArgument("video", "either video, a video file, or frames, a folder of numbered frames with fps, not both")
        }
        let purpose: LampVideoPreparation.Purpose
        switch arguments["as"]?.stringValue ?? "loop" {
        case "loop": purpose = .loop
        case "clip": purpose = .clip
        default: throw LampMCPToolError.invalidArgument("as", "loop or clip")
        }
        let stillAt = arguments["still_at"].flatMap { value -> Double? in
            if case .double(let seconds) = value { return seconds }
            return value.intValue.map(Double.init)
        }
        let prepared = try await LampVideoPreparation.prepare(from: source, in: workspaceURL, as: purpose, stillAt: stillAt)
        let fromFrames = if case .frames = source { true } else { false }
        // Named as the deck names them, inside the workspace's Assets.
        let video = "\(LampVideoPreparation.assetsFolder)/\(prepared.videoURL.lastPathComponent)"
        let still = "\(LampVideoPreparation.assetsFolder)/\(prepared.stillURL.lastPathComponent)"
        var report: [String: Value] = [
            "video": .string(video),
            "still": .string(still),
            "seconds": .double(prepared.seconds),
            "width": .int(prepared.width),
            "height": .int(prepared.height),
            "bytes": .int(Int(prepared.bytes)),
            "reducedTo1080p": .bool(prepared.reduced),
            "videoRange": Self.videoRangeValue(prepared.videoRange).value,
            "use": .string(
                (purpose == .loop
                    ? "On an image block: \"assetPath\": \"\(still)\", \"video\": \"\(video)\"\(Self.videoRangeValue(prepared.videoRange).use)."
                    : "On an image block: \"assetPath\": \"\(still)\", \"clip\": { \"source\": \"\(video)\" }\(Self.videoRangeValue(prepared.videoRange).use).")
                    + " These names change whenever the video does: write them into the deck again after each prepare."
                    + " Look at the frames before using it."
            ),
        ]
        report["stillAt"] = .double(Self.seconds(prepared.stillAt))
        // Sound: what came in, what was kept, and anything to know about it.
        var sound: [String: Value] = ["inSource": .bool(prepared.sourceHasSound), "kept": .bool(prepared.keptSound)]
        if purpose == .clip, fromFrames {
            sound["note"] = .string("Frames carry no sound, so this clip is silent. For sound, make a video with the frames and the sound (AAC in the MP4), and prepare that.")
        } else if purpose == .clip, !prepared.sourceHasSound {
            sound["note"] = .string("This clip has no sound. If it should, put the sound in the video (AAC in the MP4) and prepare it again.")
        } else if purpose == .loop, prepared.sourceHasSound {
            sound["note"] = .string("A loop plays silently behind a slide, so its sound was left out. Prepare it as a clip to keep the sound.")
        }
        report["sound"] = .object(sound)
        if !prepared.earlierCopies.isEmpty {
            report["earlierCopies"] = .array(prepared.earlierCopies.map { .string("\(LampVideoPreparation.assetsFolder)/\($0)") })
            report["earlierCopiesNote"] = .string(
                "Files in Assets named as this video's are, from an earlier prepare of it or of another video "
                    + "with the same name. Lamp leaves them, since a deck may name them; delete those that came "
                    + "from this video and that no deck names."
            )
        }
        if prepared.flattenedTransparency {
            report["transparency"] = .string(
                "The video was see-through, which a slide's video cannot be, so it was laid on black. "
                    + "To have it over something else, make it over that."
            )
        }
        // Which time each picture below is, in the order they come, so the
        // pictures can be told apart without their captions.
        var frames: [Value] = prepared.samples.enumerated().map { index, sample in
            // A clip's frames end with the one it holds when it ends.
            purpose == .clip && index == prepared.samples.count - 1 && prepared.samples.count > 4
                ? .object(["at": .double(Self.seconds(sample.seconds)), "is": .string("the last frame, held when the clip ends")])
                : .object(["at": .double(Self.seconds(sample.seconds))])
        }
        if let seam = prepared.seam {
            frames.append(.object(["at": .double(Self.seconds(seam.lastAt)), "is": .string("the last frame")]))
            let closes = seam.difference <= LampVideoPreparation.seamThreshold
            let note: String
            if seam.repeatsFirst {
                note = "The last frame is the first again, so the loop shows that picture twice running: a stutter. "
                    + "End one frame before the start: the frame after the last should be the first, not a copy of it."
            } else if closes {
                note = "The last frame is close to the first, so the loop runs on without a jump."
            } else {
                note = "The last frame is far from the first, so the loop jumps each time it starts again. "
                    + "Make the end lead back into the beginning."
            }
            report["loopSeam"] = .object([
                "difference": .double((seam.difference * 10_000).rounded() / 10_000),
                "scale": .string("The mean difference of the first and last frames' colours: 0 the same picture, "
                    + "1 opposite ones. Up to \(LampVideoPreparation.seamThreshold) reads as closing."),
                "closes": .bool(closes && !seam.repeatsFirst),
                "repeatsFirstFrame": .bool(seam.repeatsFirst),
                "note": .string(note),
            ])
        }
        report["frames"] = .array(frames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var content: [Tool.Content] = [
            .text(String(decoding: try encoder.encode(report), as: UTF8.self)),
        ]
        for sample in prepared.samples {
            content.append(.text(String(format: "At %.1f s", sample.seconds)))
            content.append(.image(sample.jpeg, mimeType: "image/jpeg"))
        }
        if let seam = prepared.seam {
            content.append(.text(String(format: "The last frame, at %.2f s, which the first follows", seam.lastAt)))
            content.append(.image(seam.lastFrame, mimeType: "image/jpeg"))
        }
        return CallTool.Result(content: content, structuredContent: .object(report), isError: false)
    }

    /// Seconds to two places, as a report gives a time.
    private static func seconds(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    /// Replaces a writing's draft, if the writer has not moved it underneath.
    ///
    /// The switch is checked here rather than by hiding the tool, so an app
    /// that was told about the tool can tell its user which setting to change.
    private func writeWritingDraft(_ arguments: [String: Value]) async throws -> CallTool.Result {
        try requirePersonalContent()
        guard allowsExternalWriting else { throw LampMCPToolError.writingNotAllowed }
        let root = try writingLibraryRoot()
        let writingID = try requiredString("writing_id", in: arguments)
        let draft = try requiredString("draft", in: arguments)
        let basedOn = try requiredString("based_on", in: arguments)

        // Check the entire body in My Writing or its editable module.
        // Only a workspace-only draft has no library revision. A refused
        // read must stop the write too.
        let libraryRevision = try await library.heldWritingRevision(writingID)
        let isDeleted = libraryRevision == nil ? try await library.isWritingDeleted(writingID) : false
        if isDeleted, try await library.isInstalledWriting(writingID) {
            throw LampWritingWrite.WriteError.writingOnlyInstalled
        }

        let note = try LampWritingWrite.writeDraft(
            libraryRootURL: root,
            applicationSupportURL: applicationSupportURL,
            writingID: writingID,
            draft: draft,
            basedOn: basedOn,
            libraryRevision: libraryRevision,
            isDeleted: isDeleted
        )
        return try result(WritingWriteOutcome(
            writingID: writingID,
            saved: true,
            draftFingerprint: note.draftFingerprint,
            // Said plainly, because it has not been imported yet and a reply
            // that implied otherwise would be the one thing worth getting
            // right here.
            message: """
            Saved to the writing's draft. Lamp will bring it in when you next \
            open this writing's agent workspace.
            """
        ))
    }

    /// A plan as it was asked for, from a tool's arguments.
    ///
    /// Core turns these words into a plan: the passages as people write them,
    /// the start date as year-month-day, the rest days by name. Nothing is
    /// worked out here.
    private func readingPlanRequest(
        _ arguments: [String: Value]
    ) throws -> LampAgentReadingPlanRequest {
        LampAgentReadingPlanRequest(
            name: try requiredString("name", in: arguments),
            description: arguments["description"]?.stringValue,
            tracks: try readingPlanTracks(arguments),
            readingDays: arguments["reading_days"]?.intValue,
            startDate: arguments["start_date"]?.stringValue,
            restDays: strings(arguments["rest_days"])
        )
    }

    private func readingPlanTracks(
        _ arguments: [String: Value]
    ) throws -> [LampAgentReadingPlanRequest.Track] {
        guard let values = arguments["tracks"]?.arrayValue, !values.isEmpty else {
            throw LampMCPToolError.missingArgument("tracks")
        }
        return try values.map { value in
            guard let track = value.objectValue else {
                throw LampMCPToolError.invalidArgument(
                    "tracks", "Each track is an object with a `passages` list."
                )
            }
            guard let passages = strings(track["passages"]), !passages.isEmpty else {
                throw LampMCPToolError.invalidArgument(
                    "tracks", "Each track needs at least one passage to read."
                )
            }
            return .init(
                passages: passages,
                chaptersPerDay: track["chapters_per_day"]?.intValue
            )
        }
    }

    /// Writes a plan down for Lamp to add, and says that this is what happened.
    ///
    /// Laid out here first, so a request Lamp could not lay out is refused now
    /// — while the caller is still there to be told which passage or length
    /// was the trouble — rather than left to fail later with nobody to tell.
    ///
    /// Lamp does the installing, because Lamp has the library open and this is
    /// another process. Handing over what was asked for, rather than adding
    /// the module here, means there is never a moment when two processes are
    /// writing one library.
    private func addReadingPlan(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard allowsExternalReadingPlans else {
            throw LampMCPToolError.readingPlansNotAllowed
        }
        guard let applicationSupportURL else { throw LampMCPToolError.nowhereToLeaveAPlan }
        var request = try readingPlanRequest(arguments)
        // Filled in rather than left to mean "today": Lamp may install this
        // hours later, and a plan asked for today has to start today. This is
        // also what makes the preview below the plan that gets installed.
        if request.startDate == nil {
            request.startDate = LampReadingPlanForm.dateText(Date())
        }
        let plan = try await library.draftReadingPlan(request)
        let id = "plan-" + UUID().uuidString.lowercased()
        try LampReadingPlanAdditions.write(
            .init(id: id, request: request),
            inApplicationSupport: applicationSupportURL
        )
        return try result(ReadingPlanAddition(
            planID: id,
            queued: true,
            plan: plan,
            message: """
            Written down for Lamp to add. Lamp lays it out on these dates, \
            installs it and includes it in Today the next time it reads its \
            library — on opening a plans view if Lamp is running, otherwise \
            when it is next opened. It is not in the library yet, so it will \
            not appear in list_reading_plans until then.
            """
        ))
    }

    /// The files a writing import names: a folder or file on this Mac, or
    /// documents passed in. A reader chat has no files, and is the read-only
    /// surface, so it is refused.
    private func writingImportFiles(
        _ arguments: [String: Value]
    ) throws -> (files: [LampWritingImportFile], sourceName: String) {
        guard readerChatID == nil else { throw LampMCPToolError.writingImportNotHere }
        if let path = arguments["path"]?.stringValue {
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                throw LampMCPToolError.invalidArgument("path", "Give the folder or file as an absolute path.")
            }
            let url = URL(fileURLWithPath: expanded)
            return (try LampWritingImport.files(at: url), url.lastPathComponent)
        }
        guard case .array(let documents)? = arguments["documents"], !documents.isEmpty else {
            throw LampMCPToolError.missingArgument("path")
        }
        let files = try documents.map { document -> LampWritingImportFile in
            guard case .object(let fields) = document,
                  let path = fields["path"]?.stringValue,
                  let markdown = fields["markdown"]?.stringValue else {
                throw LampMCPToolError.invalidArgument(
                    "documents", "Each document needs a path and its markdown."
                )
            }
            return LampWritingImportFile(path: path, markdown: markdown)
        }
        return (files, files.count == 1 ? (files[0].path as NSString).lastPathComponent : "\(files.count) documents")
    }

    /// A writing import's dry run, a writing's workspace read as it stands
    /// where there is a library to read it in.
    private func planWritingImport(_ files: [LampWritingImportFile]) async throws -> LampWritingImportPlan {
        if let libraryRootURL {
            return try await library.planWritingImport(
                files, workspace: LampMacWritingImportWorkspacePlanner(libraryRootURL: libraryRootURL)
            )
        }
        return try await library.planWritingImport(files, workspace: LampWritingImportNoWorkspace())
    }

    /// Writes an import down for Lamp to show for review, and says that this
    /// is what happened. Planned here first, so a request with nothing Lamp
    /// could import is refused while the agent is there to fix it.
    private func importWritings(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard allowsWritingStarts else { throw LampMCPToolError.writingImportsNotAllowed }
        guard let applicationSupportURL else { throw LampMCPToolError.nowhereToLeaveAPlan }
        let (files, sourceName) = try writingImportFiles(arguments)
        let plan = try await planWritingImport(files)
        guard plan.items.contains(where: { $0.action != .rejected }) else {
            throw LampMCPToolError.invalidArgument(
                "path", "No file here can be imported; plan_writing_import says why for each."
            )
        }
        let note = arguments["note"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = try LampWritingImportRequests.write(
            sourceName: sourceName,
            files: files,
            note: note?.isEmpty == false ? note : nil,
            inApplicationSupport: applicationSupportURL
        )
        return try result(WritingImportQueued(
            requestID: request.id,
            queued: true,
            report: plan.report,
            message: """
            Written down for Lamp. Nothing is in the library yet: Lamp shows \
            these files in its review sheet the next time it comes to the \
            front or is opened, and imports only the writings the person \
            ticks there. Tell them it is waiting for their review in Lamp. \
            writing_import_status, given this requestID as request_id, says \
            what they chose.
            """
        ))
    }

    private func writingImportStatus(_ arguments: [String: Value]) throws -> CallTool.Result {
        guard let applicationSupportURL else { throw LampMCPToolError.nowhereToLeaveAPlan }
        let id = try requiredString("request_id", in: arguments)
        switch LampWritingImportRequests.status(id: id, inApplicationSupport: applicationSupportURL) {
        case .waiting:
            return try result(WritingImportStatus(
                requestID: id, state: "waiting", imported: [], refused: [],
                message: "Waiting for the person to review it in Lamp."
            ))
        case .decided(let outcome):
            let writings = outcome.items == nil ? nil : outcome.writings
            return try result(WritingImportStatus(
                requestID: id,
                state: outcome.cancelled ? "cancelled" : "reviewed",
                imported: outcome.imported,
                refused: outcome.refused,
                failed: outcome.failed ?? [:],
                writings: writings,
                problems: outcome.problems,
                message: outcome.cancelled
                    ? "The person cancelled the review; nothing was imported."
                    : writings.map(Self.reviewedMessage)
                        ?? "Reviewed. The writings from the files in `imported` are in the library; any file not listed was left out by the person or could not be imported."
            ))
        case .unknown:
            throw LampMCPToolError.invalidArgument("request_id", "Lamp has no writing import with that id.")
        }
    }

    /// A reviewed import in a few sentences: how many writings arrived
    /// whole, which arrived in part and which not at all, and how to bring
    /// a deck in that did not come. The parts are in `writings`.
    static func reviewedMessage(_ writings: [LampWritingImportRequests.WritingParts]) -> String {
        func titles(_ chosen: [LampWritingImportRequests.WritingParts]) -> String {
            let names = chosen.prefix(5).map(\.title)
            return names.joined(separator: "; ") + (chosen.count > 5 ? "; and \(chosen.count - 5) more" : "")
        }
        let complete = writings.filter(\.complete)
        let partial = writings.filter(\.isPartial)
        let missing = writings.filter { !$0.complete && !$0.isPartial }
        var lines = ["Reviewed. In Lamp with every part: \(complete.count) of \(writings.count) writing\(writings.count == 1 ? "" : "s")."]
        if !partial.isEmpty {
            lines.append("In Lamp only in part, so not complete: \(titles(partial)).")
        }
        if !missing.isEmpty {
            lines.append("Not imported: \(titles(missing)).")
        }
        lines.append("Each writing in `writings` gives each part's state and Lamp's reason; report them part by part, never a writing as imported when a part of it is not.")
        if writings.contains(where: \.deckComesInAgain) {
            lines.append("To bring in a deck that failed or was refused, import the same folder again: its writing reads as unchanged, and a deck Lamp does not have yet is ticked.")
        }
        if writings.contains(where: { $0.deck?.state == .rejected }) {
            lines.append("A rejected deck needs its file fixed first, as its reason says.")
        }
        let short = writings.filter { $0.workspace.map { !$0.complete } ?? false }
        if !short.isEmpty {
            lines.append("Documents and sources not all in Lamp for: \(titles(short)). `workspace.notInLamp` lists each file with its reason. Lamp never replaces a file already in a writing\u{2019}s workspace: rename yours in the bundle and import again, or tell the person.")
        }
        if writings.contains(where: { $0.workspace?.arrived == true && $0.workspace?.state == .imported }) {
            lines.append("A writing given documents or sources shows in list_writings once it has been opened in Lamp.")
        }
        return lines.joined(separator: " ")
    }

    /// The writing whose chat this session answers in, by its workspace's
    /// folder: nil for a reader chat, which passes no workspace, and for an
    /// app outside Lamp.
    private var askingWritingFolder: String? {
        workspaceURL?.standardizedFileURL.lastPathComponent
    }

    /// Asks Lamp to open a writing in a window of its own once this reply
    /// has finished, or, for an app outside Lamp, gives the link that opens
    /// it. It needs the library to be shared with agents, and nothing more:
    /// it opens a window and reads nothing. So the identifier is checked
    /// only where personal writing is shared too, and the answer says
    /// nothing about the writing either way; Lamp, which has the library,
    /// opens nothing for an identifier it doesn't hold.
    private func openWriting(_ arguments: [String: Value]) async throws -> CallTool.Result {
        guard policy.isEnabled else { throw LampMCPToolError.accessDisabled }
        // As given, byte for byte, as the other writing tools take it: an
        // identifier is exact, and trimming one could name another.
        let writingID = try requiredString("writing_id", in: arguments)
        // The note for that writing's chat, cleaned, or refused before
        // anything is written.
        var note: String?
        // Null is no note, as for the other optional arguments.
        if let given = arguments["note"], given != .null {
            guard let raw = given.stringValue else {
                throw LampMCPToolError.invalidArgument("note", "Give the note as text.")
            }
            switch LampWritingHandOffs.cleaned(raw) {
            case .none: note = nil
            case .note(let text): note = text
            case .tooLong:
                throw LampMCPToolError.invalidArgument(
                    "note", "A note holds at most \(LampWritingHandOffs.characterLimit) characters "
                        + "and \(LampWritingHandOffs.byteLimit) bytes. Nothing was opened."
                )
            }
        }
        // Said where a note given goes nowhere.
        let notKept = note == nil ? "" : " The note wasn\u{2019}t kept."
        // Its place among this helper's requests, as it was asked: one asked
        // after it, checked sooner, still comes after it.
        let order = (sequence: opensAsked, askedAt: Date())
        opensAsked += 1
        // This chat's own writing: open already, here. By the folder's name,
        // which core derives from the exact identifier. Only for a turn that
        // takes its requests: a helper with no token is told what any is.
        if let turn, let folder = askingWritingFolder, readerChatID == nil,
           LampWritingWorkspace.directoryName(for: writingID) == folder {
            // The last asked for in a turn is what opens, and this is it:
            // written down as opening nothing, so one asked before it in
            // the same turn doesn't open.
            if let applicationSupportURL {
                try writeOpen(nil, asker: .writing(workspaceFolder: folder), turn: turn, order: order, in: applicationSupportURL)
            }
            return try result(WritingOpen(
                writingID: writingID, queued: false, link: nil,
                message: "That is this chat's own writing, already open here. Nothing else was opened." + notKept
            ))
        }
        if policy.includesPersonalContent {
            let waitingToStart = applicationSupportURL.map {
                LampWritingStarts.pending(inApplicationSupport: $0).contains { LampExactID.same($0.id, writingID) }
            } ?? false
            guard try await library.heldWritingRevision(writingID) != nil || waitingToStart else {
                throw LampMCPToolError.invalidArgument("writing_id", "No writing has this identifier. See list_writings.")
            }
        }
        let link = LampApplicationLink.writingURL(id: writingID).absoluteString
        let asker: LampWritingOpens.Asker
        if let readerChatID {
            asker = .readerChat(readerChatID)
        } else if let folder = askingWritingFolder {
            asker = .writing(workspaceFolder: folder)
        } else {
            // An app outside Lamp: no window opens behind the person's back
            // in another app. The link is theirs to click.
            return try result(WritingOpen(
                writingID: writingID, queued: false, link: link,
                message: """
                Lamp opens no window for an app outside it. Give the person \
                this link, which opens the writing in Lamp: \(link)
                """ + notKept
            ))
        }
        // Written down only for the turn Lamp started this helper for,
        // which bears its token. A helper of Lamp's with none (a Terminal's,
        // an OpenCode chat's, which reads its settings from a file, or a CLI
        // run by hand) can't say which turn asked, and is told nothing opens.
        // A link can't be clicked in Lamp's Terminal: the person is told
        // where to find the writing instead, in words that fit a chat too.
        guard let turn else {
            return try result(WritingOpen(writingID: writingID, queued: false, link: nil, message: Self.opensNothingHere + notKept))
        }
        guard let applicationSupportURL else { throw LampMCPToolError.nowhereToLeaveAPlan }
        try writeOpen(writingID, asker: asker, turn: turn, order: order, note: note, in: applicationSupportURL)
        let kept = note == nil ? "" : """
             Lamp leaves your note for that writing's chat, where the person \
            sees it, and it goes with their next message there unless they \
            choose not to send it; a Terminal session there isn't given it.
            """
        let stays = readerChatID == nil ? "this chat stays with its writing" : "this reader chat stays where it is"
        return try result(WritingOpen(
            writingID: writingID, queued: true, link: nil,
            message: """
            Lamp opens the writing in a window of its own, with its assistant, \
            once this reply has finished; \(stays), with a line to open the \
            writing again. If the person is typing in a writing when the reply \
            ends, or asked from their phone, Lamp opens nothing and the line \
            is there for them to use. Only the last writing asked for in a \
            reply opens, and only its note is kept.
            """ + kept
        ))
    }

    /// The reply where nothing opens: a helper of Lamp's with no turn's
    /// token, in a Terminal or a chat.
    static let opensNothingHere = "Nothing opens from this session. Tell the person the writing\u{2019}s title; they can open it from Writing in Lamp."

    /// Writes one request down for the turn to take, in a file of its own.
    /// `writingID` nil: the chat's own writing, which opens nothing.
    /// `order`: its count and time, taken when it was asked.
    private func writeOpen(
        _ writingID: String?, asker: LampWritingOpens.Asker, turn: UUID, order: (sequence: Int, askedAt: Date),
        note: String? = nil, in applicationSupportURL: URL
    ) throws {
        // A call its client has cancelled asks for nothing: checked last,
        // after every wait, so nothing is written for it.
        try Task.checkCancellation()
        do {
            try LampWritingOpens.write(
                .init(writingID: writingID, asker: asker, turn: turn,
                      sequence: order.sequence, askedAt: order.askedAt, note: note),
                inApplicationSupport: applicationSupportURL
            )
        } catch is LampWritingOpens.TooLarge {
            // A note at its limits fits beside any writing's identifier, so
            // it is the identifier that is too long, with the note or not.
            throw LampMCPToolError.invalidArgument(
                "writing_id", note == nil
                    ? "This identifier is too long to be a writing's. Nothing was opened."
                    : "This identifier is too long to be a writing's, with the note given. Nothing was opened."
            )
        }
    }

    private func startWriting(_ arguments: [String: Value]) throws -> CallTool.Result {
        guard allowsWritingStarts else { throw LampMCPToolError.writingStartsNotAllowed }
        guard let applicationSupportURL else { throw LampMCPToolError.nowhereToLeaveAPlan }
        let title = try requiredString("title", in: arguments)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func optional(_ name: String) -> String? {
            guard let value = arguments[name]?.stringValue,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return value
        }
        let start = LampWritingStarts.Start(
            id: UUID().uuidString,
            title: title,
            category: optional("category")?.trimmingCharacters(in: .whitespacesAndNewlines),
            draft: optional("draft"),
            readerChatID: readerChatID,
            readerChatProviderID: readerChatID == nil ? nil : providerID,
            writingWorkspaceFolder: readerChatID == nil ? askingWritingFolder : nil
        )
        try LampWritingStarts.write(start, inApplicationSupport: applicationSupportURL)
        let carried = readerChatID != nil
        let message: String
        if carried {
            message = """
            Written down for Lamp to start. When this reply has finished, \
            Lamp makes the writing and copies this conversation into its \
            chat, once; the reader can open it from this chat. It is not \
            in the library yet, so it will not appear in list_writings \
            until then.
            """
        } else if askingWritingFolder != nil {
            message = """
            Written down for Lamp to start. When this reply has finished, \
            Lamp makes the writing; this chat stays with this writing. It is \
            not in the library yet, so it will not appear in list_writings \
            until then.
            """
        } else {
            message = """
            Written down for Lamp to start. Lamp makes the writing the next \
            time it is brought to the front, or opened, or sooner if its \
            Writing section is showing. It is not in the library yet, so it \
            will not appear in list_writings until then.
            """
        }
        return try result(WritingStart(
            writingID: start.id,
            title: title,
            queued: true,
            carriesConversation: carried,
            message: message
        ))
    }

    /// What a session's skills say, served as a tool because the surfaces that
    /// need them most cannot open a file.
    ///
    /// A reader chat runs Claude with `--tools ""`, which takes away Read and
    /// Skill, and OpenCode's reader agent denies everything but `lamp_*`. The
    /// skills are installed in the workspace all the same, and the chat is
    /// told to read them — so it was being told to do something it had no way
    /// to do, and said so to the reader. The text comes from the workspace's
    /// own copy rather than a second one kept here, so a session is told
    /// exactly what was installed for it, and a reader chat is offered only
    /// the skills a read-only session can carry out because those are the only
    /// ones put there.
    struct SkillReading: Codable, Sendable {
        /// Listed on every call, including a call that names a skill: a
        /// mistyped name is then answered with what does exist, rather than
        /// costing another round trip to find out.
        let available: [String]
        let skill: String?
        let file: String?
        let text: String?
    }

    /// Somewhere a session's skills are read from, and whether only the ones
    /// Lamp serves outside a workspace may come from it.
    private struct SkillRoot {
        let url: URL
        let externalOnly: Bool
    }

    private func readSkill(named name: String?, file: String?) throws -> SkillReading {
        guard policy.isEnabled else { throw LampMCPToolError.accessDisabled }
        // A writing workspace keeps its skills in itself; a reader chat names
        // its folder separately, having no writing to serve.
        let fileManager = FileManager.default
        var roots: [SkillRoot] = []
        if let skillsRoot = skillsURL ?? workspaceURL {
            roots = [".claude/skills", ".agents/skills"].map {
                SkillRoot(
                    url: skillsRoot.appendingPathComponent($0, isDirectory: true),
                    externalOnly: false
                )
            }
        }
        // Then Lamp's own catalog, for every session but a reader chat's.
        //
        // Not only a session started without a workspace, as it was: a
        // workspace is offered the import tools, whose descriptions say to read
        // `import-lamp-writing` first, and that skill is no longer installed
        // into a workspace — the bundle it describes is built outside the
        // library, for writings that do not exist yet, so no one writing owns
        // it. Served from the workspace alone, the agent was told to read a
        // skill that, for it, did not exist.
        //
        // A reader chat is left out on purpose. It is read-only, its
        // instructions name the skills installed for it, and the catalog would
        // offer it one whose steps end in files it cannot write.
        if skillsURL == nil, let catalog = LampBundledSkills.catalogURL {
            roots.append(SkillRoot(url: catalog, externalOnly: true))
        }
        guard !roots.isEmpty else { throw LampMCPToolError.noSkills }
        // A bundled skill turned off is refused from every root, not only the
        // catalog: a workspace prepared before it was turned off still holds
        // a copy until it is next prepared.
        let off = skillsTurnedOff.intersection(LampBundledSkills.names)
        // In a writing's own session the catalog answers only for what a
        // writing never holds (the import's format): a study skill the
        // writing turned off for itself is gone from its folders, and must
        // not come back from here.
        let catalogServes = workspaceURL == nil
            ? LampBundledSkills.externalSkillNames
            : LampBundledSkills.externalSkillNames.subtracting(LampBundledSkills.names(for: .writing))
        func readable(_ skill: String, from root: SkillRoot) -> Bool {
            !off.contains(skill)
                && (!root.externalOnly || catalogServes.contains(skill))
        }
        let names = roots.reduce(into: Set<String>()) { names, root in
            let entries = ((try? fileManager.contentsOfDirectory(atPath: root.url.path)) ?? [])
                .filter { !$0.hasPrefix(".") }
            names.formUnion(entries.filter { readable($0, from: root) })
        }.sorted()
        guard let name else {
            return SkillReading(available: names, skill: nil, file: nil, text: nil)
        }
        // Matched against what is installed rather than sanitised: a name that
        // is not one of these never becomes a path at all.
        guard let skill = names.first(where: { $0 == name }) else {
            throw LampMCPToolError.invalidArgument(
                "name", "no skill called \(name) is installed for this session"
            )
        }
        // In order, so a workspace's own copy of a skill is what it is told,
        // and the catalog answers only for what the workspace does not have.
        guard let root = roots.first(where: {
            readable(skill, from: $0)
                && fileManager.fileExists(atPath: $0.url.appendingPathComponent(skill).path)
        }) else {
            throw LampMCPToolError.invalidArgument("name", "\(skill) could not be read")
        }
        let directory = root.url.appendingPathComponent(skill, isDirectory: true)
        let relative = file ?? "SKILL.md"
        guard let text = try? LampBundledSkills.read(file: relative, inside: directory) else {
            throw LampMCPToolError.invalidArgument(
                "file", "\(skill) has no file \(relative)"
            )
        }
        return SkillReading(available: names, skill: skill, file: relative, text: text)
    }

    /// `list_chats`' answer: an object, as MCP requires of structured content.
    private struct ChatList: Codable, Sendable {
        let chats: [LampAgentChatHistory.Summary]
    }

    /// Reading or changing a writing is reading or changing personal content,
    /// so it answers to the same setting as the rest of it.
    private func requirePersonalContent() throws {
        guard policy.isEnabled else { throw LampMCPToolError.accessDisabled }
        guard policy.includesPersonalContent else {
            throw LampMCPToolError.personalContentNotAllowed
        }
    }

    /// Where the workspaces are. A writing tool needs the library's path, and
    /// a session started without one cannot serve them.
    private func writingLibraryRoot() throws -> URL {
        guard let libraryRootURL else { throw LampMCPToolError.noLibraryRoot }
        return libraryRootURL
    }

    private func readWriting(_ arguments: [String: Value]) throws -> WritingDraft {
        let root = try writingLibraryRoot()
        let writingID = try requiredString("writing_id", in: arguments)
        guard LampWritingWorkspace.exists(libraryRootURL: root, writingID: writingID) else {
            throw LampMCPToolError.noWritingWorkspace(writingID)
        }
        let draft = try LampWritingWorkspace.readDraft(
            libraryRootURL: root, writingID: writingID
        )
        return WritingDraft(
            writingID: writingID,
            title: LampWritingWorkspace.title(ofDraft: draft),
            draft: draft,
            context: arguments["include_context"]?.boolValue ?? true
                ? LampWritingWorkspace.readContext(libraryRootURL: root, writingID: writingID)
                : nil
        )
    }

    /// What has changed in the writing, as diffs.
    ///
    /// An agent is told `draft.md` changed but not what changed, and used to
    /// keep private copies of the draft to compare. Lamp has the revisions.
    /// The workspace whose history to read.
    ///
    /// A session launched with `--workspace` serves that one, as it always
    /// has. An app reached through the descriptor has no workspace of its own,
    /// so it names a writing instead, and the folder is found from the
    /// identifier. Naming one is also how an outside app reads the history of
    /// a writing it has just been asked to revise.
    ///
    /// The session's own workspace wins when it has one: a workspace session
    /// is scoped to a single writing on purpose, and letting a `writing_id`
    /// widen that would quietly undo the scoping.
    private func writingHistoryWorkspace(_ arguments: [String: Value]) throws -> URL {
        if let workspaceURL { return workspaceURL }
        guard let writingID = arguments["writing_id"]?.stringValue,
              !writingID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LampMCPToolError.noWorkspace
        }
        try requirePersonalContent()
        let root = try writingLibraryRoot()
        guard LampWritingWorkspace.exists(libraryRootURL: root, writingID: writingID) else {
            throw LampMCPToolError.noWritingWorkspace(writingID)
        }
        return LampWritingWorkspace.url(libraryRootURL: root, writingID: writingID)
    }

    private func writingChanges(_ arguments: [String: Value]) throws -> [WritingChange] {
        let workspace = try writingHistoryWorkspace(arguments)
        let changes = try LampWritingChanges.changes(
            in: workspace,
            documentPath: arguments["document_path"]?.stringValue
                ?? DevotionalAgentRevisionStore.primaryDocumentPath,
            since: LampWritingChanges.since(arguments["since"]?.stringValue),
            limit: arguments["limit"]?.intValue ?? 20,
            context: arguments["context"]?.intValue ?? LampUnifiedDiff.defaultContext
        )
        return changes.map { WritingChange($0) }
    }

    private func refreshPolicy() async throws {
        guard let policyURL else { return }
        let data = try Data(contentsOf: policyURL)
        let policy = try JSONDecoder().decode(LampAgentAccessPolicy.self, from: data)
        self.policy = policy
        await library.updatePolicy(policy)
    }

    private func result<Output: Codable & Sendable>(_ output: Output) throws -> CallTool.Result {
        let data = try encoder.encode(output)
        let text = String(decoding: data, as: UTF8.self)
        return CallTool.Result(
            content: [.text(text)],
            structuredContent: Value?.some(try structuredContent(from: data)),
            isError: false
        )
    }

    /// MCP requires `structuredContent` to be a JSON *object*. Most Lamp tools
    /// answer with a list, and sending that list bare makes a client that
    /// validates the result — Claude Code does — reject every call. A list is
    /// therefore named rather than dropped, so structured consumers keep it.
    ///
    /// Built by reading back what was already encoded, rather than encoding the
    /// answer a second time through `Value`. The second encoding used the SDK's
    /// own defaults, which write a `Date` as seconds from Apple's 2001 epoch
    /// while the text beside it read ISO 8601 — two answers to one question,
    /// and `writing_changes` takes only one of them back as `since`.
    private func structuredContent(from data: Data) throws -> Value {
        let encoded = try JSONDecoder().decode(Value.self, from: data)
        if case .object = encoded { return encoded }
        return .object(["results": encoded])
    }

    private func requiredString(
        _ name: String,
        in arguments: [String: Value]
    ) throws -> String {
        guard let value = arguments[name]?.stringValue,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LampMCPToolError.missingArgument(name)
        }
        return value
    }

    private func requiredInt(_ name: String, in arguments: [String: Value]) throws -> Int {
        guard let value = arguments[name]?.intValue else {
            throw LampMCPToolError.missingArgument(name)
        }
        return value
    }

    private func requiredStrings(
        _ name: String,
        in arguments: [String: Value]
    ) throws -> [String] {
        guard let values = strings(arguments[name]), !values.isEmpty else {
            throw LampMCPToolError.missingArgument(name)
        }
        return values
    }

    private func strings(_ value: Value?) -> [String]? {
        value?.arrayValue?.compactMap(\.stringValue)
    }

    private func stringSet(_ value: Value?) -> Set<String>? {
        strings(value).map(Set.init)
    }

    private func kinds(_ value: Value?) throws -> Set<LampModuleKind>? {
        guard let rawKinds = strings(value) else { return nil }
        let parsed = rawKinds.compactMap(LampModuleKind.init(rawValue:))
        guard parsed.count == rawKinds.count else {
            let invalid = rawKinds.filter { LampModuleKind(rawValue: $0) == nil }
            throw LampMCPToolError.invalidArgument(
                "kinds",
                "Unsupported module kinds: \(invalid.joined(separator: ", "))"
            )
        }
        return Set(parsed)
    }
}

/// What a write did, as the calling app is told it.
struct WritingWriteOutcome: Codable, Sendable {
    var writingID: String
    var saved: Bool
    var draftFingerprint: String
    var message: String
}

/// What `add_reading_plan` did, as the calling app is told it.
///
/// There is no field saying the plan is installed, because nothing here can
/// know that: the install happens in Lamp, later. `queued` is as far as this
/// process's knowledge goes, and the message says the rest.
struct ReadingPlanAddition: Codable, Sendable {
    var planID: String
    var queued: Bool
    var plan: LampAgentReadingPlanDraft
    var message: String
}

/// What `start_writing` did, as the agent is told it. As with a plan, there
/// is no field saying the writing exists: Lamp makes it, later.
struct WritingImportQueued: Codable, Sendable {
    var requestID: String
    var queued: Bool
    var report: LampWritingImportReport
    var message: String
}

struct WritingImportStatus: Codable, Sendable {
    var requestID: String
    var state: String
    var imported: [String]
    var refused: [String]
    /// Chosen but not imported because something went wrong, by path.
    var failed: [String: String] = [:]
    /// Each writing the review showed, with each of its parts. Absent
    /// while waiting, and for an import reviewed by an older Lamp.
    var writings: [LampWritingImportRequests.WritingParts]?
    /// What went wrong after the writings were written.
    var problems: [String]?
    var message: String
}

/// What `open_writing` answers: whether Lamp will open the writing, or the
/// link for the person to click. Nothing about the writing itself.
struct WritingOpen: Codable, Sendable {
    var writingID: String
    var queued: Bool
    var link: String?
    var message: String
}

struct WritingStart: Codable, Sendable {
    var writingID: String
    var title: String
    var queued: Bool
    /// Whether the conversation this was asked in goes into the writing.
    var carriesConversation: Bool
    var message: String
}

/// A writing's draft and the context Lamp wrote beside it.
struct WritingDraft: Codable, Sendable {
    var writingID: String
    var title: String?
    var draft: String
    var context: String?
}

/// One change to the writing, as it is sent to an agent.
///
/// Named here rather than returned from the support layer directly, so what
/// goes over the wire is a deliberate shape — `kind` reads as `editor` or
/// `agent`, which is the question being asked.
struct WritingChange: Codable, Sendable {
    var id: String
    var at: Date
    var startedAt: Date
    var source: String
    var providerName: String?
    var documentPath: String
    var addedLines: Int
    var removedLines: Int
    var diff: String

    /// Not guarded by `canImport`: under Xcode the support sources compile
    /// into this target, so the type is here even though the module is not.
    init(_ change: LampWritingChanges.Change) {
        id = change.id.uuidString
        at = change.at
        startedAt = change.startedAt
        source = change.source.rawValue
        providerName = change.providerName
        documentPath = change.documentPath
        addedLines = change.addedLines
        removedLines = change.removedLines
        diff = change.diff
    }
}

public enum LampMCPToolError: Error, LocalizedError, Equatable, Sendable {
    case unknownTool(String)
    case missingArgument(String)
    case invalidArgument(String, String)
    case noWorkspace
    case animationNeedsWorkspace
    case noSkills
    /// Lamp's copy of three.js is missing from this install.
    case noAnimationRuntime
    case accessDisabled
    case personalContentNotAllowed
    case noLibraryRoot
    case noWritingWorkspace(String)
    case writingNotAllowed
    case readerChatCannotChangeWritings
    case readingPlansNotAllowed
    case writingStartsNotAllowed
    case writingImportsNotAllowed
    case writingImportNotHere
    case nowhereToLeaveAPlan
    /// A deck tool called with neither the deck's text nor its file.
    case noDeck
    /// A deck tool given a file in a session that serves no workspace.
    case deckPathNeedsWorkspace

    public var errorDescription: String? {
        switch self {
        case .unknownTool(let name):
            "Unknown Lamp Bible tool: \(name)."
        case .missingArgument(let name):
            "The required ‘\(name)’ argument is missing or invalid."
        case .invalidArgument(let name, let message):
            "The ‘\(name)’ argument is invalid. \(message)"
        case .noWorkspace:
            """
            This session serves no agent workspace, so name the writing: pass \
            `writing_id`, from list_writings, for the writing whose history \
            you want.
            """
        case .animationNeedsWorkspace:
            """
            render_animation, render_design and prepare_video write into a \
            writing's workspace, and this session serves none. Ask from a session opened \
            on the writing whose deck it is for.
            """
        case .noSkills:
            """
            No skills are installed for this session: Lamp started it without \
            a folder of skills, so there is nothing for read_skill to read. \
            Answer without them, and say so.
            """
        case .noAnimationRuntime:
            """
            Lamp's copy of three.js is missing from this install, so no \
            animation can be drawn. Say so, and that reinstalling Lamp brings \
            it back.
            """
        case .accessDisabled:
            """
            Lamp is not letting agents use the library. Turn on "Allow agents \
            to query Lamp modules" in Lamp's Settings, under AI & Agents.
            """
        case .personalContentNotAllowed:
            """
            Lamp is not sharing personal writing. Turn on "Include personal \
            writing, notes, and highlights" in Lamp's Settings, under AI & \
            Agents, to read it here.
            """
        case .noLibraryRoot:
            "This session was started without a library, so it has no writings."
        case .readerChatCannotChangeWritings:
            """
            A reader chat cannot change or import writings: it is a \
            conversation about scripture, and can only start a new writing \
            when the reader asks for one, with start_writing. Nothing was \
            changed.
            """
        case .writingNotAllowed:
            """
            Lamp is not letting other apps change writings. Turn on "Allow \
            other apps to change my writings" in Lamp's Settings, under AI & \
            Agents. It is separate from reading, and off until the writer \
            turns it on.
            """
        case .readingPlansNotAllowed:
            """
            Lamp is not letting other apps add reading plans. Turn on "Allow \
            other apps to add reading plans" in Lamp's Settings, under AI & \
            Agents. It is separate from reading, and off until the reader \
            turns it on. draft_reading_plan works either way, so the plan can \
            still be laid out and shown.
            """
        case .writingStartsNotAllowed:
            """
            Lamp is not letting agents start writings. Turn on "Allow agents \
            to start a writing" in Lamp's Settings, under AI & Agents. It is \
            off until the reader turns it on. Nothing was started, so tell \
            the user that rather than that a writing exists.
            """
        case .writingImportsNotAllowed:
            """
            Lamp is not letting agents bring in writing. Turn on "Allow agents \
            to start a writing" in Lamp's Settings, under AI & Agents; even \
            then, nothing is imported until the person reviews it in Lamp. \
            plan_writing_import works either way. Nothing was sent to Lamp, so \
            tell the user that rather than that it is waiting.
            """
        case .writingImportNotHere:
            """
            A reader chat cannot import writing: it has no files, and only \
            reads. Import from a writing's agent chat in Lamp, or from an app \
            outside Lamp connected to it.
            """
        case .nowhereToLeaveAPlan:
            """
            This Mac has no Application Support directory, which is where Lamp \
            and this helper agree to leave a request, so there is nowhere to put \
            one.
            """
        case .noDeck:
            """
            Pass the deck: its file in this writing's workspace as `path`, such \
            as presentation.lampdeck, or its complete JSON as `deck`.
            """
        case .deckPathNeedsWorkspace:
            """
            `path` names a deck file in a writing's workspace, and this session \
            serves none. Pass the deck's complete JSON as `deck` instead.
            """
        case .noWritingWorkspace(let id):
            """
            The writing \(id) has no agent workspace. Open it in Lamp and \
            show its agent pane once; Lamp writes the workspace, because it \
            holds the context document and instructions that belong in it. \
            Use list_writings for the writings that have one.
            """
        }
    }
}
