import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// What the agent is told of the marks in the documents beside a writing.
///
/// Told of the prose's alone, an agent reads the rest as cleared and
/// rewrites passages the writer has not looked at yet. Told of them
/// without a name, it takes them for the writing's own and looks for
/// those words in a draft that does not hold them.
struct WritingDocumentAgentNoteTests {
    private func review(from old: String, to new: String) -> LampWritingReview {
        LampWritingReview(writingID: "w").markingAssistantChange(from: old, to: new)
    }

    @Test func thenoteNamesTheDocumentEachMarkedPassageIsIn() throws {
        let outline = "One. The flood came suddenly, without warning."
        let notes = "A note the assistant rewrote completely here."
        let note = try #require(WritingChatTurns.documentReviewNotes([
            (
                name: "outline.md",
                review: review(from: "One. The flood came.", to: outline),
                text: outline, known: []
            ),
            (
                name: "notes.md",
                review: review(from: "A note.", to: notes),
                text: notes, known: []
            ),
        ]))
        #expect(note.contains("In outline.md, these are still marked as not yet read:"))
        #expect(note.contains("In notes.md, these are still marked as not yet read:"))
        #expect(note.contains("suddenly, without warning"))
        // By name, so one turn's note reads in the same order as the next.
        let outlineAt = try #require(note.range(of: "In outline.md"))
        let notesAt = try #require(note.range(of: "In notes.md"))
        #expect(notesAt.lowerBound < outlineAt.lowerBound)
    }

    /// Nothing is said of a writing whose documents are all clear, rather
    /// than a line saying so for each: the prose's note already tells the
    /// agent what the marks mean.
    @Test func adocumentWithNothingMarkedIsNotMentioned() {
        let text = "Nothing here was changed by anyone."
        #expect(WritingChatTurns.documentReviewNotes([
            (name: "outline.md", review: LampWritingReview(writingID: "w"), text: text, known: [])
        ]) == nil)
    }

    /// A mark whose words the writer has since rewritten is carried before
    /// it is said, as the prose's are, so the agent is never given a
    /// passage it cannot find.
    @Test func amarkIsCarriedIntoTheTextBeforeItIsSaid() throws {
        let marked = "One. The flood came suddenly, without warning."
        let typed = "One. The flood came suddenly, without any warning at all."
        let note = try #require(WritingChatTurns.documentReviewNotes([
            (
                name: "outline.md",
                review: review(from: "One. The flood came.", to: marked),
                text: typed, known: [marked]
            )
        ]))
        let quoted = note.components(separatedBy: "\"")
        for passage in quoted.enumerated().filter({ $0.offset % 2 == 1 }).map(\.element) {
            #expect(typed.contains(passage), "The agent is given \"\(passage)\", which is not in the file")
        }
    }
}

/// The assistant saying which files it wrote, through its own tool hook.
struct AgentDeclaredWritesTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("declared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func leave(_ payload: [String: Any], in workspace: URL) throws {
        let directory = AgentTerminalLaunchPlanner.wroteDirectory(in: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: payload).write(
            to: directory.appendingPathComponent("wrote.\(UUID().uuidString).json")
        )
    }

    @Test func apathTheAssistantWroteIsReadBackOnce() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        try leave(["tool_name": "Write", "tool_input": ["file_path": file.path]], in: root)

        #expect(AgentDeclaredWrites.take([file.standardizedFileURL.path], in: root).keys.sorted()
            == [file.standardizedFileURL.path])
        // Taken away as it is read: one write is answered once, or every
        // later poll would mark the file again.
        #expect(AgentDeclaredWrites.take([file.standardizedFileURL.path], in: root).isEmpty)
    }

    /// A payload that is not what was expected is passed over rather than
    /// taken for a write: the fallback marks less, never wrongly.
    @Test func apayloadWithNoPathSaysNothing() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try leave(["tool_name": "Bash", "tool_input": ["command": "ls"]], in: root)
        #expect(AgentDeclaredWrites.take(["/anywhere"], in: root).isEmpty)
    }

    @Test func aworkspaceTheAssistantNeverWroteInSaysNothing() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AgentDeclaredWrites.take(["/anywhere"], in: root).isEmpty)
    }

    /// A declaration for a file this look did not see is left where it
    /// is: the look that does see it needs it, and one thrown away is a
    /// mark never made.
    @Test func adeclarationWaitsForTheLookThatCanUseIt() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        try leave([
            "tool_name": "Write",
            "tool_input": ["file_path": file.path, "content": "What the assistant left."],
        ], in: root)

        #expect(AgentDeclaredWrites.take(["/another/file.md"], in: root).isEmpty)
        // Still there for the look that asks about it, with the body
        // the tool reported.
        let taken = AgentDeclaredWrites.take([file.standardizedFileURL.path], in: root)
        #expect(taken[file.standardizedFileURL.path]?.onlyBody == Data("What the assistant left.".utf8))
        #expect(AgentDeclaredWrites.take([file.standardizedFileURL.path], in: root).isEmpty)
    }

    /// A declaration for a file no mark is ever made on goes as soon as a
    /// look reads the declarations: the draft, the files Lamp writes for
    /// the assistant, a file in a folder or outside the workspace, one that
    /// is not Markdown or text. No look asks about those, and they were
    /// left behind for ever. One for a document no look has asked about
    /// yet stays for the look that does.
    @Test func adeclarationNoLookCanUseGoes() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let unusable = [
            "draft.md", "CLAUDE.md", "AGENTS.md", "devotional_context.md", "sources/notes.md", "picture.png",
        ].map { root.appendingPathComponent($0).path } + ["/elsewhere/outline.md"]
        for path in unusable {
            try leave(["tool_name": "Edit", "tool_input": ["file_path": path]], in: root)
        }
        let waiting = root.appendingPathComponent("notes.txt")
        try leave(["tool_name": "Edit", "tool_input": ["file_path": waiting.path]], in: root)
        let outline = root.appendingPathComponent("outline.md")
        try leave(["tool_name": "Edit", "tool_input": ["file_path": outline.path]], in: root)
        let directory = AgentTerminalLaunchPlanner.wroteDirectory(in: root)

        #expect(AgentDeclaredWrites.take([outline.standardizedFileURL.path], in: root).keys.sorted()
            == [outline.standardizedFileURL.path])
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left.count == 1, "\(left.count - 1) declarations no look can use were kept")
        #expect(AgentDeclaredWrites.take([waiting.standardizedFileURL.path], in: root).keys.sorted()
            == [waiting.standardizedFileURL.path])
        for path in unusable {
            #expect(!AgentDeclaredWrites.canBeMarked(URL(fileURLWithPath: path).standardizedFileURL.path, in: root))
        }
    }

    /// Asked about no file, nothing is read: the editor's look asks every
    /// 700 ms, mostly having seen nothing change, and read every payload
    /// each time. Told by one it cannot use, which a read would remove.
    @Test func askedAboutNoFileItReadsNone() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try leave(["tool_name": "Bash", "tool_input": ["command": "ls"]], in: root)
        let directory = AgentTerminalLaunchPlanner.wroteDirectory(in: root)

        #expect(AgentDeclaredWrites.take([], in: root).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
    }

    /// The hook is installed for the CLI that documents it, on the tools
    /// that write files, and never stops a turn.
    @Test func thehookIsInstalledForTheToolsThatWriteFiles() throws {
        let settings = try JSONSerialization.jsonObject(
            with: AgentTerminalLaunchPlanner.claudeSettings()
        ) as? [String: Any]
        let hooks = try #require(settings?["hooks"] as? [String: Any])
        let wrote = try #require(hooks["PostToolUse"] as? [[String: Any]])
        #expect(wrote.first?["matcher"] as? String == "Write|Edit|NotebookEdit")
        let command = try #require(
            (wrote.first?["hooks"] as? [[String: String]])?.first?["command"]
        )
        #expect(command.hasSuffix("exit 0"), "A hook that fails must not be what stops a turn")
        #expect(command.contains("LAMP_CAPTURE_DIR"))
    }
}

extension WritingWorkspaceDocuments {
    func turnBoundary(
        in root: URL, ending: UUID? = nil, starting: UUID? = nil, read: WorkspaceRead? = nil
    ) throws {
        let observer = observe(in: root)
        try observer.boundary(ending: ending, starting: starting) {
            let snapshot = read ?? WorkspaceRead.of(
                root, handOpened: all.filter(\.isHandOpened).map { ($0.relativePath, $0.url) }, observing: watchedURLs
            )
            let listing = try account(snapshot, in: root, initialized: observer.initialized, turn: ending)
            set(listing.documents)
        }
    }
}

@MainActor
final class ObservationFixture {
    let root: URL
    let file: URL
    let editor = WritingWorkspaceDocuments()
    let observer: WorkspaceObservation
    let store: LampWritingReviewStore
    let turn = UUID()
    private var date = Date(timeIntervalSince1970: 3_000_000_000)

    init(_ initial: String = "A", workspace: URL? = nil) throws {
        root = workspace ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("outline.md")
        store = LampWritingReviewStore(rootURL: root)
        try Data(initial.utf8).write(to: file)
        observer = editor.observe(in: root)
        observer.review = .init(writingID: "w", store: store)
        let listing = try editor.account(read(), in: root, initialized: false, turn: turn)
        editor.set(listing.documents)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func install(_ text: String) async throws {
        date.addTimeInterval(1)
        let publication = try await LampWritingDocumentStore.mergeDownloaded(
            Data(text.utf8), modified: date, at: file, fileManager: .default
        )
        try #require(publication != nil)
    }

    func write(_ text: String) throws { try Data(text.utf8).write(to: file, options: .atomic) }

    func read() -> WorkspaceRead { WorkspaceRead.of(root, handOpened: [], observing: [file]) }

    func poll(_ read: WorkspaceRead? = nil, turn: UUID?) throws {
        _ = try editor.account(read ?? self.read(), in: root, initialized: true, turn: turn)
    }

    func conditional(turn: UUID?, afterRead: () async throws -> Void = {}) async throws {
        let result = try await WorkspaceTextFileStore.writeOpened("M", to: file, in: root, expecting: .text("different"))
        try await afterRead()
        observer.save(result.observed, publication: result.publication, document: editor.all[0], turn: turn)
    }

    func history() async throws -> [DevotionalAgentRevision] {
        try await WorkspaceListing.history(for: "outline.md", in: root).reversed()
    }

    func marks() async throws -> [LampWritingReview.Mark] {
        await WritingReviewWork.shared.drained()
        return try store.review(writingID: "w", document: "outline.md").marks
    }

    func declare(_ body: String?, name: String = "outline.md") throws {
        let folder = AgentTerminalLaunchPlanner.wroteDirectory(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var input = ["file_path": root.appendingPathComponent(name).path]
        input["content"] = body
        try JSONSerialization.data(withJSONObject: ["tool_input": input])
            .write(to: folder.appendingPathComponent(UUID().uuidString))
    }
}

@MainActor
struct WritingDocumentMarkProvenanceTests {
    enum Row: CaseIterable {
        case installed, extended, overtaken, twice, returnedWords, remoteRemoval, removed, returned, preimage
    }

    @Test(arguments: Row.allCases, [false, true])
    func pollAndConditionalSaveObserveTheSameChain(_ row: Row, save: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        func look() async throws {
            if save { try await f.conditional(turn: f.turn) }
            else { try f.poll(turn: f.turn) }
        }
        let incoming = DevotionalAgentRevisionKind.incomingChange
        let agent = DevotionalAgentRevisionKind.agentEdit
        let expected: [(String, String, DevotionalAgentRevisionKind)]
        switch row {
        case .installed:
            try await f.install("B")
            expected = [("A", "B", incoming)]
        case .extended:
            try await f.install("B")
            try f.write("C")
            expected = [("A", "B", incoming), ("B", "C", agent)]
        case .overtaken:
            try f.write("C")
            if save {
                try await f.conditional(turn: f.turn) { try await f.install("D") }
            } else {
                let earlier = f.read()
                try await f.install("D")
                try f.poll(earlier, turn: f.turn)
            }
            #expect(f.observer.position(at: f.file)?.generation == 0)
            #expect(try await f.history().map(\.afterMarkdown) == ["C"])
            expected = [("A", "C", agent), ("C", "D", incoming)]
        case .twice:
            try await f.install("B")
            try await f.install("D")
            expected = [("A", "B", incoming), ("B", "D", incoming)]
        case .returnedWords:
            try await f.install("B")
            try await f.install("D")
            try f.write("B")
            expected = [("A", "B", incoming), ("B", "D", incoming), ("D", "B", agent)]
        case .remoteRemoval:
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
            expected = [("A", "", incoming)]
        case .removed:
            try FileManager.default.removeItem(at: f.file)
            expected = [("A", "", agent)]
        case .returned:
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
            try await look()
            try f.write("A")
            expected = [("A", "", incoming), ("", "A", agent)]
        case .preimage:
            try f.write("C")
            try await f.install("B")
            expected = [("A", "C", agent), ("C", "B", incoming)]
        }
        try await look()
        try await look()
        let records = try await f.history()
        #expect(records.map(\.beforeMarkdown) == expected.map { $0.0 })
        #expect(records.map(\.afterMarkdown) == expected.map { $0.1 })
        #expect(records.map(\.kind) == expected.map { $0.2 })
        #expect(records.map(\.turnID) == expected.map { $0.2 == agent ? f.turn : nil })
        let marks = try await f.marks()
        #expect(marks.allSatisfy { $0.turnID == f.turn })
        if row == .removed || !expected.contains(where: { $0.2 == agent }) { #expect(marks.isEmpty) }
        if row == .extended || row == .overtaken || row == .preimage {
            #expect(marks.flatMap(\.pieces).map(\.text) == ["C"])
        }
    }

    @Test(arguments: [false, true])
    func aLookDecodesEachDeclarationOnceAcrossChangedDocuments(_ opening: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let editor = opening ? WritingWorkspaceDocuments() : f.editor
        let observer = editor.observe(in: f.root)
        observer.review = f.observer.review
        let names = (0..<12).map { "part-\($0).md" }
        for name in names {
            if opening {
                _ = try await LampWritingDocumentStore.mergeDownloaded(
                    Data("First".utf8), modified: Date(timeIntervalSince1970: 3_000_000_000),
                    at: f.root.appendingPathComponent(name), fileManager: .default
                )
            }
            let text = "New text in \(name)"
            try Data(text.utf8).write(to: f.root.appendingPathComponent(name))
            try f.declare(text, name: name)
        }
        try f.declare("Later")
        var decoded = 0
        observer.declarationDecoded = { decoded += 1 }
        let listing = try editor.account(f.read(), in: f.root, initialized: !opening, turn: nil)
        editor.set(listing.documents)
        #expect(decoded == names.count + 1)
        _ = try editor.account(f.read(), in: f.root, initialized: true, turn: nil)
        #expect(decoded == names.count + 1)
        await f.observer.history.wait()
        await WritingReviewWork.shared.drained()
        for name in names {
            #expect(try !f.store.review(writingID: "w", document: name).marks.isEmpty)
        }
        let path = f.file.standardizedFileURL.path
        #expect(AgentDeclaredWrites.take([path], in: f.root)[path]?.onlyBody == Data("Later".utf8))
    }

    @Test func autosaveBeforePollMarksOnlyTheExtensionAndAdvancesTheBaseline() async throws {
        let f = try ObservationFixture("In the beginning.")
        defer { f.remove() }
        let phone = "In the beginning the earth was still."
        let agent = "In the beginning the earth was very still."
        try await f.install(phone)
        try f.write(agent)
        f.editor.takeFromSurface("My typing", in: "outline.md")
        let saved = f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: f.turn)
        #expect(saved == nil && f.editor.all[0].text == "My typing")
        let first = try await f.history()
        #expect(first.map(\.kind) == [.incomingChange, .agentEdit])
        #expect(first.map(\.beforeMarkdown) == ["In the beginning.", phone])
        #expect(first.map(\.afterMarkdown) == [phone, agent])
        let marked = try await f.marks().flatMap(\.pieces).map(\.text).joined()
        #expect(marked.contains("very") && !marked.contains("earth"))
        try f.write(agent + " More.")
        try f.poll(turn: UUID())
        #expect(try await f.history().last?.beforeMarkdown == agent)
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func aLaterAssistantCanRestoreTheDownloadedWords(declared: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("B")
        try f.poll(turn: f.turn)
        f.editor.takeSaved("B", in: "outline.md")
        f.editor.takeFromSurface("Mine", in: "outline.md")
        _ = try #require(f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: f.turn))
        if declared { try f.declare("B") }
        try f.write("B")
        try f.poll(turn: f.turn)
        let records = try await f.history()
        #expect(records.map(\.kind) == [.incomingChange, .userEdit, .agentEdit])
        #expect(records.last?.beforeMarkdown == "Mine" && records.last?.turnID == f.turn)
        #expect(try await f.marks().flatMap(\.pieces).map(\.text) == ["B"])
    }

    @Test(arguments: ["body", "path", "two", "incoming", "ambiguous"])
    func declarationsAreEvidenceOnceWithoutMakingUpOrderOrTurns(_ mode: String) async throws {
        let f = try ObservationFixture("A sentence.")
        defer { f.remove() }
        try f.declare("Pending", name: "other.md")
        if mode == "two" || mode == "ambiguous" { try f.declare("An unrelated version.") }
        try f.declare(mode == "body" || mode == "ambiguous" ? "A short sentence." :
            mode == "two" ? "A short sentence. Added later." : nil)
        if mode == "incoming" { try await f.install("A short sentence. Added later.") }
        else { try f.write("A short sentence. Added later.") }
        try f.poll(turn: nil)
        let marks = try await f.marks()
        let words = marks.flatMap(\.pieces).map(\.text).joined()
        #expect(marks.allSatisfy { $0.turnID == nil })
        if mode == "incoming" || mode == "ambiguous" { #expect(marks.isEmpty) }
        else {
            #expect(words.contains("short"))
            #expect(words.contains("later") == (mode != "body"))
        }
        let history = try await f.history()
        #expect(history.count == 1 && history.first?.turnID == nil)
        let other = f.root.appendingPathComponent("other.md").standardizedFileURL.path
        let remaining = AgentDeclaredWrites.take([other, f.file.standardizedFileURL.path], in: f.root)
        #expect(Array(remaining.keys) == [other])
    }
}

extension AgentDeclaredWritesTests {
    @Test func repeatedLargeDeclarationsRetainOnlyRelevantEvidence() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("outline.md").standardizedFileURL.path
        let long = String(repeating: "paragraph ", count: 16_384)
        for n in 0..<48 {
            try leave(["tool_input": ["file_path": path, "content": long + String(n)]], in: root)
        }
        let observed = Data((long + "17").utf8)
        var count = 0
        let result = AgentDeclaredWrites.take([path], in: root, decoded: { count += 1 }) { _ in
            [LampSyncContentRevision.digest(for: observed)]
        }
        var evidence = try #require(result[path])
        #expect(count == 48)
        #expect(evidence.ambiguous && evidence.onlyBody == nil && !evidence.pathOnly)
        let first = evidence.takeMatch(observed)
        #expect(first)
        let second = evidence.takeMatch(observed)
        #expect(!second)
    }
}
