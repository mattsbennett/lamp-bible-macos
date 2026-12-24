import Foundation
import LampCore
import LampModuleKit
import LampBibleMacSupport
import Synchronization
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

    @Test func aPollReportsTheGenerationOfEachReadAndOnlyConfirmedAbsences() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        let hand = notes(in: root)[0]
        try await WorkspaceTextFileStore.writeOpened("Outline", to: file, in: root, expecting: .text("An outline."))
        try await WorkspaceTextFileStore.writeOpened("Notes", to: hand.url, in: root, expecting: .text("A source."))
        let read = WorkspaceRead.of(root, handOpened: [hand], observing: [file])
        #expect(try read.companions.get().first?.generation == 1)
        #expect(read.reopened.first?.generation == 1)
        try Data([0xff]).write(to: file)
        try FileManager.default.removeItem(at: hand.url)
        let missed = WorkspaceRead.of(root, handOpened: [hand], observing: [file])
        #expect(missed.omitted[file] == nil)
        #expect(missed.omitted[hand.url]?.generation == 1 && missed.omitted[hand.url]?.text == nil)
        try FileManager.default.removeItem(at: file)
        let removed = WorkspaceRead.of(root, handOpened: [hand], observing: [file])
        #expect(removed.omitted[file]?.generation == 1 && removed.omitted[file]?.text == nil)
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

extension WorkspacePollReadTests {
    private func baseline(_ documents: WritingWorkspaceDocuments, in root: URL) throws -> WorkspaceKnown {
        var known = try #require(WorkspaceKnown.of(
            documents.all, closed: [], in: root, available: true, initialized: true, trashing: false
        ))
        known.unreadable = documents.observations?.unreadableRoutes ?? []
        known.generations = documents.observations?.generations(for: documents.all) ?? [:]
        return known
    }

    @Test func aSelectedPageKeepsItsTypingAcrossARenameAndItsClosedTabFollows() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let workspace = WritingWorkspaceDocuments()
        let old = root.appendingPathComponent("outline.md")
        let new = root.appendingPathComponent("Outline.md")
        var held = DevotionalWorkspaceEditorDocument(url: old, text: "typing", persistedText: "An outline.")
        held.selection = NSRange(location: 2, length: 3)
        workspace.set([held])
        let selected = held.id
        let page = workspace.surfaceTextBinding(selected) { true }
        let reads = PageReleaseReads()
        reads.schedule = { _, _ in }
        let key = "editor/" + selected
        let pending = reads.begin(key)
        reads.whenSettled(key) { page.wrappedValue = "late typing" }

        try FileManager.default.moveItem(at: old, to: new)
        let read = WorkspaceRead.of(root, handOpened: [])
        #expect(WorkspaceHint.mightDiffer(read, from: try baseline(workspace, in: root)))
        let listing = WorkspaceListing(try read.companions.get(), in: root, holding: workspace.all)
        #expect(listing.omitted.isEmpty)
        #expect(listing.files.map(\.index) == [0])
        workspace.set(listing.documents)
        try #require(workspace.all.count == 1)
        let renamed = workspace.all[0]
        #expect(renamed.id == selected)
        #expect(renamed.relativePath == "Outline.md")
        #expect(renamed.url.standardizedFileURL.path == new.standardizedFileURL.path)
        #expect(renamed.selection == held.selection)
        #expect(renamed.text == "typing")
        #expect(renamed.persistedText == "An outline.")
        #expect(workspace.dirty == [selected])
        #expect(reads.isOwed("editor/" + renamed.id))
        reads.end(key, pending)
        #expect(workspace.all[0].text == "late typing")
        page.wrappedValue = "further typing"
        #expect(workspace.all[0].text == "further typing")
        #expect(!WorkspaceHint.mightDiffer(read, from: try baseline(workspace, in: root)))
        let observer = workspace.observe(in: root)
        observer.open(try #require(listing.files.first?.snapshot))
        _ = try #require(workspace.save(workspace.all[0], in: root, closed: false))
        await observer.history.wait()
        #expect(try String(contentsOf: new, encoding: .utf8) == "further typing")

        let closed: Set<String> = [selected]
        let changed: Set<String?> = [selected]
        #expect(WritingWorkspaceTabs.closedPaths(closed, in: workspace.all) == ["Outline.md"])
        try FileManager.default.moveItem(at: new, to: root.appendingPathComponent("OUTLINE.md"))
        let again = WorkspaceRead.of(root, handOpened: [])
        let second = WorkspaceListing(try again.companions.get(), in: root, holding: workspace.all)
        workspace.set(second.documents)
        #expect(workspace.all.map(\.id) == [selected])
        #expect(WritingWorkspaceTabs.closedPaths(closed, in: workspace.all) == ["OUTLINE.md"])
        let shown = WritingWorkspaceTabs.shown(
            documents: workspace.all.map { .init(id: $0.id, needsShowing: $0.isDirty) },
            closed: closed, proseIsClosed: false, selected: nil
        )
        #expect(shown == [nil])
        #expect(WritingWorkspaceTabs.menuRows(
            documents: workspace.all.map(\.id), titles: [:], shown: shown, active: nil, changedWhileClosed: changed
        ).last?.changedWhileClosed == true)
        #expect(!WorkspaceHint.mightDiffer(again, from: try baseline(workspace, in: root)))
    }

    @Test func openingEitherSpellingByHandKeepsTheConflictAndThePollReadsOnlyOnce() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let workspace = WritingWorkspaceDocuments()
        let old = root.appendingPathComponent("outline.md")
        let new = root.appendingPathComponent("Outline.md")
        var held = DevotionalWorkspaceEditorDocument(
            url: old, text: "typing", persistedText: "An outline.", isHandOpened: true
        )
        held.externalText = held.persistedText
        workspace.set([held])
        try FileManager.default.moveItem(at: old, to: new)
        let read = WorkspaceRead.of(root, handOpened: [(held.relativePath, old)])
        #expect(read.reopened.isEmpty)
        let chosen = try WorkspaceTextFileStore.openableSnapshot(at: new, in: root)
        let store = LampWritingReviewStore(rootURL: root)
        let writing = UUID().uuidString
        let marked = LampWritingReview(writingID: writing, document: held.relativePath)
            .markingAssistantChange(from: "", to: held.persistedText, at: Date(timeIntervalSince1970: 1_750_000_000))
        try store.save(marked)
        let opened = workspace.open(chosen, in: root, byHand: true) {
            $0.reconcileReviews(writingID: writing, store: store)
        }
        #expect(opened == held.id)
        await WritingReviewWork.shared.drained()
        let moved = try store.review(writingID: writing, document: "Outline.md")
        #expect(moved.document == "Outline.md")
        #expect(!moved.marks.isEmpty && moved.marks == marked.marks)
        try store.update(writingID: writing, document: "Outline.md") { $0.clearingAll() }
        #expect(try store.review(writingID: writing, document: "Outline.md").marks.isEmpty)
        #expect(workspace.all.count == 1)
        #expect(workspace.all.first?.relativePath == "Outline.md")
        #expect(workspace.all.first?.externalText == held.externalText)
        #expect(workspace.all.first?.text == "typing")
        #expect(workspace.all.first?.isHandOpened == true)
    }

    @Test func aNestedFileOpenedByHandFollowsTheDirectoryEntry() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let old = notes(in: root)[0]
        let held = DevotionalWorkspaceEditorDocument(
            url: old.url, relativePath: old.relativePath, text: "typing", persistedText: "A source.", isHandOpened: true
        )
        try await WorkspaceTextFileStore.writeOpened("Revised", to: old.url, in: root, expecting: .text("A source."))
        try FileManager.default.moveItem(at: old.url, to: root.appendingPathComponent("sources/Notes.md"))
        let read = WorkspaceRead.of(root, handOpened: [old])
        #expect(read.reopened.first?.generation == 1)
        let listing = WorkspaceListing(read.reopened, in: root, holding: [held])
        #expect(listing.omitted.isEmpty)
        #expect(listing.documents.map(\.relativePath) == ["sources/Notes.md"])
        #expect(listing.documents.first?.text == "typing")
    }
}

extension WorkspacePollReadTests {
    @Test func exactPathsWinAndAmbiguousFoldsStaySeparate() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("outline.md")
        let first = root.appendingPathComponent("Outline.md")
        let second = root.appendingPathComponent("OUTLINE.md")
        #expect(WorkspaceListing.matches([old], to: [first, old], in: root) == [1: 0])
        #expect(WorkspaceListing.matches([old], to: [first, second], in: root).isEmpty)
        #expect(WorkspaceListing.matches([old, second], to: [first], in: root).isEmpty)
        #expect(WorkspaceListing.matches([old], to: [first], in: root, ignoresCase: { _ in false }).isEmpty)
        let other = root.appendingPathComponent("sources/Outline.md")
        try FileManager.default.linkItem(at: old, to: other)
        #expect(WorkspaceListing.matches([old], to: [other], in: root).isEmpty)
    }

    @Test func distinctFilesStaySeparateEvenWhenTheirNamesFoldTogether() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        // Back the two case-sensitive directory entries with separate real
        // files even when the test runner's volume ignores case.
        let old = root.appendingPathComponent("outline.md")
        let new = root.appendingPathComponent("Outline.md")
        let backing = root.appendingPathComponent("sources/Outline.md")
        try write("two", to: "sources/Outline.md", in: root)
        let first = try WorkspaceTextFileStore.openableSnapshot(at: old, in: root)
        let second = WorkspaceTextFileSnapshot(url: new, contents: try String(contentsOf: backing, encoding: .utf8))
        let held = DevotionalWorkspaceEditorDocument(url: old, text: "typing", persistedText: first.contents)
        let listing = WorkspaceListing([second, first], in: root, holding: [held])
        #expect(listing.files.map(\.index) == [1, 0])
        #expect(listing.documents.map(\.text) == ["typing", "two"])
        // Even if a volume reports that it ignores case, a fold alone
        // cannot merge two different files.
        for ignoresCase in [false, true] {
            let matches = WorkspaceListing.matches(
                [old], to: [new], in: root, ignoresCase: { _ in ignoresCase },
                identity: { try LampFileIdentity(regularFileAt: $0 == new ? backing : $0) }
            )
            #expect(matches.isEmpty)
        }
    }

    enum Omission: CaseIterable { case unreadable, deleted, linked }

    @Test(arguments: Omission.allCases)
    func aFailedOrMissingReadNeverSuppliesAnAlias(_ reason: Omission) throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("outline.md")
        let held = DevotionalWorkspaceEditorDocument(url: old, text: "typing", persistedText: "An outline.")
        try FileManager.default.removeItem(at: old)
        switch reason {
        case .unreadable: try Data([0xff]).write(to: old)
        case .deleted: break
        case .linked: try FileManager.default.createSymbolicLink(at: old, withDestinationURL: notes(in: root)[0].url)
        }
        let read = WorkspaceRead.of(root, handOpened: [(held.relativePath, old)])
        let listing = WorkspaceListing(try read.companions.get() + read.reopened, in: root, holding: [held])
        #expect(listing.omitted == [0])
        #expect(listing.files.isEmpty)
        #expect(listing.documents == [held])
    }

    @Test func anUnprovenRenameBackCannotReuseAPagesIdentity() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("outline.md")
        var held = DevotionalWorkspaceEditorDocument(url: original, text: "typing", persistedText: "An outline.")
        held.url = root.appendingPathComponent("Outline.md")
        held.relativePath = "Outline.md"
        let ambiguous = [original, root.appendingPathComponent("OUTLINE.md")].map {
            WorkspaceTextFileSnapshot(url: $0, contents: "on disk")
        }
        let listing = WorkspaceListing(ambiguous, in: root, holding: [held])
        #expect(listing.documents.filter { $0.id == held.id } == [held])
        #expect(listing.omitted.isEmpty)
    }

    @Test func anAliasThroughALinkedDirectoryIsNeverAdopted() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("sources"))
        let old = link.appendingPathComponent("notes.md")
        let new = link.appendingPathComponent("Notes.md")
        #expect(WorkspaceListing.matches([old], to: [new], in: root, ignoresCase: { _ in true }).isEmpty)
        #expect(WorkspaceRead.of(root, handOpened: [("linked/notes.md", old)]).reopened.isEmpty)
    }
}

extension WorkspacePollReadTests {
    @Test func anUnchangedHandOpenedFileCostsOneNamePerPoll() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<1024 {
            try Data().write(to: root.appendingPathComponent("sources/other-\(index).rst"))
        }
        let baseline = try known(in: root)
        // Search without read: the file opens by name, but the folder can't
        // be listed, so a lookup that scanned its 1,025 names finds nothing.
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: sources.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sources.path) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: sources.path)) == nil)
        var inspected = 0
        for _ in 0..<4 {
            let read = WorkspaceRead.of(root, handOpened: notes(in: root), inspectedName: { _ in inspected += 1 })
            #expect(read.reopened.map(\.contents) == ["A source."])
            #expect(!WorkspaceHint.mightDiffer(read, from: baseline))
        }
        #expect(inspected == 4)
    }

    @Test func reopeningAfterARenameShowsTheHistoryOnBothSides() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let old = root.appendingPathComponent("outline.md")
        let held = DevotionalWorkspaceEditorDocument(url: old, text: "My edits.", persistedText: "An outline.")
        let history = DevotionalAgentRevisionHistory.shared
        try await history.record(
            kind: .agentEdit, documentPath: held.relativePath, before: "", after: held.persistedText, in: root
        )
        try await history.record(
            kind: .userEdit, documentPath: "sources/outline.md", before: "", after: "Unrelated.", in: root
        )
        try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("Outline.md"))
        let workspace = WritingWorkspaceDocuments()
        let read = WorkspaceRead.of(root, handOpened: [])
        let listing = WorkspaceListing(try read.companions.get(), in: root, holding: [held])
        workspace.set(listing.documents)
        let renamed = try #require(workspace.all.first)
        #expect(renamed.id == held.id)
        let saved = try #require(workspace.save(renamed, in: root, closed: false))
        let path = try #require(renamed.revisionPath)
        try await PendingWorkspaceRevision(kind: .userEdit, before: saved.previous ?? "", after: saved.text)
            .record(for: path, in: root)
        try await history.compact(in: root)
        let files = try WorkspaceRead.of(root, handOpened: []).companions.get()
        let reopened = try #require(WorkspaceListing(files, in: root, holding: []).documents.first)
        #expect(reopened.id == "Outline.md")
        let reopenedPath = try #require(reopened.revisionPath)
        let revisions = try await WorkspaceListing.history(for: reopenedPath, in: root)
        #expect(revisions.count == 2)
        #expect(revisions.contains { $0.afterMarkdown == held.persistedText })
        #expect(revisions.contains { $0.afterMarkdown == held.text && $0.resolvedDocumentPath == reopenedPath })
    }

    @Test func aCaseOnlyRenameWithoutAnEditPreventsTurnVerification() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        guard WritingImportWorkspaceState.volumeIgnoresCase(f.root) else { return }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        let renamed = f.root.appendingPathComponent("Outline.md")
        try FileManager.default.moveItem(at: f.file, to: renamed)
        #expect(LampDocumentPublication.route(f.file) == LampDocumentPublication.route(renamed))
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(f.editor.all.map(\.relativePath) == ["Outline.md"])
        #expect(try await f.history().isEmpty)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
    }

    @Test func aTurnThatRenamesAndEditsAHandOpenedFileCannotUndoOnlyTheDraft() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let turn = UUID()
        let reconciler = DevotionalAgentDraftReconciler(workspace: root, writingID: "writing", applicationSupportURL: nil)
        _ = try await reconciler.synchronize(writing: "The prose.")
        try await DevotionalAgentWorkspaceStore.writeDraftContent("Changed", to: root)
        _ = try await reconciler.reconcile(writing: "The prose.", turnID: turn)
        let old = root.appendingPathComponent("notes.rst")
        try write("Before", to: "notes.rst", in: root)
        let held = DevotionalWorkspaceEditorDocument(
            url: old, text: "Before", persistedText: "Before", isHandOpened: true
        )
        let editor = WritingWorkspaceDocuments()
        editor.set([held])
        try editor.turnBoundary(in: root, starting: turn)
        try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("Notes.rst"))
        try write("After", to: "Notes.rst", in: root)
        let read = WorkspaceRead.of(root, handOpened: [(held.relativePath, old)])
        let listing = WorkspaceListing(read.reopened, in: root, holding: [held])
        let entry = try #require(listing.files.first)
        let document = listing.documents[entry.index]
        #expect(document.id == held.id && document.relativePath == "Notes.rst")
        try editor.turnBoundary(in: root, ending: turn)
        await editor.observations?.history.wait()
        let before = try DevotionalAgentRevisionStore.stateBefore(turn: turn, in: root)
        #expect(before["Notes.rst"] == "Before")
        let pass = try await reconciler.undo(turns: [turn], writing: "Changed")
        guard case .refused(let reason) = pass.outcome else {
            Issue.record("The companion was missed and undo was allowed")
            return
        }
        let refusal = await WorkspaceHistoryWriter.writer(in: root).refusal(for: [turn])
        #expect(reason == refusal)
        #expect(try await DevotionalAgentWorkspaceStore.readDraft(from: root) == "Changed")
    }
}

extension WorkspacePollReadTests {
    @Test func unchangedFinalTextStillWakesTheHintAndTwoObserversAdvanceIndependently() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let other = WorkspaceObservation(in: f.root)
        other.open(try WorkspaceTextFileStore.openableSnapshot(at: f.file, in: f.root))
        try await f.install("B")
        let held = f.read()
        try await f.install("A")
        let final = f.read()
        #expect(WorkspaceHint.mightDiffer(final, from: try baseline(f.editor, in: f.root)))
        try f.poll(final, turn: f.turn)
        #expect(!WorkspaceHint.mightDiffer(final, from: try baseline(f.editor, in: f.root)))
        #expect(other.position(at: f.file)?.generation == 0)
        let b = try #require(try held.companions.get().first)
        other.accept(f.editor.all[0], text: b.contents, generation: b.generation, turn: nil)
        #expect(other.position(at: f.file)?.generation == 1)
        #expect(f.observer.position(at: f.file)?.generation == 2)
        other.accept(f.editor.all[0], text: "A", generation: 2, turn: nil)
        #expect(try await f.history().map(\.afterMarkdown) == ["B", "A"])
    }

    @Test func aPublicationRunLongerThanMemoryIsRetainedThroughAnUnreadableLook() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        for n in 1...19 { try await f.install("v\(n)") }
        let outstanding = f.observer.publications.changes(at: f.file, after: 0, through: .max)
        #expect(outstanding.count == 19)
        #expect(outstanding.filter { $0.bodies.isResident }.count <= WorkspaceBodies.residentLimit)
        try Data([255]).write(to: f.file)
        try f.poll(turn: nil)
        #expect(f.observer.position(at: f.file)?.generation == 0)
        #expect(try await f.history().isEmpty)
        try f.write("v19")
        try f.poll(turn: f.turn)
        let records = try await f.history()
        #expect(records.map(\.afterMarkdown) == (1...19).map { "v\($0)" })
        #expect(records.allSatisfy { $0.kind == .incomingChange && $0.turnID == nil })
        #expect(f.observer.publications.changes(at: f.file, after: 0, through: .max).isEmpty)
    }

    @Test func aReopenedEditorStartsAtTheRestoreAndSeesTheDepartingSaveAsLocal() async throws {
        let writing = UUID().uuidString, old = UUID(), new = UUID()
        try #require(OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: old))
        defer {
            OpenWritingEditors.unregister(writingID: writing, token: old)
            OpenWritingEditors.unregister(writingID: writing, token: new)
        }
        let f = try ObservationFixture()
        defer { f.remove() }
        let writes = LampPendingWrites()
        let queue = WorkspaceRecoveryQueue(writes: writes) { _ in Issue.record("Failed recovery") }
        var page: (() -> Void)?
        let done = AsyncStream<Void>.makeStream()
        f.editor.exit.leave(
            queue: queue, documents: f.editor,
            files: WorkspaceRecoveryFiles(workspace: f.root, writingID: writing, localRoot: f.root),
            save: { _ in
                _ = f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: f.turn)
            },
            saveReported: {}, whenPageTextIsIn: { page = $0 }, saveProse: {},
            finished: { done.continuation.finish() }
        )
        OpenWritingEditors.unregister(writingID: writing, token: old)
        try await f.install("B")
        try await f.install("A")
        try #require(OpenWritingEditors.claim(PaneVisibility(), writingID: writing, token: new))
        let next = WritingWorkspaceDocuments()
        let observer = next.observe(in: f.root)
        let opened = try next.account(f.read(), in: f.root, initialized: false, turn: f.turn)
        next.set(opened.documents)
        #expect(observer.position(at: f.file)?.generation == 2)
        #expect(try await f.history().isEmpty)
        f.editor.takeFromSurface("Leaving", in: "outline.md")
        let resume = try #require(page)
        resume()
        for await _ in done.stream {}
        #expect(f.editor.observations == nil)
        #expect(try await f.history().map(\.kind) == [.incomingChange, .incomingChange, .userEdit])
        try f.write("Assistant")
        _ = try next.account(f.read(), in: f.root, initialized: true, turn: f.turn)
        let records = try await f.history()
        #expect(records.map(\.beforeMarkdown) == ["A", "B", "A", "Leaving"])
        #expect(records.map(\.turnID) == [nil, nil, nil, f.turn])
    }

    @Test func aProvenCaseAliasSurvivesRemovalAndARewriteBackToEarlierWords() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        guard WritingImportWorkspaceState.volumeIgnoresCase(f.root) else { return }
        let upper = f.root.appendingPathComponent("Outline.md")
        func update(_ turn: UUID) throws {
            let listing = try f.editor.account(f.read(), in: f.root, initialized: true, turn: turn) {
                $0.reconcileReviews(writingID: "w", store: f.store)
            }
            f.editor.set(listing.documents)
        }
        try f.write("B")
        try update(UUID())
        try FileManager.default.moveItem(at: f.file, to: upper)
        try Data("C".utf8).write(to: upper)
        try update(UUID())
        try FileManager.default.removeItem(at: upper)
        let missing = try await WorkspaceListing.history(for: "Outline.md", in: f.root)
        #expect(missing.map(\.afterMarkdown) == ["C", "B"])
        try Data("B".utf8).write(to: f.file)
        try update(f.turn)
        let records = try await f.history()
        #expect(records.map(\.afterMarkdown) == ["B", "C", "B"])
        #expect(try DevotionalAgentRevisionStore.stateBefore(turn: f.turn, in: f.root)["outline.md"] == "C")
        _ = try await f.marks()
    }

    @Test func renamedEscapedReviewRetiresItsOldFileAndKeepsTheOwedRestore() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        guard WritingImportWorkspaceState.volumeIgnoresCase(root) else { return }
        let old = "ébauche.md", new = "Ébauche.md"
        let url = root.appendingPathComponent(old)
        let text = "The red fox."
        try Data(text.utf8).write(to: url)
        let store = LampWritingReviewStore(rootURL: root)
        let review = LampWritingReview(writingID: "w", document: old).markingAssistantChange(from: "The fox.", to: text)
        try store.save(review)
        let mark = try #require(review.marks.first?.id)
        guard case .plan(let plan) = review.restoring(marks: [mark], in: text) else {
            Issue.record("No restore plan"); return
        }
        let file = root.appendingPathComponent("owed.json")
        let obligations = WritingReviewObligations(fileURL: file)
        var owed = WritingReviewSession.OwedRestore(
            restore: .init(base: text, restored: plan.applied(to: text), plan: plan), held: text
        )
        owed.document = old
        obligations.owe(owed, for: "w")
        let oldKey = WritingReviewKey(writingID: "w", document: old)
        let newKey = WritingReviewKey(writingID: "w", document: new)
        try FileManager.default.moveItem(at: url, to: root.appendingPathComponent(new))
        let listing = WorkspaceListing(
            try WorkspaceRead.of(root, handOpened: []).companions.get(), in: root,
            holding: [.init(url: url, text: text, persistedText: text)]
        )
        var late = owed
        late.id = UUID()
        obligations.beginRestore(late.id, for: oldKey)
        listing.reconcileReviews(writingID: "w", store: store, obligations: obligations)
        obligations.stillOwed(late, for: "w")
        obligations.endRestore(late.id)
        #expect(obligations.owing(for: newKey).map(\.id) == [owed.id, late.id])
        let pending = try #require(obligations.takeForWriting(owed, for: oldKey))
        #expect(pending.document == new)
        obligations.stillOwed(owed, for: "w")
        #expect(WritingReviewObligations(fileURL: file).owing(for: newKey).first?.id == owed.id)
        await WritingReviewWork.shared.drained()
        #expect(try store.review(writingID: "w", document: new).marks == review.marks)
        #expect(try store.snapshot(writingID: "w", document: old).modified == nil)

        // The old spelling returns outside the editor. A fresh opening
        // sees no rename and the next restore belongs to that spelling.
        try FileManager.default.moveItem(at: root.appendingPathComponent(new), to: url)
        let reopened = WritingWorkspaceDocuments()
        let opening = try reopened.account(WorkspaceRead.of(root, handOpened: []), in: root, initialized: false, turn: nil) {
            $0.reconcileReviews(writingID: "w", store: store, obligations: obligations)
        }
        try #require(opening.documents.contains { $0.relativePath == old })
        var fresh = owed
        fresh.id = UUID()
        obligations.beginRestore(fresh.id, for: oldKey)
        obligations.stillOwed(fresh, for: "w")
        obligations.endRestore(fresh.id)
        #expect(obligations.owing(for: oldKey).map(\.id) == [fresh.id])
        #expect(obligations.owing(for: newKey).map(\.id) == [owed.id, late.id])
    }
}

extension WorkspacePollReadTests {
    @Test func anArrivalAndRemovalBetweenListingsRetainBothVersions() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let new = f.root.appendingPathComponent("new.md")
        _ = try await LampWritingDocumentStore.mergeDownloaded(
            Data("Short lived".utf8), modified: nil, at: new, fileManager: .default
        )
        _ = try await LampWritingDocumentStore.removeDownloaded(at: new, fileManager: .default)
        let read = WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs)
        #expect(WorkspaceHint.mightDiffer(read, from: try baseline(f.editor, in: f.root)))
        try f.poll(read, turn: f.turn)
        let history = try await WorkspaceListing.history(for: "new.md", in: f.root)
        #expect(history.map(\.afterMarkdown) == ["", "Short lived"])
        #expect(history.allSatisfy { $0.kind == .incomingChange && $0.turnID == nil })
        #expect(!f.editor.watchedURLs.contains(new))
    }

    @Test func openingAfterARestoreAcknowledgesTheInstalledGeneration() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        _ = try await LampWritingDocumentStore.mergeDownloaded(
            Data("Restore".utf8), modified: Date(timeIntervalSince1970: 3_000_000_000), at: file, fileManager: .default
        )
        try write("After restore", to: "outline.md", in: root)
        let editor = WritingWorkspaceDocuments(), turn = UUID()
        let observer = editor.observe(in: root)
        let read = WorkspaceRead.of(root, handOpened: [])
        let opening = try editor.account(read, in: root, initialized: false, turn: turn)
        editor.set(opening.documents)
        #expect(observer.position(at: file)?.generation == 1)
        #expect(try await WorkspaceListing.history(for: "outline.md", in: root).isEmpty)
        editor.takeFromSurface("Saved", in: "outline.md")
        _ = try #require(editor.save(editor.all[0], in: root, closed: false))
        try write("Assistant", to: "outline.md", in: root)
        _ = try editor.account(WorkspaceRead.of(root, handOpened: []), in: root, initialized: true, turn: turn)
        let history = try await WorkspaceListing.history(for: "outline.md", in: root)
        #expect(history.map(\.beforeMarkdown) == ["Saved", "After restore"])
        #expect(history.map(\.turnID) == [turn, nil])
    }
}

extension WorkspacePollReadTests {
    @Test func aDownloadAtTheNewSpellingReopensNoAlias() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        guard WritingImportWorkspaceState.volumeIgnoresCase(f.root) else { return }
        let new = f.root.appendingPathComponent("Outline.md")
        try FileManager.default.moveItem(at: f.file, to: new)
        let change = try await LampWritingDocumentStore.mergeDownloaded(
            Data("B".utf8), modified: Date(timeIntervalSince1970: 3_000_000_000), at: new, fileManager: .default
        )
        try #require(change != nil)
        let read = WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs)
        #expect(read.reopened.isEmpty)
        let look = try f.editor.look(read, in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        #expect(look.documents.map(\.relativePath) == ["Outline.md"])
        #expect(look.documents.first?.id == "outline.md")
        await f.observer.history.wait()
    }

    @Test func failedOpeningsReleaseOnlyNewWatches() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = WritingWorkspaceDocuments()
        let observer = editor.observe(in: root)
        let file = notes(in: root)[0]
        func open(trashing: Set<String> = []) throws -> String? {
            try editor.openByHand(file.url, in: root, trashing: trashing, turn: nil, reconcileReviews: { _ in })
        }
        func download(_ version: Int) async throws {
            let change = try await LampWritingDocumentStore.mergeDownloaded(
                Data("Version \(version)".utf8), modified: Date(timeIntervalSince1970: 3_000_000_000 + Double(version)),
                at: file.url, fileManager: .default
            )
            try #require(change != nil)
        }

        try Data([255]).write(to: file.url)
        #expect(throws: (any Error).self) { try open() }
        try await download(1)
        #expect(observer.outstanding.isEmpty)
        #expect(editor.watchedURLs.isEmpty)
        #expect(try open(trashing: [file.relativePath]) == nil)
        try await download(2)
        #expect(observer.outstanding.isEmpty)

        try #require(try open() == file.relativePath)
        try await download(3)
        try Data([255]).write(to: file.url)
        #expect(throws: (any Error).self) { try open() }
        try await download(4)
        #expect(observer.publications.changes(at: file.url, after: 2, through: .max).count == 2)
        #expect(observer.position(at: file.url)?.text == "Version 2")
    }

    @Test func releasingAHandOpenedFileDropsPendingAndFutureDownloads() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = WritingWorkspaceDocuments()
        let observer = editor.observe(in: root)
        let url = notes(in: root)[0].url
        let file = try WorkspaceTextFileStore.openableSnapshot(at: url, in: root)
        _ = editor.open(file, in: root, byHand: true, reconcileReviews: { _ in })
        for body in ["B", "C"] {
            let change = try await LampWritingDocumentStore.mergeDownloaded(
                Data(body.utf8), modified: Date(timeIntervalSince1970: body == "B" ? 3_000_000_000 : 3_000_000_001),
                at: url, fileManager: .default
            )
            try #require(change != nil)
            if body == "B" {
                #expect(observer.outstanding.contains(url))
                editor.set([])
            }
            #expect(observer.outstanding.isEmpty)
            #expect(observer.position(at: url) == nil)
            let read = WorkspaceRead.of(root, handOpened: [], observing: editor.watchedURLs)
            #expect(read.reopened.isEmpty)
        }
    }

    @Test func aRecoveryCompletionDoesNotReverseAnObservedRewrite() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let created = try WorkspaceTextFileStore.createMarkdownDocument(
            named: "Found", in: f.root, initialContents: "Recovered"
        )
        try Data("Changed".utf8).write(to: created.url)
        let listing = try f.editor.account(f.read(), in: f.root, initialized: true, turn: f.turn)
        f.editor.set(listing.documents)
        let id = f.editor.open(created, in: f.root, byHand: false, reconcileReviews: { _ in })
        #expect(id == "Found.md")
        #expect(f.observer.position(at: created.url)?.text == "Changed")
        let history = try await WorkspaceListing.history(for: "Found.md", in: f.root)
        #expect(history.map(\.afterMarkdown) == ["Changed"])
        _ = try await f.marks()
    }
}

extension WorkspacePollReadTests {
    @Test func openingANewCompanionAccountsForItsDownloadAndRewrite() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let file = f.root.appendingPathComponent("new.md")
        _ = try await LampWritingDocumentStore.mergeDownloaded(
            Data("Phone".utf8), modified: nil, at: file, fileManager: .default
        )
        try Data("Agent".utf8).write(to: file)
        let id = try f.editor.openByHand(file, in: f.root, trashing: [], turn: f.turn, reconcileReviews: { _ in })
        #expect(id == "new.md")
        try f.poll(turn: UUID())
        let history = try await WorkspaceListing.history(for: "new.md", in: f.root)
        #expect(history.map(\.kind) == [.agentEdit, .incomingChange])
        #expect(history.map(\.turnID) == [f.turn, nil])
        #expect(try DevotionalAgentRevisionStore.stateBefore(turn: f.turn, in: f.root)["new.md"] == "Phone")
        _ = try await f.marks()
    }

    @Test func removalUnderAnotherSpellingUsesTheManagedURL() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        guard WritingImportWorkspaceState.volumeIgnoresCase(f.root) else { return }
        let other = f.root.appendingPathComponent("Outline.md")
        _ = try await LampWritingDocumentStore.removeDownloaded(at: other, fileManager: .default)
        #expect(f.editor.watchedURLs == [f.file])
        let read = WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs)
        let look = try f.editor.look(read, in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        #expect(look.documents.first?.wasRemovedExternally == true)
        #expect(try await f.history().map(\.kind) == [.incomingChange])
    }

    @Test func readableDocumentErrorsDoNotForceSynchronousPolling() throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        var document = f.editor.all[0]
        document.errorMessage = "Couldn’t write history"
        f.editor.set([document])
        #expect(!WorkspaceHint.mightDiffer(f.read(), from: try baseline(f.editor, in: f.root)))
        document.unreadable = true
        document.errorMessage = nil
        #expect(WorkspaceKnown.of(
            [document], closed: [], in: f.root, available: true, initialized: true, trashing: false
        ) != nil)
    }
}

extension WorkspacePollReadTests {
    @Test func openingKeepsOnlyPublicationsSinceSubscriptionThroughTheRead() async throws {
        let f = try ObservationFixture("Earlier")
        defer { f.remove() }
        try await f.install("A")
        let editor = WritingWorkspaceDocuments()
        let observer = editor.observe(in: f.root)
        try await f.install("B")
        try await f.install("C")
        let read = f.read()
        try await f.install("D")
        let listing = try editor.account(read, in: f.root, initialized: false, turn: f.turn)
        editor.set(listing.documents)
        #expect(editor.all.first?.text == "C")
        let history = try await f.history()
        #expect(history.map(\.beforeMarkdown) == ["A", "B"])
        #expect(history.map(\.afterMarkdown) == ["B", "C"])
        #expect(history.allSatisfy { $0.kind == .incomingChange && $0.turnID == nil })
        #expect(observer.outstanding == [f.file])
        _ = try editor.account(f.read(), in: f.root, initialized: true, turn: f.turn)
        #expect(try await f.history().map(\.afterMarkdown) == ["B", "C", "D"])
    }

    @Test func openingAccountsForARemovalBeforeTheFirstListing() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        let editor = WritingWorkspaceDocuments()
        let observer = editor.observe(in: root)
        _ = try await LampWritingDocumentStore.removeDownloaded(at: file, fileManager: .default)
        let read = WorkspaceRead.of(root, handOpened: [], observing: editor.watchedURLs)
        let omission = try #require(read.omitted[file])
        let listing = try editor.account(read, in: root, initialized: false, turn: UUID())
        #expect(listing.documents.isEmpty)
        #expect(observer.position(at: file)?.generation == omission.generation)
        #expect(await !observer.drainForExit(turn: UUID()))
        let history = try await WorkspaceListing.history(for: "outline.md", in: root)
        #expect(history.map(\.kind) == [.incomingChange])
        #expect(history.first?.beforeMarkdown == "An outline." && history.first?.afterMarkdown == "")
    }

    @Test(arguments: [false, true])
    func aRemovalMissedByTheOpeningReadKeepsItsPreimage(_ exit: Bool) async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("outline.md")
        let editor = WritingWorkspaceDocuments()
        let observer = editor.observe(in: root)
        let watched = editor.watchedURLs
        _ = try await LampWritingDocumentStore.removeDownloaded(at: file, fileManager: .default)
        let first = WorkspaceRead.of(root, handOpened: [], observing: watched)
        try #require(first.omitted.isEmpty)
        try #require(first.companions.get().isEmpty)
        _ = try editor.account(first, in: root, initialized: false, turn: nil)
        let turn = UUID()
        if exit {
            #expect(await observer.drainForExit(turn: turn))
        } else {
            let next = WorkspaceRead.of(root, handOpened: [], observing: editor.watchedURLs)
            _ = try editor.account(next, in: root, initialized: true, turn: turn)
        }
        let history = try await WorkspaceListing.history(for: "outline.md", in: root)
        #expect(history.map(\.kind) == [.incomingChange])
        #expect(history.first?.beforeMarkdown == "An outline." && history.first?.afterMarkdown == "")
        #expect(try DevotionalAgentRevisionStore.stateBefore(turn: turn, in: root).isEmpty)
    }

    @Test(arguments: [LampDocumentPublication.Source.imported, .keptCopy])
    func localArrivalsNameTheirSourceInBothHistories(_ source: LampDocumentPublication.Source) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("added.md")
        let data = Data("Here".utf8)
        let event = try LampWritingDocumentStore.placeExclusively(data, at: url, source: source) {
            try data.write(to: url, options: .withoutOverwriting)
        }
        try f.poll(turn: f.turn)
        let records = try await WorkspaceListing.history(for: "added.md", in: f.root)
        #expect(records.map(\.id) == [event.id])
        let record = try #require(records.first)
        #expect(record.kind.isProtected && record.turnID == nil)
        let title = source == .imported ? "Added here" : "Kept copy"
        #expect(DevotionalAgentRevisionHistoryView.revisionKindTitle(record.kind) == title)
        let changes = try LampWritingChanges.changes(in: f.root, documentPath: "added.md")
        #expect(changes.map(\.source.rawValue) == [title.lowercased()])
    }

    @Test func aFailedArrivalHoldsBackEditsAndConflictAnswersOnlyOnItsDocument() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        try await f.install("B")
        let event = try #require(f.observer.publications.changes(at: f.file, after: 0, through: .max).first)
        // Refuse just this installation. Other writes to the store can succeed.
        try DevotionalAgentRevisionStore.record(
            kind: .incomingChange, documentPath: "collision.md", before: "", after: "Other", eventID: event.id, in: f.root
        )
        try f.write("C")
        try f.poll(turn: f.turn)
        _ = await writer.record([
            .init(.init(kind: .conflictAnswer, before: "C", after: "D"), path: "outline.md"),
            .init(.init(kind: .userEdit, before: "E", after: "F"), path: "other.md")
        ]).result
        await writer.wait()
        #expect(try DevotionalAgentRevisionStore.revisions(in: f.root, documentPath: "outline.md").isEmpty)
        #expect(try DevotionalAgentRevisionStore.revisions(in: f.root, documentPath: "other.md").count == 1)
        #expect(await writer.refusal(for: [f.turn]) != nil)
        let folder = f.root.appendingPathComponent(".lamp/revisions")
        let collision = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains(event.id.uuidString) })
        try FileManager.default.removeItem(at: collision)
        let history = try await f.history()
        #expect(history.map(\.afterMarkdown) == ["B", "C", "D"])
        #expect(history.map(\.kind) == [.incomingChange, .agentEdit, .conflictAnswer])
        #expect(history.map(\.turnID) == [nil, f.turn, nil])
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(await writer.refusal(for: [f.turn]) != nil)
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func aSuccessfulRetryClearsOnlyItsOwnHistoryError(_ saveError: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        writer.beforeWrite = { throw CocoaError(.fileWriteNoPermission) }
        try await f.install("B")
        let look = try f.editor.look(f.read(), in: f.root, turn: nil, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        await writer.wait()
        let id = f.editor.all[0].id
        #expect(f.editor.all[0].errorMessage?.contains("history") == true)
        #expect(f.editor.indexReadyToLeave(id, save: {}) == nil)
        if saveError {
            var document = f.editor.all[0]
            document.errorMessage = "Save failed"
            f.editor.set([document])
        }
        writer.beforeWrite = nil
        writer.retryIfNeeded()
        await writer.wait()
        #expect(f.editor.all[0].errorMessage == (saveError ? "Save failed" : nil))
        #expect(f.editor.indexReadyToLeave(id, save: {}) == (saveError ? nil : 0))
    }

    @Test(arguments: [false, true])
    func failedIncomingHistoryRetriesWithTheOriginalIDs(_ duringWrite: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try await f.install("B")
        try await f.install("C")
        let ids = f.observer.publications.changes(at: f.file, after: 0, through: .max).map(\.id)
        let writer = f.observer.history
        let away = f.root.appendingPathExtension("away")
        if !duringWrite { writer.beforeWrite = { throw CocoaError(.fileWriteNoPermission) } }
        defer { writer.beforeWrite = nil }
        try f.poll(turn: f.turn)
        if duringWrite { try FileManager.default.moveItem(at: f.root, to: away) }
        await writer.wait()
        if duringWrite { try FileManager.default.moveItem(at: away, to: f.root) }
        #expect(f.observer.outstanding.isEmpty)
        #expect(f.observer.position(at: f.file)?.text == "C")
        #expect(try DevotionalAgentRevisionStore.revisions(in: f.root, documentPath: "outline.md").isEmpty)
        writer.beforeWrite = nil
        try f.poll(turn: nil)
        let history = try await f.history()
        #expect(history.map(\.id) == ids)
        #expect(history.map(\.beforeMarkdown) == ["A", "B"])
        #expect(history.map(\.afterMarkdown) == ["B", "C"])
        #expect(try await f.history().map(\.id) == ids)
    }

    @Test(arguments: [false, true])
    func historySpillsOffTheMainThreadWithinItsBudget(_ oneChain: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let count = WorkspaceBodies.residentLimit * 2
        let spilled = Mutex(0)
        let original = writer.spill
        writer.spill = { pair in
            #expect(!Thread.isMainThread)
            try original(pair)
            spilled.withLock { $0 += 1 }
        }
        defer { writer.spill = original }
        for index in 0..<count {
            if oneChain {
                try f.write("Edit \(index)")
                try await f.install("Download \(index)")
            } else {
                try write("Edit \(index)", to: "added\(index).md", in: f.root)
            }
        }
        try f.poll(turn: nil)
        let completed = spilled.withLock { $0 }
        #expect(completed >= count - WorkspaceBodies.residentLimit)
        await writer.wait()
        if oneChain {
            #expect(try await f.history().count == 2 * count)
        } else {
            for index in 0..<count {
                let history = try await WorkspaceListing.history(for: "added\(index).md", in: f.root)
                #expect(history.map(\.afterMarkdown) == ["Edit \(index)"])
            }
        }
    }

    @Test(arguments: ["unchanged", "download", "edit", "save"])
    func aLaterLookCannotRepairAFailedListingForUndo(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        let failure = WorkspaceRead(
            available: true, companions: .failure(CocoaError(.fileReadUnknown)), reopened: [], omitted: [:], unreadable: []
        )
        #expect(throws: CocoaError.self) { try f.poll(failure, turn: f.turn) }
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        if mode == "download" { try await f.install("B") }
        if mode == "edit" || mode == "save" { try f.write("Other") }
        if mode == "save" { try await f.conditional(turn: nil) }

        let extra = f.root.appendingPathComponent("extra.md")
        try Data([0xff]).write(to: extra)
        try f.poll(turn: nil)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        try FileManager.default.removeItem(at: extra)
        let read = WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs)
        try f.poll(read, turn: nil)
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
    }

    @Test func aNewUnreadableFileDisappearingWakesThePollButCannotVerifyUndo() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        let new = f.root.appendingPathComponent("new.md")
        try Data([0xff]).write(to: new)
        try f.poll(turn: f.turn)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        try FileManager.default.removeItem(at: new)
        let read = WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs)
        #expect(read.omitted[new]?.generation == 0)
        if WorkspaceHint.mightDiffer(read, from: try baseline(f.editor, in: f.root)) {
            try f.poll(read, turn: nil)
        }
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        #expect(f.observer.outstanding.isEmpty)
    }

    @Test func exitFilesARemovalUnderTheManagedSpelling() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        guard WritingImportWorkspaceState.volumeIgnoresCase(f.root) else { return }
        let other = f.root.appendingPathComponent("Outline.md")
        _ = try await LampWritingDocumentStore.removeDownloaded(at: other, fileManager: .default)
        #expect(await f.observer.drainForExit(turn: nil))
        #expect(try await f.history().map(\.resolvedDocumentPath) == ["outline.md"])
        #expect(await !f.observer.drainForExit(turn: nil))
        try await f.install("Later")
        #expect(f.observer.outstanding.isEmpty)
    }
}

extension WorkspacePollReadTests {
    @Test(arguments: [Data([0xff]), Data("A\0B".utf8)])
    func exitPreservesTheReadablePreimageOfAMalformedDownload(_ bytes: Data) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let change = try await LampWritingDocumentStore.mergeDownloaded(
            bytes, modified: Date(timeIntervalSince1970: 3_000_000_000), at: f.file, fileManager: .default
        )
        let publication = try #require(change)
        #expect(await f.observer.drainForExit(turn: f.turn))
        #expect(await !f.observer.drainForExit(turn: f.turn))
        let history = try await f.history()
        #expect(history.map(\.kind) == [.recoveredTyping])
        #expect(history.first?.id == publication.id)
        #expect(history.first?.beforeMarkdown == "A" && history.first?.afterMarkdown == "A")
        #expect(history.first?.turnID == nil)
        #expect(try Data(contentsOf: f.file) == bytes)
    }

    @Test func aSharedPublicationHasOnePreimageAcrossAMalformedGap() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try Data([255]).write(to: f.file)
        let reopened = WritingWorkspaceDocuments()
        _ = try reopened.account(f.read(), in: f.root, initialized: false, turn: nil)
        try await f.install("B")
        let id = try #require(f.observer.publications.changes(at: f.file, after: 0, through: .max).first?.id)
        try f.poll(turn: nil)
        _ = try reopened.account(f.read(), in: f.root, initialized: true, turn: nil)
        try f.write("C")
        try f.poll(turn: f.turn)
        let records = try await f.history()
        #expect(records.filter { $0.id == id }.map(\.beforeMarkdown) == [""])
        #expect(records.contains { $0.id != id && $0.beforeMarkdown == "A" && $0.afterMarkdown == "A" })
        #expect(records.last?.afterMarkdown == "C" && records.last?.turnID == f.turn)
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func aLocalPublicationCannotAcknowledgeAnUnreadableSpill(_ trash: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        let document = f.editor.all[0]
        try f.write("Intervening")
        try await f.install("B")
        let pending = f.observer.publications
        let first = try #require(pending.changes(at: f.file, after: 0, through: .max).first)
        try first.bodies.spill()
        let url = try #require(first.bodies.spillURL)
        let bytes = try Data(contentsOf: url)
        try Data().write(to: url)
        if trash {
            let removal = try await WorkspaceTextFileStore.moveToTrash(f.file, in: f.root, expecting: "B") {
                try FileManager.default.removeItem(at: $0)
            }
            await f.observer.trashed(document, publication: removal, turn: f.turn)
        } else {
            let result = try await WorkspaceTextFileStore.writeOpened("Mine", to: f.file, in: f.root, expecting: .text("B"))
            try #require(result.publication != nil)
            f.observer.save(result.observed, publication: result.publication, document: document, turn: f.turn)
        }
        #expect(pending.changes(at: f.file, after: 0, through: .max).count == 2)
        #expect(f.observer.position(at: f.file)?.text == "A")
        try bytes.write(to: url)
        try f.poll(turn: nil)
        let records = try await f.history()
        #expect(records.map(\.afterMarkdown) == ["Intervening", "B", trash ? "" : "Mine"])
        #expect(records.map(\.turnID) == [f.turn, nil, nil])
        #expect(records.map(\.kind) == [.agentEdit, .incomingChange, .userEdit])
        #expect(records.contains { $0.id == first.id })
        #expect(pending.outstanding.isEmpty)
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(await f.observer.history.refusal(for: [f.turn]) != nil)
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func aKnownUnreadableRouteSleepsUntilItChanges(_ held: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let url = held ? f.file : f.root.appendingPathComponent("new.md")
        try Data([255]).write(to: url)
        func read() -> WorkspaceRead { WorkspaceRead.of(f.root, handOpened: [], observing: f.editor.watchedURLs) }
        let look = try f.editor.look(read(), in: f.root, turn: nil, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        let known = try baseline(f.editor, in: f.root)
        let same = read()
        var foreground = 0
        let poll = WorkspacePoll()
        for _ in 0..<3 {
            await poll.tick(known: known, readAway: { same }, mayLook: { true },
                            readHere: { foreground += 1; return read() }, look: { _ in })
        }
        #expect(foreground == 0)
        try Data("A".utf8).write(to: url)
        #expect(WorkspaceHint.mightDiffer(read(), from: known))
        try FileManager.default.removeItem(at: url)
        #expect(WorkspaceHint.mightDiffer(read(), from: known))
    }

    @Test func aStalledReviewRetainsSpilledPairsUntilItsReservationRuns() async throws {
        final class Reference: @unchecked Sendable {
            weak var pair: WorkspaceBodies?
            init(_ pair: WorkspaceBodies) { self.pair = pair }
        }
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let refs = Mutex<[Reference]>([])
        let original = writer.spill
        writer.spill = { pair in
            try original(pair)
            refs.withLock { $0.append(Reference(pair)) }
        }
        defer { writer.spill = original }
        let count = WorkspaceBodies.residentLimit * 2
        for index in 0..<count {
            try f.write("Edit \(index)")
            try await f.install("Download \(index)")
        }
        // An unfilled reservation can expire while history drains. Hold the
        // review queue until we have counted the pairs the marks still need.
        let gate = AsyncStream<Void>.makeStream()
        WritingReviewWork.shared.run { for await _ in gate.stream {} }
        do {
            defer { gate.continuation.finish() }
            try f.poll(turn: f.turn)
            await writer.wait()
            await writer.stagedSpills.wait()
            let retained = refs.withLock { $0.compactMap(\.pair).filter { !$0.isResident }.count }
            #expect(retained >= count - WorkspaceBodies.residentLimit)
        }
        #expect(try await !f.marks().isEmpty)
    }

    @Test func failedHistorySpillsPreventVerificationEvenWhenResidentWritesSucceed() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let writer = f.observer.history
        let original = writer.spill
        writer.spill = { _ in throw CocoaError(.fileWriteNoPermission) }
        defer { writer.spill = original }
        try f.editor.turnBoundary(in: f.root, starting: f.turn)
        for index in 0..<WorkspaceBodies.residentLimit { try await f.install("Download \(index)") }
        try f.editor.turnBoundary(in: f.root, ending: f.turn)
        #expect(await writer.refusal(for: [f.turn]) != nil)
        #expect(try await f.history().count == WorkspaceBodies.residentLimit)
        writer.spill = original
        let clean = UUID()
        try f.editor.turnBoundary(in: f.root, starting: clean)
        try f.editor.turnBoundary(in: f.root, ending: clean)
        #expect(await writer.refusal(for: [clean]) == nil)
        #expect(await writer.refusal(for: [f.turn, clean]) != nil)
    }
}

extension WorkspacePollReadTests {
    @Test func restoreRenamesRespectTheBytesOfWritingIDs() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("owed.json")
        let first = "café", other = "cafe\u{301}"
        let old = "outline.md", new = "Outline.md"
        let text = "The red fox."
        let review = LampWritingReview(writingID: first).markingAssistantChange(from: "The fox.", to: text)
        let mark = try #require(review.marks.first?.id)
        guard case .plan(let plan) = review.restoring(marks: [mark], in: text) else {
            Issue.record("No restore plan"); return
        }
        var restore = WritingReviewSession.OwedRestore(
            restore: .init(base: text, restored: plan.applied(to: text), plan: plan), held: text
        )
        restore.document = old
        try JSONEncoder().encode([first: [restore]]).write(to: file)
        let obligations = WritingReviewObligations(fileURL: file)
        let otherKey = WritingReviewKey(writingID: other, document: old)
        let renamed = WritingReviewKey(writingID: first, document: new)
        var second = restore
        second.id = UUID()
        obligations.owe(second, for: other)
        var late = restore
        late.id = UUID()
        obligations.beginRestore(late.id, for: otherKey)
        obligations.rename(old, to: new, writingID: first)
        obligations.stillOwed(late, for: other)
        var unrelated = restore
        unrelated.id = UUID()
        obligations.beginRestore(unrelated.id, for: renamed)
        obligations.stillOwed(unrelated, for: other)
        for saved in [obligations, WritingReviewObligations(fileURL: file)] {
            #expect(saved.owing(for: renamed).map(\.id) == [restore.id])
            #expect(saved.owing(for: otherKey).map(\.id) == [second.id, late.id, unrelated.id])
        }
    }

    @Test func onlyLiveTurnBoundariesCanVerifyAWholeRun() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NativeAgentChatModel(provider: .claude, workspace: root, mode: .writing)
        let first = UUID(), second = UUID()
        var starts: [UUID] = [], ends: [UUID] = []
        func attach() {
            model.observeTurn(for: "pane", boundary: { ending, starting in
                if let ending { ends.append(ending) }
                if let starting { starts.append(starting) }
            }) { _ in }
        }
        attach()
        model.setCurrentTurnForTesting(first)
        #expect(starts == [first])
        model.stopObservingTurn(for: "pane")
        attach()
        model.setCurrentTurnForTesting(nil)
        #expect(starts == [first] && ends.isEmpty)
        model.setCurrentTurnForTesting(second)
        model.setCurrentTurnForTesting(nil)
        #expect(starts == [first, second] && ends == [second])
        model.stopObservingTurn(for: "pane")
    }
}
