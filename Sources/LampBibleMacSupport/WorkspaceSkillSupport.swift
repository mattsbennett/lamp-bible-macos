import CryptoKit
import Foundation
import LampCore
import LampModuleKit

public struct WorkspaceSkillDefinition: Equatable, Identifiable, Sendable {
    public let name: String
    public let description: String
    public let instructions: String
    public let directoryURL: URL

    public init(name: String, description: String, instructions: String, directoryURL: URL) {
        self.name = name
        self.description = description
        self.instructions = instructions
        self.directoryURL = directoryURL
    }

    public var id: String { name }
}

public struct WorkspaceSkillSelection: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let names: [String]

    public init(names: some Sequence<String>) {
        formatVersion = 1
        self.names = Array(Set(names)).sorted()
    }
}

/// Owns the library-wide custom-skill catalog and materializes each workspace's
/// selected skills into the provider-specific directories expected by agents.
public enum WorkspaceSkillStore {
    public static let selectionFilename = "enabled-skills.json"

    private static let catalogDirectoryName = "AgentSkills"

    /// Lamp's own skills; see `LampBundledSkills.table`.
    public static var bundledSkills: [LampBundledSkill] { LampBundledSkills.table }

    public static var bundledSkillNames: Set<String> { LampBundledSkills.names }

    /// See `LampBundledSkills.names(for:offEverywhere:offOnSurface:)`.
    public static func bundledSkillNames(
        for surface: LampSkillSurface,
        offEverywhere: Set<String> = [],
        offOnSurface: Set<String> = []
    ) -> Set<String> {
        LampBundledSkills.names(for: surface, offEverywhere: offEverywhere, offOnSurface: offOnSurface)
    }

    private static var builtInSkillNames: Set<String> { bundledSkillNames }

    /// Brings a workspace's copy of each named bundled skill up to the one this
    /// build ships, into every provider directory, and takes out the bundled
    /// skills this surface is not given. Returns what it wrote.
    ///
    /// Replacing rather than only installing when absent: a workspace used to
    /// keep whatever it was given on the day it was created, so an agent months
    /// later was reading instructions for an older renderer with no way to tell.
    /// These skills are Lamp's to own, so replacing one loses nothing of the
    /// reader's. A skill already identical is left alone, since copying it
    /// would change its modification date for nothing.
    @discardableResult
    /// Outside `WritingWorkspaceFiles`, deliberately: this installs bundled
    /// skills into whatever skills directories it is given, and the reader's
    /// chat workspaces — which are not a writing's — are its other caller.
    /// The writing-workspace paths that reach it (`migrateWorkspaceSkills`,
    /// `synchronizeWorkspace`) are on the owner themselves, so the work is
    /// serialised where it touches a writing.
    public static func installBundledSkills(
        named names: Set<String>,
        from catalog: URL?,
        intoSkillDirectoriesOf workspace: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        guard let catalog else { return [] }
        // Every provider folder reached from the workspace through real
        // folders, none of them a link — `.agents` too, not only `skills`:
        // an agent in a writing's Terminal can make one, and the removal and
        // copy below would then act on whatever it points at.
        for root in [codexSkillsDirectory(in: workspace), claudeSkillsDirectory(in: workspace)]
        where fileManager.fileExists(atPath: root.deletingLastPathComponent().path)
            || (try? root.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            guard isConfined(root.deletingLastPathComponent(), in: workspace, fileManager: fileManager) else {
                throw unsafeSkillStorageError()
            }
        }
        // `names` is the whole set this surface is to have, so a bundled skill
        // left out of it is taken away rather than left behind. Without this a
        // skill dropped from a surface — `import-lamp-writing`, when it stopped
        // belonging to one writing's workspace — would sit in every workspace
        // that ever had it, frozen at the build that put it there, and be
        // preferred by `read_skill` over the bundle it was moved to. Only
        // bundled names are removed: a custom skill cannot carry one.
        for name in bundledSkillNames.subtracting(names).sorted() {
            for root in [codexSkillsDirectory(in: workspace), claudeSkillsDirectory(in: workspace)] {
                // Confined the same way the custom-skill sweep is: a provider
                // directory that is a link leads the delete out of the
                // workspace, and this one runs on a reader chat's folder too.
                guard isSafeDirectory(root, fileManager: fileManager) else { continue }
                let stale = root.appendingPathComponent(name, isDirectory: true)
                guard isSafeDirectory(stale, fileManager: fileManager) else { continue }
                try fileManager.removeItem(at: stale)
            }
        }
        var installed: [String] = []
        for name in names.sorted() {
            let source = catalog.appendingPathComponent(name, isDirectory: true)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            var wrote = false
            for root in [codexSkillsDirectory(in: workspace), claudeSkillsDirectory(in: workspace)] {
                let destination = root.appendingPathComponent(name, isDirectory: true)
                if fileManager.fileExists(atPath: destination.path) {
                    guard try treeDigest(of: source, fileManager: fileManager)
                        != treeDigest(of: destination, fileManager: fileManager) else { continue }
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
                try fileManager.copyItem(at: source, to: destination)
                wrote = true
            }
            if wrote { installed.append(name) }
        }
        return installed
    }

    /// What `restoreSkillCopies` did.
    public struct SkillRestoration: Equatable, Sendable {
        /// The copies made again, by path in the workspace.
        public var restored: [String] = []
        /// Why some couldn't be, each in a sentence.
        public var failures: [String] = []
    }

    /// A writing's copies of its skills put back as Lamp makes them, after a
    /// turn: each of Lamp's own in `bundled`, from `bundledCatalog`, and each
    /// of the writer's own the writing has ticked, from the library's
    /// catalog, in both provider folders. A copy that differs from its source
    /// at all (`copyDigest`), or is missing, is made again whole, as
    /// preparing the workspace replaces one; one that matches is left alone.
    /// Nothing else in those folders is touched: a skill the writing isn't
    /// given, or a folder the agent made, stays. One that can't be put back
    /// is said and the rest are still tried. A selection that can't be read
    /// is said too, and Lamp's own skills are still put back.
    ///
    /// Reads of the workspace's copies are bounded by `budget`
    /// (`LampWorkspaceFile.ReadBudget`); a copy past it counts as not Lamp's
    /// and is made again. `known` gives copies already read in this check,
    /// by path (`skillCopyDigests`), so none is read twice: `paths` those
    /// looked at, `digests` what was there.
    ///
    /// The new copy is made in a folder of Lamp's own on the same volume,
    /// then the old one is moved out and the new one in, each by a rename
    /// within the provider folder opened without following a link
    /// (`LampWorkspaceFile.openFolder`): `.agents` or `.claude` made a link
    /// meanwhile can't lead a removal or a copy out of the writing.
    @WritingWorkspaceFiles
    public static func restoreSkillCopies(
        in workspaceURL: URL,
        libraryRootURL: URL,
        bundled: Set<String>,
        from bundledCatalog: URL?,
        budget: LampWorkspaceFile.ReadBudget = .init(),
        known: (paths: Set<String>, digests: [String: String])? = nil,
        fileManager: FileManager = .default
    ) -> SkillRestoration {
        var result = SkillRestoration()
        let workspace: URL
        do {
            workspace = try validatedWorkspace(
                workspaceURL, libraryRootURL: libraryRootURL, fileManager: fileManager, createIfNeeded: false
            )
        } catch {
            result.failures.append(error.localizedDescription)
            return result
        }
        // Lamp's own are still put back: which of them the writing has
        // doesn't come from the selection's list of the writer's own.
        var ticked: Set<String> = []
        do {
            ticked = try enabledSkillNames(in: workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)
        } catch {
            result.failures.append("Lamp couldn’t read which of your own skills this writing has, so it put back only its own (\(error.localizedDescription)).")
        }
        var sources: [(name: String, url: URL)] = []
        if let bundledCatalog {
            for name in bundled.intersection(builtInSkillNames).sorted() {
                sources.append((name, bundledCatalog.appendingPathComponent(name, isDirectory: true)))
            }
        }
        let catalog = catalogDirectory(in: libraryRootURL)
        for name in ticked.subtracting(builtInSkillNames).sorted() {
            let source = catalog.appendingPathComponent(name, isDirectory: true)
            if (try? definition(in: source)) != nil { sources.append((name, source)) }
        }
        for (folder, root) in skillFolders(in: workspace) {
            for source in sources {
                // A source Lamp can't read whole is one it can't vouch for.
                guard let wanted = copyDigest(of: source.url, fileManager: fileManager), wanted != copyTooLarge else { continue }
                let path = "\(folder)/\(source.name)"
                guard case .success(let opened) = LampWorkspaceFile.openFolder(of: path, in: workspace, creating: true) else {
                    result.failures.append("\(folder) in this writing is not a plain folder, so Lamp did not write into it.")
                    break
                }
                let rootFolder = opened.folder
                defer { close(rootFolder) }
                let current = known.flatMap { $0.paths.contains(path) ? .some($0.digests[path]) : nil }
                    ?? placeDigest(of: root.appendingPathComponent(source.name, isDirectory: true), budget: budget, fileManager: fileManager)
                if current == wanted { continue }
                do {
                    try replaceCopy(named: source.name, in: rootFolder, with: source.url, near: workspace, fileManager: fileManager)
                    result.restored.append(path)
                } catch {
                    result.failures.append("\(path): \(error.localizedDescription)")
                }
            }
        }
        return result
    }

    /// Puts a copy of `source` at `name` in the opened folder, by renames
    /// alone (`restoreSkillCopies`).
    private static func replaceCopy(
        named name: String, in folder: Int32, with source: URL, near workspace: URL, fileManager: FileManager
    ) throws {
        let staging = try fileManager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: workspace, create: true
        )
        var keep = false
        defer { if !keep { try? fileManager.removeItem(at: staging) } }
        try safeCopyDirectory(from: source, to: staging.appendingPathComponent("new", isDirectory: true), fileManager: fileManager)
        let stage = open(staging.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stage >= 0 else { throw unsafeSkillStorageError() }
        defer { close(stage) }
        if let failure = moveIntoPlace(named: name, in: folder, from: stage) {
            // The old copy couldn't be moved back either: the staging folder,
            // which holds it, is kept rather than removed with it.
            if failure.stranded { keep = true }
            throw POSIXError(POSIXErrorCode(rawValue: failure.error) ?? .EIO)
        }
    }

    /// Moves `new` in `stage` to `name` in `folder`, whatever was there (a
    /// link included) moved out whole to `old` in `stage` first. Where the
    /// new one can't be moved in, the old one is moved back, so a failure
    /// leaves the folder as it was rather than without the copy. The error
    /// number, and whether the old one is left in `stage` (`stranded`),
    /// where neither move worked; nil where the new one is in.
    static func moveIntoPlace(
        named name: String, in folder: Int32, from stage: Int32,
        rename: (Int32, String, Int32, String) -> Int32 = { renameat($0, $1, $2, $3) }
    ) -> (error: Int32, stranded: Bool)? {
        var info = stat()
        let hadOne = fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0
        if hadOne {
            guard rename(folder, name, stage, "old") == 0 else { return (errno, false) }
        }
        guard rename(stage, "new", folder, name) == 0 else {
            let failure = errno
            return (failure, hadOne && rename(stage, "old", folder, name) != 0)
        }
        return nil
    }

    /// The copies of the skills `names` in both provider folders, by path in
    /// the workspace (`placeDigest`): a copy as `copyDigest` reads it, and
    /// anything else at its place, a file or a link, as what it is; a copy
    /// that isn't there is left out, and so is a provider folder that isn't
    /// reached through plain folders. What a turn's end is compared with.
    @WritingWorkspaceFiles
    public static func skillCopyDigests(
        named names: Set<String>, in workspace: URL,
        budget: LampWorkspaceFile.ReadBudget = .init(), fileManager: FileManager = .default
    ) -> [String: String] {
        var digests: [String: String] = [:]
        for (folder, root) in skillFolders(in: workspace) where isConfined(root, in: workspace, fileManager: fileManager) {
            for name in names.sorted() where isValidSkillName(name) {
                digests["\(folder)/\(name)"] = placeDigest(
                    of: root.appendingPathComponent(name, isDirectory: true), budget: budget, fileManager: fileManager
                )
            }
        }
        return digests
    }

    /// The paths `skillCopyDigests` looks at for `names`, whatever is there.
    @WritingWorkspaceFiles
    public static func skillCopyPaths(
        named names: Set<String>, in workspace: URL, fileManager: FileManager = .default
    ) -> Set<String> {
        var paths: Set<String> = []
        for (folder, root) in skillFolders(in: workspace) where isConfined(root, in: workspace, fileManager: fileManager) {
            for name in names where isValidSkillName(name) { paths.insert("\(folder)/\(name)") }
        }
        return paths
    }

    /// What is at a copy's place in the workspace: a folder as `copyDigest`
    /// reads it, anything else as `LampWorkspaceFile.digest(of:budget:)`
    /// does, never equal to a folder's. Nil where nothing is.
    static func placeDigest(
        of place: URL, budget: LampWorkspaceFile.ReadBudget?, fileManager: FileManager = .default
    ) -> String? {
        if isSafeDirectory(place, fileManager: fileManager) {
            return copyDigest(of: place, fileManager: fileManager, budget: budget)
        }
        return LampWorkspaceFile.digest(of: place, budget: budget).map { "not a folder:" + $0 }
    }

    /// The writer's own skills a writing has ticked, as its selection names
    /// them; none where there is no selection or it can't be read.
    @WritingWorkspaceFiles
    public static func tickedSkillNames(in workspace: URL, libraryRootURL: URL) -> Set<String> {
        (try? enabledSkillNames(in: workspace, libraryRootURL: libraryRootURL)) ?? []
    }

    private static func skillFolders(in workspace: URL) -> [(String, URL)] {
        [(".agents/skills", codexSkillsDirectory(in: workspace)), (".claude/skills", claudeSkillsDirectory(in: workspace))]
    }

    /// A skill folder past this many entries is no copy Lamp made.
    static let copyEntryLimit = 4096

    /// What `copyDigest` gives a folder past `copyEntryLimit` entries: a
    /// copy that large is never a source's, and a source that large is not
    /// put back.
    static let copyTooLarge = "too many entries"

    /// A skill folder's whole contents as one digest: every entry by its
    /// path, hidden ones too, a file by its bytes (read in pieces), a link by
    /// where it points, anything else by its kind. Each entry is its path's
    /// length, the path and its digest, so no two folders read the same. Nil
    /// for a folder that isn't there or is a link. Files are read within
    /// `budget`, where there is one (`LampWorkspaceFile.ReadBudget`).
    static func copyDigest(
        of directory: URL, fileManager: FileManager = .default, budget: LampWorkspaceFile.ReadBudget? = nil
    ) -> String? {
        guard isSafeDirectory(directory, fileManager: fileManager) else { return nil }
        let prefix = directory.standardizedFileURL.path + "/"
        var entries: [String] = []
        // Links are listed, never followed.
        let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil, options: [])
        while let url = enumerator?.nextObject() as? URL {
            guard entries.count < copyEntryLimit else { return copyTooLarge }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            entries.append("\(relative.utf8.count):\(relative)\(LampWorkspaceFile.digest(of: url, budget: budget) ?? "gone")")
        }
        return hexDigest(of: Data(entries.sorted().joined(separator: "\n").utf8))
    }

    /// Identifies a skill folder by its relative paths and the contents of each
    /// file, so a changed reference file counts as a change even though
    /// `SKILL.md` did not move. Modification dates are no use here: copying
    /// sets its own.
    ///
    /// Each file is hashed rather than measured. Keyed on byte counts, as this
    /// was until 2026-11-04, an edit that happened to preserve a file's length
    /// — a corrected word, a reworded line, a typo — was no change at all, and
    /// the workspace went on serving an agent the copy it already had while the
    /// install reported that nothing needed doing.
    static func treeDigest(of directory: URL, fileManager: FileManager = .default) throws -> String {
        let root = directory.standardizedFileURL.path
        var entries: [String] = []
        let files = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        while let url = files?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
            entries.append("\(relative):\(try streamedDigest(of: url))")
        }
        return hexDigest(of: Data(entries.sorted().joined(separator: "\n").utf8))
    }

    /// A file's digest, read in pieces: a skill folder can hold a large file,
    /// and this runs as a Terminal opens.
    private static func streamedDigest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDigest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func catalogDirectory(in libraryRootURL: URL) -> URL {
        libraryRootURL.standardizedFileURL
            .appendingPathComponent(catalogDirectoryName, isDirectory: true)
    }

    public static func selectionURL(in workspaceURL: URL) -> URL {
        workspaceURL.standardizedFileURL
            .appendingPathComponent(".lamp", isDirectory: true)
            .appendingPathComponent(selectionFilename)
    }

    public static func isValidSkillName(_ name: String) -> Bool {
        guard (1...64).contains(name.count) else { return false }
        return name.range(
            of: "^[a-z0-9]+(?:-[a-z0-9]+)*$",
            options: .regularExpression
        ) != nil
    }

    @WritingWorkspaceFiles
    public static func catalogSkills(
        in libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws -> [WorkspaceSkillDefinition] {
        let root = catalogDirectory(in: libraryRootURL)
        guard isSafeDirectory(root, fileManager: fileManager) else { return [] }
        return try childSkillDirectories(in: root, fileManager: fileManager)
            .filter { !builtInSkillNames.contains($0.lastPathComponent) }
            .compactMap { directory in
                try definition(in: directory)
            }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @WritingWorkspaceFiles
    public static func enabledSkillNames(
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws -> Set<String> {
        _ = try validatedWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager,
            createIfNeeded: false
        )
        let manifest = selectionURL(in: workspaceURL)
        guard fileManager.fileExists(atPath: manifest.path) else { return [] }
        let values = try manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw unsafeSkillStorageError()
        }
        let selection = try JSONDecoder().decode(
            WorkspaceSkillSelection.self,
            from: Data(contentsOf: manifest)
        )
        guard selection.formatVersion == 1 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: "The workspace skill selection uses an unsupported format.",
            ])
        }
        return Set(selection.names.filter(isValidSkillName))
    }

    // MARK: A writing's own choice of Lamp's skills

    /// A writing turns one of Lamp's skills off for itself with an
    /// `off:<name>` entry among its selection's names. An older Mac reads
    /// only valid skill names, so it ignores these and serves nothing
    /// different; if it rewrites the selection — the reader ticking a skill
    /// in that writing on that Mac — they are dropped and the writing's
    /// built-ins come back on, visibly. No new file, which an older Mac would
    /// fetch and never place, on every pass (`decisions/0050`).
    public static let offMarkerPrefix = "off:"

    /// The `off:` entries among a selection's names whose name could be a
    /// skill's, kept verbatim whether or not this build ships that skill: a
    /// later build may. Anything else that starts so is dropped.
    private static func offMarkers(in names: [String]) -> Set<String> {
        Set(names.filter {
            $0.hasPrefix(offMarkerPrefix) && isValidSkillName(String($0.dropFirst(offMarkerPrefix.count)))
        })
    }

    /// The selection's names as written, `off:` entries and all; none if
    /// there is no selection yet.
    private static func rawSelectionNames(in workspace: URL, fileManager: FileManager) throws -> [String] {
        let manifest = selectionURL(in: workspace)
        guard fileManager.fileExists(atPath: manifest.path) else { return [] }
        let values = try manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw unsafeSkillStorageError()
        }
        let selection = try JSONDecoder().decode(WorkspaceSkillSelection.self, from: Data(contentsOf: manifest))
        guard selection.formatVersion == 1 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: "The workspace skill selection uses an unsupported format.",
            ])
        }
        return selection.names
    }

    /// Lamp's skills this writing has turned off for itself: only those the
    /// table says a writing has and may turn off, matched by name, never
    /// looked up as a path.
    @WritingWorkspaceFiles
    public static func builtInSkillsOff(in workspace: URL, fileManager: FileManager = .default) throws -> Set<String> {
        let switchable = Set(LampBundledSkills.table.lazy
            .filter { $0.installsInWorkspace && $0.canBeTurnedOff }.map(\.name))
        return Set(offMarkers(in: try rawSelectionNames(in: workspace, fileManager: fileManager))
            .map { String($0.dropFirst(offMarkerPrefix.count)) })
            .intersection(switchable)
    }

    /// Turns one of Lamp's skills on or off for this writing alone. Its copy
    /// is installed or taken out by the caller's next preparation.
    @WritingWorkspaceFiles
    public static func setBuiltInSkill(
        _ name: String,
        on: Bool,
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        guard LampBundledSkills.table.contains(where: {
            $0.name == name && $0.installsInWorkspace && $0.canBeTurnedOff
        }) else { return }
        _ = try validatedWorkspace(
            workspaceURL, libraryRootURL: libraryRootURL, fileManager: fileManager, createIfNeeded: true
        )
        var markers = offMarkers(in: try rawSelectionNames(in: workspaceURL, fileManager: fileManager))
        if on { markers.remove(offMarkerPrefix + name) } else { markers.insert(offMarkerPrefix + name) }
        let enabled = try enabledSkillNames(in: workspaceURL, libraryRootURL: libraryRootURL, fileManager: fileManager)
        try writeSelection(enabled, offMarkers: markers, in: workspaceURL, fileManager: fileManager)
    }

    /// Migrates custom skills from the former workspace-owned layout on first
    /// use. Conflicting definitions are retained under a unique skill name.
    @WritingWorkspaceFiles
    public static func migrateWorkspaceSkills(
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let workspace = try validatedWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager,
            createIfNeeded: true
        )
        let manifest = selectionURL(in: workspace)
        guard !fileManager.fileExists(atPath: manifest.path) else {
            try synchronizeWorkspace(
                workspace,
                libraryRootURL: libraryRootURL,
                fileManager: fileManager
            )
            return
        }

        var enabled: Set<String> = []
        let legacyRoot = codexSkillsDirectory(in: workspace)
        if isSafeDirectory(legacyRoot, fileManager: fileManager) {
            for source in try childSkillDirectories(in: legacyRoot, fileManager: fileManager)
            where !builtInSkillNames.contains(source.lastPathComponent) {
                let importedName = try importLegacySkill(
                    from: source,
                    libraryRootURL: libraryRootURL,
                    fileManager: fileManager
                )
                enabled.insert(importedName)
            }
        }
        try writeSelection(enabled, in: workspace, fileManager: fileManager)
        try synchronizeWorkspace(
            workspace,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    public static func migrateAllWorkspaces(
        in libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let root = devotionalWorkspacesDirectory(in: libraryRootURL)
        guard isSafeDirectory(root, fileManager: fileManager) else { return }
        for workspace in try safeChildDirectories(in: root, fileManager: fileManager) {
            try migrateWorkspaceSkills(
                in: workspace,
                libraryRootURL: libraryRootURL,
                fileManager: fileManager
            )
        }
    }

    /// `isNew` refuses a name the catalog already holds: a skill made from
    /// scratch under one would silently write over that skill, in every
    /// writing that uses it.
    @discardableResult
    @WritingWorkspaceFiles
    public static func saveSkill(
        name: String,
        description: String,
        instructions: String,
        in libraryRootURL: URL,
        isNew: Bool = false,
        fileManager: FileManager = .default
    ) throws -> WorkspaceSkillDefinition {
        guard isValidSkillName(name) else { throw invalidSkillNameError() }
        // A folder with files but no SKILL.md is what a removal left of an
        // edit it did not see (`decisions/0049`): a new skill under the name
        // takes those files in, which is how the edit is recovered, and the
        // editor shows them. Refusing the name would keep it for ever.
        let folder = catalogDirectory(in: libraryRootURL).appendingPathComponent(name, isDirectory: true)
        // Only where SKILL.md is truly absent: one that is there but can't be
        // read is somebody's skill, not leftovers, and is never written over.
        var skillInfo = stat()
        if isNew, lstat(folder.appendingPathComponent("SKILL.md").path, &skillInfo) == 0,
           try definition(in: folder) == nil {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "There is already a skill called \(name) that Lamp can't read. Choose another name.",
            ])
        }
        if isNew, let existing = try definition(in: folder) {
            // The same skill saved again is not a clash: a sheet whose save
            // went through but whose next step failed is retried with what it
            // holds. Left as it is, so nothing the file holds besides is lost.
            guard existing.description != description
                    || existing.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                        != instructions.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return existing
            }
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "You already have a skill called \(name). Edit that one, or choose another name.",
            ])
        }
        guard !builtInSkillNames.contains(name) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Built-in skills can be viewed but not changed.",
            ])
        }
        let catalog = catalogDirectory(in: libraryRootURL)
        try ensureSafeDirectory(catalog, fileManager: fileManager)
        let directory = catalog.appendingPathComponent(name, isDirectory: true)
        try ensureSafeDirectory(directory, fileManager: fileManager)
        let document = skillDocument(
            name: name,
            description: description,
            instructions: instructions
        )
        try document.write(
            to: directory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        // A new skill is in no writing yet, so there is nothing to bring up
        // to date; and a writing whose selection can't be read would turn a
        // skill already saved into a reported failure that can't be retried
        // under its name.
        if !isNew {
            try synchronizeAllEnabledWorkspaces(
                in: libraryRootURL,
                fileManager: fileManager
            )
        }
        return try definition(in: directory) ?? WorkspaceSkillDefinition(
            name: name,
            description: description,
            instructions: instructions,
            directoryURL: directory
        )
    }

    @WritingWorkspaceFiles
    public static func enableSkill(
        named name: String,
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else {
            throw invalidSkillNameError()
        }
        let source = catalogDirectory(in: libraryRootURL)
            .appendingPathComponent(name, isDirectory: true)
        guard try definition(in: source) != nil else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "The skill “\(name)” is not in this Lamp library.",
            ])
        }
        var enabled = try enabledSkillNames(
            in: workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        enabled.insert(name)
        try writeSelection(enabled, in: workspaceURL, fileManager: fileManager)
        try synchronizeWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
    }

    @WritingWorkspaceFiles
    public static func disableSkill(
        named name: String,
        in workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else { return }
        var enabled = try enabledSkillNames(
            in: workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        enabled.remove(name)
        try writeSelection(enabled, in: workspaceURL, fileManager: fileManager)
        try synchronizeWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
    }

    /// `bundledSkills` is what this writing is given of Lamp's own, by
    /// default Settings' choice less what the writing turned off for itself;
    /// one left out of it is taken away here, and installed again only when
    /// the workspace is next prepared.
    @WritingWorkspaceFiles
    public static func synchronizeWorkspace(
        _ workspaceURL: URL,
        libraryRootURL: URL,
        bundledSkills given: Set<String>? = nil,
        fileManager: FileManager = .default
    ) throws {
        let workspace = try validatedWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager,
            createIfNeeded: true
        )
        let bundledSkills = given ?? LampBundledSkills.names(
            for: .writing,
            offEverywhere: LampSkillChoices.current().offEverywhere,
            offOnSurface: (try? builtInSkillsOff(in: workspace, fileManager: fileManager)) ?? []
        )
        let enabled = try enabledSkillNames(
            in: workspace,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
        let catalog = catalogDirectory(in: libraryRootURL)

        for providerRoot in [
            codexSkillsDirectory(in: workspace),
            claudeSkillsDirectory(in: workspace),
        ] {
            try ensureSafeDirectory(providerRoot, fileManager: fileManager)
            // Every folder from the writing down, `.agents` and `.claude`
            // too: an agent can make one a link, and the sweep below would
            // then remove skills wherever it points.
            guard isConfined(providerRoot, in: workspace, fileManager: fileManager) else {
                throw unsafeSkillStorageError()
            }
            for installed in try safeChildDirectories(in: providerRoot, fileManager: fileManager) {
                let name = installed.lastPathComponent
                if builtInSkillNames.contains(name) {
                    // A built-in is not ticked per writing, so the rule below
                    // does not apply to it. One this writing is not given is
                    // still taken out: turned off in Settings, or
                    // `import-lamp-writing` left here by an older build, which
                    // an agent would otherwise read in place of the catalog's
                    // for as long as this workspace is never prepared again.
                    if !bundledSkills.contains(name) {
                        try fileManager.removeItem(at: installed)
                    }
                    continue
                }
                let canonical = catalog.appendingPathComponent(name, isDirectory: true)
                let hasCanonicalDefinition = try definition(in: canonical) != nil
                if !enabled.contains(name) || !hasCanonicalDefinition {
                    try fileManager.removeItem(at: installed)
                }
            }

            for name in enabled.sorted() {
                let source = catalog.appendingPathComponent(name, isDirectory: true)
                guard try definition(in: source) != nil else { continue }
                let destination = providerRoot.appendingPathComponent(name, isDirectory: true)
                try replaceDirectory(
                    at: destination,
                    with: source,
                    fileManager: fileManager
                )
            }
        }
    }

    /// When a skill file counts as saved here, for the sync plan: only one
    /// whose bytes differ from what this Mac last agreed with the server on
    /// (`digest` against `agreed`), and then "now", raised past the path's
    /// deletion if there is one, so an edit a removal never saw outlives it
    /// whatever either clock says. The agreed copy has none, and goes with a
    /// removal. Its modification time cannot stand in: a download dates the
    /// file when it arrives, and would outrank a removal made before it
    /// (`decisions/0049`). The same test the deletion applies to the live
    /// file (`LampWritingDocumentMerge.keepsOnDeletion`).
    public static func skillFileSavedAt(
        _ path: String, digest: String, agreed: LampSyncFileRecords, source: String,
        deletedAt: Int64?, now: Int64
    ) -> Int64? {
        guard agreed.changedSinceUpload(path, in: source, digest: digest) else { return nil }
        return deletedAt.map { max(now, $0 + 1) } ?? now
    }

    // MARK: A skill's references

    /// Where a skill keeps its reference files, and the only place the editor
    /// writes one.
    public static let referencesFolder = "references"

    /// Whether `relativePath` is a reference the editor may write: Markdown
    /// under `references/`, every part a plain name.
    public static func isReferencePath(_ relativePath: String) -> Bool {
        let parts = referenceParts(relativePath)
        guard parts.count >= 2, parts.count <= 4, parts[0] == referencesFolder,
              let file = parts.last, file.hasSuffix(".md"), file.count > 3,
              file != "SKILL.md"
        else { return false }
        // Each part a name the volume can hold: APFS counts 255 UTF-16
        // units, not bytes. Checked here, since a missing folder answers for
        // a name too long to exist.
        return !parts.contains {
            // Scalar by scalar: `.` or `\\` followed by a combining mark is one
            // `Character`, which a character test would miss.
            $0.isEmpty || $0.unicodeScalars.first == "." || $0.utf16.count > 255
                || $0.unicodeScalars.contains { $0 == "\\" || $0 == ":" || $0 == "\u{0}" }
        }
    }

    /// A reference path's parts, split on the slash scalar rather than on
    /// `Character`s: a name that begins with a combining mark joins the
    /// slash before it into one character, and the folder before it would
    /// go unchecked.
    static func referenceParts(_ relativePath: String) -> [String] {
        relativePath.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
    }

    /// A skill's Markdown, by path in its folder: SKILL.md, then each
    /// reference. What is not Markdown, or is reached through a link, is
    /// left out; the editor shows what an agent reads as prose.
    @WritingWorkspaceFiles
    public static func markdownFiles(
        ofSkill name: String, in libraryRootURL: URL, fileManager: FileManager = .default
    ) throws -> [(path: String, text: String)] {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else { return [] }
        let catalog = catalogDirectory(in: libraryRootURL)
        let directory = catalog.appendingPathComponent(name, isDirectory: true)
        guard isSafeDirectory(catalog, fileManager: fileManager),
              isSafeDirectory(directory, fileManager: fileManager) else { return [] }
        return try markdownFiles(in: directory, fileManager: fileManager)
    }

    static func markdownFiles(in directory: URL, fileManager: FileManager) throws -> [(path: String, text: String)] {
        try publishedFiles(in: directory, fileManager: fileManager)
            .filter { $0 == "SKILL.md" || isReferencePath($0) }
            .compactMap { path in
                (try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)).map { (path, $0) }
            }
            .sorted { ($0.path == "SKILL.md" ? 0 : 1, $0.path) < ($1.path == "SKILL.md" ? 0 : 1, $1.path) }
    }

    /// Writes one of a skill's references, then the writings that use the
    /// skill get the new copy. Reader chats copy it before their next turn.
    ///
    /// `creating` refuses a file already on disk under the name, in any
    /// case the volume folds together, so a new reference never writes over
    /// one the editor did not list.
    @WritingWorkspaceFiles
    public static func saveReference(
        ofSkill name: String,
        relativePath: String,
        text: String,
        in libraryRootURL: URL,
        creating: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name), isReferencePath(relativePath) else {
            throw unsafeSkillStorageError()
        }
        let catalog = catalogDirectory(in: libraryRootURL)
        let directory = catalog.appendingPathComponent(name, isDirectory: true)
        guard isConfined(directory, in: libraryRootURL, fileManager: fileManager),
              try definition(in: directory) != nil else { throw unsafeSkillStorageError() }
        let file = directory.appendingPathComponent(relativePath)
        // Each folder made one at a time, checked before the next, so a
        // link on the way is never written through.
        var folder = directory
        for part in referenceParts(relativePath).dropLast() {
            folder = folder.appendingPathComponent(String(part), isDirectory: true)
            var info = stat()
            if lstat(folder.path, &info) != 0 {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard isSafeDirectory(folder, fileManager: fileManager) else { throw unsafeSkillStorageError() }
        }
        var info = stat()
        let exists = lstat(file.path, &info) == 0
        if exists, info.st_mode & S_IFMT != S_IFREG { throw unsafeSkillStorageError() }
        if creating, exists {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "This skill already has a file called \(file.lastPathComponent).",
            ])
        }
        // Within what a plain skill holds (`plainReferences`), or every
        // writing using it would have its Terminal and OpenCode chats asked
        // about the copy.
        let bytes = Data(text.utf8)
        guard bytes.count <= 256 * 1024 else {
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                NSLocalizedDescriptionKey: "A reference can be at most 256 KB.",
            ])
        }
        if !exists {
            let held = try publishedFiles(in: directory, fileManager: fileManager).filter(isReferencePath).count
            guard held < 64 else {
                throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                    NSLocalizedDescriptionKey: "A skill can hold at most 64 references.",
                ])
            }
        }
        try bytes.write(to: file, options: .atomic)
        try synchronizeAllEnabledWorkspaces(in: libraryRootURL, fileManager: fileManager)
    }

    /// What a whole save committed: SKILL.md as now written, and whether the
    /// writings using the skill were all brought up to date. A failure there
    /// is not a failed save: the catalog holds the skill, and the next
    /// preparation of each writing copies it.
    public struct SkillSave: Sendable {
        public let skillFile: String
        public let writingsNotUpdated: String?
    }

    /// Saves a skill as the editor holds it, in one turn on the owner: the
    /// check that SKILL.md is the copy the editor read (`expecting`, nil for
    /// a new skill), every reference checked before anything is written,
    /// then the writes, then the writings.
    ///
    /// One call rather than a check and a write: a sync taking a turn between
    /// them could be written over, or a reference it added be refused only
    /// after SKILL.md was written. `creating` names the references new to
    /// the editor, refused if the disk already has them. A new skill made
    /// from a writing is ticked there (`enableIn`).
    @WritingWorkspaceFiles
    public static func saveSkill(
        name: String,
        description: String,
        instructions: String,
        references: [String: String],
        creating: Set<String>,
        expecting: String?,
        isNew: Bool,
        rewritesSkillFile: Bool = true,
        enableIn workspace: URL? = nil,
        in libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws -> SkillSave {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else { throw invalidSkillNameError() }
        let catalog = catalogDirectory(in: libraryRootURL)
        let directory = catalog.appendingPathComponent(name, isDirectory: true)
        let skillURL = directory.appendingPathComponent("SKILL.md")
        // Real folders from the library down, on every save: one that only
        // touches a reference writes through these too. The library first,
        // so nothing is made inside a link before it is refused.
        var rootInfo = stat()
        if lstat(libraryRootURL.path, &rootInfo) == 0, rootInfo.st_mode & S_IFMT != S_IFDIR {
            throw unsafeSkillStorageError()
        }
        try ensureSafeDirectory(catalog, fileManager: fileManager)
        try ensureSafeDirectory(directory, fileManager: fileManager)
        guard isConfined(directory, in: libraryRootURL, fileManager: fileManager) else {
            throw unsafeSkillStorageError()
        }
        var info = stat()
        let skillFileExists = lstat(skillURL.path, &info) == 0
        if skillFileExists, info.st_mode & S_IFMT != S_IFREG { throw unsafeSkillStorageError() }
        let current: String? = skillFileExists ? try String(contentsOf: skillURL, encoding: .utf8) : nil
        // A save that changes only references leaves SKILL.md byte for byte:
        // rebuilt, it would lose anything the editor does not show.
        let document = (isNew || rewritesSkillFile || current == nil)
            ? skillDocument(name: name, description: description, instructions: instructions)
            : current!
        if isNew {
            // A retry of this same skill is not a clash; anything else is.
            if let current, current != document {
                throw CocoaError(.fileWriteFileExists, userInfo: [
                    NSLocalizedDescriptionKey: "You already have a skill called \(name). Edit that one, or choose another name.",
                ])
            }
        } else if current != expecting {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: current == nil
                    ? "This skill was removed on another Mac. Copy what you need, then close this window."
                    : "This skill was changed on another Mac. Close this window and open it again to see the change.",
            ])
        }
        // Every reference checked first, so a refusal writes nothing: its
        // folders are folders or absent, its file a regular file or absent.
        let held = try publishedFiles(in: directory, fileManager: fileManager).filter(isReferencePath)
        // The pending references asked of the volume itself, which alone
        // knows how it compares names (case, normalisation, length): each
        // created exclusively, empty, in a scratch folder inside the skill,
        // then the folder removed. Two the volume would take for one file,
        // or a file where another needs a folder, fail here, before anything
        // is written.
        if references.count > 1 {
            // Every path a reference's before the probe makes anything.
            guard references.keys.allSatisfy(isReferencePath) else { throw unsafeSkillStorageError() }
            let scratch = directory.appendingPathComponent(".lamp-preflight-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: false)
            let root = open(scratch.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard root >= 0 else {
                try? fileManager.removeItem(at: scratch)
                throw unsafeSkillStorageError()
            }
            // What the probe made, by its parts, for the cleanup below.
            var made: [(parts: [String], isFolder: Bool)] = []
            // Taken apart one name at a time, deepest first, as it was made:
            // a whole-path removal meets the path limit the probe avoids.
            defer {
                for entry in made.reversed() {
                    var folder = dup(root)
                    for part in entry.parts.dropLast() {
                        let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                        close(folder)
                        folder = next
                        if folder < 0 { break }
                    }
                    if folder >= 0 {
                        unlinkat(folder, entry.parts[entry.parts.count - 1], entry.isFolder ? AT_REMOVEDIR : 0)
                        close(folder)
                    }
                }
                close(root)
                rmdir(scratch.path)
            }
            // One name at a time, from the folder before it, so the scratch
            // folder's longer path never meets the system's path limit.
            for path in references.keys.sorted() {
                var folder = dup(root)
                defer { close(folder) }
                let parts = referenceParts(path)
                for (index, part) in parts.dropLast().enumerated() {
                    if mkdirat(folder, part, 0o755) == 0 {
                        made.append((Array(parts[...index]), true))
                    } else if errno != EEXIST {
                        throw clash(path)
                    }
                    let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard next >= 0 else { throw clash(path) }
                    close(folder)
                    folder = next
                }
                let file = openat(folder, parts[parts.count - 1], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
                guard file >= 0 else { throw clash(path) }
                close(file)
                made.append((parts, false))
            }
        }
        func clash(_ path: String) -> CocoaError {
            CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "\(path) clashes with another reference in this save, as this Mac names files.",
            ])
        }
        var adding = 0
        for (path, text) in references {
            guard isReferencePath(path) else { throw unsafeSkillStorageError() }
            guard Data(text.utf8).count <= 256 * 1024 else {
                throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                    NSLocalizedDescriptionKey: "\(path) is over 256 KB, the most a reference can hold.",
                ])
            }
            var folder = directory
            for part in referenceParts(path).dropLast() {
                folder = folder.appendingPathComponent(String(part), isDirectory: true)
                var folderInfo = stat()
                if lstat(folder.path, &folderInfo) == 0, folderInfo.st_mode & S_IFMT != S_IFDIR {
                    throw CocoaError(.fileWriteFileExists, userInfo: [
                        NSLocalizedDescriptionKey: "\(folder.lastPathComponent) in this skill is a file, not a folder.",
                    ])
                }
            }
            var referenceInfo = stat()
            let exists = lstat(directory.appendingPathComponent(path).path, &referenceInfo) == 0
            // Absent only when the volume says so: a name too long to hold is
            // refused now, not after SKILL.md is written.
            if !exists, errno == ENAMETOOLONG {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [
                    NSLocalizedDescriptionKey: "\(path) can't be a file name on this Mac.",
                ])
            }
            if !exists, errno != ENOENT {
                throw CocoaError(.fileReadUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "Lamp couldn't look for \(path): \(String(cString: strerror(errno))).",
                ])
            }
            if exists, referenceInfo.st_mode & S_IFMT != S_IFREG { throw unsafeSkillStorageError() }
            if exists, creating.contains(path) {
                throw CocoaError(.fileWriteFileExists, userInfo: [
                    NSLocalizedDescriptionKey: "This skill already has a file at \(path).",
                ])
            }
            // Whatever the editor thought, a file not on disk is one more.
            if !exists { adding += 1 }
        }
        if adding > 0, held.count + adding > 64 {
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                NSLocalizedDescriptionKey: "A skill can hold at most 64 references.",
            ])
        }
        // A new skill starts out of reader chats, whatever an earlier skill
        // of the name was given: cleared here, before it exists, so no turn
        // sees it chosen. Written only if the name was in the list.
        if isNew, !skillFileExists { LampSkillChoices.setInReaderChats(false, yourSkill: name) }
        if current != document {
            try document.write(to: skillURL, atomically: true, encoding: .utf8)
        }
        for (path, text) in references.sorted(by: { $0.key < $1.key }) {
            try writeReference(text, at: path, in: directory, fileManager: fileManager)
        }
        // The writing it was made from first, on its own: another writing
        // that can't be updated must not keep it from being ticked here.
        var notUpdated: String?
        if let workspace {
            do {
                try enableSkill(named: name, in: workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)
            } catch {
                notUpdated = error.localizedDescription
            }
        }
        // Each writing on its own, so one that can't be updated does not
        // leave the rest on the old copy.
        let others: [URL]
        do {
            others = try writingWorkspaces(in: libraryRootURL, fileManager: fileManager)
        } catch {
            others = []
            notUpdated = notUpdated ?? error.localizedDescription
        }
        for other in others {
            do {
                try synchronizeWorkspace(other, libraryRootURL: libraryRootURL, fileManager: fileManager)
            } catch {
                notUpdated = notUpdated ?? error.localizedDescription
            }
        }
        return SkillSave(skillFile: document, writingsNotUpdated: notUpdated)
    }

    /// One reference written into a skill's folder through real folders
    /// only, each made and checked before the next.
    private static func writeReference(
        _ text: String, at relativePath: String, in directory: URL, fileManager: FileManager
    ) throws {
        var folder = directory
        for part in referenceParts(relativePath).dropLast() {
            folder = folder.appendingPathComponent(String(part), isDirectory: true)
            var info = stat()
            if lstat(folder.path, &info) != 0 {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard isSafeDirectory(folder, fileManager: fileManager) else { throw unsafeSkillStorageError() }
        }
        let file = directory.appendingPathComponent(relativePath)
        var info = stat()
        if lstat(file.path, &info) == 0, info.st_mode & S_IFMT != S_IFREG { throw unsafeSkillStorageError() }
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// Removes one reference, on every Mac: queued by its published path
    /// first, as the whole skill's removal is, so the server's copy does not
    /// bring it back.
    @WritingWorkspaceFiles
    public static func removeReference(
        ofSkill name: String,
        relativePath: String,
        in libraryRootURL: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name), isReferencePath(relativePath) else {
            throw unsafeSkillStorageError()
        }
        let directory = catalogDirectory(in: libraryRootURL).appendingPathComponent(name, isDirectory: true)
        let file = directory.appendingPathComponent(relativePath)
        guard isConfined(directory, in: libraryRootURL, fileManager: fileManager),
              isConfined(file.deletingLastPathComponent(), in: directory, fileManager: fileManager) else { return }
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
        if let path = try? LampWritingWorkspaceLayout.skillPath(name: name, relativePath: relativePath),
           LampSyncFolderLayout.kind(of: path) != nil {
            let time = Int64(now.timeIntervalSince1970 * 1_000)
            try LampSyncRemovedModules.update(inLibraryAt: libraryRootURL, fileManager: fileManager) { removed in
                removed.record(path, at: time)
            }
        }
        try fileManager.removeItem(at: file)
        var folder = file.deletingLastPathComponent()
        while folder.standardizedFileURL != directory.standardizedFileURL,
              (try? fileManager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try fileManager.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
        try synchronizeAllEnabledWorkspaces(in: libraryRootURL, fileManager: fileManager)
    }

    /// Removes one of the reader's own skills, on every Mac.
    ///
    /// Each file the skill publishes is queued as a deletion first, before
    /// anything is removed: a skill only deleted here would be fetched back
    /// from the server's copy by the next pass. Queued by its published path,
    /// one file at a time, as the receiving Mac checks each
    /// (`LampSyncLocalDeletion.skillFile`). Then the folder goes, the name
    /// leaves every writing's selection, and the writings lose their copies.
    /// Lamp's own skills are refused. A skill merely missing — deleted in the
    /// Finder — is never queued, so it comes back rather than going
    /// everywhere (`decisions/0049`).
    @WritingWorkspaceFiles
    public static func deleteSkill(
        named name: String,
        in libraryRootURL: URL,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "Lamp's own skills can be turned off in Settings, but not removed.",
            ])
        }
        let directory = catalogDirectory(in: libraryRootURL).appendingPathComponent(name, isDirectory: true)
        guard isSafeDirectory(catalogDirectory(in: libraryRootURL), fileManager: fileManager),
              isSafeDirectory(directory, fileManager: fileManager) else { return }
        // Only what sync can publish: a file it never sends is nothing to
        // delete anywhere, and must not stop the skill being removed here.
        let members = try publishedFiles(in: directory, fileManager: fileManager).compactMap {
            (try? LampWritingWorkspaceLayout.skillPath(name: name, relativePath: $0))
                .flatMap { LampSyncFolderLayout.kind(of: $0) == nil ? nil : $0 }
        }
        if !members.isEmpty {
            let time = Int64(now.timeIntervalSince1970 * 1_000)
            try LampSyncRemovedModules.update(inLibraryAt: libraryRootURL, fileManager: fileManager) { removed in
                for member in members { removed.record(member, at: time) }
            }
        }
        try fileManager.removeItem(at: directory)
        // Only the writings that had it, each on its own: one that can't be
        // brought up to date does not keep the skill in the rest.
        for workspace in try writingWorkspaces(in: libraryRootURL, fileManager: fileManager) {
            var enabled = (try? enabledSkillNames(in: workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)) ?? []
            let listed = enabled.remove(name) != nil
            guard listed || holdsCopy(of: name, in: workspace, fileManager: fileManager) else { continue }
            if listed { try? writeSelection(enabled, in: workspace, fileManager: fileManager) }
            try? synchronizeWorkspace(workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)
        }
    }

    /// Carries out the deletion of one of a skill's files recorded on
    /// another Mac. Once the skill has no SKILL.md it is no longer a skill:
    /// the rest of its folder goes when its own deletions arrive, and the
    /// writings lose their copies now.
    ///
    /// `agreedDigest` is what this Mac last agreed with the server on for the
    /// file. One edited here since is kept, as a writing's document is
    /// (`LampWritingDocumentMerge.keepsOnDeletion`): a deletion takes away the
    /// skill another Mac removed, never a save it did not see. Checked here,
    /// on the owner, against the live file, so a save made while the pass ran
    /// is seen too.
    @WritingWorkspaceFiles
    public static func removeDeletedSkillFile(
        name: String,
        relativePath: String,
        in libraryRootURL: URL,
        agreedDigest: String?,
        fileManager: FileManager = .default
    ) throws {
        guard isValidSkillName(name), !builtInSkillNames.contains(name) else { return }
        let catalog = catalogDirectory(in: libraryRootURL)
        let directory = catalog.appendingPathComponent(name, isDirectory: true)
        let file = directory.appendingPathComponent(relativePath)
        guard isSafeDirectory(catalog, fileManager: fileManager),
              isConfined(file.deletingLastPathComponent(), in: directory, fileManager: fileManager)
                || file.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
              isSafeDirectory(directory, fileManager: fileManager) else { return }
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if values?.isRegularFile == true, values?.isSymbolicLink != true {
            // Read or kept: a file that can't be read is one whose edits
            // can't be ruled out, and throwing leaves the deletion queued.
            let held = try Data(contentsOf: file)
            if LampWritingDocumentMerge.keepsOnDeletion(held: held, agreedDigest: agreedDigest) { return }
        }
        if values?.isRegularFile == true || values?.isSymbolicLink == true {
            try fileManager.removeItem(at: file)
        }
        // Folders the deletion left empty, up to the skill's own.
        var folder = file.deletingLastPathComponent()
        while folder.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path),
              (try? fileManager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try fileManager.removeItem(at: folder)
            if folder.standardizedFileURL == directory.standardizedFileURL { break }
            folder = folder.deletingLastPathComponent()
        }
        guard try definition(in: directory) == nil else {
            // Only a reference went: the writings that hold the skill are
            // given the copy without it.
            for workspace in (try? writingWorkspaces(in: libraryRootURL, fileManager: fileManager)) ?? []
            where holdsCopy(of: name, in: workspace, fileManager: fileManager) {
                try? synchronizeWorkspace(workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)
            }
            return
        }
        do {
            // As the reader's own removal does: out of every writing's
            // selection too, so a skill made later under the name is not
            // ticked in writings nobody ticked it in.
            for workspace in (try? writingWorkspaces(in: libraryRootURL, fileManager: fileManager)) ?? [] {
                var enabled = (try? enabledSkillNames(in: workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)) ?? []
                let listed = enabled.remove(name) != nil
                guard listed || holdsCopy(of: name, in: workspace, fileManager: fileManager) else { continue }
                if listed { try? writeSelection(enabled, in: workspace, fileManager: fileManager) }
                try? synchronizeWorkspace(workspace, libraryRootURL: libraryRootURL, fileManager: fileManager)
            }
        }
    }

    /// What the export publishes of a skill's folder: its regular files, not
    /// hidden ones, and nothing through a link. Paths relative to the folder.
    private static func publishedFiles(in directory: URL, fileManager: FileManager) throws -> [String] {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let prefix = directory.standardizedFileURL.path + "/"
        var files: [String] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            files.append(String(path.dropFirst(prefix.count)))
        }
        return files.sorted()
    }

    /// The reader's own skills a reader chat is given, copied from the
    /// catalog into both of its provider folders, and any other of theirs
    /// taken out. Returns what was written.
    ///
    /// Markdown only — SKILL.md and its references — because `read_skill`
    /// serves nothing else and the chat has no file tools. On the owner, so a
    /// skill is never copied halfway through being saved or taken in. A name
    /// the catalog no longer holds is taken out like one not chosen.
    @discardableResult
    @WritingWorkspaceFiles
    public static func installReaderSkills(
        named names: Set<String>,
        from libraryRootURL: URL,
        intoSkillDirectoriesOf chat: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        // Only the chosen are read, and a catalog that can't be read leaves
        // nothing chosen: the chat's own folders are still swept.
        let catalog = catalogDirectory(in: libraryRootURL)
        let wanted = Set(names.subtracting(builtInSkillNames).filter { name in
            isValidSkillName(name) && isSafeDirectory(catalog, fileManager: fileManager)
                && isSafeDirectory(catalog.appendingPathComponent(name, isDirectory: true), fileManager: fileManager)
                && (try? definition(in: catalog.appendingPathComponent(name, isDirectory: true))) != nil
        })
        var wrote: Set<String> = []
        for root in [codexSkillsDirectory(in: chat), claudeSkillsDirectory(in: chat)] {
            // The provider folder checked before anything is made inside it.
            let provider = root.deletingLastPathComponent()
            var providerInfo = stat()
            if lstat(provider.path, &providerInfo) == 0,
               !isConfined(provider, in: chat, fileManager: fileManager) {
                throw unsafeSkillStorageError()
            }
            try ensureSafeDirectory(root, fileManager: fileManager)
            // Every folder from the chat down, not only the last: a provider
            // folder that is a link would lead the sweep below into another
            // place's skills.
            guard isConfined(root, in: chat, fileManager: fileManager) else {
                throw unsafeSkillStorageError()
            }
            for installed in try safeChildDirectories(in: root, fileManager: fileManager) {
                let name = installed.lastPathComponent
                guard !builtInSkillNames.contains(name), !wanted.contains(name) else { continue }
                try fileManager.removeItem(at: installed)
            }
            for name in wanted.sorted() {
                let destination = root.appendingPathComponent(name, isDirectory: true)
                let temporary = root.appendingPathComponent(".lamp-skill-\(UUID().uuidString)", isDirectory: true)
                try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
                do {
                    try copyDirectoryContents(
                        from: catalog.appendingPathComponent(name, isDirectory: true),
                        to: temporary, markdownOnly: true, fileManager: fileManager
                    )
                    if isSafeDirectory(destination, fileManager: fileManager),
                       try treeDigest(of: temporary, fileManager: fileManager)
                        == treeDigest(of: destination, fileManager: fileManager) {
                        try fileManager.removeItem(at: temporary)
                        continue
                    }
                    if fileManager.fileExists(atPath: destination.path) {
                        try fileManager.removeItem(at: destination)
                    }
                    try fileManager.moveItem(at: temporary, to: destination)
                    wrote.insert(name)
                } catch {
                    try? fileManager.removeItem(at: temporary)
                    throw error
                }
            }
        }
        return wrote.sorted()
    }

    @WritingWorkspaceFiles
    public static func synchronizeAllEnabledWorkspaces(
        in libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let root = devotionalWorkspacesDirectory(in: libraryRootURL)
        guard isSafeDirectory(root, fileManager: fileManager) else { return }
        for workspace in try safeChildDirectories(in: root, fileManager: fileManager)
        where fileManager.fileExists(atPath: selectionURL(in: workspace).path) {
            try synchronizeWorkspace(
                workspace,
                libraryRootURL: libraryRootURL,
                fileManager: fileManager
            )
        }
    }

    @WritingWorkspaceFiles
    public static func applySelectionData(
        _ data: Data,
        to workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        _ = try validatedWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager,
            createIfNeeded: true
        )
        let selection = try JSONDecoder().decode(WorkspaceSkillSelection.self, from: data)
        guard selection.formatVersion == 1 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let names = Set(selection.names.filter {
            isValidSkillName($0) && !builtInSkillNames.contains($0)
        })
        // What the incoming selection turns off, if it says; a selection made
        // before there were any to say leaves this writing's as they are.
        let incoming = offMarkers(in: selection.names)
        try writeSelection(
            names, offMarkers: incoming.isEmpty ? nil : incoming, in: workspaceURL, fileManager: fileManager
        )
        try synchronizeWorkspace(
            workspaceURL,
            libraryRootURL: libraryRootURL,
            fileManager: fileManager
        )
    }

    @discardableResult
    @WritingWorkspaceFiles
    public static func importLegacySkill(
        from sourceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager = .default
    ) throws -> String {
        let originalName = sourceURL.lastPathComponent
        guard isValidSkillName(originalName),
              !builtInSkillNames.contains(originalName),
              try definition(in: sourceURL) != nil else {
            throw invalidSkillNameError()
        }

        let catalog = catalogDirectory(in: libraryRootURL)
        try ensureSafeDirectory(catalog, fileManager: fileManager)
        var destination = catalog.appendingPathComponent(originalName, isDirectory: true)
        var importedName = originalName
        if fileManager.fileExists(atPath: destination.path) {
            if try directoriesMatch(sourceURL, destination, fileManager: fileManager) {
                return originalName
            }
            importedName = availableConflictName(
                for: originalName,
                in: catalog,
                fileManager: fileManager
            )
            destination = catalog.appendingPathComponent(importedName, isDirectory: true)
        }

        try safeCopyDirectory(from: sourceURL, to: destination, fileManager: fileManager)
        if importedName != originalName {
            try rewriteSkillName(importedName, in: destination)
        }
        return importedName
    }

    ///
    /// `offMarkers` nil keeps the writing's own `off:` entries as the file
    /// holds them, so no writer here drops what another set: every caller
    /// passes only the reader's skill names.
    private static func writeSelection(
        _ names: Set<String>,
        offMarkers markers: Set<String>? = nil,
        in workspaceURL: URL,
        fileManager: FileManager
    ) throws {
        let parent = selectionURL(in: workspaceURL).deletingLastPathComponent()
        try ensureSafeDirectory(parent, fileManager: fileManager)
        let kept = try markers ?? offMarkers(in: rawSelectionNames(in: workspaceURL, fileManager: fileManager))
        let selection = WorkspaceSkillSelection(names: names.filter {
            isValidSkillName($0) && !builtInSkillNames.contains($0)
        }.union(kept))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(selection).write(to: selectionURL(in: workspaceURL), options: .atomic)
    }

    /// Whether a skill folder is as plain as Lamp writes one: its `SKILL.md`
    /// alone, a plain file, saying what `skillDocument` would make of its
    /// own name, description and instructions, so no other frontmatter (no
    /// hooks, no allowed tools) and no other file.
    ///
    /// Read by its own lines rather than `parseSkill`'s split, which a
    /// `---` inside a description would cut short: frontmatter is exactly
    /// the lines between a first `---` line and the next, and must be
    /// exactly a `name:` and a `description:`.
    public static func isPlainSkill(_ directory: URL) -> Bool {
        var info = stat()
        // A name Lamp would give a skill, and a size Lamp would write: what
        // is compared is made from the name, and read whole.
        guard isValidSkillName(directory.lastPathComponent),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              Set(entries) == ["SKILL.md"] || (Set(entries) == ["SKILL.md", "references"]
                  && plainReferences(in: directory.appendingPathComponent("references", isDirectory: true))),
              lstat(directory.appendingPathComponent("SKILL.md").path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 256 * 1024,
              let written = try? Data(contentsOf: directory.appendingPathComponent("SKILL.md")),
              let text = String(data: written, encoding: .utf8)
        else { return false }
        let lines = text.components(separatedBy: "\n")
        guard lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---"), close == 3,
              lines[1] == "name: \(directory.lastPathComponent)", lines[2].hasPrefix("description: ")
        else { return false }
        let raw = String(lines[2].dropFirst("description: ".count))
        let description = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
        let instructions = lines[(close + 1)...].joined(separator: "\n")
        return written == Data(skillDocument(name: directory.lastPathComponent, description: description, instructions: instructions).utf8)
    }

    /// Whether a skill's `references` folder holds Markdown and nothing
    /// else, as the editor writes it: regular `.md` files and folders of
    /// them, none hidden, none a link, no second SKILL.md, each small enough
    /// to read whole and not too many to walk. What an agent reads there is
    /// prose; a script, a link or a skill inside a skill is not, and stays a
    /// finding.
    static func plainReferences(in folder: URL, depth: Int = 0, count: inout Int) -> Bool {
        var info = stat()
        guard depth < 4, lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return false }
        for name in entries {
            guard !name.hasPrefix("."), name != "SKILL.md" else { return false }
            let child = folder.appendingPathComponent(name)
            var childInfo = stat()
            guard lstat(child.path, &childInfo) == 0 else { return false }
            switch childInfo.st_mode & S_IFMT {
            case S_IFREG:
                count += 1
                guard name.lowercased().hasSuffix(".md"), childInfo.st_size <= 256 * 1024, count <= 64 else {
                    return false
                }
            case S_IFDIR:
                guard plainReferences(in: child, depth: depth + 1, count: &count) else { return false }
            default:
                return false
            }
        }
        return true
    }

    static func plainReferences(in folder: URL) -> Bool {
        var count = 0
        return plainReferences(in: folder, count: &count)
    }

    private static func definition(in directory: URL) throws -> WorkspaceSkillDefinition? {
        guard isValidSkillName(directory.lastPathComponent) else { return nil }
        let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { return nil }
        let documentURL = directory.appendingPathComponent("SKILL.md")
        let documentValues = try? documentURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard documentValues?.isRegularFile == true,
              documentValues?.isSymbolicLink != true,
              let document = try? String(contentsOf: documentURL, encoding: .utf8) else { return nil }
        return parseSkill(
            named: directory.lastPathComponent,
            document: document,
            directoryURL: directory
        )
    }

    private static func parseSkill(
        named name: String,
        document: String,
        directoryURL: URL
    ) -> WorkspaceSkillDefinition {
        let parts = document.components(separatedBy: "---")
        guard parts.count >= 3 else {
            return WorkspaceSkillDefinition(
                name: name,
                description: "",
                instructions: document,
                directoryURL: directoryURL
            )
        }
        let frontmatter = parts[1]
        let descriptionLine = frontmatter.split(separator: "\n").first {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("description:")
        }
        let rawDescription = descriptionLine.map(String.init)?
            .split(separator: ":", maxSplits: 1)
            .last
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let description: String
        if let data = rawDescription.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            description = decoded
        } else {
            description = rawDescription
        }
        return WorkspaceSkillDefinition(
            name: name,
            description: description,
            instructions: parts.dropFirst(2).joined(separator: "---")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            directoryURL: directoryURL
        )
    }

    private static func skillDocument(
        name: String,
        description: String,
        instructions: String
    ) -> String {
        """
        ---
        name: \(name)
        description: \(yamlQuoted(description))
        ---

        \(instructions.trimmingCharacters(in: .whitespacesAndNewlines))
        """ + "\n"
    }

    private static func yamlQuoted(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
        return encoded
    }

    private static func rewriteSkillName(_ name: String, in directory: URL) throws {
        let documentURL = directory.appendingPathComponent("SKILL.md")
        var lines = try String(contentsOf: documentURL, encoding: .utf8)
            .components(separatedBy: "\n")
        guard lines.first == "---",
              let end = lines.dropFirst().firstIndex(of: "---") else { return }
        if let index = lines[1..<end].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("name:")
        }) {
            lines[index] = "name: \(name)"
        } else {
            lines.insert("name: \(name)", at: 1)
        }
        try lines.joined(separator: "\n").write(
            to: documentURL,
            atomically: true,
            encoding: .utf8
        )
    }

    private static func availableConflictName(
        for original: String,
        in catalog: URL,
        fileManager: FileManager
    ) -> String {
        var index = 2
        while true {
            let suffix = "-\(index)"
            let stem = String(original.prefix(64 - suffix.count))
            let candidate = stem + suffix
            if !fileManager.fileExists(
                atPath: catalog.appendingPathComponent(candidate, isDirectory: true).path
            ) {
                return candidate
            }
            index += 1
        }
    }

    private static func directoriesMatch(
        _ lhs: URL,
        _ rhs: URL,
        fileManager: FileManager
    ) throws -> Bool {
        try directoryContents(lhs, fileManager: fileManager)
            == directoryContents(rhs, fileManager: fileManager)
    }

    private static func directoryContents(
        _ directory: URL,
        fileManager: FileManager
    ) throws -> [String: Data] {
        guard isSafeDirectory(directory, fileManager: fileManager),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
              ) else { throw unsafeSkillStorageError() }
        let prefix = directory.standardizedFileURL.path + "/"
        var contents: [String: Data] = [:]
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw unsafeSkillStorageError() }
            guard values.isRegularFile == true else { continue }
            let path = item.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { throw unsafeSkillStorageError() }
            contents[String(path.dropFirst(prefix.count))] = try Data(contentsOf: item)
        }
        return contents
    }

    private static func replaceDirectory(
        at destination: URL,
        with source: URL,
        fileManager: FileManager
    ) throws {
        if fileManager.fileExists(atPath: destination.path),
           try directoriesMatch(source, destination, fileManager: fileManager) {
            return
        }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".lamp-skill-\(UUID().uuidString)", isDirectory: true)
        try safeCopyDirectory(from: source, to: temporary, fileManager: fileManager)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private static func safeCopyDirectory(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        guard isSafeDirectory(source, fileManager: fileManager),
              !fileManager.fileExists(atPath: destination.path) else {
            throw unsafeSkillStorageError()
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            try copyDirectoryContents(
                from: source,
                to: destination,
                fileManager: fileManager
            )
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    private static func copyDirectoryContents(
        from source: URL,
        to destination: URL,
        markdownOnly: Bool = false,
        fileManager: FileManager
    ) throws {
        let children = try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            ],
            options: []
        )
        for child in children {
            let values = try child.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            ])
            // A reader chat is given what `read_skill` can serve and nothing
            // else: Markdown, never a link, a hidden file or a script.
            if markdownOnly {
                guard values.isSymbolicLink != true, !child.lastPathComponent.hasPrefix(".") else { continue }
                if values.isRegularFile == true, child.pathExtension.lowercased() != "md" { continue }
            }
            guard values.isSymbolicLink != true else { throw unsafeSkillStorageError() }
            let childDestination = destination.appendingPathComponent(child.lastPathComponent)
            if values.isDirectory == true {
                try fileManager.createDirectory(
                    at: childDestination,
                    withIntermediateDirectories: false
                )
                try copyDirectoryContents(
                    from: child,
                    to: childDestination,
                    markdownOnly: markdownOnly,
                    fileManager: fileManager
                )
            } else if values.isRegularFile == true {
                try fileManager.copyItem(at: child, to: childDestination)
            } else {
                throw unsafeSkillStorageError()
            }
        }
    }

    private static func childSkillDirectories(
        in directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try safeChildDirectories(in: directory, fileManager: fileManager).filter {
            isValidSkillName($0.lastPathComponent)
        }
    }

    private static func safeChildDirectories(
        in directory: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ).filter {
            let values = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private static func validatedWorkspace(
        _ workspaceURL: URL,
        libraryRootURL: URL,
        fileManager: FileManager,
        createIfNeeded: Bool
    ) throws -> URL {
        let root = devotionalWorkspacesDirectory(in: libraryRootURL)
        let workspace = workspaceURL.standardizedFileURL
        guard workspace.deletingLastPathComponent() == root,
              !workspace.lastPathComponent.isEmpty,
              workspace.lastPathComponent != ".",
              workspace.lastPathComponent != ".." else {
            throw unsafeSkillStorageError()
        }
        if fileManager.fileExists(atPath: workspace.path) {
            guard isSafeDirectory(workspace, fileManager: fileManager) else {
                throw unsafeSkillStorageError()
            }
        } else if createIfNeeded {
            try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        }
        return workspace
    }

    /// Whether a writing holds a copy of a skill, in either provider folder.
    private static func holdsCopy(of name: String, in workspace: URL, fileManager: FileManager) -> Bool {
        [codexSkillsDirectory(in: workspace), claudeSkillsDirectory(in: workspace)].contains {
            fileManager.fileExists(atPath: $0.appendingPathComponent(name, isDirectory: true).path)
        }
    }

    /// The writings' workspaces that have a skill selection.
    private static func writingWorkspaces(in libraryRootURL: URL, fileManager: FileManager) throws -> [URL] {
        let root = devotionalWorkspacesDirectory(in: libraryRootURL)
        guard isSafeDirectory(root, fileManager: fileManager) else { return [] }
        return try safeChildDirectories(in: root, fileManager: fileManager)
            .filter { fileManager.fileExists(atPath: selectionURL(in: $0).path) }
    }

    private static func devotionalWorkspacesDirectory(in libraryRootURL: URL) -> URL {
        LampWritingWorkspace.root(libraryRootURL: libraryRootURL.standardizedFileURL).standardizedFileURL
    }

    /// Where each provider looks for a workspace's skills. The copy Codex
    /// reads is the canonical one; Claude's is a mirror of it.
    public static func codexSkillsDirectory(in workspace: URL) -> URL {
        workspace
            .appendingPathComponent(".agents", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
    }

    public static func claudeSkillsDirectory(in workspace: URL) -> URL {
        workspace
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
    }

    private static func ensureSafeDirectory(
        _ directory: URL,
        fileManager: FileManager
    ) throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue,
                  isSafeDirectory(directory, fileManager: fileManager) else {
                throw unsafeSkillStorageError()
            }
        } else {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Whether `directory` is reached from `root` through real folders only,
    /// none of them a link.
    private static func isConfined(_ directory: URL, in root: URL, fileManager: FileManager) -> Bool {
        let base = root.standardizedFileURL.pathComponents
        let parts = directory.standardizedFileURL.pathComponents
        guard parts.count > base.count, Array(parts.prefix(base.count)) == base,
              isSafeDirectory(root, fileManager: fileManager) else { return false }
        var current = root
        for part in parts.dropFirst(base.count) {
            current = current.appendingPathComponent(part, isDirectory: true)
            guard isSafeDirectory(current, fileManager: fileManager) else { return false }
        }
        return true
    }

    private static func isSafeDirectory(_ directory: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]) else {
            return false
        }
        return values.isSymbolicLink != true
    }

    private static func invalidSkillNameError() -> CocoaError {
        CocoaError(.validationMissingMandatoryProperty, userInfo: [
            NSLocalizedDescriptionKey: "Use lowercase letters, numbers, and single hyphens for the skill name.",
        ])
    }

    private static func unsafeSkillStorageError() -> CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [
            NSLocalizedDescriptionKey: "Workspace skills must use safe files and directories inside the Lamp library.",
        ])
    }
}
