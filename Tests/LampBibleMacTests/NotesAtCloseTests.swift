import AppKit
import LampBibleMacSupport
import LampCore
import SQLite3
import Testing
@testable import LampBibleMac

/// The saves Lamp makes by itself as a tab, a window or Lamp goes.
extension NotesInspectorTests {
    private var far: Int { 62_005_002 }

    /// A draft of what is stored, with words typed in it, kept by its pane as when its verse is left.
    @discardableResult
    private func leave(
        _ text: String, on verse: Int, in pane: StudyPaneState, _ model: LibraryModel, module: String? = nil
    ) async throws -> PersonalNoteDraft {
        let target = NoteTarget(module ?? mine, in: model), draft = pane.openNoteDraft(on: verse, in: target)
        draft.load(try await model.personalNote(for: verse, moduleID: target.id))
        draft.current.content = text
        pane.closeNoteDraft(draft)
        return draft
    }

    private func stored(_ verse: Int, _ shown: Shown, module: String? = nil) async throws -> LampVerseNote? {
        try await shown.model.personalNote(for: verse, moduleID: module ?? mine)
    }

    /// As another process, or a sync in one, writes the same library.
    private func writeElsewhere(_ text: String, on verse: Int, _ shown: Shown) async throws {
        try await LampLibrary(rootURL: shown.model.library.rootURL)
            .setPersonalVerseNote(reference: verse, title: nil, content: text)
    }

    private func run(_ sql: String, _ shown: Shown) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = shown.model.library.rootURL.appendingPathComponent("UserData.sqlite").path
        #expect(sqlite3_open(path, &db) == SQLITE_OK && sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func refuseSaves(_ shown: Shown) {
        run("""
            CREATE TRIGGER full BEFORE INSERT ON personal_notes BEGIN SELECT RAISE(ABORT, 'The disk is full.'); END
            """, shown)
    }

    private func allowSaves(_ shown: Shown) { run("DROP TRIGGER full", shown) }

    enum Route: CaseIterable { case tab, window }

    /// Closes the tab or its window, and says whether it went.
    private func close(_ route: Route, _ tabs: Tabs, _ shown: Shown) async throws -> Bool {
        let gone = tabs.closed.count + tabs.windowsClosed, kept = tabs.kept.count
        if route == .tab { tabs.pressCommandW() } else { tabs.closeWindow() }
        try await wait(shown.host) { tabs.closed.count + tabs.windowsClosed > gone || tabs.kept.count > kept }
        return tabs.closed.count + tabs.windowsClosed > gone
    }

    @Test(arguments: Route.allCases)
    func closingSavesEveryUnsavedNote(_ route: Route) async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let model = shown.model, chapter = try #require(shown.reader.chapter)
            let study = try await model.library.createEditableModule(kind: .notes, name: "Study")
            await model.refreshNow()
            try await model.savePersonalNote(reference: far, title: nil, content: "Far", verseReferences: [far, far + 1],
                                             footnotes: [])
            let untouched = try await stored(seven, shown)
            // Its reader is in no chapter, so each keeps the verses it has or was given.
            try await leave("Typed", on: six, in: shown.pane, model).cover(through: 8, in: chapter)
            try await leave("Far typed", on: far, in: shown.pane, model)
            try await leave("New in Study", on: six, in: shown.pane, model, module: study.id)
            // A note cleared of its words is left as it is stored.
            let cleared = try await leave("", on: seven, in: shown.pane, model)
            cleared.current.title = " "
            // And one whose page has yet to say what was typed in it.
            let (_, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            web.holds = "To the end"

            #expect(try await close(route, tabs, shown) && tabs.kept.isEmpty)
            #expect(try await stored(six, shown)?.content == "Typed")
            #expect(try await stored(six, shown)?.verseReferences == [six, seven, eight])
            #expect(try await stored(far, shown)?.content == "Far typed")
            #expect(try await stored(far, shown)?.verseReferences == [far, far + 1])
            #expect(try await stored(six, shown, module: study.id)?.content == "New in Study")
            #expect(try await stored(eight, shown)?.content == "To the end")
            #expect(try await stored(seven, shown) == untouched)
        }
    }

    /// Whether or not the draft had been told of the change, and however often it is tried.
    @Test(arguments: Route.allCases, [false, true])
    func closingLeavesANoteChangedElsewhereAlone(_ route: Route, isTold: Bool) async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model)
            try await leave("Saved", on: eight, in: shown.pane, shown.model)
            try await writeElsewhere("Theirs", on: six, shown)
            if isTold { draft.take(try await stored(six, shown), readAfter: draft.finishedWrites) }
            for _ in 0..<2 {
                #expect(try await !close(route, tabs, shown))
                #expect(tabs.kept.last == NoteDraftKey(six, mine))
                #expect(draft.changedElsewhere && draft.current.content == "Mine" && draft.errorMessage == nil)
                #expect(try await stored(six, shown)?.content == "Theirs")
            }
            #expect(try await stored(eight, shown)?.content == "Saved")
            // A save the reader chooses still replaces it.
            await draft.submit(verses: [six], studyPane: shown.pane, model: shown.model).value
            #expect(try await stored(six, shown)?.content == "Mine")
            #expect(try await close(route, tabs, shown))
        }
    }

    /// Reverted to the other version and typed in again, a draft is begun from that one.
    @Test func closingSavesOverTheVersionRevertedTo() async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let draft = shown.pane.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            draft.load(try await stored(six, shown))
            draft.current.content = "Mine"
            try await writeElsewhere("Theirs", on: six, shown)
            draft.take(try await stored(six, shown), readAfter: draft.finishedWrites)
            draft.revert()
            draft.current.content = "Theirs and mine"
            #expect(try await close(.tab, tabs, shown))
            #expect(try await stored(six, shown)?.content == "Theirs and mine")
        }
    }

    @Test(arguments: Route.allCases)
    func closingKeepsANoteThatCannotBeSaved(_ route: Route) async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            let other = try await leave("Typed too", on: eight, in: shown.pane, shown.model)
            refuseSaves(shown)
            #expect(try await !close(route, tabs, shown))
            #expect(tabs.kept == [NoteDraftKey(six, mine)] && draft.errorMessage != nil && draft.hasUnsavedEdits)
            #expect(try await stored(six, shown)?.content == "Body 6")
            // Saved the next time, no word of the failure holds the tab, though only one was in sight.
            allowSaves(shown)
            #expect(try await close(route, tabs, shown))
            #expect(draft.errorMessage == nil && other.errorMessage == nil)
            #expect(try await stored(six, shown)?.content == "Typed")
            #expect(try await stored(eight, shown)?.content == "Typed too")
        }
    }

    /// The words are saved, and the tab stays to say what else went wrong.
    @Test func closingSavesTheWordsBesideAnotherFailure() async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            draft.fail("The picture could not be copied.")
            #expect(try await !close(.tab, tabs, shown))
            #expect(draft.errorMessage == "The picture could not be copied." && !draft.hasUnsavedEdits)
            #expect(try await stored(six, shown)?.content == "Typed")
        }
    }

    /// The copy that is waited for, and its link in the note, go with it.
    @Test(arguments: [true, false])
    func closingWaitsForAPicture(isThere: Bool) async throws {
        let tabs = Tabs(), copying = DispatchSemaphore(value: 0)
        defer { copying.signal() }
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let picture = shown.model.library.rootURL.appendingPathComponent("Dawn.png")
            if isThere { try Data([1, 2, 3]).write(to: picture) }
            // In sight, where word of a failure is not kept for later.
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown)
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            holdNow(shown.model.library, until: copying)
            draft.attachPicture(picture, in: shown.model.library)
            tabs.pressCommandW()
            await turn()
            #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
            copying.signal()
            try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
            #expect(tabs.closed.count == (isThere ? 1 : 0) && tabs.kept.count == (isThere ? 0 : 1))
            #expect(try await stored(six, shown)?.content.contains("![Dawn]") == isThere)
            #expect(isThere || !draft.hasUnseenError && draft.errorMessage != nil)
        } }
    }

    @Test func closingSavesADeletedModulesNoteInMyNotes() async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            try await leave("From Study", on: eight, in: shown.pane, shown.model, module: study.id)
            try await LampLibrary(rootURL: shown.model.library.rootURL).deleteEditableModule(id: study.id)
            #expect(try await close(.tab, tabs, shown) && tabs.kept.isEmpty)
            #expect(try await stored(eight, shown)?.content == "From Study")
        }
    }

    @Test(arguments: Route.allCases)
    func closingWithNothingUnsavedWritesNothing(_ route: Route) async throws {
        let tabs = Tabs()
        try await withPane(tabs: tabs) { shown in
            let writes = LampPendingWrites(), before = try await stored(six, shown)
            shown.pane.pendingWrites = writes
            let draft = shown.pane.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            draft.load(before)
            refuseSaves(shown)
            if route == .tab { tabs.pressCommandW() } else { tabs.closeWindow() }
            #expect(tabs.closed.count + tabs.windowsClosed == 1 && writes.isQuiet)
            #expect(try await stored(six, shown) == before)
        }
    }

    /// One rule says what a change is, here and in core.
    @Test func aDraftAndCoreAgreeOnWhatChanged() async throws {
        func note(_ content: String = "Caf\u{e9}", title: String? = nil, media: String? = #"[{"a":1,"b":2}]"#) -> LampVerseNote {
            LampVerseNote(reference: six, title: title, content: content, verseReferences: [six],
                          footnotes: [LampVerseFootnote(id: "1", content: "One")], mediaJSON: media)
        }
        try await withPane { shown in
            let draft = shown.pane.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model)), held = note()
            draft.load(held)
            for (other, isNews) in [
                (note(media: #"[{"b":2,"a":1}]"#), false), (note(title: " "), false),
                (note("Cafe\u{301}"), true), (note(media: nil), true), (note(title: "Title"), true),
            ] {
                let isSame = try LampLibrary.saysTheSame(other, held)
                #expect(draft.isNews(other) == isNews && isSame == !isNews)
            }
            // What is typed is compared with what is stored by it too.
            draft.current.content = "Typed"
            draft.take(note("Typed", media: #"[{"b":2,"a":1}]"#), readAfter: draft.finishedWrites)
            #expect(!draft.changedElsewhere && !draft.hasUnsavedEdits)
        }
    }

    /// ⌘S and then ⌘Q: the save is counted, so quitting waits for it.
    @Test func aChosenSaveHoldsQuitting() async throws {
        let saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await withPane { shown in
            let writes = LampPendingWrites()
            shown.pane.pendingWrites = writes
            let draft = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            holdNow(shown.model.library, until: saving)
            let save = draft.submit(verses: [eight], studyPane: shown.pane, model: shown.model)
            var isQuiet = false
            #expect(!writes.flushAll { isQuiet = true })
            await turn()
            #expect(!isQuiet)
            saving.signal()
            await save.value
            let saved = try await stored(eight, shown)
            #expect(isQuiet && writes.isQuiet && saved?.content == "Typed")
        }
    }

    // MARK: Quitting

    /// A second window's tabs, and what quitting asks and shows.
    @MainActor private final class Quitting {
        let front = NSWindow(), behind = NSWindow(), other = ReaderTabPool()
        var asked: [[String]] = [], shown: [(window: NSWindow, tab: UUID, note: NoteDraftKey)] = []
        var answer = NotesAtQuit.Answer.cancel
        var whileAsked: () -> Void = {}

        func notes(_ tabs: Tabs) -> NotesAtQuit {
            NotesAtQuit(model: tabs.model, readers: [(front, tabs.pool), (behind, other)], ask: { [self] notes in
                asked.append(notes.map(\.name))
                whileAsked()
                return answer
            }, show: { [self] in shown.append(($0.window, $0.tab, $0.draft.key)) })
        }
    }

    /// Gives a slow machine as long as it needs before a save is given up on.
    private func waitingLong(_ body: () async throws -> Void) async rethrows {
        let reads = PageReleaseReads.shared, patience = reads.patience
        reads.patience = 600
        defer { reads.patience = patience }
        try await body()
    }

    @Test func quittingSavesEveryNoteInEveryWindow() async throws {
        let tabs = Tabs(), quitting = Quitting()
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let hidden = shown.pane, untouched = try await stored(seven, shown)
            try await leave("In a hidden tab", on: six, in: hidden, shown.model)
            tabs.pool.show(tabs.ids[1])
            try await leave("In front", on: far, in: tabs.pool.currentStudyPane, shown.model)
            try await leave("In another window", on: eight, in: quitting.other.currentStudyPane, shown.model)
            try await leave("", on: seven, in: quitting.other.currentStudyPane, shown.model).current.title = ""
            #expect(quitting.notes(tabs).areNeeded)
            #expect(await quitting.notes(tabs).save())
            #expect(quitting.asked.isEmpty && quitting.shown.isEmpty)
            #expect(try await stored(six, shown)?.content == "In a hidden tab")
            #expect(try await stored(far, shown)?.content == "In front")
            #expect(try await stored(eight, shown)?.content == "In another window")
            #expect(try await stored(seven, shown) == untouched)
        } }
    }

    @Test(arguments: [NotesAtQuit.Answer.keepMine, .keepOther, .cancel])
    func quittingAsksOnceAboutNotesChangedElsewhere(_ answer: NotesAtQuit.Answer) async throws {
        let tabs = Tabs(), quitting = Quitting()
        quitting.answer = answer
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let pane = quitting.other.currentStudyPane
            let changed = try await [leave("Mine 6", on: six, in: shown.pane, shown.model),
                                     leave("Mine 7", on: seven, in: pane, shown.model)]
            try await leave("Saved", on: eight, in: pane, shown.model)
            for verse in [six, seven] { try await writeElsewhere("Theirs", on: verse, shown) }
            #expect(await quitting.notes(tabs).save() == (answer != .cancel))
            #expect(quitting.asked == [["1 John 4:6", "1 John 4:7"]])
            #expect(try await stored(eight, shown)?.content == "Saved")
            for (verse, draft) in zip([six, seven], changed) {
                #expect(try await stored(verse, shown)?.content == (answer == .keepMine ? "Mine \(verse % 1_000)" : "Theirs"))
                #expect(draft.current.content == "Mine \(verse % 1_000)")
            }
            #expect(quitting.shown.map(\.note) == (answer == .cancel ? [NoteDraftKey(six, mine)] : []))
            #expect(quitting.shown.first?.tab == (answer == .cancel ? tabs.ids[0] : nil))
            #expect(quitting.shown.first?.window === (answer == .cancel ? quitting.front : nil))
        } }
    }

    /// The answer is about the version it was given for. A later one, or a
    /// save that fails again, stops the quitting instead of losing words.
    @Test(arguments: ["a later version", "a failure"])
    func keepingMineReplacesOnlyWhatWasAskedAbout(_ then: String) async throws {
        let tabs = Tabs(), quitting = Quitting()
        quitting.answer = .keepMine
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model)
            try await writeElsewhere("Theirs", on: six, shown)
            quitting.whileAsked = {
                if then == "a failure" { return refuseSaves(shown) }
                run("UPDATE personal_notes SET content = 'Later' WHERE verse_id = \(six)", shown)
            }
            #expect(await !quitting.notes(tabs).save())
            #expect(quitting.asked.count == 1 && quitting.shown.map(\.note) == [NoteDraftKey(six, mine)])
            #expect(try await stored(six, shown)?.content == (then == "a failure" ? "Theirs" : "Later"))
            #expect(draft.current.content == "Mine" && draft.hasUnsavedEdits)
        } }
    }

    /// ⌘W is still waiting for a page as Lamp is told to quit: each has its answer.
    @Test func quittingWhileATabClosesHasItsAnswer() async throws {
        let tabs = Tabs(), quitting = Quitting()
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            tabs.pressCommandW()
            var quits: Bool?
            Task { quits = await quitting.notes(tabs).save() }
            await turn()
            #expect(quits == nil && tabs.closed.isEmpty)
            web.holds = "To the end"
            for reply in web.answers { reply(web.holds) }
            web.answers = []
            try await wait(shown.host) { quits != nil }
            #expect(quits == true && tabs.closed == [tabs.ids[0]] && quitting.asked.isEmpty)
            #expect(try await stored(eight, shown)?.content == "To the end")
        } }
    }

    /// Nothing is known to be unsaved, and waiting longer would bring nothing.
    @Test func aPageThatNeverAnswersDoesNotStopQuitting() async throws {
        let tabs = Tabs(), quitting = Quitting()
        try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            var lost: [NoteDraftKey]?
            for giveUp in pages.holdingGiveUps({
                tabs.pool.saveNotes(in: tabs.ids[0], for: .quitting, model: shown.model) { lost = $0 }
            }) { giveUp() }
            #expect(lost == [])
            #expect(quitting.notes(tabs).areNeeded)
            web.answers = []
        }
    }

    /// What can't be undone waits until every note is saved or answered for.
    @Test(arguments: [NotesAtQuit.Answer.keepOther, .cancel])
    func theAppGoesOnToQuitOnlyOnceNotesAreSettled(_ answer: NotesAtQuit.Answer) async throws {
        let tabs = Tabs(), quitting = Quitting(), app = LampAppDelegate()
        quitting.answer = answer
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            var quits = 0, replies: [Bool] = []
            @MainActor func terminate(_ notes: NotesAtQuit?) -> NSApplication.TerminateReply {
                app.saveNotes(notes) { quits += 1; return .terminateNow } reply: { replies.append($0) }
            }
            // With no note, at once and without a question.
            #expect(terminate(nil) == .terminateNow && terminate(quitting.notes(tabs)) == .terminateNow)
            #expect(quits == 2 && replies.isEmpty)
            try await leave("Mine", on: six, in: shown.pane, shown.model)
            try await writeElsewhere("Theirs", on: six, shown)
            // Told to quit twice, it asks once.
            #expect(terminate(quitting.notes(tabs)) == .terminateLater && terminate(quitting.notes(tabs)) == .terminateLater)
            #expect(quits == 2)
            try await wait(shown.host) { !replies.isEmpty }
            #expect(replies == [answer == .keepOther] && quits == (answer == .keepOther ? 3 : 2))
            #expect(quitting.asked.count == 1)
            // It can be told to quit again after a Cancel.
            #expect(terminate(quitting.notes(tabs)) == .terminateLater)
            try await wait(shown.host) { replies.count == 2 }
        } }
    }

    @Test func theQuestionNamesTheVerses() async throws {
        try await withPane { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            @MainActor func unsaved(_ draft: PersonalNoteDraft) -> NotesAtQuit.Unsaved { .init(window: NSWindow(), tab: UUID(), draft: draft) }
            let changed = try await leave("Mine", on: six, in: shown.pane, shown.model)
            changed.take(LampVerseNote(reference: six, content: "Theirs"), readAfter: changed.finishedWrites)
            let failed = try await leave("Mine", on: seven, in: shown.pane, shown.model, module: study.id)
            failed.fail("The disk is full.")

            let one = NotesAtQuit.alert(about: [unsaved(changed), unsaved(changed)])
            #expect(one.messageText == "Your note on 1 John 4:6 was changed elsewhere.")
            #expect(one.buttons.map(\.title) == ["Keep Mine", "Keep the Other Version", "Cancel"])
            let failure = NotesAtQuit.alert(about: [unsaved(failed)])
            #expect(failure.messageText == "Lamp couldn’t save your note on 1 John 4:7 in Study.")
            #expect(failure.informativeText == "The disk is full. If you quit without saving, you’ll lose your words.")
            #expect(failure.buttons.map(\.title) == ["Try Again", "Quit Without Saving", "Cancel"])
            let both = NotesAtQuit.alert(about: [unsaved(changed), unsaved(failed)])
            #expect(both.messageText == "Lamp couldn’t save your notes on 1 John 4:6 and 1 John 4:7 in Study.")
            #expect(both.informativeText.contains("Your note on 1 John 4:6 was changed elsewhere."))
            #expect(both.buttons.map(\.title) == ["Keep Mine", "Quit Without Saving", "Cancel"])
        }
    }

    /// The places SwiftUI calls these from can't be reached in a test.
    @Test func everyWayOutSavesNotesFirst() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LampBibleMac")
        func source(_ path: String) throws -> String {
            try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
        }
        let root = try source("Library/LibraryRootView.swift")
        // Nothing closes a tab but the save's own end.
        #expect(root.contains("close: closeReaderTabSavingNotes,") && root.contains("keepWindow: keepWindow,"))
        #expect(root.components(separatedBy: "closeReaderTab(").count == 3)
        #expect(root.contains("closeKeepingNotes(id, model: model) { closeReaderTab(id) }"))
        #expect(root.contains("host.readers = readers"))
        let delegate = try source("App/LampBibleMacApp.swift")
        let terminate = try #require(delegate.components(separatedBy: "func applicationShouldTerminate(").last)
            .components(separatedBy: "\n    }\n")[0]
        #expect(terminate.contains("saveNotes(libraryModel.map { NotesAtQuit(model: $0) })") && !terminate.contains("isQuitting"))
    }
}
