import Foundation
import LampModuleKit

public typealias LampBundledSkills = LampModuleKit.LampBundledSkills
public typealias LampBundledSkill = LampModuleKit.LampBundledSkill
public typealias LampSkillSurface = LampModuleKit.LampSkillSurface
public typealias LampSkillChoices = LampModuleKit.LampSkillChoices

extension LampModuleKit.LampBundledSkills {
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
