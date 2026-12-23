import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
#if canImport(LampMCPServer)
import LampMCPServer
#endif

#if canImport(Darwin)
import Darwin
#endif

@main
struct LampMCPCommand {
    static func main() async {
        do {
            let options = try Options(arguments: Array(CommandLine.arguments.dropFirst()))
            if let deckURL = options.buildDeckURL {
                try await buildDeck(deckURL, options: options)
                return
            }
            if let deckURL = options.renderDeckURL {
                try await renderDeck(deckURL, options: options)
                return
            }
            if let page = options.renderDesignPage {
                try await renderDesign(page, options: options)
                return
            }
            // An outside app's config names this helper and nothing more, so
            // what it was not told it reads from the descriptor Lamp keeps.
            // Anything given explicitly still wins: a workspace config that
            // names its own library is not second-guessed.
            let resolved = try options.usesDescriptor ? descriptor() : nil
            // Every mode but `--render-deck` serves a library, and `Options`
            // has already refused the combination that lacks one.
            guard let libraryRootURL = options.libraryRootURL ?? resolved?.libraryRootURL else {
                throw OptionError.missingLibraryRoot
            }
            let policyURL = options.policyURL ?? resolved?.policyURL
            let policy = try policyURL.map(LampAgentAccessPolicyFile.read) ?? LampAgentAccessPolicy()
            // The bundled modules wherever this helper finds them, and
            // otherwise those of the app it ships in (record 0110).
            let library = LampAgentLibrary(
                libraryRootURL: libraryRootURL,
                bundledModulesArchiveURL: options.bundledModulesArchiveURL
                    ?? resolved?.bundledModulesArchiveURL
                    ?? LampBundledModules.archiveURL,
                policy: policy
            )
            if let importURL = options.planWritingImportURL {
                // The same check as plan_writing_import, from a shell: the
                // report on standard output, and a non-zero status when a
                // file would be refused.
                let plan = try await library.planWritingImport(
                    LampWritingImport.files(at: importURL),
                    workspace: LampMacWritingImportWorkspacePlanner(libraryRootURL: libraryRootURL)
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                encoder.dateEncodingStrategy = .iso8601
                FileHandle.standardOutput.write(try encoder.encode(plan.report))
                FileHandle.standardOutput.write(Data("\n".utf8))
                if plan.count(.rejected) > 0 { exit(1) }
                return
            }
            if options.healthCheck {
                let modules = try await library.listModules()
                let result = HealthCheckResult(
                    status: "ok",
                    moduleCount: modules.count,
                    moduleKinds: Array(Set(modules.map { $0.kind.rawValue })).sorted()
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                FileHandle.standardOutput.write(try encoder.encode(result))
                FileHandle.standardOutput.write(Data("\n".utf8))
                return
            }
            try await LampMCPServerFactory.runStdio(
                library: library,
                libraryRootURL: libraryRootURL,
                policy: policy,
                policyURL: policyURL,
                workspaceURL: options.workspaceURL,
                skillsURL: options.skillsURL,
                readerChatID: options.readerChatID,
                providerID: options.providerID,
                turn: options.turn
            )
        } catch {
            FileHandle.standardError.write(Data("lamp-mcp: \(error.localizedDescription)\n".utf8))
            exit(64)
        }
    }

    /// What Lamp wrote down about its library, for a helper started without
    /// being told where anything is.
    ///
    /// The external switch is checked here rather than by the caller, because
    /// a helper reached this way is being used from outside Lamp whichever
    /// app did the reaching.
    private static func descriptor() throws -> LampAgentDescriptor {
        guard let applicationSupport =
            LampAgentDescriptorStore.defaultApplicationSupportURL() else {
            throw OptionError.missingLibraryRoot
        }
        return try LampAgentDescriptorStore.readForExternalUse(
            inApplicationSupport: applicationSupport
        )
    }

    /// The library a deck command reads translations through, when it was
    /// given one: an agent's, as Lamp's own agent tools read it (record
    /// 0110), since it is an agent that runs these commands from a shell.
    private static func deckLibrary(_ options: Options) throws -> LampAgentLibrary? {
        try options.libraryRootURL.map { root in
            try LampAgentDeckLibrary.commandLibrary(
                libraryRoot: root,
                bundledModulesArchive: options.bundledModulesArchiveURL,
                policyURL: options.policyURL
            )
        }
    }

    /// Derives what a deck can derive — its speaker notes and any missing
    /// identifiers — and says what it could not.
    private static func buildDeck(_ deckURL: URL, options: Options) async throws {
        // A chart's values come from a library, so they are filled in only
        // when one was named. Without `--library-root` the report says so
        // rather than leaving a chart quietly empty.
        let charts = try deckLibrary(options).map(LampAgentDeckLibrary.charts(from:))
        let built = try await LampDeckTools.buildFile(
            deckURL: deckURL,
            manuscriptURL: options.manuscriptURL,
            charts: charts
        )
        FileHandle.standardOutput.write(built.json)
        FileHandle.standardOutput.write(Data("\n".utf8))
        // A broken anchor is the one failure worth a non-zero status: it means
        // a slide's notes are no longer the manuscript's.
        if !built.resolved { exit(1) }
    }

    /// Draws a design page as `render_design` does, through the same
    /// function (record 0115): the still written beside the page, and the
    /// report printed.
    @MainActor
    private static func renderDesign(_ page: String, options: Options) async throws {
        guard let workspace = options.workspaceURL else {
            throw OptionError.invalidValue("--render-design", "Give the workspace the page is in with --workspace.")
        }
        let source: LampDesignTool.Source
        switch (options.deckPath, options.themeJSON) {
        case let (deck?, nil):
            source = .deck(path: deck, slide: options.slideNumber)
        case let (nil, theme?):
            guard options.slideNumber == nil else {
                throw OptionError.invalidValue("--slide", "A slide is chosen from a deck; give --deck with it.")
            }
            source = .theme(try LampDesignTool.theme(fromJSON: Data(theme.utf8)))
        default:
            throw OptionError.invalidValue("--render-design", "Give a deck to draw in with --deck, or a theme with --theme, not both.")
        }
        var settings: [String: LampDesignRenderer.Value] = [:]
        if let given = options.settingsJSON {
            guard let decoded = try? JSONDecoder().decode([String: LampDesignRenderer.Value].self, from: Data(given.utf8)) else {
                throw OptionError.invalidValue("--settings", "Give an object of names and values that are true or false, numbers or text.")
            }
            settings = decoded
        }
        guard let three = LampAnimationRuntime.threeFolderURL else {
            throw OptionError.invalidValue("--render-design", "Lamp's three.js is missing from this install; reinstall Lamp.")
        }
        let session = LampDesignRenderer(three: three)
        defer { session.close() }
        let drawn = try await LampDesignTool.render(
            .init(page: page, source: source, settings: settings), in: workspace, session: session
        )
        FileHandle.standardOutput.write(drawn.json)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    /// Draws a deck's slides to PNGs and prints what the drawing showed.
    @MainActor
    private static func renderDeck(_ deckURL: URL, options: Options) async throws {
        let json = try await LampDeckTools.renderFile(
            deckURL: deckURL,
            outputDirectory: options.outputURL
                ?? deckURL.deletingLastPathComponent()
                    .appendingPathComponent("presentation-preview", isDirectory: true),
            overviewURL: options.overviewURL,
            libraryRoot: options.libraryRootURL,
            scripture: try deckLibrary(options),
            manuscriptURL: options.manuscriptURL,
            slideNumbers: options.slideNumbers,
            width: options.renderWidth
        )
        FileHandle.standardOutput.write(json)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}

private struct HealthCheckResult: Codable {
    let status: String
    let moduleCount: Int
    let moduleKinds: [String]
}

private struct Options {
    let libraryRootURL: URL?
    let bundledModulesArchiveURL: URL?
    let policyURL: URL?
    let healthCheck: Bool
    let renderDeckURL: URL?
    /// A design page to draw, relative to `--workspace`, with `--deck`
    /// (and `--slide`) or `--theme`, and `--settings`.
    let renderDesignPage: String?
    let deckPath: String?
    let slideNumber: Int?
    let themeJSON: String?
    let settingsJSON: String?
    let buildDeckURL: URL?
    /// A folder or file to check as a writing import, printing the report.
    let planWritingImportURL: URL?
    let manuscriptURL: URL?
    let outputURL: URL?
    let overviewURL: URL?
    let slideNumbers: [Int]?
    let renderWidth: Double
    let workspaceURL: URL?
    /// The folder whose installed skills `read_skill` serves, for a session
    /// with no workspace of its own: a reader chat.
    let skillsURL: URL?
    /// The reader chat this helper answers in, so `start_writing` can bring
    /// its conversation along.
    let readerChatID: UUID?
    /// Whose conversation in that chat this helper serves
    /// (`--reader-chat-provider`).
    let providerID: String?
    /// The token of the one turn of Lamp's this helper was started for
    /// (`--turn`), which each writing it asks Lamp to open bears. Nil for a
    /// helper started from a settings file, and for an app outside Lamp.
    let turn: UUID?
    /// Whether to fill in what wasn't given from the descriptor Lamp writes.
    /// Set by `--external`, and by being started with no arguments at all:
    /// that is what an outside app's config looks like, since a config cannot
    /// hold paths that stay true.
    let usesDescriptor: Bool

    init(arguments: [String]) throws {
        var libraryRootURL: URL?
        var bundledModulesArchiveURL: URL?
        var policyURL: URL?
        var healthCheck = false
        var renderDeckURL: URL?
        var renderDesignPage: String?
        var deckPath: String?
        var slideNumber: Int?
        var themeJSON: String?
        var settingsJSON: String?
        var buildDeckURL: URL?
        var planWritingImportURL: URL?
        var manuscriptURL: URL?
        var outputURL: URL?
        var overviewURL: URL?
        var slideNumbers: [Int]?
        var renderWidth = 1_600.0
        var workspaceURL: URL?
        var skillsURL: URL?
        var readerChatID: UUID?
        var providerID: String?
        var turn: UUID?
        var usesDescriptor = arguments.isEmpty
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--library-root":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                libraryRootURL = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--bundled-modules-archive":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                bundledModulesArchiveURL = URL(fileURLWithPath: arguments[index])
            case "--policy":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                policyURL = URL(fileURLWithPath: arguments[index])
            case "--health-check":
                healthCheck = true
            case "--external":
                usesDescriptor = true
            case "--render-deck":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                renderDeckURL = URL(fileURLWithPath: arguments[index])
            case "--render-design":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                renderDesignPage = arguments[index]
            case "--deck":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                deckPath = arguments[index]
            case "--slide":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                guard let number = Int(arguments[index]), number >= 1 else {
                    throw OptionError.invalidValue(argument, "Use a slide's number, from 1.")
                }
                slideNumber = number
            case "--theme":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                themeJSON = arguments[index]
            case "--settings":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                settingsJSON = arguments[index]
            case "--build-deck":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                buildDeckURL = URL(fileURLWithPath: arguments[index])
            case "--plan-writing-import":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                planWritingImportURL = URL(fileURLWithPath: (arguments[index] as NSString).expandingTildeInPath)
            case "--manuscript":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                manuscriptURL = URL(fileURLWithPath: arguments[index])
            case "--output":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                outputURL = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--overview":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                overviewURL = URL(fileURLWithPath: arguments[index])
            case "--workspace":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                workspaceURL = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--skills":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                skillsURL = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--reader-chat":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                guard let id = UUID(uuidString: arguments[index]) else {
                    throw OptionError.invalidValue(argument, "Use the reader chat's identifier.")
                }
                readerChatID = id
            case "--reader-chat-provider":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                providerID = arguments[index]
            case "--turn":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                guard let token = UUID(uuidString: arguments[index]) else {
                    throw OptionError.invalidValue(argument, "Use the token Lamp made for the turn.")
                }
                turn = token
            case "--slides":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                let parsed = arguments[index]
                    .split(separator: ",")
                    .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard !parsed.isEmpty else {
                    throw OptionError.invalidValue(argument, "Use slide numbers such as 1,3,5.")
                }
                slideNumbers = parsed
            case "--width":
                index += 1
                guard arguments.indices.contains(index) else { throw OptionError.missingValue(argument) }
                guard let parsed = Double(arguments[index]), parsed >= 320, parsed <= 4_096 else {
                    throw OptionError.invalidValue(argument, "Use a width between 320 and 4096.")
                }
                renderWidth = parsed
            case "--help", "-h":
                throw OptionError.help
            default:
                throw OptionError.unknown(argument)
            }
            index += 1
        }
        // A writing import is compared with the library Lamp describes,
        // unless one was named, wherever in the arguments it was.
        if planWritingImportURL != nil && libraryRootURL == nil { usesDescriptor = true }
        // Rendering a deck reads the deck and the images beside it, and a
        // design its page's folder, so neither needs a library; every other
        // mode serves one, named here or in the descriptor.
        if renderDeckURL == nil && renderDesignPage == nil && buildDeckURL == nil && libraryRootURL == nil && !usesDescriptor {
            throw OptionError.missingLibraryRoot
        }
        self.libraryRootURL = libraryRootURL
        self.bundledModulesArchiveURL = bundledModulesArchiveURL
        self.policyURL = policyURL
        self.healthCheck = healthCheck
        self.renderDeckURL = renderDeckURL
        self.renderDesignPage = renderDesignPage
        self.deckPath = deckPath
        self.slideNumber = slideNumber
        self.themeJSON = themeJSON
        self.settingsJSON = settingsJSON
        self.buildDeckURL = buildDeckURL
        self.planWritingImportURL = planWritingImportURL
        self.manuscriptURL = manuscriptURL
        self.outputURL = outputURL
        self.overviewURL = overviewURL
        self.slideNumbers = slideNumbers
        self.renderWidth = renderWidth
        self.workspaceURL = workspaceURL
        self.skillsURL = skillsURL
        self.readerChatID = readerChatID
        self.providerID = providerID
        self.turn = turn
        self.usesDescriptor = usesDescriptor
    }
}

private enum OptionError: Error, LocalizedError {
    case help
    case missingLibraryRoot
    case missingValue(String)
    case invalidValue(String, String)
    case unknown(String)

    var errorDescription: String? {
        let usage = """
        Usage: lamp-mcp [--external]
               lamp-mcp --library-root PATH [--bundled-modules-archive PATH] [--policy PATH] [--workspace DIR] [--skills DIR] [--reader-chat ID [--reader-chat-provider NAME]] [--turn ID] [--health-check]
               lamp-mcp --render-deck PATH [--output DIR] [--overview FILE] [--slides 1,3,5] [--width 1600] [--library-root PATH [--bundled-modules-archive PATH] [--policy PATH]] [--manuscript PATH]
               lamp-mcp --render-design PAGE --workspace DIR (--deck PATH [--slide N] | --theme JSON) [--settings JSON]
               lamp-mcp --build-deck PATH --manuscript PATH [--library-root PATH [--bundled-modules-archive PATH] [--policy PATH]]
               lamp-mcp --plan-writing-import PATH [--library-root PATH] [--policy PATH]
        """
        switch self {
        case .help: return usage
        case .missingLibraryRoot: return "Missing --library-root. \(usage)"
        case .missingValue(let option): return "Missing value for \(option). \(usage)"
        case .invalidValue(let option, let detail): return "Invalid value for \(option). \(detail)"
        case .unknown(let option): return "Unknown option \(option). \(usage)"
        }
    }
}
