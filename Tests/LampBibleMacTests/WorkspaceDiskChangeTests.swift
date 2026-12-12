import Foundation
import LampCore
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// What a look at the workspace does with an open document whose file
/// changed on disk (`WorkspaceDiskChange`). The visual page reports typing
/// only after a pause, so a document can look clean while its page holds
/// words the host has not been given. Taking the file's text then put it
/// over those words, and the page's report of them was refused as being
/// about text the host had since replaced.
struct WorkspaceDiskChangeTests {
    private let saved = "The first paragraph."
    private let disk = "The first paragraph, as the assistant left it."

    /// A clean document with a page that may hold typing is not given the
    /// file's text yet: the page is read first.
    @Test func aDocumentThatLooksCleanReadsItsPageFirst() {
        #expect(WorkspaceDiskChange.of(
            disk: disk, persisted: saved, text: saved, pageMayHoldTyping: true
        ) == .readPageFirst)
    }

    /// The page held typing: once it is in, the document is dirty, and the
    /// file's text is held as a conflict rather than put over the typing.
    @Test func typingThePageBroughtMakesTheChangeAConflict() {
        #expect(WorkspaceDiskChange.of(
            disk: disk, persisted: saved, text: saved, pageMayHoldTyping: true
        ) == .readPageFirst)
        let typed = saved + " A sentence typed just now."
        #expect(WorkspaceDiskChange.of(
            disk: disk, persisted: saved, text: typed, pageMayHoldTyping: false
        ) == .conflict)
    }

    /// The page held nothing new: once it is read, the document is clean and
    /// takes the file's text.
    @Test func aPageWithNothingNewLetsTheDocumentTakeTheFile() {
        #expect(WorkspaceDiskChange.of(
            disk: disk, persisted: saved, text: saved, pageMayHoldTyping: false
        ) == .adopt)
    }

    /// Where the document's own state already decides, the page is not
    /// waited on.
    @Test func aPageIsNotWaitedOnWhereNothingWouldBeTaken() {
        for page in [true, false] {
            #expect(WorkspaceDiskChange.of(
                disk: saved, persisted: saved, text: saved + " typed", pageMayHoldTyping: page
            ) == WorkspaceDiskChange.none)
            #expect(WorkspaceDiskChange.of(
                disk: disk, persisted: saved, text: disk, pageMayHoldTyping: page
            ) == .caughtUp)
            #expect(WorkspaceDiskChange.of(
                disk: disk, persisted: saved, text: saved + " typed", pageMayHoldTyping: page
            ) == .conflict)
        }
    }
}

extension WorkspaceDiskChangeTests {
    @MainActor
    @Test func canonicalEquivalenceDoesNotHideAChangeOfReviewBaseline() async throws {
        let f = try ObservationFixture("é")
        defer { f.remove() }
        try f.write("e\u{301}")
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        #expect(look.documents.first?.persistedText.utf8.elementsEqual("e\u{301}".utf8) == true)
        let revision = try #require(try await f.history().first)
        #expect(revision.beforeMarkdown.utf8.elementsEqual("é".utf8))
        #expect(revision.afterMarkdown.utf8.elementsEqual("e\u{301}".utf8))
        _ = try await f.marks()
    }
}

extension WorkspaceDiskChangeTests {
    @MainActor
    @Test func aSpellingChangeAloneCannotMakePollingRaceAutosave() async throws {
        let f = try ObservationFixture("é")
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try f.write("e\u{301}")
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        #expect(!f.editor.all[0].hasExternalConflict && f.editor.all[0].text == "Mine")
        #expect(WorkspaceDiskChange.of(
            disk: "e\u{301}", persisted: "A", text: "é", pageMayHoldTyping: false
        ) == .caughtUp)
        _ = try #require(f.editor.save(f.editor.all[0], in: f.root, closed: false))
        let history = try await f.history()
        #expect(history.last?.beforeMarkdown.utf8.elementsEqual("e\u{301}".utf8) == true)
        _ = try await f.marks()
    }
}

@MainActor
struct WorkspaceConditionalSaveTests {
    @Test(arguments: ["changed", "removed", "returned", "cleanReturn"])
    func keepAnswersOnlyTheVersionShown(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let removed = mode == "returned" || mode == "cleanReturn"
        let mine = mode == "cleanReturn" ? "A" : "Mine"
        f.editor.takeFromSurface(mine, in: "outline.md")
        if removed {
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
        } else {
            try await f.install("B")
        }
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        let shown = try #require(f.editor.all.first)
        try #require(shown.hasExternalConflict)
        let saved = f.editor.save(shown, in: f.root, closed: false, intent: .keepMine(shown.externalText), turn: f.turn) {
            request, url, workspace in
            #expect(request.expectation == (removed ? .absent : .text("B")))
            if mode == "removed" { try FileManager.default.removeItem(at: url) }
            else { try f.write("Third") }
            return try request.perform(at: url, in: workspace)
        }
        #expect(saved == nil)
        let held = f.editor.all[0]
        #expect(held.text == mine && held.hasExternalConflict && held.isDirty)
        #expect(held.wasRemovedExternally == (mode == "removed"))
        #expect(held.externalText == (mode == "removed" ? nil : "Third"))
        #expect(try WorkspaceTextFileStore.observeOpened(at: f.file, in: f.root).text == held.externalText)
        let records = try await f.history()
        #expect(records.map(\.kind) == [.incomingChange, .agentEdit])
        #expect(records.last?.beforeMarkdown == (removed ? "" : "B"))
        #expect(records.last?.turnID == f.turn)
        _ = try await f.marks()
    }

    @Test(arguments: [false, true])
    func closeAndTrashRecheckAfterRefusal(removed: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        if removed {
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
        } else { try await f.install("Phone") }
        var completed = false
        let index = f.editor.indexReadyToLeave("outline.md") {
            completed = f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: f.turn) != nil
        }
        #expect(index == nil && !completed)
        #expect(f.editor.all[0].hasExternalConflict && f.editor.all[0].text == "Mine")
        #expect(f.editor.dirty == ["outline.md"])
        #expect(try await f.history().map(\.kind) == [.incomingChange])
        #expect(try await f.marks().isEmpty)
    }

    @Test func anOrdinarySaveCannotAnswerAConflict() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("Phone")
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        let document = f.editor.all[0]
        let result = f.editor.save(document, in: f.root, closed: false)
        #expect(result == nil && f.editor.all[0] == document)
        #expect(try Data(contentsOf: f.file) == Data("Phone".utf8))
        #expect(try await f.history().map(\.kind) == [.incomingChange])
    }

    @Test(arguments: [false, true])
    func alreadyCurrentSettlesWithTheFilesSpelling(download: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Café", in: "outline.md")
        let actual = "Cafe\u{301}"
        if download { try await f.install("\u{feff}" + actual) }
        else { try f.write(actual) }
        let saved = try #require(f.editor.save(f.editor.all[0], in: f.root, closed: false, turn: f.turn))
        #expect(!saved.wrote && saved.text.utf8.elementsEqual(actual.utf8))
        #expect(f.editor.all[0].text.utf8.elementsEqual(actual.utf8))
        #expect(f.editor.all[0].persistedText.utf8.elementsEqual(actual.utf8))
        #expect(f.editor.dirty.isEmpty)
        #expect(try Data(contentsOf: f.file) == Data(((download ? "\u{feff}" : "") + actual).utf8))
        try f.poll(turn: UUID())
        let records = try await f.history()
        #expect(records.map(\.kind) == [download ? .incomingChange : .agentEdit])
        #expect(records.first?.afterMarkdown.utf8.elementsEqual(actual.utf8) == true)
        let marks = try await f.marks()
        #expect(marks.isEmpty == download)
        #expect(marks.allSatisfy { $0.turnID == f.turn })
    }

    @Test func aClosedTabAccountsForAFullCycleBeforeItsOwnSave() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Late", in: "outline.md")
        let revision = f.editor.hostRevision
        try await f.install("B")
        try await f.install("A")
        let saved = try #require(f.editor.save(f.editor.all[0], in: f.root, closed: true, turn: f.turn))
        #expect(saved.wrote && saved.previous == "A")
        #expect(f.editor.hostRevision > revision && f.editor.dirty.isEmpty)
        #expect(f.observer.position(at: f.file)?.text == "Late")
        #expect(f.observer.outstanding.isEmpty)
        let history = try await f.history()
        #expect(history.map(\.kind) == [.incomingChange, .incomingChange, .userEdit])
        #expect(history.map(\.afterMarkdown) == ["B", "A", "Late"])
        #expect(try await f.marks().isEmpty)
    }

    @Test(arguments: ["saved", "changed", "removed", "dirty", "stale", "failed"])
    func revisionRestoreProtectsTheShownVersionAndTyping(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        if mode == "dirty" { f.editor.takeFromSurface("Typing", in: "outline.md") }
        if mode == "changed" || mode == "stale" { try await f.install("Phone") }
        if mode == "removed" { try FileManager.default.removeItem(at: f.file) }
        if mode == "stale" {
            let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
            f.editor.set(look.documents)
        }
        let before = f.editor.all[0]
        let saved = f.editor.save(before, in: f.root, closed: false, intent: .restore("Old", replacing: "A")) {
            request, url, root in
            #expect(request.expectation == .text("A"))
            if mode == "failed" { throw CocoaError(.fileWriteNoPermission) }
            return try request.perform(at: url, in: root)
        }
        let history = try await f.history()
        let held = f.editor.all[0]
        #expect((saved != nil) == (mode == "saved"))
        switch mode {
        case "saved":
            #expect(held.text == "Old" && !held.isDirty)
            #expect(history.map(\.kind) == [.restoration])
            #expect(history.first?.beforeMarkdown == "A" && history.first?.afterMarkdown == "Old")
        case "changed", "removed":
            #expect(held.hasExternalConflict && held.text == "Old")
            #expect(history.map(\.kind) == [mode == "changed" ? .incomingChange : .agentEdit])
        default:
            #expect(f.editor.operationError != nil && held == before)
            #expect(try Data(contentsOf: f.file) == Data(before.persistedText.utf8))
            if mode == "failed" {
                #expect(f.editor.indexReadyToLeave(held.id) { Issue.record("Unexpected save") } == 0)
                #expect(history.isEmpty)
            }
        }
        _ = try await f.marks()
    }
}

extension WorkspaceConditionalSaveTests {
    @Test(arguments: ["use", "keep", "removed", "keepRemoved", "returnedUnreadable", "alreadyCurrent"])
    func answersKeepTheArrivalAndTheWritersChoiceSeparate(_ mode: String) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let removed = mode == "removed" || mode == "keepRemoved" || mode == "returnedUnreadable"
        let keep = mode == "keep" || mode == "keepRemoved" || mode == "alreadyCurrent"
        f.editor.takeFromSurface("Mine", in: "outline.md")
        if removed {
            _ = try await LampWritingDocumentStore.removeDownloaded(at: f.file, fileManager: .default)
        } else { try await f.install("B") }
        let look = try f.editor.look(f.read(), in: f.root, turn: f.turn, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        try #require(f.editor.all.first?.hasExternalConflict == true)
        if mode == "returnedUnreadable" { try Data([0xff]).write(to: f.file) }
        let done = AsyncStream<Void>.makeStream()
        let answering = UUID()
        let copies = WorkspaceRecoveryFiles(workspace: f.root, writingID: "w", localRoot: f.root.appendingPathComponent("copies"))
        var refreshed = false
        f.editor.answerConflict(
            "outline.md", keep ? .keepMine : .useFile, recovery: copies,
            afterPageText: { $0() }, afterReadBack: { $0() },
            refresh: { refreshed = true; done.continuation.finish() },
            useFile: { id in
                f.editor.acceptExternal(id)
                done.continuation.finish()
            },
            keepMine: { _, intent in
                defer { done.continuation.finish() }
                return f.editor.save(f.editor.all[0], in: f.root, closed: false, intent: intent, turn: answering) {
                    request, url, root in
                    if mode == "alreadyCurrent" { try f.write("Mine") }
                    return try request.perform(at: url, in: root)
                }
            }
        )
        for await _ in done.stream {}
        await f.observer.history.wait()
        let original = try await f.history()
        let date = try #require(original.last?.effectiveDate)
        for days in [1, 30] {
            try DevotionalAgentRevisionStore.compact(in: f.root, now: date.addingTimeInterval(Double(days) * 86_400))
            let records = try await f.history()
            #expect(records.map(\.id) == original.map(\.id))
            #expect(records.first?.kind == .incomingChange && records.first?.beforeMarkdown == "A")
            #expect(records.first?.afterMarkdown == (removed ? "" : "B"))
            if mode == "returnedUnreadable" {
                #expect(refreshed && f.editor.all.first?.text == "Mine" && f.editor.all.first?.hasExternalConflict == true)
                #expect(try Data(contentsOf: f.file) == Data([0xff]))
                #expect(records.count == 1)
            } else if mode == "alreadyCurrent" {
                #expect(records.map(\.kind) == [.incomingChange, .agentEdit])
                #expect(records.last?.turnID == answering)
            } else {
                #expect(!refreshed && f.editor.all.first?.hasExternalConflict != true)
                #expect(records.map(\.kind) == [.incomingChange, .conflictAnswer])
                #expect(records.allSatisfy { $0.turnID == nil })
                if keep { #expect(try Data(contentsOf: f.file) == Data("Mine".utf8)) }
                #expect(records.last?.beforeMarkdown == (keep ? (removed ? "" : "B") : "Mine"))
                #expect(records.last?.afterMarkdown == (keep ? "Mine" : removed ? "" : "B"))
            }
        }
        let marks = try await f.marks()
        if mode != "alreadyCurrent" { #expect(marks.isEmpty) }
    }
}

extension WorkspaceConditionalSaveTests {
    @Test(arguments: [false, true])
    func anEditReturnsBeforeApplyingAndPreservesLaterTyping(close: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let id = "outline.md"
        f.editor.takeFromSurface("First", in: id)
        var saved: [String] = []
        let edit = try #require(f.editor.saveEdit(id, in: f.root, closed: true, turn: f.turn) {
            _, result in saved.append(result.text)
        })
        // Still in the submitting main-actor event. Even an immediate
        // write must leave the editor free to take the next report.
        #expect(saved.isEmpty && f.editor.all[0].persistedText == "A")
        f.editor.takeFromSurface("Second", in: id)
        if close {
            let index = f.editor.indexReadyToLeave(id) {
                _ = f.editor.save(f.editor.all[0], in: f.root, closed: true)
            }
            #expect(index == 0)
        }
        await edit.value
        #expect(saved == ["First"])
        #expect(f.editor.all[0].text == "Second")
        #expect(f.editor.all[0].isDirty == !close)
        let expected = close ? "Second" : "First"
        #expect(f.editor.all[0].persistedText == expected)
        #expect(try Data(contentsOf: f.file) == Data(expected.utf8))
        #expect(try await f.history().last?.afterMarkdown == expected)
    }

    @Test func anEditCannotSettleAReplacementTab() async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        let edit = try #require(f.editor.saveEdit("outline.md", in: f.root, closed: false, turn: nil) { _, _ in
            Issue.record("Settled a different document")
        })
        var replacement = f.editor.all[0]
        replacement.url = f.root.appendingPathComponent("Outline.md")
        replacement.relativePath = "Outline.md"
        replacement.text = "Other typing"
        f.editor.set([replacement])
        await edit.value
        #expect(f.editor.all == [replacement])
        #expect(try Data(contentsOf: f.file) == Data("Mine".utf8))
        await f.observer.history.wait()
    }

    @Test(arguments: [false, true])
    func aRefusedEditCanSaveWhenTheOriginalReturns(pollWhileChanged: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        f.editor.takeFromSurface("Mine", in: "outline.md")
        try await f.install("B")
        func look() throws {
            let look = try f.editor.look(f.read(), in: f.root, turn: nil, pageMayHoldTyping: { _ in false })
            f.editor.set(look.documents)
        }
        await f.editor.saveEdit("outline.md", in: f.root, closed: false, turn: nil) { _, _ in
            Issue.record("A refused edit reported success")
        }?.value
        if pollWhileChanged { try look() }
        #expect(f.editor.all[0].externalText == "B" && f.editor.all[0].persistedText == "A")
        #expect(f.observer.position(at: f.file)?.text == "B")
        try await f.install("A")
        try look()
        #expect(!f.editor.all[0].hasExternalConflict && f.editor.all[0].isDirty)
        await f.editor.saveEdit("outline.md", in: f.root, closed: false, turn: nil) { _, _ in }?.value
        #expect(try Data(contentsOf: f.file) == Data("Mine".utf8))
        #expect(try await f.history().map(\.afterMarkdown) == ["B", "A", "Mine"])
    }
}

extension WorkspaceConditionalSaveTests {
    @Test(arguments: [false, true])
    func aPollCanReadTheWriteBeforeTheSaveResumes(replaced: Bool) async throws {
        let f = try ObservationFixture()
        defer { f.remove() }
        let id = "outline.md"
        f.editor.takeFromSurface("First", in: id)
        let published = DispatchSemaphore(value: 0)
        let route = LampDocumentPublication.route(f.file)
        let listener = LampDocumentPublication.Subscription { change in
            guard change.route == route, change.source == .localSave else { return nil }
            return { published.signal() }
        }
        var settled = false
        let edit = try #require(f.editor.saveEdit(id, in: f.root, closed: false, turn: nil) { _, _ in settled = true })
        f.editor.takeFromSurface("Second", in: id)
        // Hold the main actor through the poll. The owner signals after
        // releasing the file lock, independently of the save continuation.
        withExtendedLifetime(listener) { published.wait() }
        if replaced { try f.write("Other") }
        let look = try f.editor.look(f.read(), in: f.root, turn: nil, pageMayHoldTyping: { _ in false })
        f.editor.set(look.documents)
        await edit.value
        #expect(settled == !replaced)
        #expect(f.editor.all[0].text == "Second")
        #expect(f.editor.all[0].externalText == (replaced ? "Other" : nil))
        #expect(f.observer.position(at: f.file)?.text == (replaced ? "Other" : "First"))
        let history = try await f.history()
        #expect(history.map(\.kind) == (replaced ? [.userEdit, .agentEdit] : [.userEdit]))
        #expect(history.map(\.afterMarkdown) == (replaced ? ["First", "Other"] : ["First"]))
    }
}
