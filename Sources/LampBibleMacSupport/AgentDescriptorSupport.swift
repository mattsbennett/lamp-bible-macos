import Foundation
import LampCore

/// Where Lamp keeps its library and what an agent may see of it, written down
/// so that `lamp-mcp` can find both without being told.
///
/// An outside app's MCP configuration names the helper and nothing else. Paths
/// written into such a config go stale — the library moves, the access
/// settings change — and the app whose config it is has no way to notice. This
/// is the one place that does change: Lamp rewrites it whenever the
/// agent-access settings are applied, and the helper reads it at startup.
///
/// It grants nothing. Anything running as this user could already read the
/// library files directly; what the descriptor removes is the lookup, not a
/// barrier. `allowsExternalApps` is a setting Lamp's own helper honours, not
/// an enforcement boundary, and so is the access policy: it bounds what
/// Lamp's tools volunteer to an agent, which can name its own `--policy` or
/// open the library's SQLite itself (record 0110).
public struct LampAgentDescriptor: Codable, Equatable, Sendable {
    /// Raised when a field changes meaning. A helper that meets a descriptor
    /// from a newer Lamp says so rather than guessing at it, because guessing
    /// here means serving the wrong library or the wrong policy.
    public static let currentVersion = 1

    public var version: Int
    public var libraryRootPath: String
    public var policyPath: String
    public var bundledModulesArchivePath: String?
    /// Whether apps other than Lamp may use the library through the helper.
    /// Off until the user turns it on.
    public var allowsExternalApps: Bool
    /// Whether those apps may *change* a writing, as against reading one.
    /// Its own switch, and its own default of off: reading a library and
    /// rewriting someone's prose are not the same risk, and turning on the
    /// first must not quietly grant the second.
    public var allowsExternalWriting: Bool
    /// Whether those apps may add a reading plan. Its own switch for the same
    /// reason, and a narrow one: a plan is a module Lamp makes from a
    /// description, so this grants adding something new and nothing else —
    /// never changing or removing what is already in the library.
    public var allowsExternalReadingPlans: Bool
    /// Whether an agent may start a new writing: one in a reader chat, which
    /// carries its conversation into it, or one in another app. Its own
    /// switch, off until turned on. It grants adding a writing that was not
    /// there, and nothing else — never changing one that was.
    public var allowsWritingStarts: Bool
    /// Lamp's skills the reader turned off in Settings, which the helper
    /// neither lists nor serves, as a skill or as a prompt. Written each time
    /// the settings are applied, so an app already connected sees the next
    /// change on its next call.
    public var skillsTurnedOff: [String]

    public init(
        version: Int = currentVersion,
        libraryRootPath: String,
        policyPath: String,
        bundledModulesArchivePath: String? = nil,
        allowsExternalApps: Bool = false,
        allowsExternalWriting: Bool = false,
        allowsExternalReadingPlans: Bool = false,
        allowsWritingStarts: Bool = false,
        skillsTurnedOff: [String] = []
    ) {
        self.version = version
        self.libraryRootPath = libraryRootPath
        self.policyPath = policyPath
        self.bundledModulesArchivePath = bundledModulesArchivePath
        self.allowsExternalApps = allowsExternalApps
        self.allowsExternalWriting = allowsExternalWriting
        self.allowsExternalReadingPlans = allowsExternalReadingPlans
        self.allowsWritingStarts = allowsWritingStarts
        self.skillsTurnedOff = skillsTurnedOff
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        libraryRootPath = try container.decode(String.self, forKey: .libraryRootPath)
        policyPath = try container.decode(String.self, forKey: .policyPath)
        bundledModulesArchivePath = try container.decodeIfPresent(
            String.self, forKey: .bundledModulesArchivePath
        )
        // Absent means off. A descriptor written before this field existed
        // must not read as permission nobody gave.
        allowsExternalApps = try container.decodeIfPresent(
            Bool.self, forKey: .allowsExternalApps
        ) ?? false
        allowsExternalWriting = try container.decodeIfPresent(
            Bool.self, forKey: .allowsExternalWriting
        ) ?? false
        allowsExternalReadingPlans = try container.decodeIfPresent(
            Bool.self, forKey: .allowsExternalReadingPlans
        ) ?? false
        allowsWritingStarts = try container.decodeIfPresent(
            Bool.self, forKey: .allowsWritingStarts
        ) ?? false
        // Absent means nothing is off, which is what a descriptor from before
        // this field said.
        skillsTurnedOff = try container.decodeIfPresent(
            [String].self, forKey: .skillsTurnedOff
        ) ?? []
    }

    public var libraryRootURL: URL {
        URL(fileURLWithPath: libraryRootPath, isDirectory: true)
    }

    public var policyURL: URL {
        URL(fileURLWithPath: policyPath)
    }

    public var bundledModulesArchiveURL: URL? {
        bundledModulesArchivePath.map { URL(fileURLWithPath: $0) }
    }
}

public enum LampAgentDescriptorStore {
    public static let filename = "agent-descriptor.json"

    public enum StoreError: Error, LocalizedError, Equatable {
        case missing(URL)
        case unreadable(URL)
        case unsupportedVersion(Int)
        case externalAppsNotAllowed

        public var errorDescription: String? {
            switch self {
            case .missing(let url):
                return """
                No Lamp descriptor at \(url.path). Open Lamp, then Settings › \
                Agent Access, to write one.
                """
            case .unreadable(let url):
                return "The Lamp descriptor at \(url.path) could not be read."
            case .unsupportedVersion(let version):
                return """
                The Lamp descriptor is version \(version), which this helper \
                does not understand. The app and its helper are from different \
                versions of Lamp.
                """
            case .externalAppsNotAllowed:
                return """
                Lamp is not set up for use from other apps. Turn on "Allow \
                other apps to read my library" in Lamp's Settings, under Agent \
                Access.
                """
            }
        }
    }

    /// `~/Library/Application Support/Lamp Bible`, as the slide studio's
    /// drafts use.
    public static func directoryURL(inApplicationSupport root: URL) -> URL {
        root.appendingPathComponent("Lamp Bible", isDirectory: true)
    }

    public static func url(inApplicationSupport root: URL) -> URL {
        directoryURL(inApplicationSupport: root).appendingPathComponent(filename)
    }

    /// This user's Application Support, which is where both the app and a
    /// helper launched by another app look. Nil only if the system has no
    /// such directory, in which case there is nowhere agreed to look.
    public static func defaultApplicationSupportURL(
        fileManager: FileManager = .default
    ) -> URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    @discardableResult
    public static func write(
        _ descriptor: LampAgentDescriptor,
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let directory = directoryURL(inApplicationSupport: root)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(filename)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(descriptor)
        data.append(0x0A)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    public static func read(
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws -> LampAgentDescriptor {
        let source = url(inApplicationSupport: root)
        guard fileManager.fileExists(atPath: source.path) else {
            throw StoreError.missing(source)
        }
        guard let data = try? Data(contentsOf: source),
              let descriptor = try? JSONDecoder().decode(LampAgentDescriptor.self, from: data)
        else {
            throw StoreError.unreadable(source)
        }
        guard descriptor.version <= LampAgentDescriptor.currentVersion else {
            throw StoreError.unsupportedVersion(descriptor.version)
        }
        return descriptor
    }

    /// The descriptor to serve an outside app from, or the reason not to.
    ///
    /// Separate from `read` because refusing an app the user has not allowed
    /// is not the same as failing to find the library, and the two want
    /// different things said to whoever is reading the helper's stderr.
    /// Changes only what is off of Lamp's skills in a descriptor already
    /// written, leaving the policy and every switch as they were published.
    /// A choice can change before the library has loaded its modules, and a
    /// whole publish then would narrow the module allowlist to nothing.
    /// Nothing is written where no descriptor is.
    public static func updateSkillsTurnedOff(
        _ names: Set<String>,
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws {
        guard var descriptor = try? read(inApplicationSupport: root, fileManager: fileManager),
              Set(descriptor.skillsTurnedOff) != names else { return }
        descriptor.skillsTurnedOff = names.sorted()
        try write(descriptor, inApplicationSupport: root, fileManager: fileManager)
    }

    public static func readForExternalUse(
        inApplicationSupport root: URL,
        fileManager: FileManager = .default
    ) throws -> LampAgentDescriptor {
        let descriptor = try read(inApplicationSupport: root, fileManager: fileManager)
        guard descriptor.allowsExternalApps else { throw StoreError.externalAppsNotAllowed }
        return descriptor
    }
}

/// Where the modules Lamp ships are found, by every Lamp process on this Mac.
///
/// They live in one compressed archive in the app's `Contents/Resources`,
/// which core unpacks into the library's `Bundled` folder on first use,
/// under its own lock (`LampLibrary.preparedBundledDatabaseURL`). A library
/// told nothing of the archive shows none of them, unpacked or not: the
/// golden deck's `lamp-mcp --build-deck` and `--render-deck`, given only
/// `--library-root`, could not read the KJV or count it (record 0110).
public enum LampBundledModules {
    public static let archiveName = "bundled_modules.db.zlib"

    /// The archive the running process ships with, or nil where it ships
    /// none (a test, or a SwiftPM build).
    public static var archiveURL: URL? {
        archiveURL(forExecutable: Bundle.main.executableURL)
    }

    /// The app (`Contents/MacOS/Lamp Bible`) and its helper
    /// (`Contents/Helpers/lamp-mcp`) both sit one folder below `Contents`,
    /// so one rule finds the archive for both. Links are followed first, so
    /// a helper reached through one still finds its own app.
    public static func archiveURL(forExecutable executableURL: URL?) -> URL? {
        guard let executable = executableURL?.resolvingSymlinksInPath() else { return nil }
        let archive = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent(archiveName)
        return FileManager.default.fileExists(atPath: archive.path) ? archive : nil
    }
}

/// The access policy Lamp writes for a library, and how it is read back.
public enum LampAgentAccessPolicyFile {
    /// Beside the library, in Lamp's own folder: where the app writes the
    /// policy its agent tools are started with.
    public static func url(libraryRootURL: URL) -> URL {
        libraryRootURL.deletingLastPathComponent()
            .appendingPathComponent("AgentAccessPolicy.json")
    }

    public struct Unreadable: Error, LocalizedError, Equatable {
        public let url: URL
        public let detail: String

        /// `JSONDecoder`'s own description of a missing key is "The data
        /// couldn't be read because it is missing", which says neither what
        /// data nor where it was; this names the file and how to mend it.
        public var errorDescription: String? {
            """
            The access policy at \(url.path) could not be read: \(detail) \
            Re-apply the agent access settings in Lamp to write it again.
            """
        }
    }

    public static func read(from url: URL) throws -> LampAgentAccessPolicy {
        try decoded(try bytes(of: url), from: url)
    }

    private static func bytes(of url: URL, reading: (URL) throws -> Data = { try Data(contentsOf: $0) }) throws -> Data {
        guard let data = try? reading(url) else {
            throw Unreadable(url: url, detail: "it could not be opened.")
        }
        return data
    }

    private static func decoded(_ data: Data, from url: URL) throws -> LampAgentAccessPolicy {
        do {
            return try JSONDecoder().decode(LampAgentAccessPolicy.self, from: data)
        } catch {
            throw Unreadable(url: url, detail: error.localizedDescription)
        }
    }

    /// The key naming the library a policy file was written for.
    static let libraryKey = "library"

    /// The file's bytes for `policy`, written for the library at
    /// `libraryRootURL`: the same bytes for equal policies, since the
    /// allowlist is a set and `.sortedKeys` orders keys, not arrays, and
    /// bound to its library by that folder's name (record 0110).
    ///
    /// By name, not by path or by an identifier kept inside the library: the
    /// file sits beside the library in one folder, so the name picks out the
    /// one folder it was written for, and a move of that folder with the
    /// library in it (to another Mac, another home) keeps both. A path would
    /// break on that move until Lamp wrote the file again; an identifier
    /// would be a new file in the library, and a copy of it would carry it.
    public static func encoded(_ policy: LampAgentAccessPolicy, libraryRootURL: URL) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(policy)
        ) as? [String: Any] else { throw Unreadable(url: url(libraryRootURL: libraryRootURL), detail: "it could not be encoded.") }
        if let allowed = object["allowedModuleIDs"] as? [String] {
            object["allowedModuleIDs"] = allowed.sorted()
        }
        object[libraryKey] = libraryRootURL.standardizedFileURL.lastPathComponent
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        data.append(0x0A)
        return data
    }

    public struct Unbound: Error, LocalizedError, Equatable {
        public let url: URL
        public let libraryRootURL: URL

        public var errorDescription: String? {
            """
            The access policy at \(url.path) was not written for the library at \(libraryRootURL.path). \
            Pass that library's policy with --policy.
            """
        }
    }

    /// The policy Lamp keeps for the library at `libraryRootURL`, found
    /// without being named: refused unless the file beside it says it was
    /// written for that library, so a second library or a backup in the same
    /// folder never runs under this one's grants.
    ///
    /// The file is read once, and the policy and its binding both taken from
    /// those bytes: read twice, a file replaced between the reads could pair
    /// one library's policy with another's name. `reading` is for a test.
    public static func readBound(
        libraryRootURL: URL,
        reading: (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) throws -> LampAgentAccessPolicy {
        let file = url(libraryRootURL: libraryRootURL)
        let data = try bytes(of: file, reading: reading)
        let policy = try decoded(data, from: file)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object[libraryKey] as? String == libraryRootURL.standardizedFileURL.lastPathComponent
        else { throw Unbound(url: file, libraryRootURL: libraryRootURL) }
        return policy
    }
}

/// How the deck commands an agent runs from a shell read a library: as Lamp's
/// own agent tools read it (record 0110).
public enum LampAgentDeckLibrary {
    /// The library a deck command run from a shell (`lamp-mcp --build-deck`
    /// or `--render-deck` with `--library-root`) reads translations through:
    /// the agent's, as Lamp's own agent tools read it (record 0110).
    ///
    /// - The bundled modules are those of the archive named, or else of the
    ///   one this process ships with (`LampBundledModules`), so a command
    ///   given only the library reads the KJV as the app does.
    /// - The policy is the one named, or else the one Lamp keeps for that
    ///   library, the file its agent tools are started with, if it was
    ///   written for that library (`readBound`). A library with no such
    ///   policy is refused, as an unreadable one is: an agent in a shell is
    ///   the very caller who names none, and it must not read more than
    ///   Lamp's tools would let it.
    public static func commandLibrary(
        libraryRoot: URL,
        bundledModulesArchive: URL? = nil,
        policyURL: URL? = nil,
        shippedArchive: URL? = LampBundledModules.archiveURL
    ) throws -> LampAgentLibrary {
        LampAgentLibrary(
            libraryRootURL: libraryRoot,
            bundledModulesArchiveURL: bundledModulesArchive ?? shippedArchive,
            policy: try policyURL.map(LampAgentAccessPolicyFile.read)
                ?? LampAgentAccessPolicyFile.readBound(libraryRootURL: libraryRoot)
        )
    }

    /// Charts worked out through an agent's library, which counts only the
    /// translations its policy permits and keeps the values of a chart
    /// naming any other. A refusal is said on the deck rather than
    /// swallowed: a refused policy would otherwise look like a deck whose
    /// charts are simply empty, and the agent would go looking at its own
    /// chart sources for the fault.
    public static func charts(
        from library: LampAgentLibrary
    ) -> @Sendable (LampPresentationDeck) async -> LampPresentationChartReport {
        { deck in
            do {
                return try await library.workingOutCharts(in: deck)
            } catch {
                return LampPresentationChartReport(
                    deck: deck,
                    issues: [.init(
                        severity: .warning,
                        path: "chart",
                        message: "Lamp did not work out this deck's charts: "
                            + error.localizedDescription
                    )],
                    changed: false
                )
            }
        }
    }
}
