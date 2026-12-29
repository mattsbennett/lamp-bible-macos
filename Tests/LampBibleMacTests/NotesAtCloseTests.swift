import AppKit
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SQLite3
import Testing
import WebKit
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
        let tabs = Tabs(self)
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
        let tabs = Tabs(self)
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
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await stored(six, shown)?.content == "Mine")
            #expect(try await close(route, tabs, shown))
        }
    }

    /// Reverted to the other version and typed in again, a draft is begun from that one.
    @Test func closingSavesOverTheVersionRevertedTo() async throws {
        let tabs = Tabs(self)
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
        let tabs = Tabs(self)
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
        let tabs = Tabs(self)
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
        let tabs = Tabs(self), copying = DispatchSemaphore(value: 0)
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
        let tabs = Tabs(self)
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
        let tabs = Tabs(self)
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

    private func writeElsewhere(_ note: LampVerseNote, _ shown: Shown) async throws {
        try await LampLibrary(rootURL: shown.model.library.rootURL).setPersonalVerseNote(
            reference: note.reference, title: note.title, content: note.content, verseReferences: note.verseReferences,
            footnotes: note.footnotes, mediaJSON: note.mediaJSON)
    }

    /// The verses are the draft's own, whatever became of the stored note:
    /// they are asked about as its words are, and saved with them.
    @Test(arguments: ["deleted", "on fewer verses", "the same words on other verses"])
    func aDraftKeepsEveryVerseOfItsNote(_ then: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = .keepMine
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let own = [six, seven, eight]
            try await writeElsewhere(LampVerseNote(reference: six, content: "Held", verseReferences: own), shown)
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model)
            // Its reader goes on to a chapter that has none of them.
            shown.reader.openReference(far)
            let theirs = switch then {
            case "deleted": LampVerseNote(reference: six, content: "")
            case "on fewer verses": LampVerseNote(reference: six, content: "Theirs", verseReferences: [six])
            default: LampVerseNote(reference: six, content: "Mine", verseReferences: [six, eight])
            }
            try await writeElsewhere(theirs, shown)
            #expect(try await !close(.tab, tabs, shown))
            #expect(draft.changedElsewhere && draft.hasUnsavedEdits && draft.current.verseReferences == own)
            #expect(try await stored(six, shown)?.verseReferences == (then == "deleted" ? nil : theirs.verseReferences))
            #expect(await quitting.notes(tabs).save())
            #expect(quitting.asked == [["1 John 4:6"]])
            #expect(try await stored(six, shown)?.content == "Mine")
            #expect(try await stored(six, shown)?.verseReferences == own)
        } }
    }

    /// A chosen save keeps them too, and only another end to the range replaces them.
    @Test func onlyChoosingAnotherRangeChangesTheVerses() async throws {
        try await withPane { shown in
            let chapter = try #require(shown.reader.chapter)
            try await writeElsewhere(LampVerseNote(reference: six, content: "Held", verseReferences: [six, eight]), shown)
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            draft.cover(through: 8, in: chapter)
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await stored(six, shown)?.verseReferences == [six, eight])
            draft.cover(through: 9, in: chapter)
            #expect(draft.hasUnsavedEdits && draft.current.verseReferences == [six, seven, eight, eight + 1])
        }
    }

    /// No pictures in a draft leaves the stored ones, as core has it, so they aren't a difference.
    @Test func aDraftWithoutPicturesTakesTheStoredOnes() async throws {
        let media = #"[{"id":"dawn"}]"#
        try await withPane { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            var theirs = LampVerseNote(reference: six, title: "Note 6", content: "Typed", verseReferences: [six], mediaJSON: media)
            draft.take(theirs, readAfter: draft.finishedWrites)
            #expect(!draft.changedElsewhere && !draft.hasUnsavedEdits && draft.current.mediaJSON == media)
            // And where a save finds them there.
            theirs = LampVerseNote(reference: seven, content: "Theirs", mediaJSON: media)
            try await writeElsewhere(theirs, shown)
            let other = shown.pane.typeNote("Mine", at: seven, in: shown.model)
            await other.submit(studyPane: shown.pane, model: shown.model).value
            #expect(other.current.mediaJSON == media && other.saved.mediaJSON == media && !other.hasUnsavedEdits)
        }
    }

    enum Part: CaseIterable { case title, content, footnote }

    /// Core tells two spellings of an accent apart, so the draft does.
    @Test(arguments: Part.allCases) func anEditOfSpellingAloneIsKept(_ part: Part) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            func note(_ text: String) -> LampVerseNote {
                LampVerseNote(reference: six, title: part == .title ? text : "Title", content: part == .content ? text : "Body",
                              verseReferences: [six],
                              footnotes: [LampVerseFootnote(id: "1", content: part == .footnote ? text : "One")])
            }
            func bytes(_ note: LampVerseNote?) -> [[UInt8]]? {
                note.map { [$0.title ?? "", $0.content, $0.footnotes.first?.content ?? ""].map { Array($0.utf8) } }
            }
            let composed = note("Caf\u{e9}"), decomposed = note("Cafe\u{301}")
            try await writeElsewhere(composed, shown)
            let draft = shown.pane.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            draft.load(try await stored(six, shown))
            // The same words from their text fields are no edit.
            draft.current.footnotes[0].contentField = draft.current.footnotes[0].content.decomposedStringWithCanonicalMapping
            draft.titleField = draft.current.title.decomposedStringWithCanonicalMapping
            #expect(!draft.hasUnsavedEdits)
            switch part {
            case .title: draft.current.title = "Cafe\u{301}"
            case .content: draft.current.content = "Cafe\u{301}"
            case .footnote: draft.current.footnotes[0].content = "Cafe\u{301}"
            }
            #expect(draft.hasUnsavedEdits)
            // Refused over a third version, it is still an edit beside the one it only respells.
            try await writeElsewhere(note("Coffee"), shown)
            try await writeElsewhere(composed, shown)
            draft.take(note("Coffee"), readAfter: draft.finishedWrites)
            draft.take(composed, readAfter: draft.finishedWrites)
            #expect(draft.changedElsewhere && draft.hasUnsavedEdits)
            #expect(shown.pane.unsavedNotes == [NoteDraftKey(six, mine)])
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            let saved = try await stored(six, shown)
            #expect(bytes(saved) == bytes(decomposed) && !draft.hasUnsavedEdits)
        }
    }

    /// A page that doesn't answer holds up its own note, not the others.
    @Test(arguments: [NotesClosing.Exit.closing, .quitting])
    func aSilentPageHoldsUpNoOtherNote(_ exit: NotesClosing.Exit) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            let (silent, web) = openSlowPage(on: eight, shown)
            let (open, answering) = openSlowPage(on: eight + 1, shown, isNew: true)
            defer { (web.coordinator, answering.coordinator) = (nil, nil) }
            answering.holds = "On its page"
            var lost: [NoteDraftKey]?
            let giveUps = pages.holdingGiveUps {
                NotesClosing.save([(shown.pane, nil)], for: exit, model: shown.model) { lost = $0.map(\.draft.key) }
            }
            try await wait(shown.host) { [draft, open].allSatisfy { $0.isSavedNote && !$0.hasUnsavedEdits && !$0.isSaving } }
            #expect(lost == nil)
            for giveUp in giveUps { giveUp() }
            try await wait(shown.host) { lost != nil }
            #expect(lost == (exit == .closing ? [silent.key] : []))
            #expect(try await stored(six, shown)?.content == "Typed")
            #expect(try await stored(eight + 1, shown)?.content == "On its page")
            web.answers = []
        }
    }

    /// The pictures of a deleted module are gone. The tab stays once to say so,
    /// with the note where it was saved.
    private func leaveLosingPictures(on verse: Int? = nil, _ shown: Shown) async throws {
        let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
        await shown.model.refreshNow()
        let draft = try await leave("See ![Dawn](media/lost).", on: verse ?? eight, in: shown.pane, shown.model, module: study.id)
        draft.current.mediaJSON = try LampPortableDevotionalMedia.appending(
            LampMediaReference(id: "lost", type: .image, filename: "lost.png", mimeType: "image/png"), to: nil)
        try await LampLibrary(rootURL: shown.model.library.rootURL).deleteEditableModule(id: study.id)
    }

    private var lostPictures: String {
        "Study was deleted, so this note was saved in My Notes. Its pictures could not be kept."
    }

    @Test(arguments: Route.allCases)
    func closingSaysPicturesCouldNotBeKept(_ route: Route) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            try await leaveLosingPictures(shown)
            // Saved after it, which says nothing of the pictures.
            try await leave("Typed", on: eight + 1, in: shown.pane, shown.model)
            #expect(try await !close(route, tabs, shown))
            #expect(tabs.kept == [NoteDraftKey(eight, mine)])
            #expect(try await stored(eight, shown)?.content == "See Dawn.")
            try await wait(shown.host) { shown.pane.noteToBringIntoView == nil && shown.reader.selectedVerseReference == eight }
            let draft = try #require(shown.pane.noteDraft(on: eight, in: mine))
            try await wait(shown.host) { draft.hasLoaded && !draft.isLoading && draft.isOnAPage }
            #expect(draft.errorMessage == lostPictures && shown.pane.noteNotice == nil && !draft.hasUnsavedEdits)
            #expect(try await close(route, tabs, shown) && tabs.kept.count == 1)
        }
    }

    /// ⌘S and then ⌘Q, or ⌘Q alone, says so before Lamp goes.
    @Test(arguments: [NotesAtQuit.Answer.keepOther, .cancel])
    func quittingSaysPicturesCouldNotBeKept(_ answer: NotesAtQuit.Answer) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = answer
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            try await leaveLosingPictures(shown)
            #expect(await quitting.notes(tabs).save() == (answer == .keepOther))
            #expect(quitting.asked == [["1 John 4:8"]])
            let alert = try #require(quitting.alerts.first)
            #expect(alert.messageText == "Something went wrong with your note on 1 John 4:8." && alert.informativeText == lostPictures)
            #expect(alert.buttons.map(\.title) == ["Show Note", "Quit Anyway"])
            #expect(quitting.shown.map(\.note) == (answer == .cancel ? [NoteDraftKey(eight, mine)] : []))
            #expect(try await stored(eight, shown)?.content == "See Dawn.")
        } }
    }

    /// The words are saved, so there is nothing to try again but the picture, which only the reader can.
    @Test func quittingOffersNoRetryOfAPicture() async throws {
        let tabs = Tabs(self), quitting = Quitting(self), copying = DispatchSemaphore(value: 0)
        defer { copying.signal() }
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            holdNow(shown.model.library, until: copying)
            draft.attachPicture(shown.model.library.rootURL.appendingPathComponent("Missing.png"), in: shown.model.library)
            let notes = quitting.notes(tabs)
            var quits: Bool?
            Task { quits = await notes.save() }
            await turn()
            #expect(quits == nil)
            copying.signal()
            try await wait(shown.host) { quits != nil }
            #expect(quits == false && quitting.shown.map(\.note) == [NoteDraftKey(six, mine)])
            #expect(quitting.alerts.first?.buttons.map(\.title) == ["Show Note", "Quit Anyway"])
            #expect(quitting.answers(to: .alertFirstButtonReturn) == [.cancel])
            #expect(quitting.answers(to: .alertSecondButtonReturn) == [.keepOther])
            #expect(try await stored(six, shown)?.content == "Typed")
        } }
    }

    /// Word of a picture isn't lost to a failed save, nor to the one that then succeeds.
    @Test func aSaveTriedAgainLeavesWordOfThePicture() async throws {
        let tabs = Tabs(self), picture = "The picture could not be copied."
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: six, in: shown.pane, shown.model)
            draft.fail(picture)
            // Nor to another that hasn't been seen.
            let two = try await leave("Typed", on: eight, in: shown.pane, shown.model)
            two.fail(picture)
            two.fail("Nor could the next.")
            #expect(two.errorMessage == picture + " Nor could the next.")
            refuseSaves(shown)
            #expect(try await !close(.tab, tabs, shown))
            let both = try #require(draft.errorMessage)
            #expect(both.hasPrefix(picture + " ") && both.count > picture.count + 1)
            allowSaves(shown)
            _ = try await close(.tab, tabs, shown)
            #expect(draft.errorMessage == picture && !draft.hasUnsavedEdits)
        }
    }

    /// What `LampMeasure` has ⌘W keep a tab for, which leaves the library's own note alone.
    @Test func theMeasuredNoteKeepsItsTab() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            for verse in [eight, six] {
                let before = try await stored(verse, shown)
                let draft = LampMeasure.typeOverAChangedNote(on: verse, in: shown.pane, model: shown.model)
                #expect(try await !close(.tab, tabs, shown))
                #expect(tabs.kept.last == NoteDraftKey(verse, mine))
                #expect(try await stored(verse, shown) == before)
                draft.load(nil)
                shown.pane.closeNoteDraft(draft)
            }
            #expect(try await close(.tab, tabs, shown))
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
            let save = draft.submit(studyPane: shown.pane, model: shown.model)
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
        let front = NSWindow(), behind = NSWindow(), other: ReaderTabPool
        /// Windows opened later.
        var opened: [(window: NSWindow, tabs: ReaderTabPool)] = []
        var asked: [[String]] = [], alerts: [NSAlert] = [], shown: [(window: NSWindow, tab: UUID, note: NoteDraftKey)] = []
        var answer = NotesAtQuit.Answer.cancel
        var whileAsked: () -> Void = {}
        private var askedAbout: [[NotesAtQuit.Unsaved]] = []

        init(_ test: NotesInspectorTests) { other = test.tabPool() }

        func answers(to response: NSApplication.ModalResponse) -> [NotesAtQuit.Answer] {
            askedAbout.map { NotesAtQuit.answer(response, about: $0) }
        }

        func notes(_ tabs: Tabs) -> NotesAtQuit {
            NotesAtQuit(model: tabs.model, readers: { [self] in [(front, tabs.pool), (behind, other)] + opened }, ask: { [self] notes in
                asked.append(notes.map(\.name))
                alerts.append(NotesAtQuit.alert(about: notes))
                askedAbout.append(notes)
                whileAsked()
                return answer
            }, show: { [self] in shown.append(($0.window, $0.tab, $0.draft.key)) })
        }
    }

    /// Gives a slow machine as long as it needs before a save is given up on.
    private func waitingLong(_ body: () async throws -> Void) async rethrows {
        (reads.patience, writes.patience) = (600, 600)
        try await body()
    }

    @Test func quittingSavesEveryNoteInEveryWindow() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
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
        let tabs = Tabs(self), quitting = Quitting(self)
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
    @Test(arguments: ["a later version", "a later version it is told of", "a failure"])
    func keepingMineReplacesOnlyWhatWasAskedAbout(_ then: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = .keepMine
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model)
            // As it will be stored, since core compares more than the words.
            try await writeElsewhere("Later", on: six, shown)
            let later = try #require(try await stored(six, shown))
            try await writeElsewhere("Theirs", on: six, shown)
            quitting.whileAsked = {
                if then == "a failure" { return refuseSaves(shown) }
                run("UPDATE personal_notes SET content = 'Later' WHERE verse_id = \(six)", shown)
                if then == "a later version it is told of" {
                    draft.take(later, readAfter: draft.finishedWrites)
                }
            }
            #expect(await !quitting.notes(tabs).save())
            #expect(quitting.asked.count == 1 && quitting.shown.map(\.note) == [NoteDraftKey(six, mine)])
            let now = try #require(try await stored(six, shown))
            #expect(now.content == (then == "a failure" ? "Theirs" : "Later"))
            #expect(try LampLibrary.saysTheSame(now, later) == (then != "a failure"))
            #expect(draft.current.content == "Mine" && draft.hasUnsavedEdits)
        } }
    }

    /// Its own save ended while the question was open, so the version asked about has gone.
    @Test func keepingMineGoesOnFromItsOwnSave() async throws {
        try await waitingLong { try await withPane { shown in
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model), keepMine = draft.keepingTheseWords()
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            draft.current.content = "Mine too"
            keepMine()
            await draft.submit(studyPane: shown.pane, model: shown.model, unasked: true).value
            #expect(try await stored(six, shown)?.content == "Mine too")
        } }
    }

    /// Show Note doesn't become Keep Mine because the note that couldn't be tried again has gone.
    @Test func theFirstButtonDoesWhatItSaid() async throws {
        try await withPane { shown in
            let refused = try await leave("Mine", on: six, in: shown.pane, shown.model)
            refused.refuse(.differsInAnotherTab)
            let changed = try await leave("Mine", on: seven, in: shown.pane, shown.model)
            changed.take(LampVerseNote(reference: seven, content: "Theirs"), readAfter: changed.finishedWrites)
            let notes = [refused, changed].map { NotesAtQuit.Unsaved(window: NSWindow(), tab: UUID(), draft: $0) }
            let answer = NotesAtQuit.ask(about: notes) { alert in
                #expect(alert.buttons.first?.title == "Show Note")
                refused.revert()
                return .alertFirstButtonReturn
            }
            #expect(answer == .cancel && NotesAtQuit.answer(.alertFirstButtonReturn, about: notes) == .keepMine)
        }
    }

    /// A delegate whose waits the test ends, writes of the test's own, and the replies it gives.
    @MainActor private final class Settling {
        let app = LampAppDelegate(), writes: LampPendingWrites
        private(set) var replies = 0

        init(_ test: NotesInspectorTests) {
            writes = test.writes
            app.pageReads = test.reads
        }

        func settle(_ notes: NotesAtQuit?, havingWaited: Bool = false) -> Bool {
            app.settle(notes, havingWaited: havingWaited, writes: writes) { self.replies += 1 }
        }
    }

    /// With nothing to wait for, Lamp goes at once: a page still open was read as the notes were saved.
    @Test func nothingOwedRepliesInTheSameTurn() async throws {
        let tabs = Tabs(self), quitting = Quitting(self), settling = Settling(self)
        try await withPane(tabs: tabs) { shown in
            #expect(settling.settle(nil) && settling.settle(nil, havingWaited: true))
            #expect(settling.settle(quitting.notes(tabs), havingWaited: true), "no note is open")
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            web.holds = "As loaded"
            #expect(await quitting.notes(tabs).save() && quitting.notes(tabs).areNeeded)
            #expect(settling.settle(quitting.notes(tabs)))
            await turn()
            #expect(settling.replies == 0, "it has its answer already")
        }
    }

    /// Lamp stops replies and waits for writes once the notes are settled, and they can be typed in until it goes.
    @Test(arguments: ["a reply stopped", "a write waited for", "a write given up on"])
    func wordsTypedWhileQuittingWaitedAreSaved(_ wait: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), settling = Settling(self)
        try await withPane(tabs: tabs) { shown in
            try await holdingWaits { end in
                if wait == "a reply stopped" {
                    try await leave("Typed", on: six, in: shown.pane, shown.model)
                    #expect(!settling.settle(quitting.notes(tabs), havingWaited: true))
                } else {
                    settling.writes.begin()
                    #expect(!settling.settle(quitting.notes(tabs)))
                    try await leave("Typed", on: six, in: shown.pane, shown.model)
                    if wait == "a write given up on" { end() } else { settling.writes.end() }
                }
                #expect(settling.replies == 0)
                try await self.wait(shown.host) { settling.replies == 1 }
            }
            #expect(try await stored(six, shown)?.content == "Typed" && quitting.asked.isEmpty)
        }
    }

    /// The sync records are being written as the last notes are saved.
    @Test func aLastingWriteBegunDuringTheLastNoteSaveIsWaitedFor() async throws {
        let tabs = Tabs(self), quitting = Quitting(self), settling = Settling(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await withPane(tabs: tabs) { shown in
            let draft = shown.pane.typeNote("Typed", at: eight, in: shown.model)
            holdNow(shown.model.library, until: saving)
            try await holdingWaits { _ in
                #expect(!settling.settle(quitting.notes(tabs), havingWaited: true))
                try await wait(shown.host) { draft.isSaving }
                settling.writes.beginLasting()
                saving.signal()
                try await wait(shown.host) { !draft.isSaving }
                for _ in 0..<5 { await turn() }
                #expect(settling.replies == 0)
                // And what is typed meanwhile is saved too.
                draft.current.content = "Typed on"
                settling.writes.endLasting()
                try await wait(shown.host) { settling.replies == 1 }
            }
            #expect(try await stored(eight, shown)?.content == "Typed on")
        }
    }

    /// The reader chose to lose them. What is typed after that was never asked about.
    @Test(arguments: [false, true]) func wordsDeclinedAreNotSavedAsLampGoes(typesOn: Bool) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), settling = Settling(self)
        quitting.answer = .keepOther
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Declined", on: six, in: shown.pane, shown.model), before = try await stored(six, shown)
            refuseSaves(shown)
            #expect(await quitting.notes(tabs).save() && quitting.asked.count == 1)
            allowSaves(shown)
            if typesOn { draft.current.content = "Declined, then more" }
            try await holdingWaits { _ in
                #expect(!settling.settle(quitting.notes(tabs), havingWaited: true))
                try await wait(shown.host) { settling.replies == 1 }
            }
            #expect(quitting.asked.count == 1)
            guard !typesOn else {
                #expect(try await stored(six, shown)?.content == "Declined, then more" && draft.declined == nil)
                return
            }
            #expect(try await stored(six, shown) == before)
            // The reader's own save is theirs to make.
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await stored(six, shown)?.content == "Declined" && draft.declined == nil)
            draft.current.content = "Again"
            draft.decline()
            draft.revert()
            #expect(draft.declined == nil)
        }
    }

    /// Words given up in one tab don't stand in the way of what is typed after that in another.
    @Test func wordsDeclinedDoNotContestThoseTypedSince() async throws {
        let tabs = Tabs(self), quitting = Quitting(self), settling = Settling(self)
        quitting.answer = .keepOther
        try await withPane(tabs: tabs) { shown in
            let one = try await leave("One", on: six, in: shown.pane, shown.model)
            let two = try await leave("Two", on: six, in: quitting.other.currentStudyPane, shown.model)
            #expect(await quitting.notes(tabs).save() && quitting.asked.count == 1)
            one.current.content = "One, then more"
            try await holdingWaits { _ in
                #expect(!settling.settle(quitting.notes(tabs), havingWaited: true))
                try await wait(shown.host) { settling.replies == 1 }
            }
            #expect(try await stored(six, shown)?.content == "One, then more")
            #expect(two.current.content == "Two" && quitting.asked.count == 1)
        }
    }

    /// ⌘W is still waiting for a page as Lamp is told to quit: each has its answer.
    @Test func quittingWhileATabClosesHasItsAnswer() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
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
        let tabs = Tabs(self), quitting = Quitting(self)
        try await withPane(tabs: tabs) { shown in
            let (_, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            var lost: [NoteDraftKey]?
            for giveUp in pages.holdingGiveUps({
                NotesClosing.save([(shown.pane, nil)], for: .quitting, model: shown.model) { lost = $0.map(\.draft.key) }
            }) { giveUp() }
            try await wait(shown.host) { lost != nil }
            #expect(lost == [])
            #expect(quitting.notes(tabs).areNeeded)
            web.answers = []
        }
    }

    /// What can't be undone waits until every note is saved or answered for.
    @Test(arguments: [NotesAtQuit.Answer.keepOther, .cancel])
    func theAppGoesOnToQuitOnlyOnceNotesAreSettled(_ answer: NotesAtQuit.Answer) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), app = LampAppDelegate()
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
            failed.fail("The disk is full.", toSave: true)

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
            #expect(NotesAtQuit.answer(.alertFirstButtonReturn, about: [unsaved(changed), unsaved(failed)]) == .keepMine)
            // What is no longer unsaved is said after, by its verse.
            let picture = shown.pane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
            picture.load(nil)
            picture.fail("The picture could not be copied.")
            let also = NotesAtQuit.alert(about: [unsaved(changed), unsaved(picture)])
            #expect(also.messageText == one.messageText)
            #expect(also.informativeText == one.informativeText + " 1 John 4:8: The picture could not be copied.")
            #expect(also.buttons.map(\.title) == ["Keep Mine", "Keep the Other Version", "Cancel"])
            // A save that failed, of words since put back as they were.
            picture.errorMessage = nil
            picture.fail("The disk is full.", toSave: true)
            let undone = NotesAtQuit.alert(about: [unsaved(picture)])
            #expect(undone.messageText == "Something went wrong with your note on 1 John 4:8.")
            #expect(undone.informativeText == "The disk is full." && undone.buttons.map(\.title) == ["Show Note", "Quit Anyway"])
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
        #expect(terminate.contains("saveNotes(notesAtQuit)"))
    }
}

// MARK: Every way a draft ends

/// What a page tells its editor.
final class PageReport: WKScriptMessage {
    private let said: [String: Any]
    init(_ said: [String: Any]) { self.said = said }
    override var name: String { "tiptapBridge" }
    override var body: Any { said }
}

extension NotesInspectorTests {
    /// The waits begun while `body` runs, which end only where it calls `end`.
    private func holdingWaits(_ body: (_ end: () -> Void) async throws -> Void) async throws {
        let schedule = reads.schedule
        var held: [() -> Void] = []
        reads.schedule = { _, action in held.append(action) }
        defer { reads.schedule = schedule }
        try await body {
            let ending = held
            held = []
            for wait in ending { wait() }
        }
    }

    private func deletedStudy(_ shown: Shown) async throws -> (id: String, delete: () async throws -> Void) {
        let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
        await shown.model.refreshNow()
        return (study.id, { try await LampLibrary(rootURL: shown.model.library.rootURL).deleteEditableModule(id: study.id) })
    }

    private func saysInStudy(_ shown: Shown, _ module: String) -> PersonalNoteDraft {
        shown.pane.openNoteDraft(on: eight, in: NoteTarget(module, in: shown.model))
    }

    enum Places: CaseIterable { case tabs, windows }

    /// Neither can be told from the other by its verse, so neither is saved and neither is called mine.
    @Test(arguments: Places.allCases, [NotesAtQuit.Answer.keepOther, .cancel])
    func quittingSavesNeitherOfTwoTabsWords(_ places: Places, answer: NotesAtQuit.Answer) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = answer
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            if places == .tabs { _ = tabs.pool.show(tabs.ids[1]) }
            let pane = places == .tabs ? tabs.pool.currentStudyPane : quitting.other.currentStudyPane
            let one = try await leave("One", on: six, in: shown.pane, shown.model)
            let two = try await leave("Two", on: six, in: pane, shown.model)
            try await leave("Saved", on: eight, in: pane, shown.model)
            #expect(await quitting.notes(tabs).save() == (answer == .keepOther))
            #expect(quitting.asked == [["1 John 4:6", "1 John 4:6"]])
            #expect(try await stored(six, shown)?.content == "Body 6" && one.current.content == "One" && two.current.content == "Two")
            #expect(try await stored(eight, shown)?.content == "Saved")
            #expect(!one.changedElsewhere && !two.changedElsewhere)
            let alert = try #require(quitting.alerts.first)
            #expect(alert.messageText == "Your note on 1 John 4:6 is open in two tabs with different words.")
            #expect(alert.informativeText == "Neither was saved. Show the note to choose which words to keep. "
                + "If you quit without saving, you’ll lose the unsaved words in both.")
            #expect(alert.buttons.map(\.title) == ["Show Note", "Quit Without Saving"])
            #expect(quitting.answers(to: .alertFirstButtonReturn) == [.cancel])
            #expect(quitting.shown.map(\.note) == (answer == .cancel ? [NoteDraftKey(six, mine)] : []))
        } }
    }

    /// Saying the same, they are one draft, written once. And a note in another module is another note.
    @Test func quittingSavesTheSameWordsInTwoTabsOnce() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await shown.model.library.createEditableModule(kind: .notes, name: "Study")
            await shown.model.refreshNow()
            run("CREATE TABLE writes (verse INT); CREATE TRIGGER counted AFTER INSERT ON personal_notes "
                + "BEGIN INSERT INTO writes VALUES (NEW.verse_id); END", shown)
            let pane = quitting.other.currentStudyPane
            for pane in [shown.pane, pane] { try await leave("The same", on: six, in: pane, shown.model) }
            try await leave("In Study", on: seven, in: pane, shown.model, module: study.id)
            try await leave("In My Notes", on: seven, in: shown.pane, shown.model)
            #expect(await quitting.notes(tabs).save() && quitting.asked.isEmpty)
            #expect(try await stored(six, shown)?.content == "The same")
            #expect(try await stored(seven, shown)?.content == "In My Notes")
            #expect(try await stored(seven, shown, module: study.id)?.content == "In Study")
            #expect(try count("SELECT COUNT(*) FROM writes WHERE verse = \(six)", shown) == 1)
        } }
    }

    private func count(_ sql: String, _ shown: Shown) throws -> Int {
        var db: OpaquePointer?, row: OpaquePointer?
        defer { sqlite3_finalize(row); sqlite3_close(db) }
        let path = shown.model.library.rootURL.appendingPathComponent("UserData.sqlite").path
        try #require(sqlite3_open(path, &db) == SQLITE_OK && sqlite3_prepare_v2(db, sql, -1, &row, nil) == SQLITE_OK)
        try #require(sqlite3_step(row) == SQLITE_ROW)
        return Int(sqlite3_column_int(row, 0))
    }

    /// A window takes both tabs, so it saves neither. A tab takes one, which is
    /// saved, and the other is told while it is on screen.
    @Test func closingWithTheNoteInAnotherTabToo() async throws {
        let tabs = Tabs(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let front = try await open(six, shown)
            try await wait(shown.host) { front.isOnAPage && !front.isLoading }
            front.current.title = "In front"
            _ = tabs.pool.show(tabs.ids[1])
            let behind = tabs.pool.currentStudyPane
            _ = tabs.pool.show(tabs.ids[0])
            let other = try await leave("Behind", on: six, in: behind, shown.model)

            #expect(try await !close(.window, tabs, shown))
            #expect(tabs.kept == [NoteDraftKey(six, mine)] && tabs.keptIn == tabs.ids[0])
            #expect(try await stored(six, shown)?.content == "Body 6")
            for draft in [front, other] {
                #expect(draft.errorMessage == PersonalNoteDraft.Refusal.differsInAnotherTab.message && draft.hasUnsavedEdits)
            }

            _ = tabs.closeInFront(tabs.ids[1])
            try await wait(shown.host) { !tabs.closed.isEmpty || tabs.kept.count > 1 }
            #expect(tabs.closed == [tabs.ids[1]])
            #expect(try await stored(six, shown)?.content == "Behind")
            // Told, and it takes no Save before it has read the note, so that its own is a choice.
            #expect(front.isLoading || front.changedElsewhere)
            try await wait(shown.host) { !front.isLoading }
            #expect(front.changedElsewhere && front.current.title == "In front" && front.hasUnsavedEdits)
            // The other tab has nothing unsaved now, so this is a note changed elsewhere, told as one.
            #expect(try await !close(.window, tabs, shown))
            #expect(try await stored(six, shown)?.content == "Behind")
        } }
    }

    /// The footnote's words can't be stored, so nothing is saved without them.
    @Test(arguments: ["Body", ""], [Route.tab, .window])
    func closingKeepsAFootnoteWithoutItsID(_ body: String, _ route: Route) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let held = LampVerseNote(reference: six, content: "Held", verseReferences: [six],
                                     footnotes: [LampVerseFootnote(id: "a", content: "One")])
            try await writeElsewhere(held, shown)
            let draft = try await leave(body, on: six, in: shown.pane, shown.model)
            draft.current.footnotes[0].idField = " "
            #expect(try await !close(route, tabs, shown))
            #expect(tabs.kept == [NoteDraftKey(six, mine)])
            #expect(draft.errorMessage == PersonalNoteDraft.Refusal.footnoteWithoutID.message && draft.hasUnsavedEdits)
            #expect(try await stored(six, shown)?.footnotes.map(\.content) == ["One"])
            #expect(try await stored(six, shown)?.content == "Held")

            #expect(await !quitting.notes(tabs).save())
            let alert = try #require(quitting.alerts.first)
            #expect(alert.messageText == "Lamp couldn’t save your note on 1 John 4:6.")
            #expect(alert.informativeText == "Your note on 1 John 4:6 has a footnote with words but no ID. "
                + "If you quit without saving, you’ll lose your words.")
            #expect(alert.buttons.map(\.title) == ["Show Note", "Quit Without Saving"])
            #expect(quitting.answers(to: .alertFirstButtonReturn) == [.cancel])

            // Another device's note that only lacks the footnote doesn't say the same.
            draft.take(LampVerseNote(reference: six, content: body, verseReferences: [six]), readAfter: draft.finishedWrites)
            #expect(draft.changedElsewhere && draft.hasUnsavedEdits)
            draft.take(held, readAfter: draft.finishedWrites)
            draft.current.footnotes[0].idField = "b"
            draft.keepingTheseWords()()
            #expect(try await close(route, tabs, shown))
            #expect(try await stored(six, shown)?.footnotes.map(\.id) == ["b"])
        } }
    }

    /// The save the reader chooses is as it was, and so is a footnote cleared of its words.
    @Test func otherSavesOfAFootnoteAreAsTheyWere() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            for verse in [six, seven] {
                try await writeElsewhere(LampVerseNote(reference: verse, content: "Held", verseReferences: [verse],
                                                       footnotes: [LampVerseFootnote(id: "a", content: "One")]), shown)
            }
            let chosen = try await leave("Typed", on: six, in: shown.pane, shown.model)
            chosen.current.footnotes[0].idField = ""
            await chosen.submit(studyPane: shown.pane, model: shown.model).value
            #expect(try await stored(six, shown)?.footnotes == [] && !chosen.hasUnsavedEdits)
            let cleared = try await leave("Typed", on: seven, in: shown.pane, shown.model)
            cleared.current.footnotes[0].contentField = ""
            #expect(try await close(.tab, tabs, shown))
            #expect(try await stored(seven, shown)?.footnotes == [])
        }
    }

    /// What the draft has is saved. What comes after is saved over it.
    @Test(arguments: ["after the save", "during it"])
    func closingSavesWhatIsKnownOfASilentPage(_ later: String) async throws {
        let tabs = Tabs(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            draft.current.title = "Known"
            try await holdingWaits { end in
                tabs.pressCommandWNow()
                #expect(web.answers.count == 1)
                if later == "during it" { holdNow(shown.model.library, until: saving) }
                end()
                if later == "during it" {
                    try await wait(shown.host) { draft.isSaving }
                    web.coordinator?.userContentController(
                        WKUserContentController(), didReceive: PageReport(["type": "contentChanged", "markdown": "Later"]))
                    saving.signal()
                }
                try await wait(shown.host) { !tabs.kept.isEmpty || !tabs.closed.isEmpty }
            }
            #expect(tabs.kept == [draft.key] && tabs.closed.isEmpty && !draft.hasUnsavedEdits)
            #expect(draft.errorMessage == "Lamp couldn’t read what was last typed in this note, so some of it may be missing.")
            #expect(try await stored(eight, shown)?.title == "Known")
            #expect(try await stored(eight, shown)?.content == (later == "during it" ? "Later" : ""))
            // Reported by the page itself once it goes on.
            web.coordinator?.userContentController(
                WKUserContentController(), didReceive: PageReport(["type": "contentChanged", "markdown": "Later still"]))
            #expect(draft.current.content == "Later still")
            (web.answers, web.holds) = ([], "Later still")
            #expect(try await close(.tab, tabs, shown))
            #expect(try await stored(eight, shown)?.content == "Later still")
            #expect(!draft.changedElsewhere && draft.errorMessage == nil)
        }
    }

    /// Quitting says so where the page may have been typed in, once what is known is saved.
    @Test(arguments: [true, false]) func quittingSaysAPageDidNotAnswer(hadCaret: Bool) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            draft.current.title = "Known"
            if hadCaret {
                web.coordinator?.userContentController(
                    WKUserContentController(), didReceive: PageReport(["type": "focusChanged", "focused": true]))
            }
            var quits: Bool?
            try await holdingWaits { end in
                Task { quits = await quitting.notes(tabs).save() }
                try await wait(shown.host) { !web.answers.isEmpty }
                end()
                try await wait(shown.host) { quits != nil }
            }
            #expect(quits == !hadCaret && quitting.asked == (hadCaret ? [["1 John 4:8"]] : []))
            #expect(try await stored(eight, shown)?.title == "Known")
            #expect(!hadCaret || quitting.alerts.first?.informativeText
                == "Lamp couldn’t read what was last typed in this note, so some of it may be missing.")
            web.answers = []
        }
    }

    /// A page let go as its verse was left says so too, on the note.
    @Test func aPageLetGoThatNeverAnswersIsSaid() async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            say(["type": "focusChanged", "focused": true], in: web)
            try await holdingWaits { end in
                try letGo(web, of: draft, shown)
                await turn()
                tabs.pressCommandWNow()
                #expect(tabs.closed.isEmpty && tabs.kept.isEmpty)
                end()
                try await wait(shown.host) { !tabs.kept.isEmpty || !tabs.closed.isEmpty }
            }
            #expect(tabs.kept == [draft.key] && draft.errorMessage?.contains("couldn’t read") == true)
        }
    }

    /// Quitting can't take a save back, so it asks only once the save has failed, and only while it waits.
    @Test(arguments: ["is saved", "fails", "is given up on"])
    func quittingWaitsForASaveOnItsWay(_ end: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        #expect(LampPendingWrites().patience == 5)
        try await withPane(tabs: tabs) { shown in
            let draft = try await leave("Typed", on: eight, in: shown.pane, shown.model)
            if end == "fails" { refuseSaves(shown) }
            holdNow(shown.model.library, until: saving)
            var quits: Bool?
            try await holdingWaits { giveUp in
                Task { quits = await quitting.notes(tabs).save() }
                try await wait(shown.host) { draft.isSaving }
                for _ in 0..<5 { await turn() }
                #expect(quits == nil && quitting.asked.isEmpty)
                if end == "is given up on" { giveUp() } else { saving.signal() }
                try await wait(shown.host) { quits != nil }
            }
            #expect(quits == (end != "fails") && quitting.asked == (end == "fails" ? [["1 John 4:8"]] : []))
            #expect(quitting.alerts.first?.buttons.map(\.title) == (end == "fails" ? ["Try Again", "Quit Without Saving", "Cancel"] : nil))
            saving.signal()
            try await wait(shown.host) { !draft.isSaving }
            #expect(try await stored(eight, shown)?.content == (end == "fails" ? nil : "Typed"))
        }
    }

    /// The page takes typing while the note is saved in My Notes. The words are there too, whenever it gives them.
    @Test(arguments: ["the tab closes", "the reader saves"])
    func typingDuringARecoveryIsKept(as then: String) async throws {
        let tabs = Tabs(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown), web = SlowPage()
            defer { web.coordinator = nil }
            let draft = saysInStudy(shown, study.id)
            draft.load(nil)
            draft.current.title = "Title"
            draft.current.content = "Typed"
            show(draft, on: web)
            let old = draft.editorContent(for: draft.editorID)
            try await study.delete()
            holdNow(shown.model.library, until: saving)
            if then == "the tab closes" {
                tabs.pressCommandW()
                for reply in web.answers { reply("Typed") }
                web.answers = []
            } else {
                draft.submit(studyPane: shown.pane, model: shown.model)
            }
            try await wait(shown.host) { draft.isSaving }
            web.holds = "Typed on"
            saving.signal()
            if then == "the tab closes" {
                try await wait(shown.host) { !tabs.closed.isEmpty || !tabs.kept.isEmpty }
                #expect(tabs.closed == [tabs.ids[0]])
            } else {
                try await wait(shown.host) { !draft.isSaving }
                #expect(!draft.hasUnsavedEdits)
                // As its last page is taken down.
                old.wrappedValue = "Typed"
                #expect(!draft.hasUnsavedEdits)
                web.coordinator?.userContentController(
                    WKUserContentController(), didReceive: PageReport(["type": "contentChanged", "markdown": "Typed on"]))
                #expect(draft.hasUnsavedEdits && !draft.changedElsewhere && draft.current.title == "Title")
                #expect(try await close(.tab, tabs, shown))
            }
            let saved = try await stored(eight, shown)
            #expect(saved?.content == "Typed on" && saved?.title == "Title")
        } }
    }

    private func show(_ draft: PersonalNoteDraft, on web: SlowPage) {
        let page = TipTapEditorCoordinator(mediaScopeID: "note"), text = draft.editorContent(for: draft.editorID)
        page.reads = reads
        web.loaded = draft.current.content
        page.webView = web
        page.currentText = { text.wrappedValue }
        page.onContentChanged = { text.wrappedValue = $0 }
        page.setContent(web.loaded)
        page.becomeReady()
        draft.pageOpened(page)
        web.coordinator = page
    }

    enum Going: CaseIterable { case tab, window, lamp }

    /// Word of a picture that couldn't be copied goes with the words to My Notes.
    @Test(arguments: Going.allCases) func aRecoveredNoteStillSaysWhatFailed(_ going: Going) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), picture = "The picture could not be copied."
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            let draft = try await leave("From Study", on: eight, in: shown.pane, shown.model, module: study.id)
            draft.fail(picture)
            try await study.delete()
            if going == .lamp {
                #expect(await !quitting.notes(tabs).save())
                #expect(quitting.asked == [["1 John 4:8"]])
            } else {
                #expect(try await !close(going == .tab ? .tab : .window, tabs, shown))
                #expect(tabs.kept == [NoteDraftKey(eight, mine)])
            }
            #expect(try await stored(eight, shown)?.content == "From Study")
            #expect(shown.pane.noteDraft(on: eight, in: mine)?.errorMessage
                == "Study was deleted, so this note was saved in My Notes. " + picture)
            #expect(shown.pane.noteDraft(on: eight, in: study.id) == nil)
        } }
    }

    /// Each tab's words for a module that has gone. The second would take the first's place in My Notes.
    @Test func aRecoveryLeavesAnotherTabsWords() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = .keepMine
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            try await leave("One", on: eight, in: shown.pane, shown.model, module: study.id)
            let two = try await leave("Two", on: eight, in: other, shown.model, module: study.id)
            let same = try await leave("The same", on: seven, in: other, shown.model, module: study.id)
            try await leave("The same", on: seven, in: shown.pane, shown.model, module: study.id)
            try await study.delete()
            // Going together, neither is saved.
            quitting.answer = .cancel
            #expect(await !quitting.notes(tabs).save())
            #expect(quitting.asked == [["1 John 4:8 in Study", "1 John 4:8 in Study"]])
            #expect(try await stored(eight, shown) == nil && !same.hasUnsavedEdits)
            #expect(try await stored(seven, shown)?.content == "Body 7\n\n---\n\nThe same")

            #expect(try await close(.tab, tabs, shown))
            #expect(try await stored(eight, shown)?.content == "One")
            quitting.answer = .keepOther
            tabs.pool.currentStudyPane.closeNotes(in: two.target.editors, model: shown.model)
            #expect(await quitting.notes(tabs).save())
            #expect(two.changedElsewhere && quitting.asked.last == ["1 John 4:8 in Study"])
            #expect(try await stored(eight, shown)?.content == "One")
            quitting.answer = .keepMine
            #expect(await quitting.notes(tabs).save())
            #expect(try await stored(eight, shown)?.content == "Two")
        } }
    }

    /// Sync kept the newest version of a deleted module's note in My Notes. A
    /// draft begun from an older one goes under it, and nobody is asked.
    @Test(arguments: [true, false], ["as it was", "changed", "changed, and the draft told"])
    func aRecoveryKeepsAVersionItsDraftNeverHeld(isChosen: Bool, theNote: String) async throws {
        let tabs = Tabs(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown), elsewhere = LampLibrary(rootURL: shown.model.library.rootURL)
            try await elsewhere.setPersonalVerseNote(reference: eight, moduleID: study.id, content: "Held")
            let draft = try await leave("Mine", on: eight, in: shown.pane, shown.model, module: study.id)
            if theNote != "as it was" {
                try await elsewhere.setPersonalVerseNote(reference: eight, moduleID: study.id, content: "Newer")
            }
            if theNote == "changed, and the draft told" {
                draft.take(try await stored(eight, shown, module: study.id), readAfter: draft.finishedWrites)
                try #require(draft.changedElsewhere)
            }
            try #require(try await elsewhere.removeEditableModuleDeletedElsewhere(
                id: study.id, kind: .notes, ifUnchangedSince: nil))
            try #require(try await stored(eight, shown)?.content == (theNote == "as it was" ? "Held" : "Newer"))
            if isChosen {
                await draft.submit(studyPane: shown.pane, model: shown.model).value
            } else {
                #expect(try await close(.tab, tabs, shown) && tabs.kept.isEmpty)
            }
            // A reader told that Save replaces the newer one has chosen that.
            let isReplaced = theNote == "as it was" || isChosen && theNote == "changed, and the draft told"
            #expect(try await stored(eight, shown)?.content == (isReplaced ? "Mine" : "Newer\n\n---\n\nMine"))
            #expect(!draft.hasUnsavedEdits && draft.errorMessage == nil)
            if isChosen {
                #expect(shown.pane.noteNotice?.contains("It was added under the existing note.") == !isReplaced)
            }
        } }
    }

    /// Another tab's words, rescued while ⌘S reads the page, are ones the
    /// reader hadn't seen as they pressed it. They are kept.
    @Test func aSaveKeepsARescueMadeAsItReadsItsPage() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let first = try await leave("Theirs", on: eight, in: other, shown.model, module: study.id)
            let draft = try await leave("Mine", on: eight, in: shown.pane, shown.model, module: study.id)
            try await study.delete()
            var answer: (() -> Void)?
            let saving = draft.save(reading: { answer = $0 }, studyPane: shown.pane, model: shown.model)
            try await wait(shown.host) { answer != nil }
            await first.submit(studyPane: other, model: shown.model).value
            answer?()
            await saving.value
            #expect(try await stored(eight, shown)?.content == "Theirs\n\n---\n\nMine")
        } }
    }

    /// A page can bring more of a note already moved to My Notes while what
    /// was begun since is being saved. The save is then of both, and replaces
    /// the draft's own rescue.
    @Test func wordsAMovedPageGivesDuringASaveReplaceItsRescue() async throws {
        let tabs = Tabs(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            let draft = try await leave("First", on: eight, in: shown.pane, shown.model, module: study.id)
            let page = draft.editorContent(for: draft.editorID)
            try await study.delete()
            await draft.submit(studyPane: shown.pane, model: shown.model).value
            try #require(try await stored(eight, shown)?.content == "First")
            try #require(draft.current.content.isEmpty)
            draft.current.content = "Begun since"
            var answer: (() -> Void)?
            let saving = draft.save(reading: { answer = $0 }, studyPane: shown.pane, model: shown.model)
            try await wait(shown.host) { answer != nil }
            page.wrappedValue = "First, and more"
            answer?()
            await saving.value
            #expect(try await stored(eight, shown)?.content == "Begun since\n\nFirst, and more")
        } }
    }

    /// Save, chosen with nothing reported, is followed by a deletion before
    /// the page answers. What the page then holds isn't saved, whether the
    /// deletion failed, and says so, or a new note has been begun since.
    @Test(arguments: [true, false])
    func aDeletionEndsTheSaveChosenBeforeIt(fails: Bool) async throws {
        try await withPane { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown), press = press(draft, shown), editor = draft.editorID
            try await wait(shown.host) { press.isOnScreen }
            var answer: (() -> Void)?
            press { answer = $0 }
            let answers = try #require(answer)
            if fails {
                run("CREATE TRIGGER kept BEFORE DELETE ON personal_notes BEGIN SELECT RAISE(ABORT, 'It is kept.'); END", shown)
            }
            let deletion = NoteDeletion(reference: six, target: draft.target, draft: draft)
            await (try #require(deletion.confirm(in: shown.model))).value
            if fails { run("DROP TRIGGER kept", shown) }
            #expect((draft.editorID == editor) == fails)
            let error = draft.errorMessage
            #expect((error != nil) == fails)
            draft.current.content = "Begun since"
            try await wait(shown.host) { press.isOnScreen }
            answers()
            #expect(!draft.isSaving)
            for _ in 0..<20 { await turn() }
            #expect(draft.errorMessage == error)
            #expect(try await stored(six, shown)?.content == (fails ? "Body 6" : nil))
            // Chosen again, it is saved.
            press(reading: nil)
            #expect(draft.isSaving)
            try await wait(shown.host) { !draft.isSaving }
            #expect(try await stored(six, shown)?.content == "Begun since")
        }
    }

    /// Words recovered before are written again where My Notes has lost them since.
    @Test(arguments: ["there", "deleted", "changed"])
    func aRecoveryIsLookedForInMyNotes(now: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown), elsewhere = LampLibrary(rootURL: shown.model.library.rootURL)
            let other = quitting.other.currentStudyPane
            let first = try await leave("Mine", on: eight, in: other, shown.model, module: study.id)
            let draft = saysInStudy(shown, study.id)
            draft.load(nil)
            try await study.delete()
            await first.submit(studyPane: other, model: shown.model).value
            let recovered = try #require(try await stored(eight, shown))
            if now == "deleted" { try await elsewhere.deleteVerseNote(id: recovered.id) }
            if now == "changed" { try await elsewhere.setPersonalVerseNote(reference: eight, content: "Later") }
            let before = try await stored(eight, shown)
            draft.current.content = "Mine"
            await draft.submit(studyPane: shown.pane, model: shown.model, unasked: true).value
            let after = try await stored(eight, shown)
            #expect(after?.content == (now == "changed" ? "Later\n\n---\n\nMine" : "Mine"))
            #expect((after == before) == (now == "there") && !draft.hasUnsavedEdits)
        } }
    }

    /// The database keeps text only up to a NUL.
    @Test(arguments: [true, false], ["Title", "Ti\0tle"])
    func aRecoveryThatWouldBeCutShortKeepsItsDraft(isChosen: Bool, title: String) async throws {
        let tabs = Tabs(self), text = title == "Title" ? "Be\0fore" : "Before"
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            let draft = try await leave(text, on: eight, in: shown.pane, shown.model, module: study.id)
            draft.current.title = title
            try await study.delete()
            if isChosen {
                await draft.submit(studyPane: shown.pane, model: shown.model).value
            } else {
                #expect(try await !close(.tab, tabs, shown))
            }
            #expect(try await stored(eight, shown) == nil)
            #expect(draft.hasUnsavedEdits && draft.current.content == text && draft.current.title == title)
            #expect(draft.errorMessage?.contains("NUL") == true)
            #expect(shown.pane.noteDraft(on: eight, in: study.id) === draft)
        } }
    }

    /// Any save is told to the other tabs, so that none replaces it, or shows the old note, unawares.
    @Test func aSaveIsToldToTheOtherTabs() async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let saved = try await leave("Saved", on: six, in: shown.pane, shown.model)
            let clean = other.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            clean.load(try await stored(six, shown))
            // Read before the save and answered after it.
            let older = try await stored(six, shown), writes = clean.finishedWrites
            await saved.submit(studyPane: shown.pane, model: shown.model).value
            clean.take(older, readAfter: writes)
            #expect(clean.current.content == "Saved" && !clean.hasUnsavedEdits)

            let recovered = try await leave("One", on: eight, in: shown.pane, shown.model, module: study.id)
            let two = try await leave("Two", on: eight, in: other, shown.model, module: study.id)
            let unsaved = try await leave("Mine", on: eight, in: other, shown.model)
            try await study.delete()
            await recovered.submit(studyPane: shown.pane, model: shown.model).value
            #expect(two.changedElsewhere && two.current.content == "Two")
            #expect(unsaved.changedElsewhere && unsaved.current.content == "Mine" && unsaved.saved.content == "One")
        }
    }

    /// My Notes' own unsaved words are saved first, and the other module's are added under them.
    @Test(arguments: Places.allCases) func aRecoveryGoesUnderMyNotesUnsavedWords(_ places: Places) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            // The front window's are asked for first.
            let front = places == .tabs ? shown.pane : quitting.other.currentStudyPane
            try await leave("From Study", on: six, in: shown.pane, shown.model, module: study.id)
            try await leave("In My Notes", on: six, in: front, shown.model)
            try await study.delete()
            #expect(await quitting.notes(tabs).save() && quitting.asked.isEmpty)
            #expect(try await stored(six, shown)?.content == "In My Notes\n\n---\n\nFrom Study")
        } }
    }

    /// It waits for My Notes' page too.
    @Test func aRecoveryWaitsForMyNotesPage() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            let recovered = try await leave("From Study", on: eight, in: quitting.other.currentStudyPane, shown.model, module: study.id)
            let (_, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            try await study.delete()
            var quits: Bool?
            Task { quits = await quitting.notes(tabs).save() }
            try await wait(shown.host) { !web.answers.isEmpty }
            for _ in 0..<5 { await turn() }
            #expect(!recovered.isSaving && recovered.hasUnsavedEdits && quits == nil)
            web.holds = "In My Notes"
            for reply in web.answers { reply(web.holds) }
            web.answers = []
            try await wait(shown.host) { quits != nil }
            #expect(quits == true && quitting.asked.isEmpty)
            #expect(try await stored(eight, shown)?.content == "In My Notes\n\n---\n\nFrom Study")
        } }
    }

    /// Where My Notes' own words can't be saved, the other version holds the recovered ones, and no button replaces them.
    @Test func quittingNeverReplacesRecoveredWords() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            try await leave("From Study", on: six, in: shown.pane, shown.model, module: study.id)
            let draft = try await leave("Mine", on: six, in: shown.pane, shown.model)
            try await writeElsewhere("Theirs", on: six, shown)
            try await study.delete()
            #expect(await !quitting.notes(tabs).save())
            #expect(quitting.asked == [["1 John 4:6"]] && draft.changedElsewhere && draft.current.content == "Mine")
            #expect(try await stored(six, shown)?.content == "Theirs\n\n---\n\nFrom Study")
            let alert = try #require(quitting.alerts.first)
            #expect(alert.informativeText
                == "Your note on 1 John 4:6 was changed elsewhere. If you quit without saving, you’ll lose your words.")
            #expect(alert.buttons.map(\.title) == ["Show Note", "Quit Without Saving"])
            #expect(quitting.answers(to: .alertFirstButtonReturn) == [.cancel])
        } }
    }

    /// The words don't wait for a picture that takes too long, and the picture isn't forgotten.
    @Test(arguments: Going.allCases, [false, true])
    func aPictureThatTakesTooLongIsSaid(_ going: Going, inADeletedModule isDeleted: Bool) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        try await withPane(tabs: tabs) { shown in
            let study = try await deletedStudy(shown)
            let module = isDeleted ? study.id : mine
            let draft = try await leave("Typed", on: eight, in: shown.pane, shown.model, module: module)
            draft.isAttaching = true
            if isDeleted { try await study.delete() }
            var quits: Bool?
            try await holdingWaits { end in
                switch going {
                case .tab: tabs.pressCommandWNow()
                case .window: tabs.closeWindowNow()
                case .lamp: Task { quits = await quitting.notes(tabs).save() }
                }
                for _ in 0..<5 { await turn() }
                #expect(quits == nil && tabs.kept.isEmpty && tabs.closed.isEmpty && !draft.isSaving)
                end()
                try await wait(shown.host) { quits != nil || !tabs.kept.isEmpty || tabs.closed.count + tabs.windowsClosed > 0 }
            }
            #expect(tabs.closed.isEmpty && tabs.windowsClosed == 0 && quits != true)
            #expect(try await stored(eight, shown)?.content == "Typed")
            if going == .lamp {
                let alert = try #require(quitting.alerts.first), name = isDeleted ? "1 John 4:8 in Study" : "1 John 4:8"
                #expect(alert.messageText == "A picture is still being copied into your note on \(name).")
                #expect(alert.informativeText == "If you quit now, the note won’t have it.")
                #expect(alert.buttons.map(\.title) == ["Show Note", "Quit Anyway"])
            } else {
                #expect(tabs.kept == [draft.key])
            }
            // It arrives, and is saved with the words it was put in.
            draft.current.content = "Typed\n\n![Dawn](media/dawn)"
            draft.isAttaching = false
            // Its editor may have come on screen, and gives its page the text on the next update.
            try await wait(shown.host) { page(in: shown.host).map { $0.lastKnownMarkdown == draft.current.content } ?? true }
            #expect(try await close(.tab, tabs, shown))
            #expect(try await stored(eight, shown)?.content == "Typed\n\n![Dawn](media/dawn)")
        }
    }

    /// A failure nobody has seen isn't lost with Lamp, though nothing is unsaved.
    @Test func quittingSaysAnOlderFailureNobodySaw() async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = .keepOther
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let draft = shown.pane.openNoteDraft(on: six, in: NoteTarget(mine, in: shown.model))
            draft.load(try await stored(six, shown))
            draft.fail("The picture could not be copied.")
            shown.pane.closeNoteDraft(draft)
            #expect(quitting.notes(tabs).areNeeded)
            #expect(await quitting.notes(tabs).save())
            #expect(quitting.asked == [["1 John 4:6"]])
        } }
    }

    // MARK: What changes during a wait

    private func say(_ report: [String: Any], in web: SlowPage) {
        web.coordinator?.userContentController(WKUserContentController(), didReceive: PageReport(report))
    }

    func answer(_ web: SlowPage, _ text: String?) {
        let answers = web.answers
        web.answers = []
        for answer in answers { answer(text) }
    }

    /// The page with the caret has answered, and takes more while another page has still to answer.
    @Test(arguments: [NotesClosing.Exit.closing, .quitting], ["it had the caret", "it is given the caret", "the caret moves on"])
    func thePageBeingTypedInIsReadLast(_ exit: NotesClosing.Exit, _ how: String) async throws {
        try await withPane { shown in
            let (_, typed) = openSlowPage(on: eight, shown, isNew: true)
            let (_, slow) = openSlowPage(on: eight + 1, shown, isNew: true)
            defer { (typed.coordinator, slow.coordinator) = (nil, nil) }
            let caret: [String: Any] = ["type": "focusChanged", "focused": true]
            var lost: [NoteDraftKey]?
            try await holdingWaits { _ in
                if how != "it is given the caret" { say(caret, in: typed) }
                NotesClosing.save([(shown.pane, nil)], for: exit, model: shown.model) { lost = $0.map(\.draft.key) }
                answer(typed, "")
                for _ in 0..<3 { await turn() }
                #expect(lost == nil && typed.answers.isEmpty)
                if how == "it is given the caret" { say(caret, in: typed) }
                if how == "the caret moves on" { say(caret, in: slow) }
                answer(slow, "")
                try await wait(shown.host) { lost != nil || !typed.answers.isEmpty }
                #expect(lost == nil)
                if how == "the caret moves on" {
                    #expect(slow.answers.count == 1)
                    answer(slow, "")
                    for _ in 0..<3 { await turn() }
                }
                answer(typed, "Typed on")
                if how == "the caret moves on" {
                    try await wait(shown.host) { lost != nil || !slow.answers.isEmpty }
                    answer(slow, "And here")
                }
                // Read again after what it gave was saved.
                (typed.holds, slow.holds) = ("Typed on", how == "the caret moves on" ? "And here" : "")
                answer(typed, typed.holds)
                answer(slow, slow.holds)
                try await wait(shown.host) { lost != nil }
            }
            #expect(lost == [])
            #expect(try await stored(eight, shown)?.content == "Typed on")
            #expect(try await stored(eight + 1, shown)?.content == (how == "the caret moves on" ? "And here" : nil))
        }
    }

    /// Lets go of a slow page as its editor would, asking it for its last words.
    func letGo(_ web: SlowPage, of draft: PersonalNoteDraft, _ shown: Shown) throws {
        let coordinator = try #require(web.coordinator)
        let page = TipTapEditorPage(webView: web, key: .init(libraryRootURL: shown.model.library.rootURL, compact: true))
        page.becameReady()
        coordinator.attach(page)
        coordinator.documentKey = draft.pageKey
        shown.pane.closeNoteDraft(draft)
        coordinator.detach()
        #expect(web.answers.count == 1 && reads.isOwed(draft.pageKey))
    }

    /// Another tab saves the note after its page is let go of and before the page has given its last words.
    @Test(arguments: ["nothing typed", "typed", "typed, and saved there twice", "typed, and recovered there"])
    func anotherTabsSaveWaitsForThePageLetGo(_ then: String) async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let isRecovery = then.contains("recovered"), isTyped = then != "nothing typed"
            let saved = try await leave("Saved", on: eight, in: other, shown.model, module: isRecovery ? study.id : nil)
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            try await holdingWaits { _ in
                try letGo(web, of: draft, shown)
                if isRecovery { try await study.delete() }
                await saved.submit(studyPane: other, model: shown.model).value
                for _ in 0..<5 { await turn() }
                #expect(draft.current.content == "As loaded" && draft.saved.content == "As loaded")
                if then.contains("twice") {
                    saved.current.content = "Later"
                    await saved.submit(studyPane: other, model: shown.model).value
                }
                answer(web, isTyped ? "Typed" : "As loaded")
                try await wait(shown.host) { draft.saved.content != "As loaded" }
            }
            #expect(draft.saved.content == (then.contains("twice") ? "Later" : "Saved"))
            #expect(draft.current.content == (isTyped ? "Typed" : "Saved"))
            #expect(draft.hasUnsavedEdits == isTyped && draft.changedElsewhere == isTyped)
            #expect(draft.otherHoldsRecovery == isRecovery)
        }
    }

    /// The page gives its words only once it is handed the recovered note, which Quit then never offers to replace.
    @Test(arguments: [true, false]) func aPageTypedInKeepsWordOfARecovery(isTyped: Bool) async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let recovered = try await leave("One", on: eight, in: other, shown.model, module: study.id)
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            try await study.delete()
            if isTyped { web.typedSince = "Typed" }
            try await holdingWaits { _ in
                await recovered.submit(studyPane: other, model: shown.model).value
                try await wait(shown.host) { web.answers.count == 1 }
                answer(web, "As loaded")
                try await wait(shown.host) { draft.saved.content == "One" }
                for _ in 0..<3 { await turn() }
            }
            #expect(draft.current.content == (isTyped ? "Typed" : "One"))
            #expect(draft.changedElsewhere == isTyped && draft.otherHoldsRecovery == isTyped)
            web.answers = []
        }
    }

    /// The same words are recovered again, over a note that already shows them. What is typed after that
    /// was begun from them, so a save of it that fails can be tried again.
    @Test(arguments: [true, false]) func aNoteThatAlreadyShowsTheRecoveredWordsIsItsOwn(isOnAPage: Bool) async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane, web = SlowPage()
            defer { web.coordinator = nil }
            let recovered = other.openNoteDraft(on: eight, in: NoteTarget(study.id, in: shown.model))
            recovered.load(nil)
            try await study.delete()
            recovered.current.content = "One"
            await recovered.submit(studyPane: other, model: shown.model).value

            let draft = shown.pane.openNoteDraft(on: eight, in: NoteTarget(mine, in: shown.model))
            draft.load(try await stored(eight, shown))
            #expect(draft.current.content == "One")
            if isOnAPage { show(draft, on: web) }
            try await holdingWaits { _ in
                let writes = draft.finishedWrites
                recovered.current.content = "One"
                await recovered.submit(studyPane: other, model: shown.model).value
                #expect(draft.finishedWrites == writes + 1 && !draft.hasUnsavedEdits)
                if isOnAPage {
                    // Until its page has said that nothing was typed.
                    #expect(draft.otherHoldsRecovery)
                    try await wait(shown.host) { web.answers.count == 1 }
                    answer(web, "One")
                    for _ in 0..<5 { await turn() }
                }
            }
            draft.current.content = "One and more"
            draft.fail("The disk is full.", toSave: true)
            #expect(!draft.otherHoldsRecovery)
            let alert = NotesAtQuit.alert(about: [.init(window: NSWindow(), tab: UUID(), draft: draft)])
            #expect(alert.buttons.map(\.title) == ["Try Again", "Quit Without Saving", "Cancel"])
        }
    }

    /// A read from before another tab's save ends after it. It is refused, and mustn't take that save's place.
    @Test func anOlderReadDoesNotHideAnotherTabsSave() async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let saved = try await leave("Saved", on: eight, in: quitting.other.currentStudyPane, shown.model)
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            let page = try #require(web.coordinator), writes = draft.finishedWrites
            try await holdingWaits { _ in
                await saved.submit(studyPane: quitting.other.currentStudyPane, model: shown.model).value
                try await wait(shown.host) { web.answers.count == 1 }
                Task { await draft.take(LampVerseNote(reference: eight, content: "Older"), readAfter: writes, into: page) }
                try await wait(shown.host) { web.answers.count == 2 }
                answer(web, "As loaded")
                for _ in 0..<5 { await turn() }
            }
            #expect(draft.current.content == "Saved" && !draft.hasUnsavedEdits)
            web.answers = []
        }
    }

    /// Its module is deleted while closing waits for nothing but its page, which can no longer say it has answered.
    @Test(arguments: [NotesClosing.Exit.closing, .quitting])
    func aDeletedModulesPageIsNotWaitedFor(_ exit: NotesClosing.Exit) async throws {
        try await withPane { shown in
            let study = try await deletedStudy(shown), web = SlowPage(), draft = saysInStudy(shown, study.id)
            defer { web.coordinator = nil }
            draft.load(nil)
            show(draft, on: web)
            var lost: [NoteDraftKey]?
            try await holdingWaits { _ in
                NotesClosing.save([(shown.pane, nil)], for: exit, model: shown.model) { lost = $0.map(\.draft.key) }
                for _ in 0..<3 { await turn() }
                #expect(lost == nil && web.answers.count == 1)
                shown.pane.closeNotes(in: draft.target.editors, model: shown.model)
                try await wait(shown.host) { lost != nil }
            }
            #expect(lost == [] && !shown.pane.isClosing)
            web.answers = []
        }
    }

    /// A page let go of can answer without its words, or with words that can't be taken.
    @Test(arguments: ["it answered", "it had the caret", "it never had the caret", "its note was deleted", "the note moved on"])
    func aPageLetGoThatCannotSayIsSaid(_ how: String) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown)
            defer { web.coordinator = nil }
            if how != "it never had the caret" { say(["type": "focusChanged", "focused": true], in: web) }
            try await holdingWaits { _ in
                try letGo(web, of: draft, shown)
                if how == "its note was deleted" { draft.clearAfterDeletion() }
                if how == "the note moved on" { draft.load(LampVerseNote(reference: eight, content: "Later")) }
                answer(web, ["it answered": "As loaded", "the note moved on": "Typed"][how])
                for _ in 0..<3 { await turn() }
                tabs.pressCommandWNow()
                try await wait(shown.host) { !tabs.kept.isEmpty || !tabs.closed.isEmpty }
            }
            let isSaid = how == "it had the caret" || how == "the note moved on"
            #expect(tabs.kept == (isSaid ? [draft.key] : []) && tabs.closed == (isSaid ? [] : [tabs.ids[0]]))
            #expect(draft.errorMessage
                == (isSaid ? "Lamp couldn’t read what was last typed in this note, so some of it may be missing." : nil))
        }
    }

    // MARK: Two drafts, two tabs and what was said

    /// The save given up on can still land, so nothing goes in beneath it. The same words are on their way with it.
    @Test(arguments: [NotesClosing.Exit.closing, .quitting], ["the same words", "other words", "a deleted module's"])
    func nothingIsSavedBeneathAStuckSave(_ exit: NotesClosing.Exit, _ how: String) async throws {
        let quitting = Quitting(self), saving = DispatchSemaphore(value: 0)
        defer { saving.signal() }
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let first = try await leave("First", on: eight, in: shown.pane, shown.model)
            let second = try await leave(how == "the same words" ? "First" : "Second", on: eight, in: other, shown.model,
                                         module: how == "a deleted module's" ? study.id : nil)
            if how == "a deleted module's" { try await study.delete() }
            holdNow(shown.model.library, until: saving)
            first.submit(studyPane: shown.pane, model: shown.model)
            var lost: [PersonalNoteDraft]?
            try await holdingWaits { end in
                NotesClosing.save([(shown.pane, nil), (other, nil)], for: exit, model: shown.model) { lost = $0.map(\.draft) }
                for _ in 0..<3 { await turn() }
                #expect(lost == nil)
                end()
                try await wait(shown.host) { lost != nil }
            }
            #expect(first.isSaving && !second.isSaving && second.hasUnsavedEdits)
            let isLost = exit == .closing || how != "the same words"
            #expect(lost?.map(ObjectIdentifier.init) == ((exit == .closing ? [first] : []) + (isLost ? [second] : [])).map(ObjectIdentifier.init))
            if exit == .quitting, isLost {
                let alert = NotesAtQuit.alert(about: [.init(window: NSWindow(), tab: UUID(), draft: second)])
                #expect(alert.messageText == "Lamp couldn’t save your note on 1 John 4:8\(how == "other words" ? "" : " in Study").")
                #expect(alert.informativeText == "If you quit without saving, you’ll lose your words.")
                #expect(alert.buttons.map(\.title) == ["Try Again", "Quit Without Saving", "Cancel"])
            }
            saving.signal()
            try await wait(shown.host) { !first.isSaving }
            #expect(try await stored(eight, shown)?.content == "First")
            #expect(second.hasUnsavedEdits == (how != "the same words"))
        }
    }

    /// Lamp goes as soon as the notes are settled, so what was opened or typed while they were is settled with them.
    @Test(arguments: ["a tab", "a window", "a page read already"])
    func whatIsOpenedAsLampQuitsIsSaved(_ place: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self), app = LampAppDelegate()
        try await withPane(tabs: tabs) { shown in
            let (_, slow) = openSlowPage(on: eight, shown), late = SlowPage()
            defer { (slow.coordinator, late.coordinator) = (nil, nil) }
            @MainActor func openLate(in pane: StudyPaneState) {
                let draft = pane.openNoteDraft(on: far, in: NoteTarget(mine, in: shown.model))
                draft.load(nil)
                show(draft, on: late)
            }
            if place == "a page read already" { openLate(in: shown.pane) }
            var quits = 0, replies: [Bool] = []
            try await holdingWaits { _ in
                #expect(app.saveNotes(quitting.notes(tabs)) { quits += 1; return .terminateNow } reply: { replies.append($0) }
                    == .terminateLater)
                try await wait(shown.host) { !slow.answers.isEmpty }
                switch place {
                case "a tab":
                    _ = tabs.pool.show(tabs.ids[1])
                    openLate(in: tabs.pool.currentStudyPane)
                case "a window":
                    quitting.opened = [(NSWindow(), tabPool())]
                    openLate(in: quitting.opened[0].tabs.currentStudyPane)
                    // One that can't be saved is asked about there.
                    let pane = quitting.opened[0].tabs.currentStudyPane
                    try await leave("Mine", on: six, in: pane, shown.model)
                    try await writeElsewhere("Theirs", on: six, shown)
                default:
                    answer(late, "")
                    for isFocused in [true, false] { say(["type": "focusChanged", "focused": isFocused], in: late) }
                }
                late.holds = "Typed late"
                slow.holds = "As loaded"
                answer(slow, "As loaded")
                try await wait(shown.host) { !replies.isEmpty }
            }
            #expect(try await stored(far, shown)?.content == "Typed late")
            let isAsked = place == "a window"
            #expect(replies == [!isAsked] && quits == (isAsked ? 0 : 1) && quitting.asked == (isAsked ? [["1 John 4:6"]] : []))
            #expect(quitting.shown.first?.window === quitting.opened.first?.window)
        }
    }

    /// The words come under a note that is on screen, which takes in the stored one and still says what they lost.
    @Test(arguments: Route.allCases)
    func aNoteOnScreenSaysPicturesCouldNotBeKept(_ route: Route) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            shown.pane.showVerseNotes(in: shown.model)
            let draft = try await open(six, shown)
            // Unsaved, or its verse would show the other module's note.
            draft.current.title = "Mine"
            try await leaveLosingPictures(on: six, shown)
            try await wait(shown.host) { draft.isOnAPage && !draft.isLoading }
            #expect(try await !close(route, tabs, shown))
            #expect(tabs.kept == [draft.key])
            for _ in 0..<20 {
                await turn()
                shown.host.layoutSubtreeIfNeeded()
            }
            #expect(draft.current.content == "Body 6\n\n---\n\nSee Dawn.")
            #expect(draft.errorMessage == "Study was deleted, so this note was saved in My Notes. It was added under the "
                + "existing note. Its pictures could not be kept.")
            #expect(try await close(route, tabs, shown))
        }
    }

    /// The page of the note they were added to is given the stored one before it is read again, and that isn't taken
    /// for a page that couldn't be read.
    @Test func aRecoveryIsTakenInBeforeThePageIsReadAgain() async throws {
        try await withPane { shown in
            let (draft, web) = openSlowPage(on: eight, shown, isNew: true)
            defer { web.coordinator = nil }
            try await leaveLosingPictures(shown)
            (web.takesText, web.loaded) = (true, "See Dawn.")
            var lost: [PersonalNoteDraft]?
            try await holdingWaits { _ in
                NotesClosing.save([(shown.pane, nil)], for: .closing, model: shown.model) { lost = $0.map(\.draft) }
                answer(web, "")
                try await wait(shown.host) { !web.answers.isEmpty }
                for _ in 0..<5 { await turn() }
                #expect(web.answers.count == 1 && lost == nil)
                answer(web, "")
                try await wait(shown.host) { !web.answers.isEmpty }
                #expect(draft.current.content == "See Dawn.")
                web.holds = "See Dawn."
                answer(web, "See Dawn.")
                try await wait(shown.host) { lost != nil }
            }
            #expect(lost?.count == 1 && lost?.first === draft && draft.errorMessage == lostPictures)
        }
    }

    /// Another page of the same note, or one with nothing loaded, says nothing of the words that weren't read.
    @Test(arguments: ["itself", "another page", "nothing loaded"])
    func wordOfAnUnreadPageStaysUntilItIsRead(_ then: String) async throws {
        let tabs = Tabs(self)
        try await withPane(tabs: tabs) { shown in
            let (draft, web) = openSlowPage(on: eight, shown), other = SlowPage()
            defer { (web.coordinator, other.coordinator) = (nil, nil) }
            draft.failToRead()
            let said = try #require(draft.errorMessage)
            (web.holds, other.holds) = ("As loaded", "As loaded")
            if then == "another page" { show(draft, on: other) }
            if then == "nothing loaded" { web.coordinator?.webView = nil }
            draft.readPage()
            #expect(!draft.owesWords && !draft.isUnread)
            #expect(draft.errorMessage == (then == "itself" ? nil : said))
            // Told once, it doesn't go on holding the tab up.
            draft.errorMessage = nil
            #expect(try await close(.tab, tabs, shown))
        }
    }

    /// The recovered words are in the other version, whatever the draft was doing when it was told.
    @Test func aDraftKnowsOfARecoveryAsItIsSaved() async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let recovered = try await leave("One", on: eight, in: other, shown.model, module: study.id)
            let draft = try await leave("Mine", on: eight, in: shown.pane, shown.model)
            try await study.delete()
            draft.isSaving = true
            await recovered.submit(studyPane: other, model: shown.model).value
            draft.isSaving = false
            #expect(draft.otherHoldsRecovery && !draft.changedElsewhere)
            await draft.submit(studyPane: shown.pane, model: shown.model, unasked: true).value
            #expect(draft.otherHoldsRecovery && draft.changedElsewhere && draft.current.content == "Mine")
            // Stored with those very words since, it holds nothing the draft doesn't.
            draft.take(LampVerseNote(reference: eight, content: "Mine", verseReferences: [eight]), readAfter: draft.finishedWrites)
            #expect(!draft.otherHoldsRecovery && !draft.changedElsewhere)

            // Told of one that comes after its own save, before that save ends.
            let after = try await leave("Mine", on: eight + 1, in: shown.pane, shown.model)
            let save = after.submit(studyPane: shown.pane, model: shown.model, unasked: true)
            after.hear(of: LampVerseNote(reference: eight + 1, content: "Mine\n\n---\n\nOne"), holdsRecovery: true)
            await save.value
            #expect(!after.hasUnsavedEdits && after.otherHoldsRecovery)
            after.current.content = "Mine again"
            await after.submit(studyPane: shown.pane, model: shown.model).value
            #expect(!after.otherHoldsRecovery)
        }
    }

    /// The question said the picture was lost, and the answer was to save the words. Only something else stops Lamp then.
    @Test(arguments: ["nothing more", "another failure"])
    func whatTheQuestionSaidDoesNotStopQuitting(_ then: String) async throws {
        let tabs = Tabs(self), quitting = Quitting(self)
        quitting.answer = .keepMine
        try await waitingLong { try await withPane(tabs: tabs) { shown in
            let failed = try await leave("Typed", on: eight, in: shown.pane, shown.model)
            failed.fail("The picture could not be copied.")
            try await leave("Mine", on: six, in: shown.pane, shown.model)
            try await writeElsewhere("Theirs", on: six, shown)
            quitting.whileAsked = { if then == "another failure" { failed.fail("Nor could the next.") } }
            #expect(await quitting.notes(tabs).save() == (then == "nothing more"))
            #expect(quitting.asked == [["1 John 4:6", "1 John 4:8"]])
            #expect(quitting.shown.map(\.note) == (then == "nothing more" ? [] : [failed.key]))
            #expect(try await stored(six, shown)?.content == "Mine")
            #expect(try await stored(eight, shown)?.content == "Typed")
        } }
    }

    /// The second waits to know what came of the first: not told of words that were never stored,
    /// nor saved over ones that were.
    @Test(arguments: ["One", "Two"], [false, true])
    func ofTwoRecoveriesAtOnceTheSecondKnowsOfTheFirst(_ words: String, fails: Bool) async throws {
        let quitting = Quitting(self)
        try await withPane { shown in
            let study = try await deletedStudy(shown), other = quitting.other.currentStudyPane
            let one = try await leave("One", on: eight, in: shown.pane, shown.model, module: study.id)
            let two = try await leave(words, on: eight, in: other, shown.model, module: study.id)
            try await study.delete()
            if fails { refuseSaves(shown) }
            let saves = [one.submit(studyPane: shown.pane, model: shown.model, unasked: true),
                         two.submit(studyPane: other, model: shown.model, unasked: true)]
            for save in saves { await save.value }
            #expect(try await stored(eight, shown)?.content == (fails ? nil : "One"))
            #expect(one.hasUnsavedEdits == fails && (one.saveError != nil) == fails)
            #expect(two.hasUnsavedEdits == (fails || words == "Two") && (two.saveError != nil) == fails)
            #expect(two.changedElsewhere == (!fails && words == "Two"))
        }
    }
}
