import Foundation
import Testing
@testable import LampBibleMac

/// The writing editor's poll reads its workspace away from the main thread,
/// but only for a hint: whether the files there might differ from what the
/// editor holds. Where they might, the look is made from a read made on the
/// main thread there and then, so nothing read away is taken for the disk's
/// word. A read away can be overtaken while it is away, and acted on, each
/// way of being overtaken went wrong.
@MainActor
struct WorkspacePollReadTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sources", isDirectory: true), withIntermediateDirectories: true
        )
        try write("The prose.", to: "draft.md", in: root)
        try write("An outline.", to: "outline.md", in: root)
        try write("A source.", to: "sources/notes.md", in: root)
        return root
    }

    private func write(_ text: String, to path: String, in root: URL) throws {
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    private func notes(in root: URL) -> [(relativePath: String, url: URL)] {
        [("sources/notes.md", root.appendingPathComponent("sources/notes.md"))]
    }

    /// The editor holding the outline and the source opened by hand, each
    /// as given.
    private func known(
        in root: URL, outline: String = "An outline.", notes: String? = "A source."
    ) throws -> WorkspaceKnown {
        var documents = [document("outline.md", outline)]
        if let notes { documents.append(document("sources/notes.md", notes)) }
        return try #require(WorkspaceKnown.of(
            documents, in: root, available: true, initialized: true, trashing: false
        ))
    }

    private func document(
        _ id: String, _ text: String, inConflict: Bool = false, removed: Bool = false,
        closed: Bool = false, failed: Bool = false
    ) -> WorkspaceKnown.Document {
        WorkspaceKnown.Document(
            id: id, persistedText: text, inConflict: inConflict, removed: removed, closed: closed, failed: failed
        )
    }

    // MARK: - The read

    /// A read holds what the editor's own look reads: the companions, the
    /// draft left out, and each file opened by hand that the listing does
    /// not reach.
    @Test func aReadHoldsTheCompanionsAndTheFilesOpenedByHand() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let read = WorkspaceRead.of(root, handOpened: notes(in: root) + [
            ("outline.md", root.appendingPathComponent("outline.md")),
        ])
        #expect(read.available)
        #expect(try read.companions.get().map { $0.url.lastPathComponent } == ["outline.md"])
        #expect(read.reopened.map(\.contents) == ["A source."], "an open file the listing reaches is not read twice")
    }

    @Test func aMissingWorkspaceReadsAsNotThere() {
        let read = WorkspaceRead.of(
            FileManager.default.temporaryDirectory.appendingPathComponent("lamp-poll-none-\(UUID().uuidString)"),
            handOpened: []
        )
        #expect(!read.available)
        #expect((try? read.companions.get()) == [])
    }

    // MARK: - The hint

    @Test func aReadMightDifferWhereverAlookWouldFindSomething() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let read = WorkspaceRead.of(root, handOpened: notes(in: root))
        #expect(!WorkspaceHint.mightDiffer(read, from: try known(in: root)))
        #expect(WorkspaceHint.mightDiffer(read, from: try known(in: root, outline: "Older.")), "a file changed")
        #expect(WorkspaceHint.mightDiffer(read, from: try known(in: root, notes: nil)), "a file the editor does not hold")
        let removed = try #require(WorkspaceKnown.of(
            [document("outline.md", "An outline."), document("sources/notes.md", "A source.", removed: true)],
            in: root, available: true, initialized: true, trashing: false
        ))
        #expect(WorkspaceHint.mightDiffer(read, from: removed), "a file come back")
        try FileManager.default.removeItem(at: root.appendingPathComponent("outline.md"))
        #expect(WorkspaceHint.mightDiffer(
            WorkspaceRead.of(root, handOpened: notes(in: root)), from: try known(in: root)
        ), "a file gone")
        let unavailable = try #require(WorkspaceKnown.of(
            [], in: root, available: false, initialized: true, trashing: false
        ))
        #expect(WorkspaceHint.mightDiffer(WorkspaceRead.of(root, handOpened: []), from: unavailable), "the workspace back")
    }

    /// Where a look would act on more than the disk's difference from the
    /// documents, a read cannot stand for it, and the look is made at once.
    @Test func whatOnlyAlookCanTellIsLeftToOne() throws {
        let root = URL(fileURLWithPath: "/tmp/lamp-poll-known")
        let plain = [document("outline.md", "An outline.")]
        #expect(WorkspaceKnown.of(plain, in: root, available: true, initialized: true, trashing: false) != nil)
        #expect(WorkspaceKnown.of(plain, in: root, available: true, initialized: false, trashing: false) == nil)
        #expect(WorkspaceKnown.of(plain, in: root, available: true, initialized: true, trashing: true) == nil)
        for held in [
            document("outline.md", "An outline.", inConflict: true),
            document("outline.md", "An outline.", removed: true, closed: true),
            document("outline.md", "An outline.", removed: true, failed: true),
        ] {
            #expect(WorkspaceKnown.of([held], in: root, available: true, initialized: true, trashing: false) == nil)
        }
        let removed = try #require(WorkspaceKnown.of(
            [document("outline.md", "An outline.", removed: true)],
            in: root, available: true, initialized: true, trashing: false
        ))
        #expect(removed.saved.isEmpty, "a removed document's file is not held as there")
    }

    // MARK: - Overtaken reads

    /// One poll whose read away is overtaken by `meanwhile`, landing after
    /// the read and before the poll comes back. Returns what the look was
    /// given, or nil if none was made.
    private func poll(
        _ root: URL, known: WorkspaceKnown, meanwhile: @escaping @Sendable () throws -> Void
    ) async -> WorkspaceRead? {
        let handOpened = notes(in: root)
        var looked: WorkspaceRead?
        await WorkspacePoll().tick(
            known: known,
            readAway: {
                let read = WorkspaceRead.of(root, handOpened: handOpened)
                try? meanwhile()
                return read
            },
            mayLook: { true },
            readHere: { WorkspaceRead.of(root, handOpened: handOpened) },
            look: { looked = $0 }
        )
        return looked
    }

    private func text(of path: String, in read: WorkspaceRead?) -> String? {
        guard let read else { return nil }
        return ((try? read.companions.get()) ?? []).first { $0.url.lastPathComponent == path }?.contents
            ?? read.reopened.first { $0.url.path.hasSuffix(path) }?.contents
    }

    /// A file opened by hand, gone as the read looked, closed and opened
    /// again meanwhile: the look sees it there, not deleted.
    @Test func aFileClosedAndOpenedAgainDuringAreadIsSeenThere() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("sources/notes.md"))
        let looked = await poll(root, known: try known(in: root)) {
            try "A source.".write(
                to: root.appendingPathComponent("sources/notes.md"), atomically: true, encoding: .utf8
            )
        }
        #expect(looked != nil, "the read saw the file gone, so a look is made")
        #expect(text(of: "sources/notes.md", in: looked) == "A source.", "the look was given the read made away")
    }

    /// The assistant writing a file and declaring it between the read and
    /// the look: the look sees the write the declaration names, not the
    /// older text the read found.
    @Test func aWriteDeclaredDuringAreadIsSeenWithItsDeclaration() async throws {
        let root = try workspace()
        try write("An outline, changed elsewhere.", to: "outline.md", in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let looked = await poll(root, known: try known(in: root)) {
            try "An outline, the assistant's.".write(
                to: root.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8
            )
        }
        #expect(text(of: "outline.md", in: looked) == "An outline, the assistant's.", "the look was given the read made away")
    }

    /// Sync installing a phone's copy during the read: the look sees the
    /// phone's copy, so it is the baseline the next change is measured from.
    @Test func aCopySyncInstallsDuringAreadIsSeen() async throws {
        let root = try workspace()
        try write("An outline, before the phone's.", to: "outline.md", in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let looked = await poll(root, known: try known(in: root)) {
            try "An outline, from the phone.".write(
                to: root.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8
            )
        }
        #expect(text(of: "outline.md", in: looked) == "An outline, from the phone.", "the look was given the read made away")
    }

    /// A read that found nothing, overtaken by a change, makes no look: the
    /// next poll sees the change and makes one.
    @Test func aChangeAfterAquietReadIsTheNextPollsToSee() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let known = try known(in: root)
        let missed = await poll(root, known: known) {
            try "An outline, changed.".write(
                to: root.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8
            )
        }
        #expect(missed == nil)
        let next = await poll(root, known: known) {}
        #expect(text(of: "outline.md", in: next) == "An outline, changed.")
    }

    /// The editor's poll goes through `WorkspacePoll`, and every look it
    /// makes is from a read made there and then. Read rather than driven,
    /// because the poll is inside the editor's view.
    @Test func theEditorsPollLooksOnlyAtAreadMadeHere() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/DevotionalEditorView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "private func pollWorkspace() {"))
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let poll = source[start.upperBound..<end.lowerBound]
        #expect(poll.contains("workspacePoll.tick("))
        #expect(poll.contains("readHere: { readWorkspaceHere() }"))
        #expect(poll.contains("refreshWorkspaceDocuments()"), "what only a look can tell is not looked at")
        #expect(poll.components(separatedBy: "lookAtWorkspace(").count == 2)
        #expect(source.components(separatedBy: "WorkspaceRead.of(").count == 3, "a read is made elsewhere")
        let monitor = try #require(source.range(of: "private func monitorWorkspaceDocuments()"))
        #expect(source[monitor.upperBound...].prefix(400).contains("pollWorkspace()"))
    }
}
