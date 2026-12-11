import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMacSupport

/// Noticing work this Mac has to publish that no ledger records, in its
/// workspaces and skills.
///
/// A workspace document written, a source gathered, a skill edited: none of
/// them writes anything but the file itself, so none of them used to start a
/// pass, and they waited on this Mac until somebody pressed Sync. The
/// library's half — modules, a commentary's pictures, decks, review marks —
/// is core's, and tested there (`LampCoreTests.LampSyncLocalWorkTests`);
/// this checks the two halves together, as the controller reads them.
///
/// Every test here stamps the whole library with one old date first, so a
/// change is a change rather than two writes landing in the same millisecond.
struct LampSyncLocalWorkTests {
    private let old = Date(timeIntervalSince1970: 1_600_000_000)
    private let newer = Date(timeIntervalSince1970: 1_700_000_000)
    private var fileManager: FileManager { .default }

    /// A library with one of everything this looks at.
    private func makeLibrary() throws -> URL {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("lamp-local-work-\(UUID().uuidString)", isDirectory: true)
        for file in [
            "Modules/mcheyne.lamp",
            "Databases/mcheyne.sqlite",
            "Presentations/sunday.lampdeck",
            "Presentations/Assets/picture.png",
            "Media/Commentaries/esvsb/map-01.png",
            "WritingReview/advent.json",
            "AgentSkills/write-a-devotional/SKILL.md",
            "AgentWorkspaces/Writing/Advent/notes.md",
            "AgentWorkspaces/Writing/Advent/context/isaiah.md",
            "AgentWorkspaces/Writing/Advent/.lamp/DeletedFiles.json",
            "Indexes/StrongsIndex.sqlite",
            "Bundled/bundled_modules.db.zlib",
        ] {
            try write("{}", to: root.appendingPathComponent(file))
        }
        try stamp(root, to: old)
        return root
    }

    private func write(_ contents: String, to url: URL) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Every file and folder given one date, so nothing differs by accident.
    private func stamp(_ root: URL, to date: Date) throws {
        var urls = [root]
        if let walker = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker { urls.append(url) }
        }
        // Deepest first: setting a date on a file touches its folder.
        for url in urls.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
    }

    private func marks(_ root: URL) -> [String: Int64] {
        LampSyncLocalWork.marks(inLibraryAt: root, includingWorkspaceFiles: true, fileManager: fileManager)
    }

    /// With workspace sync off, an attached source or an edited skill is no
    /// work to publish — only the writing's documents are (`decisions/0024`).
    @Test func withWorkspaceSyncOffOnlyDocumentsAreWork() throws {
        let root = try makeLibrary()
        defer { try? fileManager.removeItem(at: root) }
        let on = LampSyncLocalWork.marks(inLibraryAt: root, includingWorkspaceFiles: true, fileManager: fileManager)
        let off = LampSyncLocalWork.marks(inLibraryAt: root, includingWorkspaceFiles: false, fileManager: fileManager)
        #expect(on.keys.contains { $0.hasSuffix("Context/isaiah.md") })
        #expect(on.keys.contains { $0.contains("write-a-devotional") })
        #expect(!off.keys.contains { $0.hasSuffix("Context/isaiah.md") })
        #expect(!off.keys.contains { $0.contains("write-a-devotional") })
        #expect(off.keys.contains { $0.hasSuffix("Documents/notes.md") }, "documents still are")
    }

    // MARK: - Workspaces and skills

    @Test func editingAWorkspaceDocumentIsWorkToPublish() throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let before = marks(library)

        let document = library
            .appendingPathComponent("AgentWorkspaces/Writing/Advent/notes.md")
        try write("What Advent is for.", to: document)
        try fileManager.setAttributes([.modificationDate: newer], ofItemAtPath: document.path)

        #expect(marks(library) != before)
    }

    @Test func gatheringContextForAWorkspaceIsWorkToPublish() throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let before = marks(library)

        try write(
            "Isaiah 40",
            to: library.appendingPathComponent(
                "AgentWorkspaces/Writing/Advent/context/isaiah-40.md"
            )
        )

        #expect(marks(library) != before)
    }

    @Test func editingASkillIsWorkToPublish() throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let before = marks(library)

        let skill = library.appendingPathComponent("AgentSkills/write-a-devotional/SKILL.md")
        try write("# How to write one", to: skill)
        try fileManager.setAttributes([.modificationDate: newer], ofItemAtPath: skill.path)

        #expect(marks(library) != before)
    }

    /// The one that matters most. A pass writes a workspace's own bookkeeping
    /// as it exports it — the file ledger, the compacted revisions — so a
    /// reading that counted those would find work left behind by every pass,
    /// and this Mac would sync, notice its own writing, and sync again for as
    /// long as the app stayed open.
    @Test func whatAPassWritesBesideAWorkspaceIsNotWork() async throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let workspace = library.appendingPathComponent("AgentWorkspaces/Writing/Advent")
        let before = marks(library)

        var ledger = WorkspaceFileLedger.load(in: workspace)
        ledger.noteChanges(present: ["Documents/notes.md": 1])
        try await ledger.save(in: workspace)
        try write("{}", to: workspace.appendingPathComponent(".lamp/revisions/1.json"))
        try write("{}", to: workspace.appendingPathComponent(".lamp/native-chat-claude.json"))

        #expect(marks(library) == before)
    }

    /// What a pass rebuilds on each Mac is not published and not read here:
    /// the generated instructions, the draft, the provider's own copies.
    @Test func generatedWorkspaceDocumentsAreNotWork() throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let workspace = library.appendingPathComponent("AgentWorkspaces/Writing/Advent")
        let before = marks(library)

        for generated in ["agents.md", "claude.md", "devotional_context.md", "draft.md"] {
            try write("generated", to: workspace.appendingPathComponent(generated))
        }

        #expect(marks(library) == before)
    }

    // MARK: - Every kind of content

    /// Where the Mac keeps each kind of file sync carries, and so what in the
    /// reading moves when one of them changes.
    ///
    /// Exhaustive on purpose. A kind added to `LampSyncFileKind` or
    /// `LampSyncContentKind` stops this compiling until somebody says where
    /// the Mac keeps it — which is the mistake this guards: `gather()` grew a
    /// home for every kind, and a kind left out of *this* reading syncs only
    /// when something else starts a pass.
    ///
    /// An empty list means nothing of its own has to move: it arrives with
    /// something that does.
    private func homes(of kind: LampSyncFileKind) -> [String] {
        switch kind {
        case .module:
            // Every module is installed and removed as whole files in these
            // two folders, whatever is inside it. The content of a notes,
            // writings or highlights module also lives in the user database,
            // and the personal ledger answers for that.
            return ["Modules", "Databases"]
        case .devotionalMedia, .noteMedia, .bookMedia:
            // A writing's and a note's attachments are saved with what holds
            // them, and a book's
            // pictures arrive with the book, so each is already answered for
            // — by the personal ledger, or by the module folders above.
            return []
        case .commentaryMedia:
            // This Mac publishes the first copies, which may be put there by
            // hand: by folder, since a picture is never rewritten at a path.
            return ["Media/Commentaries", "Media/Commentaries/esvsb"]
        case .deck:
            return ["Presentations/sunday.lampdeck"]
        case .deckAsset:
            // Immutable at a path, so only the folder's own date can matter.
            return ["Presentations/Assets"]
        case .writingReview:
            return ["WritingReview/advent.json"]
        case .writingDocument:
            return ["Workspaces/Advent/Documents/notes.md"]
        case .workspaceFile:
            return [
                "Workspaces/Advent/Context/isaiah.md",
                "AgentSkills/write-a-devotional/SKILL.md",
            ]
        }
    }

    @Test func everyKindOfSyncedFileIsReadFromSomewhere() throws {
        let library = try makeLibrary()
        defer { try? fileManager.removeItem(at: library) }
        let marks = marks(library)
        let kinds: [LampSyncFileKind] =
            LampSyncContentKind.allCases.map { .module($0) }
                + [.devotionalMedia, .bookMedia, .commentaryMedia, .deck, .deckAsset, .workspaceFile,
                   .writingReview, .writingDocument]

        for kind in kinds {
            for home in homes(of: kind) {
                #expect(marks[home] != nil, "\(kind) is kept at \(home), which nothing here reads")
            }
        }
    }
}
