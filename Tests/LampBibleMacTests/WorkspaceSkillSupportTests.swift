import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

struct WorkspaceSkillStoreTests {
    /// Removing a skill queues each file it publishes, by its published
    /// path, before anything goes; then it leaves the catalog, every
    /// writing's selection and every writing's folders.
    @Test func removingASkillQueuesEachFileAndLeavesEveryWriting() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan.", in: fixture.libraryRoot
        )
        let skill = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner")
        try FileManager.default.createDirectory(at: skill.appendingPathComponent("references"), withIntermediateDirectories: true)
        try "A.".write(to: skill.appendingPathComponent("references/a.md"), atomically: true, encoding: .utf8)
        try "hidden".write(to: skill.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try await WorkspaceSkillStore.enableSkill(
            named: "series-planner", in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
        )

        try await WorkspaceSkillStore.deleteSkill(
            named: "series-planner", in: fixture.libraryRoot, now: Date(timeIntervalSince1970: 1_000)
        )

        let queued = LampSyncRemovedModules.load(fromLibraryAt: fixture.libraryRoot).removedAt
        #expect(queued == [
            "Workspaces/Skills/series-planner/SKILL.md": 1_000_000,
            "Workspaces/Skills/series-planner/references/a.md": 1_000_000,
        ])
        #expect(!FileManager.default.fileExists(atPath: skill.path))
        #expect(try await !WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
        ).contains("series-planner"))
        #expect(!FileManager.default.fileExists(atPath: fixture.firstWorkspace
            .appendingPathComponent(".agents/skills/series-planner").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.firstWorkspace
            .appendingPathComponent(".claude/skills/series-planner").path))
    }

    /// A writing whose `.agents` is a link is not swept through it: its
    /// skills are brought up to date nowhere but in the writing.
    @Test func aWritingsLinkedProviderFolderIsNotSweptThrough() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let elsewhere = fixture.root.appendingPathComponent("elsewhere/skills/someone-elses", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.firstWorkspace.appendingPathComponent(".agents"),
            withDestinationURL: fixture.root.appendingPathComponent("elsewhere")
        )
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.synchronizeWorkspace(fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot)
        }
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    /// A skill file counts as saved here only when it differs from what was
    /// last agreed: a downloaded copy, however recently it arrived, goes
    /// with a removal; an edit outlives one, whatever the clocks say.
    @Test func aSkillFilesSaveTimeComesFromItsAgreedDigest() {
        let path = "Workspaces/Skills/word-study/SKILL.md"
        var records = LampSyncFileRecords()
        records.recordInstall(path, in: "src", revision: "r1", digest: "downloaded")
        #expect(WorkspaceSkillStore.skillFileSavedAt(
            path, digest: "downloaded", agreed: records, source: "src", deletedAt: 5_000, now: 9_000
        ) == nil)
        // An offline edit, with the removing Mac's clock ahead of this one.
        #expect(WorkspaceSkillStore.skillFileSavedAt(
            path, digest: "edited", agreed: records, source: "src", deletedAt: 20_000, now: 9_000
        ) == 20_001)
        #expect(WorkspaceSkillStore.skillFileSavedAt(
            path, digest: "edited", agreed: records, source: "src", deletedAt: nil, now: 9_000
        ) == 9_000)
        // No record of agreeing at all: the file is this Mac's to publish.
        #expect(WorkspaceSkillStore.skillFileSavedAt(
            path, digest: "x", agreed: LampSyncFileRecords(), source: "src", deletedAt: 1, now: 9_000
        ) == 9_000)
    }

    /// A file that can't be read is kept, and the deletion stays queued.
    @Test func anUnreadableSkillFileIsNotDeleted() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan.", in: fixture.libraryRoot
        )
        let file = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner/SKILL.md")
        let agreed = try LampSyncContentRevision.digest(forFileAt: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.removeDeletedSkillFile(
                name: "series-planner", relativePath: "SKILL.md", in: fixture.libraryRoot, agreedDigest: agreed
            )
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// A removal from another Mac takes the name out of this Mac's writings;
    /// a kept edit takes nothing.
    @Test func aRemovalElsewhereStripsThisMacsSelections() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan.", in: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.enableSkill(
            named: "series-planner", in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
        )
        let file = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner/SKILL.md")
        try await WorkspaceSkillStore.removeDeletedSkillFile(
            name: "series-planner", relativePath: "SKILL.md", in: fixture.libraryRoot, agreedDigest: "not this"
        )
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot) == ["series-planner"])
        try await WorkspaceSkillStore.removeDeletedSkillFile(
            name: "series-planner", relativePath: "SKILL.md", in: fixture.libraryRoot,
            agreedDigest: try LampSyncContentRevision.digest(forFileAt: file)
        )
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot).isEmpty)
    }

    /// A reference removed on another Mac leaves the writings' copies too,
    /// and their selections as they were.
    @Test func aReferenceRemovedElsewhereLeavesTheCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let library = fixture.libraryRoot
        try await WorkspaceSkillStore.saveSkill(name: "series-planner", description: "Plans", instructions: "Plan.", in: library)
        try await WorkspaceSkillStore.saveReference(ofSkill: "series-planner", relativePath: "references/a.md", text: "A.", in: library)
        try await WorkspaceSkillStore.enableSkill(named: "series-planner", in: fixture.firstWorkspace, libraryRootURL: library)
        let copy = fixture.firstWorkspace.appendingPathComponent(".agents/skills/series-planner/references/a.md")
        #expect(FileManager.default.fileExists(atPath: copy.path))
        let reference = WorkspaceSkillStore.catalogDirectory(in: library).appendingPathComponent("series-planner/references/a.md")
        try await WorkspaceSkillStore.removeDeletedSkillFile(
            name: "series-planner", relativePath: "references/a.md", in: library,
            agreedDigest: try LampSyncContentRevision.digest(forFileAt: reference)
        )
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace, libraryRootURL: library) == ["series-planner"])
    }

    /// A reference is saved only within what a plain skill holds, so a save
    /// never makes a skill the Terminal asks about.
    @Test func aReferenceIsHeldToAPlainSkillsLimits() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = fixture.libraryRoot
        try await WorkspaceSkillStore.saveSkill(name: "series-planner", description: "Plans", instructions: "Plan.", in: library)
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveReference(
                ofSkill: "series-planner", relativePath: "references/big.md",
                text: String(repeating: "a", count: 256 * 1024 + 1), in: library
            )
        }
        for index in 0..<64 {
            try await WorkspaceSkillStore.saveReference(
                ofSkill: "series-planner", relativePath: "references/r\(index).md", text: "R.", in: library
            )
        }
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveReference(
                ofSkill: "series-planner", relativePath: "references/one-more.md", text: "R.", in: library
            )
        }
        // Editing one already there is not one more.
        try await WorkspaceSkillStore.saveReference(
            ofSkill: "series-planner", relativePath: "references/r0.md", text: "Edited.", in: library
        )
        #expect(!WorkspaceSkillStore.isReferencePath("references/Notes.MD"))
        // Counted as the volume counts, in UTF-16 units, not bytes.
        #expect(WorkspaceSkillStore.isReferencePath("references/" + String(repeating: "文", count: 150) + ".md"))
        #expect(!WorkspaceSkillStore.isReferencePath("references/" + String(repeating: "a", count: 300) + ".md"))
        #expect(!WorkspaceSkillStore.isReferencePath("references/a\u{0}b.md"))
        #expect(!WorkspaceSkillStore.isReferencePath("references/f/.\u{0301}hidden.md"))
        let backslashed = "references/a" + "\\" + "\u{0301}b.md"
        #expect(!WorkspaceSkillStore.isReferencePath(backslashed))
        // A part that begins with a combining mark is still a part of its own.
        #expect(WorkspaceSkillStore.referenceParts("references/\u{0301}x/a.md").count == 3)
    }

    /// A new skill under the name of one removed elsewhere takes in what
    /// the removal left of an edit it did not see: that is how the edit is
    /// recovered, and the name is never held for ever.
    @Test func aNewSkillTakesInWhatARemovalLeft() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let left = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner/references", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try "Kept.".write(to: left.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "New", instructions: "New.", in: fixture.libraryRoot, isNew: true
        )
        let files = try await WorkspaceSkillStore.markdownFiles(ofSkill: "series-planner", in: fixture.libraryRoot)
        #expect(files.map(\.path) == ["SKILL.md", "references/a.md"])
        // A new reference never writes over one already on disk.
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveReference(
                ofSkill: "series-planner", relativePath: "references/a.md", text: "Over.", in: fixture.libraryRoot,
                creating: true
            )
        }
    }

    /// Taking a skill out of reader chats that was never in them writes
    /// nothing, so no empty list goes out over another Mac's choice.
    @Test func anUnchangedReaderChatListIsNotWritten() {
        let name = "lamp-reader-list-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        LampSkillChoices.setInReaderChats(false, yourSkill: "series-planner", defaults: defaults)
        #expect(defaults.object(forKey: LampSkillChoices.readerNamesKey) == nil)
        LampSkillChoices.setInReaderChats(true, yourSkill: "series-planner", defaults: defaults)
        LampSkillChoices.setInReaderChats(false, yourSkill: "series-planner", defaults: defaults)
        #expect(defaults.stringArray(forKey: LampSkillChoices.readerNamesKey) == [])
    }

    // MARK: The editor's whole save

    private func skillText(_ fixture: Fixture) throws -> String {
        try String(contentsOf: WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner/SKILL.md"), encoding: .utf8)
    }

    /// Saved over the copy the editor read, or not at all: a copy changed or
    /// removed since is refused, and nothing is written.
    @Test func aWholeSaveRefusesACopyChangedSince() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let made = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: ["references/a.md": "A."], creating: ["references/a.md"],
            expecting: nil, isNew: true, in: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Changed elsewhere.", in: fixture.libraryRoot
        )
        let elsewhere = try skillText(fixture)
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Mine.",
                references: ["references/a.md": "Mine."], creating: [],
                expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
            )
        }
        #expect(try skillText(fixture) == elsewhere)
        let reference = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner/references/a.md")
        #expect(try String(contentsOf: reference, encoding: .utf8) == "A.")
        // Against the copy as it now is, it goes through, and says what it wrote.
        let saved = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Mine.",
            references: [:], creating: [], expecting: elsewhere, isNew: false, in: fixture.libraryRoot
        )
        #expect(saved.skillFile == (try skillText(fixture)))
    }

    /// Every reference is checked before anything is written: a new one the
    /// disk already has refuses the save, SKILL.md included.
    @Test func aWholeSaveChecksEveryReferenceFirst() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let made = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: ["references/a.md": "A."], creating: ["references/a.md"],
            expecting: nil, isNew: true, in: fixture.libraryRoot
        )
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Changed.",
                references: ["references/a.md": "Over."], creating: ["references/a.md"],
                expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
            )
        }
        #expect(try skillText(fixture) == made.skillFile)
        // Nor one pending reference where another needs a folder.
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Changed.",
                references: ["references/n.md": "N.", "references/n.md/c.md": "C."],
                creating: ["references/n.md", "references/n.md/c.md"],
                expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
            )
        }
        // Pairs the volume itself takes for one file, as it says.
        let foldsCase = (try? fixture.libraryRoot.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames != true
        let pairs: [[String]] = foldsCase ? [
            ["references/Notes.md", "references/notes.md/child.md"],
            ["references/Sources.md", "references/\u{017F}ources.md"],
            ["references/\u{03B1}\u{0323}\u{0345}.md", "references/\u{03B1}\u{0323}\u{03B9}.md"],
            ["references/\u{0432}.md", "references/\u{1C80}.md"],
        ] : [["references/notes.md", "references/notes.md/child.md"]]
        for pair in pairs {
            await #expect(throws: (any Error).self) {
                try await WorkspaceSkillStore.saveSkill(
                    name: "series-planner", description: "Plans", instructions: "Changed.",
                    references: [pair[0]: "1.", pair[1]: "2."], creating: Set(pair),
                    expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
                )
            }
        }
        #expect(try skillText(fixture) == made.skillFile)
        // Nor when the probe made an entry past the system's path limit before
        // the clash: taken apart a name at a time, it still goes.
        // Sized so the reference itself fits the limit, 1,000 bytes from
        // the root, and only its copy in the scratch folder passes it.
        let skillPath = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner").path
        let wide = String(repeating: "\u{6587}", count: 80)
        let head = "references/a\(wide)/\(wide)/"
        let room = 1_000 - skillPath.utf8.count - 1 - head.utf8.count - ".md".utf8.count
        // Three bytes and one UTF-16 unit a character, so the name keeps
        // within the volume's 255 units however much room there is.
        let tail = String(repeating: "\u{6587}", count: room / 3) + String(repeating: "b", count: room % 3)
        #expect((tail + ".md").utf16.count <= 255)
        let deep = head + tail + ".md"
        #expect(skillPath.utf8.count + 1 + deep.utf8.count < 1_024)
        #expect(skillPath.utf8.count + 54 + deep.utf8.count > 1_024)
        do {
            _ = try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Changed.",
                references: [deep: "D.", "references/x.md": "X.", "references/x.md/c.md": "C."],
                creating: [deep, "references/x.md", "references/x.md/c.md"],
                expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
            )
            Issue.record("a save whose references clash went through")
        } catch {
            #expect(error.localizedDescription.contains("references/x.md/c.md"))
        }
        // The probe leaves nothing behind, refused or not.
        let skillFolder = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner")
        #expect(try FileManager.default.contentsOfDirectory(atPath: skillFolder.path)
            .allSatisfy { !$0.hasPrefix(".lamp-preflight") })
        // A skill already over the count can still have its instructions saved.
        let references = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner/references", isDirectory: true)
        for index in 0..<70 {
            try "R.".write(to: references.appendingPathComponent("r\(index).md"), atomically: true, encoding: .utf8)
        }
        _ = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Still saves.",
            references: [:], creating: [], expecting: made.skillFile, isNew: false, in: fixture.libraryRoot
        )
    }

    /// A save whose writings could not all be updated is still a save: the
    /// skill is in the catalog, and the failure is reported beside it.
    @Test func aWholeSaveKeepsWhatItWroteWhenAWritingFails() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let selection = WorkspaceSkillStore.selectionURL(in: fixture.firstWorkspace)
        try FileManager.default.createDirectory(at: selection.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: selection)
        let saved = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: ["references/a.md": "A."], creating: ["references/a.md"],
            expecting: nil, isNew: true, in: fixture.libraryRoot
        )
        #expect(saved.writingsNotUpdated != nil)
        #expect(try skillText(fixture) == saved.skillFile)
    }

    /// Every save checks the folders, a reference-only one too: a skill
    /// folder swapped for a link is refused, and nothing is written there.
    @Test func aWholeSaveNeverWritesThroughALink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let made = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: [:], creating: [], expecting: nil, isNew: true, in: fixture.libraryRoot
        )
        let folder = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner")
        let elsewhere = fixture.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try made.skillFile.write(to: elsewhere.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Plan.",
                references: ["references/a.md": "A."], creating: ["references/a.md"],
                expecting: made.skillFile, isNew: false, rewritesSkillFile: false, in: fixture.libraryRoot
            )
        }
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("references").path))
    }

    /// A save that changes only references leaves SKILL.md as it is, with
    /// whatever the editor does not show; a file where a folder should be
    /// refuses the save before anything is written.
    @Test func aReferenceOnlySaveKeepsSkillMDByteForByte() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let imported = "---\nname: series-planner\ndescription: \"Plans\"\nallowed-tools: Read\n---\n\nPlan.\n"
        try imported.write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        _ = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: ["references/a.md": "A."], creating: ["references/a.md"],
            expecting: imported, isNew: false, rewritesSkillFile: false, in: fixture.libraryRoot
        )
        #expect(try skillText(fixture) == imported)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("references"))
        try "not a folder".write(to: folder.appendingPathComponent("references"), atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Changed.",
                references: ["references/b.md": "B."], creating: ["references/b.md"],
                expecting: imported, isNew: false, in: fixture.libraryRoot
            )
        }
        #expect(try skillText(fixture) == imported)
    }

    /// A new skill is ticked in the writing it was made from even where
    /// another writing can't be updated.
    @Test func aNewSkillIsTickedWhereItWasMadePastABrokenWriting() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let broken = WorkspaceSkillStore.selectionURL(in: fixture.secondWorkspace)
        try FileManager.default.createDirectory(at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken)
        let saved = try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans", instructions: "Plan.",
            references: [:], creating: [], expecting: nil, isNew: true,
            enableIn: fixture.firstWorkspace, in: fixture.libraryRoot
        )
        #expect(saved.writingsNotUpdated != nil)
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot) == ["series-planner"])
        #expect(FileManager.default.fileExists(atPath: fixture.firstWorkspace
            .appendingPathComponent(".agents/skills/series-planner/SKILL.md").path))
        // A name too long to hold is refused before anything is written.
        let long = "references/" + String(repeating: "a", count: 300) + ".md"
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Plans", instructions: "Changed.",
                references: [long: "L."], creating: [long],
                expecting: saved.skillFile, isNew: false, in: fixture.libraryRoot
            )
        }
        #expect(try skillText(fixture) == saved.skillFile)
    }

    /// A SKILL.md that is there but can't be read is somebody's skill, and a
    /// new one is never made over it.
    @Test func aNewSkillIsNotMadeOverAnUnreadableOne() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: folder.appendingPathComponent("SKILL.md"))
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "New", instructions: "New.", in: fixture.libraryRoot, isNew: true
            )
        }
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "New", instructions: "New.",
                references: [:], creating: [], expecting: nil, isNew: true, in: fixture.libraryRoot
            )
        }
        #expect(try Data(contentsOf: folder.appendingPathComponent("SKILL.md")) == Data([0xFF, 0xFE, 0x00, 0xD8]))
    }

    /// Lamp's own skills are turned off, never removed.
    @Test func aBuiltInSkillCannotBeRemoved() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.deleteSkill(named: "sola-scriptura", in: fixture.libraryRoot)
        }
        #expect(LampSyncRemovedModules.load(fromLibraryAt: fixture.libraryRoot).removedAt.isEmpty)
    }

    /// A deletion from another Mac takes the file, and once SKILL.md is gone
    /// the writings lose their copies; the last file takes the folder.
    @Test func aSkillRemovedElsewhereLeavesHere() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan.", in: fixture.libraryRoot
        )
        let skill = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot).appendingPathComponent("series-planner")
        try FileManager.default.createDirectory(at: skill.appendingPathComponent("references"), withIntermediateDirectories: true)
        try "A.".write(to: skill.appendingPathComponent("references/a.md"), atomically: true, encoding: .utf8)
        try await WorkspaceSkillStore.enableSkill(
            named: "series-planner", in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
        )
        let copy = fixture.firstWorkspace.appendingPathComponent(".agents/skills/series-planner")
        #expect(FileManager.default.fileExists(atPath: copy.path))

        for path in ["Workspaces/Skills/series-planner/SKILL.md", "Workspaces/Skills/series-planner/references/a.md"] {
            guard case .skillFile(let name, let relativePath) = LampSyncLocalDeletion.target(of: path) else {
                Issue.record("\(path) is not a skill's file"); continue
            }
            let agreed = try LampSyncContentRevision.digest(forFileAt: skill.appendingPathComponent(relativePath))
            try await WorkspaceSkillStore.removeDeletedSkillFile(
                name: name, relativePath: relativePath, in: fixture.libraryRoot, agreedDigest: agreed
            )
            #expect(!FileManager.default.fileExists(atPath: copy.path))
        }
        #expect(!FileManager.default.fileExists(atPath: skill.path))
        // Nothing here asks anything of a path outside the skill.
        try await WorkspaceSkillStore.removeDeletedSkillFile(
            name: "series-planner", relativePath: "../../Library.sqlite", in: fixture.libraryRoot, agreedDigest: nil
        )
    }

    /// A deletion from another Mac never takes a save it did not see: a file
    /// edited here since it was last agreed is kept.
    @Test func aSkillEditedHereOutlivesADeletionElsewhere() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan.", in: fixture.libraryRoot
        )
        let file = WorkspaceSkillStore.catalogDirectory(in: fixture.libraryRoot)
            .appendingPathComponent("series-planner/SKILL.md")
        let agreed = try LampSyncContentRevision.digest(forFileAt: file)
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series", instructions: "Plan better.", in: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.removeDeletedSkillFile(
            name: "series-planner", relativePath: "SKILL.md", in: fixture.libraryRoot, agreedDigest: agreed
        )
        #expect(try await WorkspaceSkillStore.catalogSkills(in: fixture.libraryRoot).map(\.instructions) == ["Plan better."])
    }

    // MARK: A writing's own choice of Lamp's skills

    private var shipped: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMacSupport/Resources/AgentSkills", isDirectory: true)
    }

    private func rawNames(_ workspace: URL) throws -> [String] {
        try JSONDecoder().decode(
            WorkspaceSkillSelection.self,
            from: Data(contentsOf: WorkspaceSkillStore.selectionURL(in: workspace))
        ).names
    }

    /// A writing's off-list rides in its selection as `off:` entries, which
    /// the reading every build shares ignores, and every writer here keeps.
    @Test func aWritingsOffListSurvivesEveryWriter() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let workspace = fixture.firstWorkspace, library = fixture.libraryRoot
        try await WorkspaceSkillStore.saveSkill(name: "planner", description: "Plans", instructions: "Plan.", in: library)
        try await WorkspaceSkillStore.saveSkill(name: "outliner", description: "Outlines", instructions: "Outline.", in: library)
        try await WorkspaceSkillStore.setBuiltInSkill("sola-scriptura", on: false, in: workspace, libraryRootURL: library)
        #expect(try await WorkspaceSkillStore.builtInSkillsOff(in: workspace) == ["sola-scriptura"])
        #expect(try rawNames(workspace) == ["off:sola-scriptura"])

        try await WorkspaceSkillStore.enableSkill(named: "planner", in: workspace, libraryRootURL: library)
        try await WorkspaceSkillStore.enableSkill(named: "outliner", in: workspace, libraryRootURL: library)
        try await WorkspaceSkillStore.disableSkill(named: "outliner", in: workspace, libraryRootURL: library)
        try await WorkspaceSkillStore.deleteSkill(named: "outliner", in: library)
        // A selection from a backup made before there were any to say.
        try await WorkspaceSkillStore.applySelectionData(
            JSONEncoder().encode(WorkspaceSkillSelection(names: ["planner"])), to: workspace, libraryRootURL: library
        )
        #expect(try rawNames(workspace) == ["off:sola-scriptura", "planner"])
        // What every build reads of it is the reader's skills alone.
        #expect(try await WorkspaceSkillStore.enabledSkillNames(in: workspace, libraryRootURL: library) == ["planner"])

        // One that says arrives as it says.
        try await WorkspaceSkillStore.applySelectionData(
            JSONEncoder().encode(WorkspaceSkillSelection(names: ["planner", "off:build-lamp-deck"])),
            to: workspace, libraryRootURL: library
        )
        #expect(try await WorkspaceSkillStore.builtInSkillsOff(in: workspace) == ["build-lamp-deck"])

        try await WorkspaceSkillStore.setBuiltInSkill("build-lamp-deck", on: true, in: workspace, libraryRootURL: library)
        #expect(try rawNames(workspace) == ["planner"])
    }

    /// An `off:` entry is matched against Lamp's table, never looked up as a
    /// path; one for a skill this build lacks is kept for the build that has
    /// it, and one that could not be a skill's name is dropped.
    @Test func anOffEntryIsANameNeverAPath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let workspace = fixture.firstWorkspace, library = fixture.libraryRoot
        let selection = WorkspaceSkillStore.selectionURL(in: workspace)
        try FileManager.default.createDirectory(at: selection.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(WorkspaceSkillSelection(names: [
            "off:import-lamp-writing", "off:../x", "off:", "off:a-future-skill", "off:Sola",
        ])).write(to: selection)
        #expect(try await WorkspaceSkillStore.builtInSkillsOff(in: workspace).isEmpty)
        try await WorkspaceSkillStore.setBuiltInSkill("original-languages", on: false, in: workspace, libraryRootURL: library)
        #expect(try rawNames(workspace) == ["off:a-future-skill", "off:import-lamp-writing", "off:original-languages"])
        #expect(try await WorkspaceSkillStore.builtInSkillsOff(in: workspace) == ["original-languages"])
        // Turning off what a writing cannot is nothing.
        try await WorkspaceSkillStore.setBuiltInSkill("import-lamp-writing", on: true, in: workspace, libraryRootURL: library)
        #expect(try rawNames(workspace).contains("off:import-lamp-writing"))
    }

    /// Arrived from another Mac, a writing's off entry takes that skill out
    /// of the writing here; dropped by an older Mac's rewrite, nothing throws
    /// and the skill is the writing's again.
    @Test func aWritingsOffListReachesItsFolders() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let workspace = fixture.firstWorkspace, library = fixture.libraryRoot
        try WorkspaceSkillStore.installBundledSkills(
            named: LampBundledSkills.names(for: .writing), from: shipped, intoSkillDirectoriesOf: workspace
        )
        try await WorkspaceSkillStore.applySelectionData(
            JSONEncoder().encode(WorkspaceSkillSelection(names: ["off:sola-scriptura"])),
            to: workspace, libraryRootURL: library
        )
        for root in [".agents/skills", ".claude/skills"] {
            let held = try FileManager.default.contentsOfDirectory(atPath: workspace.appendingPathComponent(root).path)
            #expect(!held.contains("sola-scriptura"))
            #expect(held.contains("original-languages"))
        }
        // An older Mac's encoder, which knows only the reader's names.
        try JSONEncoder().encode(WorkspaceSkillSelection(names: [])).write(to: WorkspaceSkillStore.selectionURL(in: workspace))
        #expect(try await WorkspaceSkillStore.builtInSkillsOff(in: workspace).isEmpty)
        try await WorkspaceSkillStore.synchronizeWorkspace(workspace, libraryRootURL: library)
    }

    /// Ticking a skill writes only the selection, so the selection is among
    /// what starts a sync.
    @Test func aTickStartsASync() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let before = LampSyncLocalWork.marks(inLibraryAt: fixture.libraryRoot, includingWorkspaceFiles: true)
        try await WorkspaceSkillStore.setBuiltInSkill(
            "sola-scriptura", on: false, in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
        )
        #expect(LampSyncLocalWork.marks(inLibraryAt: fixture.libraryRoot, includingWorkspaceFiles: true) != before)
    }

    /// A new skill is saved even where a writing's selection can't be read:
    /// it is in no writing yet, and a failure reported after it was written
    /// could never be retried under its name.
    @Test func aNewSkillIsSavedPastAWritingThatCannotBeRead() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()
        let selection = WorkspaceSkillStore.selectionURL(in: fixture.firstWorkspace)
        try FileManager.default.createDirectory(
            at: selection.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("not json".utf8).write(to: selection)
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series",
            instructions: "Plan.", in: fixture.libraryRoot, isNew: true
        )
        #expect(try await WorkspaceSkillStore.catalogSkills(in: fixture.libraryRoot).map(\.name) == ["series-planner"])
    }

    /// A skill made from scratch under a name already used is refused, not
    /// written over the one there, which every writing using it would lose.
    @Test func aNewSkillCannotTakeAnExistingName() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series",
            instructions: "Keep this.", in: fixture.libraryRoot, isNew: true
        )
        await #expect(throws: (any Error).self) {
            try await WorkspaceSkillStore.saveSkill(
                name: "series-planner", description: "Another",
                instructions: "Not this.", in: fixture.libraryRoot, isNew: true
            )
        }
        let kept = try await WorkspaceSkillStore.catalogSkills(in: fixture.libraryRoot)
        #expect(kept.map(\.instructions) == ["Keep this."])
        // The same skill saved again, as a sheet whose save went through
        // retries it, is not a clash.
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series",
            instructions: "Keep this.", in: fixture.libraryRoot, isNew: true
        )
        // Editing it is still saving it.
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner", description: "Plans a series",
            instructions: "Edited.", in: fixture.libraryRoot
        )
        #expect(try await WorkspaceSkillStore.catalogSkills(in: fixture.libraryRoot)
            .map(\.instructions) == ["Edited."])
    }

    @Test func reusesAndUpdatesOneLibrarySkillAcrossWorkspaces() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()

        try await WorkspaceSkillStore.migrateWorkspaceSkills(
            in: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.migrateWorkspaceSkills(
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner",
            description: "Plans a connected teaching series",
            instructions: "Create the series outline.",
            in: fixture.libraryRoot
        )

        try await WorkspaceSkillStore.enableSkill(
            named: "series-planner",
            in: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        let firstCodex = fixture.firstWorkspace.appendingPathComponent(
            ".agents/skills/series-planner/SKILL.md"
        )
        let firstClaude = fixture.firstWorkspace.appendingPathComponent(
            ".claude/skills/series-planner/SKILL.md"
        )
        #expect(FileManager.default.fileExists(atPath: firstCodex.path))
        #expect(FileManager.default.fileExists(atPath: firstClaude.path))
        #expect(!FileManager.default.fileExists(
            atPath: fixture.secondWorkspace.appendingPathComponent(
                ".agents/skills/series-planner/SKILL.md"
            ).path
        ))

        try await WorkspaceSkillStore.enableSkill(
            named: "series-planner",
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.saveSkill(
            name: "series-planner",
            description: "Updated description",
            instructions: "Create a revised series outline.",
            in: fixture.libraryRoot
        )

        for workspace in [fixture.firstWorkspace, fixture.secondWorkspace] {
            let document = try String(
                contentsOf: workspace.appendingPathComponent(
                    ".agents/skills/series-planner/SKILL.md"
                ),
                encoding: .utf8
            )
            #expect(document.contains("Updated description"))
            #expect(document.contains("Create a revised series outline."))
        }

        try await WorkspaceSkillStore.disableSkill(
            named: "series-planner",
            in: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        #expect(!FileManager.default.fileExists(
            atPath: firstCodex.deletingLastPathComponent().path
        ))
        #expect(FileManager.default.fileExists(
            atPath: fixture.libraryRoot.appendingPathComponent(
                "AgentSkills/series-planner/SKILL.md"
            ).path
        ))
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        ) == Set(["series-planner"]))
    }

    @Test func migratesLegacyWorkspaceSkillsWithoutLosingNameConflicts() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.prepareWorkspaces()

        try writeLegacySkill(
            name: "talk-helper",
            instructions: "First definition",
            to: fixture.firstWorkspace
        )
        try writeLegacySkill(
            name: "talk-helper",
            instructions: "Different definition",
            to: fixture.secondWorkspace
        )

        try await WorkspaceSkillStore.migrateWorkspaceSkills(
            in: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        try await WorkspaceSkillStore.migrateWorkspaceSkills(
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        )

        #expect(try await WorkspaceSkillStore.catalogSkills(in: fixture.libraryRoot).map(\.name) == [
            "talk-helper", "talk-helper-2",
        ])
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        ) == Set(["talk-helper"]))
        #expect(try await WorkspaceSkillStore.enabledSkillNames(
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        ) == Set(["talk-helper-2"]))

        let renamedDocument = try String(
            contentsOf: fixture.secondWorkspace.appendingPathComponent(
                ".agents/skills/talk-helper-2/SKILL.md"
            ),
            encoding: .utf8
        )
        #expect(renamedDocument.contains("name: talk-helper-2"))
        #expect(renamedDocument.contains("Different definition"))
    }

    private func writeLegacySkill(name: String, instructions: String, to workspace: URL) throws {
        let directory = workspace.appendingPathComponent(
            ".agents/skills/\(name)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        ---
        name: \(name)
        description: "Legacy skill"
        ---

        \(instructions)
        """.write(
            to: directory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    private struct Fixture {
        let root: URL
        let libraryRoot: URL
        let firstWorkspace: URL
        let secondWorkspace: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-skills-\(UUID().uuidString)", isDirectory: true)
            libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
            firstWorkspace = libraryRoot.appendingPathComponent(
                "AgentWorkspaces/Writing/first",
                isDirectory: true
            )
            secondWorkspace = libraryRoot.appendingPathComponent(
                "AgentWorkspaces/Writing/second",
                isDirectory: true
            )
        }

        func prepareWorkspaces() throws {
            try FileManager.default.createDirectory(
                at: firstWorkspace,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: secondWorkspace,
                withIntermediateDirectories: true
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
