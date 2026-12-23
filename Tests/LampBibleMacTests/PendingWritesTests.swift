import Foundation
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport
import LampCore

/// Holding the app open until what was typed has been written.
///
/// Quit asks everything to write and then waits on this count, so the count is
/// what decides whether an edit survives closing the app. Most of what is held
/// here is about letting go: a hook that never says it is finished stops the
/// app quitting at all, which is worse than the bug it exists to fix.
@MainActor
struct PendingWritesTests {
    @Test(arguments: [false, true])
    func aFailedQuitCopyRequiresRetryOrExplicitDiscard(retry: Bool) {
        var prompts: [Bool] = []
        var attempts = 0
        LampAppDelegate.offerCopyBeforeQuit(ask: { failed in
            prompts.append(failed)
            return prompts.count == 1 || (retry && prompts.count == 2)
                ? .alertFirstButtonReturn : .alertSecondButtonReturn
        }, copy: {
            attempts += 1
            return attempts == 2
        })
        #expect(prompts == [false, true])
        #expect(attempts == (retry ? 2 : 1))
    }

    /// A delegate waiting on `writes`, with its waits held for the test to end.
    @MainActor private final class Quit {
        let app = LampAppDelegate(), writes = LampPendingWrites()
        private(set) var replies = 0
        private(set) var waits: [(length: TimeInterval, end: () -> Void)] = []

        init() {
            let reads = PageReleaseReads()
            reads.schedule = { [unowned self] in waits.append(($0, $1)) }
            app.pageReads = reads
        }

        func settle() -> Bool { app.settle(nil, writes: writes) { self.replies += 1 } }
    }

    /// The five seconds are for all the writes, however many begin meanwhile.
    @Test func patienceIsSpentOnce() {
        let quit = Quit()
        quit.writes.begin()
        #expect(!quit.settle())
        // Another begins as the last one ends, over and over.
        for _ in 0..<3 {
            quit.writes.begin()
            quit.writes.end()
        }
        quit.writes.beginLasting()
        quit.writes.end()
        #expect(quit.replies == 0 && quit.waits.map(\.length) == [5])
        quit.waits[0].end()
        #expect(quit.replies == 0)
        quit.writes.endLasting()
        #expect(quit.replies == 1 && quit.waits.count == 1)
    }

    /// Quitting gives up on a write that takes too long, but not on a lasting
    /// one such as the sync records.
    @Test func lastingOutlastsPatience() {
        let quit = Quit()
        quit.writes.begin()
        quit.writes.beginLasting()
        #expect(!quit.settle())
        quit.waits[0].end()
        #expect(quit.replies == 0, "the records are still being written")
        quit.writes.endLasting()
        #expect(quit.replies == 1, "the other write is given up on")
        quit.writes.end()
        quit.waits[0].end()
        #expect(quit.replies == 1, "it replies once")
    }

    /// Everything is asked to write once, however often quitting looks again.
    @Test func whenQuietStartsNothing() {
        let quit = Quit()
        var flushes = 0
        quit.writes.register(UUID()) { flushes += 1 }
        #expect(quit.writes.whenQuiet { Issue.record("Nothing was in flight") } && flushes == 0)
        quit.writes.begin()
        #expect(!quit.settle() && flushes == 1)
        quit.writes.end()
        #expect(quit.replies == 1 && flushes == 1)
    }

    @Test func anappWithNothingToWriteGoesStraightAway() {
        let writes = LampPendingWrites()
        var finished = false

        let quiet = writes.flushAll { finished = true }

        #expect(quiet, "nothing was outstanding, so there is nothing to wait for")
        #expect(
            finished == false,
            "the caller goes ahead on the return value; calling back as well would answer twice"
        )
    }

    /// An editor holding something registers, is asked, and starts a write. The
    /// app waits for that write and not for the asking.
    @Test func thewaitLastsUntilTheWriteItStartedIsDone() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false

        let quiet = writes.flushAll { finished = true }

        #expect(quiet == false)
        #expect(finished == false, "the write has not landed yet")

        writes.end()

        #expect(finished, "the last write finished, so the app may go")
    }

    @Test func everyWriteHasToFinishBeforeTheAppGoes() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        writes.register(UUID()) { writes.begin() }
        var finished = false

        #expect(writes.flushAll { finished = true } == false)
        writes.end()
        #expect(finished == false, "one editor has written; the other has not")

        writes.end()
        #expect(finished)
    }

    /// A save that fails still ends. Waiting for a write that already gave up
    /// would hold the app open for ever.
    @Test func afailedWriteStillCountsAsFinished() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)

        writes.end()

        #expect(finished, "end() says the write is over, not that it succeeded")
    }

    /// The five-second deadline gives up on a write and lets the app quit. A
    /// write landing afterwards must not then answer a question already
    /// answered.
    @Test func awriteThatLandsAfterTheWaitWasAbandonedSaysNothing() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)

        writes.cancelQuietHandler()
        writes.end()

        #expect(finished == false, "the deadline already let the app go")
    }

    /// The deadline gives up on an ordinary write but not on a lasting one:
    /// the app goes when that write lands, or fails, and not before.
    @Test func theDeadlineWaitsOutAlastingWrite() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        writes.beginLasting()
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)

        #expect(writes.giveUp(butWaitForLasting: { answered += 1 }) == false, "a lasting write is in flight")
        writes.end()
        #expect(answered == 0, "the ordinary write was given up on, and the lasting one is still going")
        writes.endLasting()
        #expect(answered == 1, "the lasting write is over, so the app may go")
        #expect(writes.isQuiet)
    }

    /// With no lasting write in flight the deadline lets the app go at
    /// once, and a write landing later answers nothing.
    @Test func theDeadlineWithNoLastingWriteGoesAtOnce() {
        let writes = LampPendingWrites()
        writes.register(UUID()) { writes.begin() }
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)
        #expect(writes.giveUp(butWaitForLasting: { answered += 1 }))
        writes.end()
        #expect(answered == 0)
    }

    /// Before the deadline, a lasting write is waited for like any other.
    @Test func alastingWriteLandingInTimeLetsTheAppGo() {
        let writes = LampPendingWrites()
        writes.beginLasting()
        var answered = 0
        #expect(writes.flushAll { answered += 1 } == false)
        writes.endLasting()
        #expect(answered == 1)
    }

    @Test func aneditorThatHasGoneAwayIsNotAsked() {
        let writes = LampPendingWrites()
        let id = UUID()
        var asked = 0
        writes.register(id) { asked += 1 }

        writes.unregister(id)
        #expect(writes.flushAll {} )

        #expect(asked == 0)
        #expect(writes.registrationCount == 0)
    }

    /// Reopening the same editor must not leave two registrations behind, or a
    /// stale one would be asked to write on behalf of a view that is gone.
    @Test func registeringTwiceUnderOneKeyKeepsOneRegistration() {
        let writes = LampPendingWrites()
        let id = UUID()
        writes.register(id) {}
        writes.register(id) {}

        #expect(writes.registrationCount == 1)
    }

    /// Belt and braces: an unbalanced `end()` must not drive the count below
    /// zero, where a later real write would never bring it back to quiet.
    @Test func anunmatchedEndDoesNotBreakTheCount() {
        let writes = LampPendingWrites()
        writes.end()
        writes.end()
        #expect(writes.isQuiet)

        writes.register(UUID()) { writes.begin() }
        var finished = false
        #expect(writes.flushAll { finished = true } == false)
        writes.end()

        #expect(finished, "the count still reaches quiet after a stray end()")
    }

    // MARK: - The way out

    /// The page's read never answers. What the page had already reported is
    /// saved anyway, at once, and quitting is still held for the wait.
    @Test func whatIsReportedIsSavedBeforeThePageIsWaitedOn() {
        let writes = LampPendingWrites()
        var reported = false
        var quietWhenThePageWasAsked: Bool?
        var arrived = false

        writes.leave(
            saveReported: { reported = true },
            whenPageTextIsIn: { _ in quietWhenThePageWasAsked = writes.isQuiet },
            saveWhatArrived: { arrived = true }
        )

        #expect(reported, "text already in the document does not wait on the page")
        #expect(
            quietWhenThePageWasAsked == false,
            "counted from before the wait, so a quit meanwhile waits for it"
        )
        #expect(writes.isQuiet == false, "the page has not answered yet")
        #expect(arrived == false)
    }

    /// Quit asks, the page answers, and the app waits until what the page
    /// brought is saved, not merely until the page has answered.
    @Test func quittingWaitsUntilWhatArrivedIsSaved() async {
        let writes = LampPendingWrites()
        let gate = Gate()
        var pageTextIsIn: (() -> Void)?
        var saving = false
        var saved = false
        writes.register(UUID()) {
            writes.leave(
                saveReported: {},
                whenPageTextIsIn: { pageTextIsIn = $0 },
                saveWhatArrived: {
                    saving = true
                    await gate.wait()
                    saved = true
                }
            )
        }
        var finished = false

        #expect(writes.flushAll { finished = true } == false)
        #expect(finished == false, "the page has not answered")

        pageTextIsIn?()
        await settle { saving }
        #expect(saving, "the page answered, so the save of what it brought began")
        #expect(finished == false, "that save has not landed")
        #expect(writes.isQuiet == false)

        gate.open()
        await settle { finished }
        #expect(saved)
        #expect(finished, "the save landed, so the app may go")
    }

    /// Text arriving while the save is written overtakes it; the save is made
    /// again with that text, since on the way out no autosave follows.
    @Test func aSaveOvertakenByArrivingTextIsMadeAgain() async {
        var held = "older"
        var submitted: [String] = []

        let landed = await LampPendingWrites.saveUntilLanded(
            tries: 3,
            ready: { true },
            held: { held },
            save: { text in
                submitted.append(text)
                if submitted.count == 1 {
                    held = "newer"
                    return false
                }
                return true
            }
        )

        #expect(landed)
        #expect(submitted == ["older", "newer"])
    }

    /// A save that fails with nothing having overtaken it would fail the same
    /// way again.
    @Test func aSaveThatFailsIsNotRepeated() async {
        var submitted: [String] = []

        let landed = await LampPendingWrites.saveUntilLanded(
            tries: 3,
            ready: { true },
            held: { "text" },
            save: { text in
                submitted.append(text)
                return false
            }
        )

        #expect(landed == false)
        #expect(submitted == ["text"])
    }

    // MARK: - The writing editor's exit

    @Test(arguments: ["invalid", "nul", "directory", "refused"])
    func aFailedLastWriteKeepsBothTheObstructionAndTheTyping(_ obstacle: String) async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let url = try editor.open("outline.md", typed: "My last sentence.")
        let bytes: Data
        switch obstacle {
        case "invalid": bytes = Data([0xff])
        case "nul": bytes = Data("a\0b".utf8)
        case "directory":
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            bytes = Data()
        default:
            editor.refused.insert("outline.md")
            bytes = Data("Original".utf8)
        }
        if obstacle != "directory" { try bytes.write(to: url) }

        editor.leave()
        await editor.finish()
        let held = try #require(editor.documents.all.first)
        #expect(held.isDirty)
        #expect(!held.hasExternalConflict && held.errorMessage != nil)
        #expect(held.unreadable == (obstacle != "refused"))
        #expect(editor.saved.isEmpty)
        if obstacle == "directory" {
            #expect(try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        } else {
            #expect(try Data(contentsOf: url) == bytes)
        }
        let entries = await editor.files.copies(for: "outline.md") { Issue.record(Comment(rawValue: $0)) }
        #expect(entries.count == 1)
        let copy = try await #require(entries.first { $0.preview == "My last sentence." }).load()
        #expect(copy.kind == .recoveredTyping && copy.turnID == nil)
        #expect(copy.beforeMarkdown == "Original")
        #expect(copy.afterMarkdown == "My last sentence.")
        let history = try editor.history("outline.md")
        #expect(Set(history.map(\.id)) == Set(entries.map(\.id)))
        #expect(history.first?.id == copy.id)
        #expect(history.first?.kind == .recoveredTyping && history.first?.turnID == nil)
        #expect(history.first?.beforeMarkdown == copy.beforeMarkdown)
        #expect(editor.issues.isEmpty)
    }

    @Test func deletingAFileAsTheWriterClearsItKeepsTheOriginal() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "")
        try FileManager.default.removeItem(at: url)
        editor.leave()
        await editor.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let history = try editor.history(path)
        #expect(history.map(\.beforeMarkdown) == ["", ""])
        #expect(history.map(\.afterMarkdown) == ["", "Original"])
        #expect(try await editor.copies(path).sorted() == ["", "Original"])
    }

    @Test func aNewConflictDuringExitKeepsBothBaselinesForTheSameTyping() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "Mine")
        editor.refused.insert(path)
        editor.leave()
        try Data("Replacement".utf8).write(to: url)
        await editor.finish()
        let typing = try editor.history(path).filter { $0.afterMarkdown == "Mine" }
        #expect(typing.map(\.beforeMarkdown) == ["Replacement", "Original"])
        let copies = await editor.files.copies(for: path) { Issue.record(Comment(rawValue: $0)) }
        #expect(Set(copies.filter { $0.preview == "Mine" }.map(\.id)) == Set(typing.map(\.id)))
    }

    @Test(arguments: ["path", "before", "after"])
    func exitComparesTheCurrentPathAndBothSnapshotsByBytes(_ changed: String) async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "é.md"
        try editor.open(path, typed: "é")
        var document = try #require(editor.documents.all.first)
        document.externalText = "à"
        editor.documents.set([document])
        editor.leave()
        switch changed {
        case "path": document.relativePath = "e\u{301}.md"
        case "before": document.externalText = "a\u{300}"
        default: document.text = "e\u{301}"
        }
        document.errorMessage = "Still unsaved"
        editor.documents.set([document])
        await editor.finish()
        let typing = try editor.history(path).filter { $0.afterMarkdown == "é" }
        #expect(typing.count == 2)
        let latest = try #require(typing.first)
        #expect(latest.resolvedDocumentPath.utf8.elementsEqual(document.relativePath.utf8))
        #expect(latest.beforeMarkdown.utf8.elementsEqual(try #require(document.externalText).utf8))
        #expect(latest.afterMarkdown.utf8.elementsEqual(document.text.utf8))
    }

    @Test func historyUsesTheTimeCapturedForTheIndependentCopy() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let copy = DevotionalAgentRevision(createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                                           kind: .recoveredTyping, documentPath: "outline.md",
                                           beforeMarkdown: "Original", afterMarkdown: "Mine")
        _ = try await editor.files.store(copy)
        try await WorkspaceRecoveryHistory.record(copy, in: editor.workspace)
        let entry = try #require(try editor.history("outline.md").first)
        #expect(entry.id == copy.id && entry.createdAt == copy.createdAt)
    }

    @Test func recoveryPrecedesThePageAndProseAndKeepsLateTyping() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        try editor.open(path, typed: "First")
        editor.refused.insert(path)
        editor.closed.insert(path)
        let prose = Gate()
        editor.prose = prose
        editor.quit()

        // A late report clears the write error before the first task can run.
        editor.documents.takeFromSurface("Page", in: path)
        await editor.exit.waitForRecovery()
        #expect(try await editor.copies(path) == ["First"])
        #expect(try editor.history(path).map(\.afterMarkdown) == ["First"])
        editor.answerPage()
        await settle { editor.savingProse }
        #expect(editor.savingProse)
        await editor.exit.waitForRecovery()
        #expect(try await editor.copies(path).sorted() == ["First", "Page"])
        editor.documents.takeFromSurface("Last", in: path)
        prose.open()
        await editor.finish()
        #expect(editor.quiet)
        #expect(try await editor.copies(path).sorted() == ["First", "Last", "Page"])
        let history = try editor.history(path)
        let latest = try #require(history.first)
        try DevotionalAgentRevisionStore.compact(
            in: editor.workspace, now: latest.createdAt.addingTimeInterval(31 * 86_400)
        )
        #expect(try editor.history(path).map(\.afterMarkdown) == ["Last", "Page", "First"])
        #expect(history.allSatisfy { $0.kind == .recoveredTyping && $0.turnID == nil })
    }

    @Test func aConflictStillFilesTheWritersWordsEvenWhenLocalStorageFails() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "My words")
        try Data("Their words".utf8).write(to: url)
        try Data([1]).write(to: editor.local)
        editor.leave()
        await editor.finish()
        let history = try editor.history(path)
        #expect(history.map(\.kind) == [.recoveredTyping, .recoveredTyping])
        #expect(history.last?.afterMarkdown == "Original")
        let revision = try #require(history.first)
        #expect(revision.kind == .recoveredTyping && revision.turnID == nil)
        #expect(revision.beforeMarkdown == "Their words" && revision.afterMarkdown == "My words")
        #expect(editor.queue.textForQuit?.contains("My words") == true)
        #expect(editor.queue.textForQuit?.contains("Original") == true)
        #expect(try Data(contentsOf: url) == Data("Their words".utf8))

        // A later edit and a local retry leave both recoveries unchanged.
        try DevotionalAgentRevisionStore.record(
            kind: .userEdit, documentPath: path, before: "My words", after: "Original",
            in: editor.workspace, createdAt: revision.effectiveDate.addingTimeInterval(1)
        )
        try DevotionalAgentRevisionStore.compact(in: editor.workspace, now: revision.effectiveDate.addingTimeInterval(2))
        #expect(try editor.history(path).filter { $0.kind == .recoveredTyping } == history)
        try FileManager.default.removeItem(at: editor.local)
        var quiet = false
        let immediate = editor.writes.flushAll { quiet = true }
        #expect(!immediate)
        await editor.queue.retrying?.value
        #expect(quiet && editor.writes.isQuiet)
        #expect(editor.queue.textForQuit == nil)
        #expect(try await editor.copies(path).sorted() == ["My words", "Original"])
        #expect(try editor.history(path).filter { $0.kind == .recoveredTyping } == history)
    }

    @Test(arguments: [false, true])
    func turnUndoStillDependsOnTheTurnsCompanionRecord(changedCompanion: Bool) async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let workspace = editor.workspace
        let path = "notes.md"
        let url = try editor.open(path, typed: "Unsaved")
        let turn = UUID()
        try editor.documents.turnBoundary(in: workspace, starting: turn)
        let reconciler = DevotionalAgentDraftReconciler(workspace: workspace, writingID: "writing", applicationSupportURL: nil)
        try await DevotionalAgentWorkspaceStore.writeDraftContent("Mine", to: workspace)
        _ = try await reconciler.synchronize(writing: "Mine")
        try await DevotionalAgentWorkspaceStore.writeDraftContent("Changed", to: workspace)
        _ = try await reconciler.reconcile(writing: "Mine", turnID: turn)
        if changedCompanion {
            try Data("Notes".utf8).write(to: url)
        } else {
            editor.refused.insert(path)
        }
        try editor.documents.turnBoundary(in: workspace, ending: turn)
        editor.leave()
        await editor.finish()
        try await DevotionalAgentRevisionHistory.shared.compact(in: workspace)
        let pass = try await reconciler.undo(turns: [turn], writing: "Changed")
        if changedCompanion {
            guard case .refused(let reason) = pass.outcome else {
                Issue.record("Undo accepted a turn that changed a companion")
                return
            }
            #expect(reason.contains(path))
            #expect(try await DevotionalAgentWorkspaceStore.readDraft(from: workspace) == "Changed")
        } else {
            #expect(pass.outcome == .restored("Mine"))
            #expect(try await DevotionalAgentWorkspaceStore.readDraft(from: workspace) == "Mine")
        }
        #expect(try await editor.copies(path).sorted() == (changedCompanion ? ["Original", "Unsaved"] : ["Unsaved"]))
    }

    @Test func quittingWaitsForRecoveryButCanAbandonThePage() async throws {
        let gate = Gate()
        var recording = false
        let editor = try ExitEditor(beforeRecording: {
            recording = true
            await gate.wait()
        })
        defer { editor.remove() }
        let url = try editor.open("outline.md", typed: "Keep me")
        try Data("Someone else".utf8).write(to: url)
        editor.quit()
        var released = 0
        let gaveUp = editor.writes.giveUp { released += 1 }
        #expect(!gaveUp, "the reservation precedes the recovery task")
        #expect(!recording)
        await settle { recording }
        #expect(recording)
        let stillWaiting = editor.writes.giveUp { released += 1 }
        #expect(!stillWaiting, "the recovery itself is still writing")
        #expect(released == 0)
        #expect(!editor.quiet)
        gate.open()
        await editor.exit.waitForRecovery()
        #expect(released == 1)
        #expect(!editor.writes.isQuiet, "the page hasn't answered")
        #expect(try await editor.copies("outline.md").sorted() == ["Keep me", "Original"])
        #expect(try Data(contentsOf: url) == Data("Someone else".utf8))
        await editor.finish()
        #expect(!editor.quiet && released == 1)
        #expect(try await editor.copies("outline.md").sorted() == ["Keep me", "Original"])
    }

    @Test func onlyUnsavedWordsAreRecoveredIncludingAHandOpenedFile() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let saved = try editor.open("saved.md", typed: "Saved")
        let clean = try editor.open("clean.md", typed: "Original")
        let hand = "notes/other.rst"
        try editor.open(hand, typed: "Hand opened", byHand: true)
        editor.refused.insert(hand)
        let document = try #require(editor.documents.all.first { $0.id == "clean.md" })
        let failed = editor.documents.save(
            document, in: editor.workspace, closed: false, intent: .restore("Older", replacing: document.persistedText)
        ) {
            _, _, _ in throw CocoaError(.fileWriteNoPermission)
        }
        #expect(failed == nil)
        #expect(editor.documents.operationError != nil)
        editor.quit()
        await editor.finish()
        #expect(try Data(contentsOf: saved) == Data("Saved".utf8))
        #expect(try Data(contentsOf: clean) == Data("Original".utf8))
        #expect(editor.documents.all.first { $0.id == "clean.md" } == document)
        #expect(editor.documents.dirty == [hand])
        #expect(editor.saved == ["saved.md"])
        for path in ["clean.md", "saved.md"] {
            #expect(try await editor.copies(path).isEmpty)
            #expect(try editor.history(path).isEmpty)
        }
        #expect(try await editor.copies(hand) == ["Hand opened"])
        #expect(try editor.history(hand).map(\.afterMarkdown) == ["Hand opened"])
    }

    @Test(arguments: [false, true])
    func anIndependentCopyCanBeReadWithHistoryStillBroken(writingExists: Bool) async throws {
        let editor = try ExitEditor()
        editor.writingExists = writingExists
        defer { editor.remove() }
        let path = "notes/é.rst"
        let url = try editor.open(path, typed: "Recovered", byHand: true)
        try Data("External".utf8).write(to: url)
        try Data([1]).write(to: editor.workspace.appendingPathComponent(".lamp"))
        editor.leave()
        await editor.finish()
        #expect(try Data(contentsOf: url) == Data("External".utf8))
        #expect(try await editor.copies(path).sorted() == ["Original", "Recovered"])
        let issue = try #require(editor.issues.first { $0.contains("history") })
        #expect(issue.contains("File › Recovery Copies") == !writingExists)
        #expect(issue.contains("Recovery Copies from the Workspace menu (folder icon) in the writing’s toolbar") == writingExists)
        #expect(try await editor.copies("notes/e\u{301}.rst").isEmpty)
        let different = WorkspaceRecoveryFiles(workspace: editor.workspace, writingID: "e\u{301}", localRoot: editor.local)
        let other = await different.copies(for: path) { Issue.record(Comment(rawValue: $0)) }
        #expect(other.isEmpty)
    }

    /// One piece of work begins the next before it ends.
    @Test func anEditorsWordsSettleOnceTheLastOfThemEnds() async {
        let words = WritingWordsInFlight()
        #expect(await words.settled(within: .zero))
        words.begin()
        words.begin()
        words.end()
        #expect(await words.settled(within: .zero) == false)
        words.end()
        #expect(await words.settled(within: .zero))
    }

    /// The history syncs to other devices. A copy that isn't for it stays here.
    @Test func aCopyKeptOutOfTheHistoryIsOnlyLocal() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        try editor.open("outline.md", typed: "Unsaved")
        let documents = editor.documents.all
        editor.exit.capture(documents, before: documents, inHistory: false, files: editor.files, queue: editor.queue)
        editor.exit.keepLocally(["notes.md": "Saved"], files: editor.files, queue: editor.queue)
        await editor.exit.waitForRecovery()
        #expect(try await editor.copies("outline.md") == ["Unsaved"])
        #expect(try await editor.copies("notes.md") == ["Saved"])
        #expect(try editor.history("outline.md").isEmpty && editor.history("notes.md").isEmpty)
        #expect(editor.issues.isEmpty)
    }

    @Test func failedHistoryAndLocalCopyReportOnlyHowToCopyFromMemory() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        try editor.open("outline.md", typed: "Unsaved")
        // Block both directories with ordinary files.
        try Data([1]).write(to: editor.workspace.appendingPathComponent(".lamp"))
        try Data([2]).write(to: editor.local)
        // Check one capture before later exit stages retry local storage.
        let documents = editor.documents.all
        editor.exit.capture(documents, before: documents, files: editor.files, queue: editor.queue)
        await editor.exit.waitForRecovery()

        #expect(editor.issues.count == 1)
        let issue = try #require(editor.issues.first)
        #expect(issue.contains("File › Recovery Copies"))
        #expect(editor.queue.textForQuit == "Unsaved")
    }

    @Test func failedLocalStorageIsReportedAndAnOlderSnapshotCanRetry() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        try editor.open(path, typed: "First")
        editor.refused.insert(path)
        try Data([2]).write(to: editor.local)
        editor.quit()
        await editor.exit.waitForRecovery()
        #expect(editor.issues.contains { $0.contains("local recovery") && $0.contains("File › Recovery Copies") })
        #expect(editor.queue.textForQuit == "First")
        try FileManager.default.removeItem(at: editor.local)
        editor.documents.takeFromSurface("Second", in: path)
        await editor.finish()
        #expect(try editor.history(path).map(\.afterMarkdown) == ["Second", "First"])
        #expect(editor.queue.textForQuit == nil)
        #expect(try await editor.copies(path).sorted() == ["First", "Second"])
    }

    @Test(arguments: [false, true])
    func aClosedEditorsWordsCanBeCopiedAndRetriedOnExitOrQuit(quit: Bool) async throws {
        var issues: [String] = []
        let queue: WorkspaceRecoveryQueue
        let files: WorkspaceRecoveryFiles
        weak var closed: WorkspaceExit?
        let path = "outline.md"
        let first = String(repeating: "First", count: 100)
        do {
            let editor = try ExitEditor()
            queue = WorkspaceRecoveryQueue(writes: editor.writes) { issues.append($0) }
            editor.queue = queue
            files = editor.files
            closed = editor.exit
            try editor.open(path, typed: first)
            editor.refused.insert(path)
            try Data([2]).write(to: editor.local)
            editor.leave()
            editor.documents.takeFromSurface("Second", in: path)
            await editor.finish()
        }
        defer { try? FileManager.default.removeItem(at: files.workspace.deletingLastPathComponent()) }
        #expect(closed == nil)
        let writes = queue.writes
        #expect(writes.isQuiet && writes.registrationCount == 1)
        let held = await queue.copies { [] }
        #expect(try await bodies(held).sorted() == [first, "Second"])
        let writing = await queue.copies(for: files) { [] }
        #expect(Set(writing.map(\.id)) == Set(held.map(\.id)))
        let other = WorkspaceRecoveryFiles(workspace: files.workspace, writingID: "e\u{301}", localRoot: files.localRoot)
        #expect(await queue.copies(for: other) { [] }.isEmpty)

        // The retry itself holds quit. Failure reports before letting go,
        // even if the ordinary deadline has already expired.
        issues.removeAll()
        let immediate = writes.flushAll { Issue.record("The quit deadline replaced this handler") }
        #expect(!immediate)
        var released = false
        let gaveUp = writes.giveUp {
            #expect(issues.contains { $0.contains("File › Recovery Copies") })
            #expect(queue.textForQuit?.contains(first) == true && queue.textForQuit?.contains("Second") == true)
            released = true
        }
        #expect(!gaveUp)
        await queue.retrying?.value
        #expect(released && writes.isQuiet)
        try FileManager.default.removeItem(at: #require(files.localRoot))
        if quit {
            var quiet = false
            writes.flushAll { quiet = true }
            await queue.retrying?.value
            #expect(quiet)
        } else {
            let later = WorkspaceExit()
            await withCheckedContinuation { done in
                later.leave(
                    queue: queue, documents: WritingWorkspaceDocuments(), files: files,
                    save: { _ in }, saveReported: {}, whenPageTextIsIn: { $0() },
                    saveProse: {}, finished: { done.resume() }
                )
            }
            await queue.retrying?.value
        }
        #expect(queue.textForQuit == nil)
        #expect(writes.isQuiet && writes.registrationCount == 0)
        #expect(await queue.copies { [] }.isEmpty)
        let saved = await files.copies { Issue.record(Comment(rawValue: $0)) }
        #expect(try await bodies(saved).sorted() == [first, "Second"])
    }

    @Test func aFailedClipboardWriteKeepsTheRecoveryAvailableForRetry() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "notes.md"
        let text = String(repeating: "My words ", count: 60)
        try editor.open(path, typed: text)
        editor.refused.insert(path)
        try Data([1]).write(to: editor.local)
        editor.leave()
        await editor.finish()
        let entries = await editor.queue.copies { [] }
        let copy = try await #require(entries.first).load()
        var issues = ["Another issue"]
        WorkspaceRecoverySheet.copyText(copy, issues: &issues) { submitted in
            #expect(submitted == text)
            return false
        }
        #expect(issues.first?.contains("clipboard") == true && issues.first?.contains("Try Copy Text again") == true)
        #expect(editor.queue.textForQuit == text)
        let retained = await editor.queue.copies { [] }
        let retry = try await #require(retained.first).load()
        var clipboard: String?
        WorkspaceRecoverySheet.copyText(retry, issues: &issues) {
            clipboard = $0
            return true
        }
        #expect(clipboard == text)
        #expect(issues == ["Another issue"])
    }

    @Test func submittedNullStaysDirtyAndRecoverableUntilCorrected() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "One\0Two")
        editor.quit()
        await editor.finish()
        let held = try #require(editor.documents.all.first)
        #expect(held.isDirty && held.errorMessage != nil)
        #expect(editor.saved.isEmpty)
        #expect(try WorkspaceTextFileStore.openableSnapshot(at: url, in: editor.workspace).contents == "Original")
        let copies = await editor.files.copies(for: path) { Issue.record(Comment(rawValue: $0)) }
        let copy = try await #require(copies.first).load()
        #expect(copy.afterMarkdown == "One\0Two")
        let new = try await WorkspaceRecoveryHistory.saveAsNewDocument(copy, named: "Recovered", in: editor.workspace, savedBy: saver).snapshot
        #expect(try WorkspaceTextFileStore.openableSnapshot(at: new.url, in: editor.workspace).contents == "OneTwo")
        #expect(try await editor.copies(path) == ["One\0Two"])
        editor.documents.takeFromSurface("Corrected", in: path)
        let corrected = try #require(editor.documents.all.first)
        #expect(editor.documents.save(corrected, in: editor.workspace, closed: false) != nil)
        #expect(try Data(contentsOf: url) == Data("Corrected".utf8))
    }

    @Test func historyOffersCopyAndSaveForABaselineWithNullCharacters() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "My last sentence.")
        // An older editor could save a NUL-bearing conflict baseline.
        try await WorkspaceRecoveryHistory.record(.init(
            kind: .recoveredTyping, documentPath: path, beforeMarkdown: "a\0b", afterMarkdown: "My last sentence."
        ), in: editor.workspace)
        try Data("Replaced again".utf8).write(to: url)

        let revision = try #require(try editor.history(path).first)
        let before = DevotionalAgentRevisionHistoryView.versionActions(for: revision, snapshot: .before)
        #expect(before.restore == nil)
        let recovery = try #require(before.recovery)
        var issues: [String] = []
        WorkspaceRecoverySheet.copyText(recovery, issues: &issues) { $0 == "a\0b" }
        #expect(issues.isEmpty)
        let new = try await WorkspaceRecoveryHistory.saveAsNewDocument(recovery, named: "Before", in: editor.workspace, savedBy: saver).snapshot
        #expect(try Data(contentsOf: new.url) == Data("ab".utf8))
        #expect(try Data(contentsOf: url) == Data("Replaced again".utf8))
        #expect(try editor.history(path).first?.beforeMarkdown == "a\0b")
        let after = DevotionalAgentRevisionHistoryView.versionActions(for: revision)
        #expect(after.restore == "My last sentence.")
        #expect(after.recovery == revision)
    }

    @Test func historyOffersCopyAndSaveForTypingWithNullCharacters() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        try editor.open(path, typed: "One\0Two")
        editor.leave()
        await editor.finish()
        let revision = try #require(try editor.history(path).first)
        let before = DevotionalAgentRevisionHistoryView.versionActions(for: revision, snapshot: .before)
        #expect(before.restore == "Original" && before.recovery == nil)
        let actions = DevotionalAgentRevisionHistoryView.versionActions(for: revision)
        #expect(actions.restore == nil)
        let recovery = try #require(actions.recovery)
        #expect(recovery.id == revision.id)
        var issues: [String] = []
        WorkspaceRecoverySheet.copyText(recovery, issues: &issues) { $0 == "One\0Two" }
        #expect(issues.isEmpty)
        let new = try await WorkspaceRecoveryHistory.saveAsNewDocument(recovery, named: "New", in: editor.workspace, savedBy: saver).snapshot
        #expect(try Data(contentsOf: new.url) == Data("OneTwo".utf8))
        #expect(try editor.history(path).first?.afterMarkdown == "One\0Two")
    }

    @Test func aRejectedRestoreLeavesACleanTabAndRetryClearsItsIssue() throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let url = try editor.open("outline.md", typed: "Original")
        let document = try #require(editor.documents.all.first)
        let failed = editor.documents.save(
            document, in: editor.workspace, closed: false, intent: .restore("a\0b", replacing: document.persistedText)
        )
        #expect(failed == nil)
        #expect(editor.documents.operationError != nil)
        #expect(editor.documents.all == [document])
        #expect(try Data(contentsOf: url) == Data("Original".utf8))
        let refused = editor.documents.save(
            document, in: editor.workspace, closed: false, intent: .restore("Older", replacing: document.persistedText)
        ) {
            _, _, _ in throw CocoaError(.fileWriteNoPermission)
        }
        #expect(refused == nil)
        #expect(editor.documents.operationError != nil)
        let retry = editor.documents.save(
            document, in: editor.workspace, closed: false, intent: .restore("Older", replacing: document.persistedText)
        )
        #expect(retry?.text == "Older")
        #expect(editor.documents.operationError == nil)
        #expect(try Data(contentsOf: url) == Data("Older".utf8))
    }

    @Test func recoveryCopiesAreAvailableWithoutReopeningAnyDocument() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let invalid = try editor.open("invalid.md", typed: "One")
        let directory = try editor.open("directory.md", typed: "Two")
        let gone = try editor.open("notes/gone.rst", typed: "Three", byHand: true)
        try Data([0xff]).write(to: invalid)
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: gone)
        editor.leave()
        editor.documents.takeFromSurface("Four", in: "invalid.md")
        await editor.finish()
        #expect(try WorkspaceTextFileStore.snapshots(in: editor.workspace).isEmpty)
        let files = editor.files
        let other = WorkspaceRecoveryFiles(workspace: editor.workspace, writingID: "e\u{301}", localRoot: editor.local)
        _ = try await other.store(.init(kind: .userEdit, documentPath: "invalid.md", beforeMarkdown: "", afterMarkdown: "Other"))
        let copies = await files.copies { Issue.record(Comment(rawValue: $0)) }
        #expect(copies.map(\.resolvedDocumentPath) == [
            "directory.md", "invalid.md", "invalid.md", "notes/gone.rst", "notes/gone.rst"
        ])
        #expect(try await bodies(copies).sorted() == ["Four", "One", "Original", "Three", "Two"])
        let copy = try await #require(copies.first { $0.preview == "One" }).load()
        for name in ["invalid.md", "directory.md"] {
            await #expect(throws: CocoaError.self) {
                _ = try await WorkspaceRecoveryHistory.saveAsNewDocument(copy, named: name, in: files.workspace, savedBy: saver)
            }
        }
        let new = try await WorkspaceRecoveryHistory.saveAsNewDocument(copy, named: "Found", in: files.workspace, savedBy: saver).snapshot
        #expect(try Data(contentsOf: new.url) == Data("One".utf8))
        #expect(try Data(contentsOf: invalid) == Data([0xff]))
        #expect(try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    @Test func theLibraryFindsCopiesAfterSyncDeletesTheWriting() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        try editor.open("outline.md", typed: "My last words")
        try FileManager.default.removeItem(at: editor.workspace)
        editor.leave()
        await editor.finish()
        let other = WorkspaceRecoveryFiles(workspace: editor.workspace, writingID: "e\u{301}", localRoot: editor.local)
        _ = try await other.store(.init(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "Still listed"))
        let orphans = await WorkspaceRecoveryFiles.orphanedCopies(
            under: editor.local, existingWritingIDs: [other.writingID]
        ) { Issue.record(Comment(rawValue: $0)) }
        #expect(try await bodies(orphans).sorted() == ["My last words", "Original"])
        let entry = try #require(orphans.first { $0.preview == "My last words" })
        #expect(entry.writingID.utf8.elementsEqual(editor.files.writingID.utf8))
        #expect(entry.resolvedDocumentPath == "outline.md")
        #expect(try await entry.load().afterMarkdown == "My last words")
        #expect(!FileManager.default.fileExists(atPath: editor.workspace.path))
    }

    @Test func recoveryListsKeepOnlyPreviewsAndReadTheChosenPairOnDemand() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "notes/large.rst"
        let large = String(repeating: "a", count: 512 * 1024)
        for index in 0..<12 {
            _ = try await editor.files.store(.init(
                kind: .userEdit, documentPath: path, beforeMarkdown: large, afterMarkdown: large + String(index)
            ))
        }
        let entries = await editor.files.copies { Issue.record(Comment(rawValue: $0)) }
        #expect(entries.count == 12)
        #expect(entries.reduce(0) { $0 + $1.preview.utf8.count } == 12 * 220)
        let first = try #require(entries.first)
        let loaded = try await first.load()
        #expect(loaded.beforeMarkdown.utf8.count == large.utf8.count)
        #expect(loaded.afterMarkdown.utf8.count > large.utf8.count)
        try FileManager.default.removeItem(at: #require(first.url))
        await #expect(throws: CocoaError.self) { try await first.load() }
    }

    @Test(arguments: [false, true])
    func keepingInvalidTypingExplainsTheFailureUntilCorrected(removed: Bool) throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let path = "outline.md"
        let url = try editor.open(path, typed: "Keep\0me")
        if removed { try FileManager.default.removeItem(at: url) }
        else { try Data("External".utf8).write(to: url) }
        let documents = editor.documents
        _ = documents.save(try #require(documents.all.first), in: editor.workspace, closed: false)
        let conflict = try #require(documents.all.first)
        #expect(conflict.hasExternalConflict)
        #expect(documents.save(conflict, in: editor.workspace, closed: false, intent: .keepMine(conflict.externalText)) == nil)
        #expect(documents.operationError?.contains("U+0000") == true)
        #expect(documents.all.first?.hasExternalConflict == true)
        documents.takeFromSurface("Keep me", in: path)
        let fixed = try #require(documents.all.first)
        #expect(documents.save(fixed, in: editor.workspace, closed: false, intent: .keepMine(fixed.externalText)) != nil)
        #expect(documents.operationError == nil)
    }

    @Test(arguments: [false, true])
    func acceptingTheFileOrRemovalClearsOnlyItsFailedKeep(removed: Bool) throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let documents = editor.documents
        for path in ["one.md", "two.md"] {
            let url = try editor.open(path, typed: "Keep\0me")
            if removed { try FileManager.default.removeItem(at: url) }
            else { try Data("External".utf8).write(to: url) }
            _ = documents.save(try #require(documents.all.last), in: editor.workspace, closed: false)
        }
        let conflict = try #require(documents.all.first)
        #expect(documents.save(conflict, in: editor.workspace, closed: false, intent: .keepMine(conflict.externalText)) == nil)
        documents.acceptExternal("two.md")
        #expect(documents.operationError?.contains("U+0000") == true)
        documents.acceptExternal("one.md")
        #expect(documents.operationError == nil)
        #expect(documents.all.map(\.text) == (removed ? [] : ["External", "External"]))
        #expect(!documents.all.contains { $0.hasExternalConflict })
    }

    @Test(arguments: [" Found ", "found.md"])
    func aMissingFileStillHasItsTabsName(name: String) async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let url = try editor.open("Found.md", typed: "Unsaved")
        try FileManager.default.removeItem(at: url)
        let copy = DevotionalAgentRevision(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "Recovered")
        var failed = false
        await editor.documents.createFromRecovery(
            copy, named: name, in: editor.workspace, savedBy: saver, writes: editor.writes
        ) { result in
            if case .failure = result { failed = true }
        }.value
        #expect(failed && editor.documents.creating.isEmpty)
        #expect(try WorkspaceTextFileStore.snapshots(in: editor.workspace).isEmpty)
        #expect(editor.documents.all.first?.text == "Unsaved")
    }

    @Test func aRecoveredFileCanBeObservedBeforeItsTabOpens() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let documents = editor.documents
        let copy = DevotionalAgentRevision(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "My words")
        let observer = documents.observe(in: editor.workspace)
        let creation = documents.createFromRecovery(
            copy, named: "  Found  ", in: editor.workspace, savedBy: saver, writes: editor.writes
        ) { result in
            do {
                let file = try result.get().snapshot
                let published = try WorkspaceRead.of(editor.workspace, handOpened: []).companions.get()
                #expect(published.map(\.id) == [file.id])
                #expect(published.map(\.contents) == [file.contents])
                let read = WorkspaceRead.of(editor.workspace, handOpened: [])
                let listing = try documents.account(read, in: editor.workspace, initialized: true, turn: UUID())
                documents.set(listing.documents)
            } catch { Issue.record(error) }
        }
        #expect(documents.creating == ["Found.md"])
        await creation.value
        #expect(documents.creating.isEmpty)
        #expect(documents.all.first?.text == "My words")
        await observer.history.wait()
        #expect(try editor.history("Found.md").isEmpty)
    }

    @Test func aFailedRecoveryCreationCannotHideTheFinishingTurnsNewFile() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let documents = editor.documents, turn = UUID()
        let observer = documents.observe(in: editor.workspace)
        let url = editor.workspace.appendingPathComponent("Found.md")
        try Data("The assistant".utf8).write(to: url)
        let copy = DevotionalAgentRevision(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "My words")
        let creation = documents.createFromRecovery(
            copy, named: "Found", in: editor.workspace, savedBy: saver, writes: editor.writes
        ) { result in
            if case .success = result { Issue.record("Creation overwrote the file") }
        }
        #expect(documents.creating.contains("Found.md"))
        let read = WorkspaceRead.of(editor.workspace, handOpened: [])
        _ = try documents.account(read, in: editor.workspace, initialized: true, turn: turn)
        await creation.value
        await observer.history.wait()
        #expect(try editor.history("Found.md").first?.turnID == turn)
    }

    @Test(arguments: [false, true])
    func quitCountsSaveAsNewFromTheButtonThroughSuccessOrFailure(exists: Bool) async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        if exists { try Data("Original".utf8).write(to: editor.workspace.appendingPathComponent("Found.md")) }
        let copy = DevotionalAgentRevision(kind: .userEdit, beforeMarkdown: "", afterMarkdown: "My words")
        var completed = false
        let creation = editor.documents.createFromRecovery(
            copy, named: "Found", in: editor.workspace, savedBy: saver, writes: editor.writes
        ) { result in
            #expect(!editor.writes.isQuiet)
            #expect(((try? result.get()) == nil) == exists)
            completed = true
        }
        var quit = false
        let immediate = editor.writes.flushAll { quit = true }
        #expect(!immediate)
        await creation.value
        #expect(quit && completed && editor.writes.isQuiet)
        #expect(editor.documents.creating.isEmpty)
    }

    @Test func aDamagedCopyDoesNotHideItsNeighbours() async throws {
        let editor = try ExitEditor()
        defer { editor.remove() }
        let files = editor.files
        let path = "outline.md"
        for text in ["First", "Damaged", "Last"] {
            let url = try await files.store(.init(kind: .userEdit, documentPath: path, beforeMarkdown: "", afterMarkdown: text))
            if text == "Damaged" {
                try Data("bad".utf8).write(to: url)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent().appendingPathComponent("unreadable.json"),
                    withIntermediateDirectories: false
                )
            }
        }
        let copies = await files.copies(for: path) { editor.issues.append($0) }
        #expect(try await bodies(copies).sorted() == ["First", "Last"])
        #expect(editor.issues.count == 2)
        #expect(editor.issues.contains { $0.contains("unreadable.json") })
    }

    @Test func aPageAnswerDuringQuitDoesNotRaceTheRetry() async throws {
        let retry = Gate()
        var attempts = 0
        let editor = try ExitEditor(beforeRecording: {
            attempts += 1
            if attempts == 2 { await retry.wait() }
        })
        defer { editor.remove() }
        let path = "outline.md"
        try editor.open(path, typed: "Keep")
        editor.refused.insert(path)
        try Data([1]).write(to: editor.local)
        editor.leave()
        await editor.exit.waitForRecovery()
        #expect(editor.queue.textForQuit == "Keep")
        try FileManager.default.removeItem(at: editor.local)

        var quiet = false
        let immediate = editor.writes.flushAll { quiet = true }
        #expect(!immediate)
        await settle { attempts == 2 }
        #expect(attempts == 2)
        editor.answerPage()
        await settle { editor.savingProse }
        #expect(editor.savingProse && !editor.finished && !quiet)
        retry.open()
        await editor.finish()
        #expect(attempts == 2)
        #expect(quiet && editor.queue.textForQuit == nil)
        #expect(try await editor.copies(path) == ["Keep"])
    }

    @Test func fastExitReservesARetryBeforeTheFirstRecoveryFails() async throws {
        let gate = Gate()
        let editor = try ExitEditor(beforeRecording: { await gate.wait() })
        defer { editor.remove() }
        let path = "outline.md"
        try editor.open(path, typed: "Keep")
        editor.refused.insert(path)
        try Data([2]).write(to: editor.local)
        editor.onIssue = { [local = editor.local] in
            do {
                try FileManager.default.removeItem(at: local)
            } catch { Issue.record(error) }
        }
        editor.quit()
        editor.answerPage()
        await settle { editor.savingProse }
        #expect(editor.savingProse)
        #expect(!editor.finished, "The hold must outlive the queued recovery attempts")
        var released = false
        let immediate = editor.writes.giveUp {
            #expect(!editor.finished, "The writing must still be held when the last recovery lands")
            #expect(editor.queue.textForQuit == nil)
            released = true
        }
        #expect(!immediate)
        gate.open()
        await editor.exit.waitForRecovery()
        await editor.finish()
        #expect(released)
        #expect(editor.issues.count == 1)
        #expect(try await editor.copies(path) == ["Keep"])
    }

    /// Lets the main actor run what is queued on it until `done`, or gives up
    /// after a bounded number of turns so a broken hand-off fails, not hangs.
    private func settle(until done: () -> Bool) async {
        for _ in 0..<1_000 where !done() {
            await Task.yield()
        }
    }
}

private func bodies(_ entries: [WorkspaceRecoveryFiles.Entry]) async throws -> [String] {
    var result: [String] = []
    for entry in entries { result.append(try await entry.load().afterMarkdown) }
    return result
}

/// A save held open until the test lets it finish.
@MainActor
private final class Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }
}

/// There is no library here to tell of these.
private let saver = LampDocumentSaver.person(
    writingID: "w", inLibraryAt: URL(fileURLWithPath: "/nonexistent"), waitingUpTo: 0
)

/// The editor's actual document collection, comparison, write and way out.
/// No view, preferences, window or real library required.
@MainActor
private final class ExitEditor {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var local: URL { root.appendingPathComponent("local") }
    var workspace: URL { root.appendingPathComponent("workspace", isDirectory: true) }
    var writingExists = true
    var files: WorkspaceRecoveryFiles {
        WorkspaceRecoveryFiles(
            workspace: workspace, writingID: "é", localRoot: local,
            writingExists: { [writingExists] _ in writingExists }
        )
    }
    let writes = LampPendingWrites()
    private let beforeRecording: @MainActor () async -> Void
    lazy var queue = WorkspaceRecoveryQueue(writes: writes, beforeRecording: beforeRecording) { [weak self] in
        self?.issues.append($0)
        self?.onIssue?()
    }
    let documents = WritingWorkspaceDocuments()
    var exit: WorkspaceExit { documents.exit }
    var refused = Set<String>()
    var closed = Set<String>()
    var saved: [String] = []
    var issues: [String] = []
    var prose: Gate?
    var savingProse = false
    var quiet = false
    private var answer: (() -> Void)?
    var finished = false
    private let completion = Gate()
    var onIssue: (() -> Void)?

    init(beforeRecording: @escaping @MainActor () async -> Void = {}) throws {
        self.beforeRecording = beforeRecording
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    func remove() {
        do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
    }

    @discardableResult
    func open(_ path: String, typed: String, byHand: Bool = false) throws -> URL {
        let url = workspace.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Original".utf8).write(to: url)
        let snapshot = try WorkspaceTextFileStore.openableSnapshot(at: url, in: workspace)
        documents.set(documents.all + [DevotionalWorkspaceEditorDocument(
            url: url, relativePath: path, text: snapshot.contents, persistedText: snapshot.contents, isHandOpened: byHand
        )])
        documents.takeFromSurface(typed, in: path)
        return url
    }

    func history(_ path: String) throws -> [DevotionalAgentRevision] {
        try DevotionalAgentRevisionStore.revisions(in: workspace, documentPath: path)
    }

    func copies(_ path: String) async throws -> [String] {
        let entries = await files.copies(for: path) { Issue.record(Comment(rawValue: $0)) }
        return try await bodies(entries)
    }

    func quit() {
        writes.register(UUID()) { [weak self] in self?.leave() }
        let immediate = writes.flushAll { self.quiet = true }
        #expect(!immediate)
    }

    func leave() {
        exit.leave(
            queue: queue, documents: documents, files: files,
            save: { [self] id in
                guard let document = documents.all.first(where: { $0.id == id }) else { return }
                let result = documents.save(document, in: workspace, closed: closed.contains(id)) {
                    request, url, workspace in
                    if refused.contains(id),
                       try WorkspaceTextFileStore.observeOpened(at: url, in: workspace).text == document.persistedText {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    return try request.perform(at: url, in: workspace)
                }
                if result != nil { saved.append(id) }
            },
            saveReported: {},
            whenPageTextIsIn: { answer = $0 },
            saveProse: {
                self.savingProse = true
                await self.prose?.wait()
            },
            finished: {
                self.finished = true
                self.completion.open()
            }
        )
    }

    func answerPage() {
        answer?()
        answer = nil
    }

    func finish() async {
        answerPage()
        await completion.wait()
        #expect(finished)
        await exit.waitForRecovery()
        #expect(writes.isQuiet)
    }
}
