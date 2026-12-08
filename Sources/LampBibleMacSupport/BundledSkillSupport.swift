import Foundation

/// The canonical study instructions, shared by workspace installation and MCP.
/// Reference files stay on demand rather than being inlined into every prompt.
public enum LampBundledSkills {
    /// The skills that ship with Lamp, by the folder name each has under
    /// `Resources/AgentSkills`, and what each one asks of the surface it is
    /// installed on.
    ///
    /// Written down once, and every rule reads it: a built-in is kept out of
    /// the custom catalog, refused by every editing path, left out of the sync
    /// export, and given to a surface only through `names(for:)`. Kept here,
    /// not on `WorkspaceSkillStore`, because the `lamp-mcp` helper is built
    /// from this file and not that one. A skill added to the resources but not here becomes editable and
    /// syncable, which is how a reader's copy silently diverges from the one
    /// their build ships.
    public static let table: [LampBundledSkill] = [
        LampBundledSkill(
            name: "build-lamp-deck", title: "Build a slide deck",
            writesFiles: true, installsInWorkspace: true, readableOutside: true, canBeTurnedOff: true
        ),
        LampBundledSkill(
            name: "import-lamp-writing", title: "Import writings",
            writesFiles: true, installsInWorkspace: false, readableOutside: true, canBeTurnedOff: false
        ),
        LampBundledSkill(
            name: "original-languages", title: "Read the Hebrew or Greek",
            writesFiles: false, installsInWorkspace: true, readableOutside: true, canBeTurnedOff: true
        ),
        LampBundledSkill(
            name: "sola-scriptura", title: "Audit against scripture alone",
            writesFiles: false, installsInWorkspace: true, readableOutside: true, canBeTurnedOff: true
        ),
    ]

    public static var names: Set<String> { Set(table.map(\.name)) }

    /// The one answer to which of Lamp's skills a surface is given.
    ///
    /// `offEverywhere` is what the reader turned off in Settings, and
    /// `offOnSurface` what they turned off for this surface alone. Off wins:
    /// a skill off in either is not given, and one Lamp needs on
    /// (`canBeTurnedOff == false`) is given whatever either says.
    public static func names(
        for surface: LampSkillSurface,
        offEverywhere: Set<String> = [],
        offOnSurface: Set<String> = []
    ) -> Set<String> {
        let off = offEverywhere.union(offOnSurface)
        return Set(table.lazy.filter { skill in
            skill.belongs(on: surface) && !(skill.canBeTurnedOff && off.contains(skill.name))
        }.map(\.name))
    }

    /// What an app outside Lamp can read with `read_skill`: the study skills,
    /// the writing import's format, and the deck format an import's decks are
    /// built to, which such an app needs and has no workspace to find them in.
    public static var externalSkillNames: Set<String> {
        names(for: .connectedApp)
    }

    public static var catalogURL: URL? {
        #if SWIFT_PACKAGE
        let resources = Bundle.module.resourceURL
        #else
        let resources = Bundle.main.resourceURL
        #endif
        return catalogURL(resourceURL: resources, executableURL: Bundle.main.executableURL)
    }

    /// Native app resources, an embedded Contents/Helpers executable, or a
    /// standalone helper with its catalog beside it. Never consult the cwd.
    static func catalogURL(resourceURL: URL?, executableURL: URL?) -> URL? {
        var candidates = resourceURL.map { [$0.appendingPathComponent("AgentSkills")] } ?? []
        if let executableDirectory = executableURL?.deletingLastPathComponent() {
            candidates += [
                executableDirectory.deletingLastPathComponent()
                    .appendingPathComponent("Resources/AgentSkills"),
                executableDirectory.appendingPathComponent("AgentSkills"),
            ]
        }
        return candidates.first {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    public static func read(
        name: String, file: String = "SKILL.md", catalogURL: URL? = LampBundledSkills.catalogURL
    ) throws -> String {
        guard externalSkillNames.contains(name), let catalogURL else {
            throw SkillError.unavailable(name)
        }
        return try read(file: file, inside: catalogURL.appendingPathComponent(name))
    }

    /// One of Lamp's skills, as the editor shows it: SKILL.md, then each
    /// Markdown reference, read from the catalog this build ships.
    public static func markdownFiles(
        ofSkill name: String, catalogURL: URL? = LampBundledSkills.catalogURL
    ) -> [(path: String, text: String)] {
        guard names.contains(name), let catalogURL else { return [] }
        let directory = catalogURL.appendingPathComponent(name, isDirectory: true)
        let prefix = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard let walk = FileManager.default.enumerator(
            at: directory.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [(path: String, text: String)] = []
        for case let url as URL in walk where url.pathExtension.lowercased() == "md" {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix), let text = try? read(file: String(path.dropFirst(prefix.count)), inside: directory)
            else { continue }
            files.append((String(path.dropFirst(prefix.count)), text))
        }
        return files.sorted { ($0.path == "SKILL.md" ? 0 : 1, $0.path) < ($1.path == "SKILL.md" ? 0 : 1, $1.path) }
    }

    /// Also used for installed workspace skills, keeping the confinement rule
    /// identical for bundled references and user-defined skills.
    public static func read(file: String, inside directory: URL) throws -> String {
        guard file.hasSuffix(".md"), !file.hasPrefix("/"),
              !file.split(separator: "/").contains("..") else {
            throw SkillError.invalidPath
        }
        let folder = directory.resolvingSymlinksInPath().standardizedFileURL
        let target = directory.appendingPathComponent(file)
            .resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(folder.path + "/") else {
            throw SkillError.invalidPath
        }
        return try String(contentsOf: target, encoding: .utf8)
    }

    public enum SkillError: Error, LocalizedError {
        case unavailable(String)
        case invalidPath

        public var errorDescription: String? {
            switch self {
            case .unavailable(let name): "The bundled skill \(name) is unavailable."
            case .invalidPath: "A skill reference must be a Markdown path inside that skill."
            }
        }
    }
}

/// Where an agent is given skills.
public enum LampSkillSurface: Sendable, CaseIterable {
    /// A writing's workspace, its chat and its Terminal.
    case writing
    /// A reader chat, which cannot write anything.
    case readerChat
    /// An app outside Lamp reading `read_skill` with no workspace of its own.
    case connectedApp
}

/// One of the skills that ship with Lamp.
public struct LampBundledSkill: Equatable, Sendable {
    public let name: String
    /// What Settings calls it.
    public let title: String
    /// Keeps a skill out of a read-only surface. A reader chat cannot write
    /// anything, and a skill whose steps end in a file is worse there than
    /// no skill at all: the agent follows it and fails at the last step,
    /// having spent the reader's time.
    public let writesFiles: Bool
    /// A separate question from `writesFiles`, because writing a file is not
    /// the same as belonging to a writing. `import-lamp-writing` builds its
    /// bundle outside the library and brings in writings that do not exist
    /// yet, so no one writing's workspace is its home. It is read from the
    /// bundled catalog instead, wherever `read_skill` is offered alongside the
    /// import tools.
    public let installsInWorkspace: Bool
    /// Whether an app outside Lamp may read it with `read_skill`.
    public let readableOutside: Bool
    /// Whether the reader may take it away. `import-lamp-writing` is the
    /// format Add to Library's import is built to, so it stays.
    public let canBeTurnedOff: Bool

    func belongs(on surface: LampSkillSurface) -> Bool {
        switch surface {
        case .writing: installsInWorkspace
        case .readerChat: !writesFiles
        case .connectedApp: readableOutside
        }
    }
}

/// What the reader chose in Settings for Lamp's own skills: off everywhere,
/// or kept to writings and out of reader chats.
///
/// Each choice is its own boolean in the Mac's settings, which sync per key
/// (`LampPortableSettingsCodec.syncedKeys`). Absent means on, so a Mac whose
/// build never knew a key changes nothing. Turning a skill back on writes
/// `false` rather than removing the key: a key a Mac's settings lack is no
/// news to the others, so a removal would never reach them.
///
/// The reader's own skills are off in reader chats until chosen there, and
/// the ones chosen are one list of names (`readerNamesKey`), because their
/// names are the reader's and cannot be listed in core.
public struct LampSkillChoices: Equatable, Sendable {
    public var offEverywhere: Set<String>
    public var offInReaderChats: Set<String>
    /// The reader's own skills a reader chat is given. A writing is given one
    /// only when it is ticked there, whatever this says.
    public var yourSkillsInReaderChats: Set<String>

    public init(
        offEverywhere: Set<String> = [],
        offInReaderChats: Set<String> = [],
        yourSkillsInReaderChats: Set<String> = []
    ) {
        self.offEverywhere = offEverywhere
        self.offInReaderChats = offInReaderChats
        self.yourSkillsInReaderChats = yourSkillsInReaderChats
    }

    public static let readerNamesKey = "agent.skills.readerNames"

    public static func offKey(_ name: String) -> String { "agent.skills.off.\(name)" }
    public static func readerOffKey(_ name: String) -> String { "agent.skills.readerOff.\(name)" }

    /// Every key a choice is kept under: one for each skill that can be
    /// turned off, and a reader-chat one for each that a reader chat is
    /// given at all.
    public static var keys: [String] {
        LampBundledSkills.table.filter(\.canBeTurnedOff).flatMap { skill in
            [offKey(skill.name)] + (skill.belongs(on: .readerChat) ? [readerOffKey(skill.name)] : [])
        } + [readerNamesKey]
    }

    public static func current(defaults: UserDefaults = .standard) -> LampSkillChoices {
        let skills = LampBundledSkills.table.filter(\.canBeTurnedOff)
        return LampSkillChoices(
            offEverywhere: Set(skills.lazy.filter { defaults.bool(forKey: offKey($0.name)) }.map(\.name)),
            offInReaderChats: Set(skills.lazy.filter {
                $0.belongs(on: .readerChat) && defaults.bool(forKey: readerOffKey($0.name))
            }.map(\.name)),
            yourSkillsInReaderChats: Set(defaults.stringArray(forKey: readerNamesKey) ?? [])
        )
    }

    /// The skills a surface is given under these choices.
    public func bundledSkillNames(for surface: LampSkillSurface) -> Set<String> {
        LampBundledSkills.names(
            for: surface,
            offEverywhere: offEverywhere,
            offOnSurface: surface == .readerChat ? offInReaderChats : []
        )
    }

    /// Where a skill is used, as Settings offers it.
    public enum Use: String, CaseIterable, Sendable {
        case writingsAndReaderChats
        case writingsOnly
        case off
    }

    public func use(of name: String) -> Use {
        if offEverywhere.contains(name) { return .off }
        if offInReaderChats.contains(name) { return .writingsOnly }
        return .writingsAndReaderChats
    }

    /// Puts one of the reader's own skills in reader chats or takes it out.
    /// An empty list is written as one, not removed, for the same reason as
    /// `false` is.
    public static func setInReaderChats(
        _ inReaderChats: Bool, yourSkill name: String, defaults: UserDefaults = .standard
    ) {
        guard !LampBundledSkills.names.contains(name) else { return }
        var names = Set(defaults.stringArray(forKey: readerNamesKey) ?? [])
        // Written only when it changes: an empty list written for a skill
        // that was never in it reads as this Mac's own edit, and would be
        // published over another Mac's choice.
        let before = names
        if inReaderChats { names.insert(name) } else { names.remove(name) }
        guard names != before else { return }
        defaults.set(names.sorted(), forKey: readerNamesKey)
    }

    /// Writes one skill's choice, each of its keys explicitly.
    public static func set(_ use: Use, for name: String, defaults: UserDefaults = .standard) {
        guard let skill = LampBundledSkills.table.first(where: { $0.name == name }),
              skill.canBeTurnedOff else { return }
        defaults.set(use == .off, forKey: offKey(name))
        if skill.belongs(on: .readerChat) {
            defaults.set(use == .writingsOnly, forKey: readerOffKey(name))
        }
    }
}
