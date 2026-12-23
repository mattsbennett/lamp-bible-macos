import Foundation
import Testing
@testable import LampBibleMacSupport

/// What ships under `Resources/AgentSkills` and what `bundledSkillNames` says
/// ships must be the same set.
///
/// They are read by different rules, and a disagreement is silent in both
/// directions. A folder that ships unregistered becomes editable, deletable and
/// syncable, so a reader's copy quietly diverges from the one their build ships
/// and an agent reads year-old instructions. A name registered with no folder
/// behind it hides a skill from the catalog without anything taking its place.
struct BundledSkillsTests {
    private var catalogURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
    }

    private var shippedSkillNames: Set<String> {
        get throws {
            let contents = try FileManager.default.contentsOfDirectory(
                at: catalogURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            return Set(
                contents.filter {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }.map(\.lastPathComponent)
            )
        }
    }

    @Test func everyShippedSkillIsRegisteredAndEveryRegisteredSkillShips() throws {
        #expect(try shippedSkillNames == WorkspaceSkillStore.bundledSkillNames)
    }

    /// Each shipped skill needs the frontmatter an agent picks it by: a `name`
    /// matching its folder, and a `description` saying when to use it.
    @Test func everyShippedSkillHasFrontmatterNamingItself() throws {
        for name in try shippedSkillNames {
            let document = try String(
                contentsOf: catalogURL
                    .appendingPathComponent(name, isDirectory: true)
                    .appendingPathComponent("SKILL.md"),
                encoding: .utf8
            )
            #expect(document.hasPrefix("---\n"), "\(name)/SKILL.md has no frontmatter")
            let frontmatter = document.components(separatedBy: "---").dropFirst().first ?? ""
            #expect(frontmatter.contains("name: \(name)\n"), "\(name)/SKILL.md names something else")
            #expect(frontmatter.contains("description:"), "\(name)/SKILL.md has no description")
        }
    }

    /// Resolve links from every instruction file, including references which
    /// link to siblings. Delivery parity alone would happily serve dead links.
    @Test func everyReferenceLinkedBySkillExists() throws {
        for name in try shippedSkillNames {
            let skill = catalogURL.appendingPathComponent(name, isDirectory: true)
            let files = try #require(FileManager.default.enumerator(at: skill, includingPropertiesForKeys: nil))
            let pattern = try NSRegularExpression(pattern: #"\]\(([^)#]+)(?:#[^)]*)?\)"#)
            for case let file as URL in files where file.pathExtension == "md" {
                let document = try String(contentsOf: file, encoding: .utf8)
                let matches = pattern.matches(in: document, range: NSRange(document.startIndex..., in: document))
                for match in matches {
                    let range = try #require(Range(match.range(at: 1), in: document))
                    let path = String(document[range])
                    if URL(string: path)?.scheme != nil { continue }
                    let target = file.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL
                    #expect(target.path.hasPrefix(skill.standardizedFileURL.path + "/"))
                    #expect(
                        FileManager.default.fileExists(atPath: target.path),
                        "\(file.lastPathComponent) links \(path), which is not there"
                    )
                }
            }
        }
    }

    /// A library holds the KJV only once the reader has downloaded it, or
    /// from an earlier bundle: no skill may promise it.
    @Test func noSkillCallsTheKJVBundled() throws {
        var clauses = 0
        let files = try #require(FileManager.default.enumerator(at: catalogURL, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "md" {
            let words = try String(contentsOf: file, encoding: .utf8)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            #expect(!words.contains("bundled five"), "\(file.lastPathComponent)")
            for clause in words.replacingOccurrences(of: ". ", with: ";").split(separator: ";")
            where clause.contains("KJV") {
                clauses += 1
                #expect(!clause.localizedCaseInsensitiveContains("bundled"), "\(file.lastPathComponent): \(clause)")
            }
        }
        #expect(clauses > 0)
    }
}
