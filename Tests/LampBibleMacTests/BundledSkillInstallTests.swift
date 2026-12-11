import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// Installing the skills that ship with Lamp into a workspace.
///
/// Both surfaces that host an agent do this, and until now the writing
/// workspace did it with a name written into the function. Shipping a second
/// and third skill turned that into a loop with nothing covering it, which is
/// what these are for.
struct BundledSkillInstallTests {
    private func catalog(_ names: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("skills-\(UUID().uuidString)", isDirectory: true)
        for name in names {
            let skill = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(
                at: skill.appendingPathComponent("references", isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data("---\nname: \(name)\n---\n".utf8)
                .write(to: skill.appendingPathComponent("SKILL.md"))
            try Data("a reference".utf8)
                .write(to: skill.appendingPathComponent("references/one.md"))
        }
        return root
    }

    private func workspace() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("workspace-\(UUID().uuidString)", isDirectory: true)
    }

    private func installed(in workspace: URL, provider: (URL) -> URL) -> Set<String> {
        let root = provider(workspace)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return Set(contents.map(\.lastPathComponent))
    }

    /// Every provider gets the skill, complete with its references: a skill
    /// whose SKILL.md arrives without the files it links sends an agent to a
    /// dead link, which it will work around without saying so.
    @Test func askillArrivesWholeInEveryProviderDirectory() throws {
        let catalog = try catalog(["sola-scriptura", "original-languages"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }

        let names = try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura", "original-languages"],
            from: catalog,
            intoSkillDirectoriesOf: workspace
        )

        #expect(names == ["original-languages", "sola-scriptura"])
        for provider in [
            WorkspaceSkillStore.codexSkillsDirectory, WorkspaceSkillStore.claudeSkillsDirectory,
        ] {
            #expect(installed(in: workspace, provider: provider)
                == ["original-languages", "sola-scriptura"])
            let reference = provider(workspace)
                .appendingPathComponent("sola-scriptura/references/one.md")
            #expect(FileManager.default.fileExists(atPath: reference.path))
        }
    }

    /// Only what was asked for, so a read-only surface does not receive a skill
    /// whose last step it cannot carry out.
    @Test func onlyTheNamedSkillsAreInstalled() throws {
        let catalog = try catalog(["build-lamp-deck", "sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }

        try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )

        #expect(installed(in: workspace, provider: WorkspaceSkillStore.codexSkillsDirectory)
            == ["sola-scriptura"])
    }

    /// A skill that has not changed is left alone. Copying it again would move
    /// its modification date for nothing, and a workspace watched for changes
    /// would see work where there was none.
    @Test func anunchangedSkillIsNotRewritten() throws {
        let catalog = try catalog(["sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }
        try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )
        let file = WorkspaceSkillStore.codexSkillsDirectory(in: workspace)
            .appendingPathComponent("sola-scriptura/SKILL.md")
        let marker = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: file.path)

        let again = try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )

        #expect(again.isEmpty)
        let date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]
        #expect(date as? Date == marker)
    }

    /// A changed skill replaces what is there, including when only a reference
    /// file changed: a workspace that kept the copy it was given on the day it
    /// was made is a workspace reading last year's instructions.
    @Test func achangedSkillReplacesTheCopyInTheWorkspace() throws {
        let catalog = try catalog(["sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }
        try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )
        try Data("a longer reference than before".utf8).write(
            to: catalog.appendingPathComponent("sola-scriptura/references/one.md")
        )

        let again = try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )

        #expect(again == ["sola-scriptura"])
        let copied = try String(
            contentsOf: WorkspaceSkillStore.codexSkillsDirectory(in: workspace)
                .appendingPathComponent("sola-scriptura/references/one.md"),
            encoding: .utf8
        )
        #expect(copied == "a longer reference than before")
    }

    /// The same again where the edit did not change the file's length. The
    /// digest was keyed on each file's byte count, so a corrected word, a
    /// reworded sentence or a fixed typo of the same length counted as no
    /// change at all: the workspace kept the copy it had, the install reported
    /// nothing, and an agent went on reading the old instructions. Lengths
    /// match far too often for that to stay a theoretical hole, and the one
    /// test that covered replacement edited a file to a deliberately longer
    /// string, which is the shape of edit that was already working.
    @Test func areferenceEditedToTheSameLengthIsStillAchange() throws {
        let catalog = try catalog(["sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }
        try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )
        let edited = "a different"  // the same byte count as "a reference"
        try Data(edited.utf8).write(
            to: catalog.appendingPathComponent("sola-scriptura/references/one.md")
        )

        let again = try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: catalog, intoSkillDirectoriesOf: workspace
        )

        #expect(again == ["sola-scriptura"])
        for provider in [
            WorkspaceSkillStore.codexSkillsDirectory, WorkspaceSkillStore.claudeSkillsDirectory,
        ] {
            let copied = try String(
                contentsOf: provider(workspace)
                    .appendingPathComponent("sola-scriptura/references/one.md"),
                encoding: .utf8
            )
            #expect(copied == edited)
        }
    }

    /// A build with no resources, and a name with no folder behind it, install
    /// nothing rather than failing the workspace's preparation.
    @Test func amissingCatalogOrSkillInstallsNothing() throws {
        let catalog = try catalog(["sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }

        #expect(try WorkspaceSkillStore.installBundledSkills(
            named: ["sola-scriptura"], from: nil, intoSkillDirectoriesOf: workspace
        ).isEmpty)
        #expect(try WorkspaceSkillStore.installBundledSkills(
            named: ["not-a-skill"], from: catalog, intoSkillDirectoriesOf: workspace
        ).isEmpty)
    }

    /// The read-only set is the table's own answer, not a second list to keep
    /// in step with it.
    @Test func thereadOnlySetIsThoseThatWriteNothing() {
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .readerChat)
            .isSubset(of: WorkspaceSkillStore.bundledSkillNames))
        #expect(!WorkspaceSkillStore.bundledSkillNames(for: .readerChat).contains("build-lamp-deck"))
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .readerChat).contains("sola-scriptura"))
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .readerChat).contains("original-languages"))
        #expect(WorkspaceSkillStore.bundledSkills.filter(\.writesFiles).map(\.name)
            == ["build-lamp-deck", "import-lamp-writing"])
        #expect(!WorkspaceSkillStore.bundledSkillNames(for: .readerChat).contains("import-lamp-writing"))
    }

    /// Writing a file and belonging to a writing are two different questions.
    ///
    /// The deck skill writes one of the writing's own files, so a writing's
    /// workspace is where it belongs. The import skill builds a bundle outside
    /// the library, of writings that do not exist yet, so it belongs to no one
    /// writing — it was installed into every workspace all the same, which is
    /// the last place anyone would look for it. `read_skill` serves it from
    /// Lamp's catalog instead.
    @Test func theworkspaceSetIsNotSimplyTheSkillsThatWriteFiles() {
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .writing)
            == ["build-lamp-deck", "original-languages", "sola-scriptura"])
        #expect(!WorkspaceSkillStore.bundledSkillNames(for: .writing).contains("import-lamp-writing"))
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .writing)
            .isSubset(of: WorkspaceSkillStore.bundledSkillNames))
    }

    /// An app outside Lamp reads the study skills, the import's format, and
    /// the deck format the import's decks are built to: an agent converting a
    /// talk delivers its deck beside the writing, and has no workspace to
    /// find the deck skill in.
    @Test func aConnectedAppReadsTheStudySkillsTheImportAndTheDeckFormat() {
        #expect(WorkspaceSkillStore.bundledSkillNames(for: .connectedApp)
            == ["build-lamp-deck", "import-lamp-writing", "original-languages", "sola-scriptura"])
        #expect(LampBundledSkills.externalSkillNames
            == WorkspaceSkillStore.bundledSkillNames(for: .connectedApp))
    }

    /// Off wins, on every surface, from either list; a skill Lamp needs on
    /// stays whatever either says.
    @Test func aSkillOffInEitherListIsNotGiven() {
        for surface in LampSkillSurface.allCases {
            let all = WorkspaceSkillStore.bundledSkillNames(for: surface)
            #expect(!WorkspaceSkillStore.bundledSkillNames(
                for: surface, offEverywhere: ["sola-scriptura"]
            ).contains("sola-scriptura"))
            #expect(!WorkspaceSkillStore.bundledSkillNames(
                for: surface, offOnSurface: ["sola-scriptura"]
            ).contains("sola-scriptura"))
            #expect(WorkspaceSkillStore.bundledSkillNames(
                for: surface, offEverywhere: ["sola-scriptura"]
            ) == all.subtracting(["sola-scriptura"]))
            #expect(WorkspaceSkillStore.bundledSkillNames(
                for: surface, offEverywhere: ["import-lamp-writing"], offOnSurface: ["import-lamp-writing"]
            ) == all)
        }
        #expect(WorkspaceSkillStore.bundledSkills.filter { !$0.canBeTurnedOff }.map(\.name)
            == ["import-lamp-writing"])
    }

    /// A bundled skill a surface is no longer given is taken out of it.
    ///
    /// Installing only replaces what it is asked for, so a workspace that was
    /// given `import-lamp-writing` by an older build would keep that copy for
    /// ever, frozen at that build, and `read_skill` prefers a workspace's own
    /// copy to the catalog — so the one surface that had the skill would be the
    /// one surface reading a stale one.
    @Test func abundledSkillDroppedFromAsurfaceIsTakenOutOfIt() throws {
        let catalog = try catalog(["build-lamp-deck", "import-lamp-writing", "sola-scriptura"])
        let workspace = workspace()
        defer {
            try? FileManager.default.removeItem(at: catalog)
            try? FileManager.default.removeItem(at: workspace)
        }

        try WorkspaceSkillStore.installBundledSkills(
            named: ["build-lamp-deck", "import-lamp-writing", "sola-scriptura"],
            from: catalog,
            intoSkillDirectoriesOf: workspace
        )
        // A skill of the reader's own, which no install of Lamp's may remove.
        let mine = WorkspaceSkillStore.codexSkillsDirectory(in: workspace)
            .appendingPathComponent("series-planner", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("---\nname: series-planner\n---\n".utf8)
            .write(to: mine.appendingPathComponent("SKILL.md"))

        try WorkspaceSkillStore.installBundledSkills(
            named: WorkspaceSkillStore.bundledSkillNames(for: .writing),
            from: catalog,
            intoSkillDirectoriesOf: workspace
        )

        for provider in [
            WorkspaceSkillStore.codexSkillsDirectory,
            WorkspaceSkillStore.claudeSkillsDirectory,
        ] {
            let present = installed(in: workspace, provider: provider)
            #expect(!present.contains("import-lamp-writing"))
            #expect(present.contains("build-lamp-deck"))
            #expect(present.contains("sola-scriptura"))
        }
        #expect(
            installed(in: workspace, provider: WorkspaceSkillStore.codexSkillsDirectory)
                .contains("series-planner"),
            "a skill of the reader's own was removed by Lamp's own install"
        )
    }

    /// A workspace left over from an older build loses the import skill the
    /// next time its custom skills are brought up to date, not only when Lamp
    /// prepares it again.
    ///
    /// `synchronizeWorkspace` used to exempt every bundled name from its sweep,
    /// so a copy that was installed before the skill left the workspace set
    /// survived every path but `prepare` — and `read_skill` serves a
    /// workspace's own copy ahead of the catalog, so the one workspace holding
    /// a stale copy is the one reading it.
    @Test func synchronizingAworkspaceTakesOutAbundledSkillThatLeftIt() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let workspace = LampWritingWorkspace.root(libraryRootURL: library)
            .appendingPathComponent("a-writing", isDirectory: true)
        let catalog = try catalog(["build-lamp-deck", "import-lamp-writing", "sola-scriptura"])
        defer { try? FileManager.default.removeItem(at: catalog) }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try WorkspaceSkillStore.installBundledSkills(
            named: ["build-lamp-deck", "import-lamp-writing", "sola-scriptura"],
            from: catalog,
            intoSkillDirectoriesOf: workspace
        )

        try await WorkspaceSkillStore.synchronizeWorkspace(workspace, libraryRootURL: library)

        for provider in [
            WorkspaceSkillStore.codexSkillsDirectory,
            WorkspaceSkillStore.claudeSkillsDirectory,
        ] {
            let present = installed(in: workspace, provider: provider)
            #expect(!present.contains("import-lamp-writing"))
            #expect(
                present.contains("build-lamp-deck"),
                "a built-in that does belong here was swept away with it"
            )
            #expect(present.contains("sola-scriptura"))
        }
    }

    /// A built-in stays out of the custom catalog however it got there, so a
    /// reader cannot edit or delete the copy their build ships.
    @Test func aninstalledBuiltInIsStillNotAcustomSkill() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let catalogRoot = WorkspaceSkillStore.catalogDirectory(in: library)
        for name in ["sola-scriptura", "series-planner"] {
            let skill = catalogRoot.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try Data("---\nname: \(name)\ndescription: d\n---\n".utf8)
                .write(to: skill.appendingPathComponent("SKILL.md"))
        }

        let catalogued = try await WorkspaceSkillStore.catalogSkills(in: library).map(\.name)

        #expect(catalogued == ["series-planner"])
    }
}
