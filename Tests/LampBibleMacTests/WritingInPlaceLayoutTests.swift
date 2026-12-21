import Testing
@testable import LampBibleMacSupport

/// Whether Writing shows its list, and what the list's one button does.
struct WritingInPlaceLayoutTests {
    @Test func theButtonIsTheSavedChoice() {
        var layout = WritingInPlaceLayout()
        var saved = true
        #expect(layout.showsList(saved: saved))
        layout.toggleList(saved: &saved)
        #expect(!saved, "hiding the list is remembered")
        #expect(!layout.showsList(saved: saved))
        layout.toggleList(saved: &saved)
        #expect(saved)
        #expect(layout.showsList(saved: saved))
    }

    @Test func theAssistantFoldsTheListAndTheButtonAsksItBack() {
        var layout = WritingInPlaceLayout()
        var saved = true
        layout.setAssistantOpen(true)
        #expect(!layout.showsList(saved: saved))
        layout.toggleList(saved: &saved)
        #expect(layout.showsList(saved: saved), "the button is never dead")
        layout.toggleList(saved: &saved)
        #expect(!layout.showsList(saved: saved))
        #expect(saved, "hiding it over the assistant leaves the saved choice")
        layout.toggleList(saved: &saved)
        layout.setAssistantOpen(false)
        layout.setAssistantOpen(true)
        #expect(!layout.showsList(saved: saved), "each opening folds it again")
        layout.setAssistantOpen(false)
        #expect(layout.showsList(saved: saved))
    }

    @Test func aListHiddenBeforeTheAssistantComesBackWhenAskedFor() {
        var layout = WritingInPlaceLayout()
        var saved = false
        layout.setAssistantOpen(true)
        #expect(!layout.showsList(saved: saved))
        layout.toggleList(saved: &saved)
        #expect(saved)
        #expect(layout.showsList(saved: saved))
        layout.setAssistantOpen(false)
        #expect(layout.showsList(saved: saved), "asked for, it stays when the assistant closes")
    }

    @Test func hidingItAgainOverTheAssistantPutsTheSavedChoiceBack() {
        var layout = WritingInPlaceLayout()
        var saved = false
        layout.setAssistantOpen(true)
        layout.toggleList(saved: &saved)
        layout.toggleList(saved: &saved)
        #expect(!layout.showsList(saved: saved))
        #expect(!saved, "Hide was the last thing asked")
        layout.setAssistantOpen(false)
        #expect(!layout.showsList(saved: saved))
    }

    @Test func aWindowWithNoRoomFoldsTheListAndTheButtonAsksItBack() {
        var layout = WritingInPlaceLayout()
        var saved = true
        layout.setHasRoomForList(false)
        #expect(!layout.showsList(saved: saved), "no room folds it")
        layout.toggleList(saved: &saved)
        #expect(layout.showsList(saved: saved), "the button is never dead")
        layout.setHasRoomForList(true)
        layout.setHasRoomForList(false)
        #expect(!layout.showsList(saved: saved), "each time the room runs out it folds again")
        layout.setHasRoomForList(true)
        #expect(layout.showsList(saved: saved), "room back, the saved choice holds")
    }

    @Test func theAssistantClosingLeavesTheListAskedBackOverNoRoom() {
        var layout = WritingInPlaceLayout()
        var saved = true
        layout.setHasRoomForList(false)
        layout.setAssistantOpen(true)
        layout.toggleList(saved: &saved)
        layout.setAssistantOpen(false)
        #expect(layout.showsList(saved: saved))
    }

    @Test func theListFitsWhereItLeavesAnEditorItsComfortableWidth() {
        #expect(WritingPaneRoom.fitsList(paneWidth: 881, listWidth: 240))
        #expect(!WritingPaneRoom.fitsList(paneWidth: 880, listWidth: 240))
    }

    /// A choice after the list has been still for the quiet period opens at
    /// once; one sooner waits that long, each from its own choosing.
    @Test func aChoiceOpensAtOnceOnlyOnceTheListHasBeenStill() {
        var settle = WritingChoiceSettle()
        let start = ContinuousClock.now
        let quiet = WritingChoiceSettle.quietPeriod
        #expect(settle.wait(choosingAt: start) == .zero)
        #expect(settle.wait(choosingAt: start + .milliseconds(40)) == quiet)
        #expect(settle.wait(choosingAt: start + .milliseconds(80)) == quiet)
        #expect(settle.wait(choosingAt: start + .milliseconds(80) + quiet) == .zero)
    }

    @Test func placeAndChoiceWaitForTheirOwnCommits() {
        var pane = WritingPaneOpening()
        let now = ContinuousClock.now
        let ground = pane.frame
        #expect(ground.stage == .ground)
        #expect(pane.committed(ground, at: now) == .list)
        #expect(pane.committed(ground, at: now) == nil)
        let list = pane.frame
        #expect(pane.committed(list, at: now) == .toolbar)
        #expect(pane.frame.stage == .toolbar)
        #expect(pane.committed(pane.frame, at: now) == .editor)
        pane.choose(at: now)
        #expect(pane.frame.stage == .highlight)
        #expect(pane.committed(pane.frame, at: now) == .editor)
        #expect(pane.committed(pane.frame, at: now) == nil)
    }

    @Test func onlyTheLatestHighlightMayMountAnEditor() {
        var pane = WritingPaneOpening()
        let now = ContinuousClock.now
        pane.choose(at: now)
        let first = pane.frame
        pane.choose(at: now + .seconds(1))
        let second = pane.frame
        #expect(pane.committed(first, at: now + .seconds(2)) == nil)
        #expect(pane.frame == second)
        pane.leave()
        #expect(pane.committed(second, at: now + .seconds(2)) == nil)
        #expect(pane.frame.stage == .ground)
    }

    @Test func commitsDoNotShortenTheQuietPeriod() {
        var pane = WritingPaneOpening()
        let now = ContinuousClock.now
        let quiet = WritingChoiceSettle.quietPeriod
        pane.choose(at: now)
        pane.choose(at: now + .milliseconds(40))
        let last = now + .milliseconds(80)
        pane.choose(at: last)
        let frame = pane.frame
        #expect(frame.earliestCommit == last + quiet)
        #expect(pane.committed(frame, at: last + quiet - .milliseconds(1)) == nil)
        #expect(pane.committed(frame, at: last + quiet) == .editor)
    }

    /// The writer's own writing opens in the editor, unless another
    /// window's editor has it (read, with the way there), or an editor is
    /// still saving it on its way out, or a Delete or an undo is weighing it
    /// (bare ground, until that ends); an installed one is read; nothing
    /// chosen, or what is open here already, leaves the pane be.
    @Test func aChosenWritingOpensEditsReadsOrWaits() {
        func choice(
            _ chosen: String? = "a", editable: Bool? = true, here: Bool = false,
            barred: Bool = false, elsewhere: Bool = false, held: Bool = false
        ) -> WritingPaneChoice {
            WritingPaneChoice.of(
                chosen: chosen, isEditable: editable, isOpenHere: here,
                isBarred: barred, isOpenElsewhere: elsewhere, isHeld: held
            )
        }
        #expect(choice() == .edit)
        #expect(choice(elsewhere: true, held: true) == .readOpenElsewhere)
        #expect(choice(held: true) == .wait)
        #expect(choice(barred: true) == .wait)
        #expect(choice(barred: true, elsewhere: true, held: true) == .wait)
        #expect(choice(editable: false) == .read)
        #expect(choice(editable: false, barred: true) == .read)
        // An installed row of the same id as the writing open here.
        #expect(choice(editable: false, here: true) == .read)
        #expect(choice(nil) == .nothing)
        #expect(choice(editable: nil) == .nothing)
        #expect(choice(here: true, held: true) == .nothing)
    }

    /// What an editor says of what is stored, once it has read its page
    /// and saved what it could.
    @Test func whatAnEditorSaysIsStored() {
        func of(
            dirty: Bool = false, saved: Bool = false, failure: String? = nil,
            waits: Bool = false, kept: Bool = false
        ) -> WritingStored {
            WritingStored.of(isDirty: dirty, savedHere: saved, failure: failure, newerCopyWaits: waits, keptAsCopy: kept)
        }
        #expect(of() == .stored)
        #expect(of(saved: true) == .stored)
        // Typed on after the save: what was on the page when asked is in.
        #expect(of(dirty: true, saved: true) == .stored)
        #expect(of(dirty: true, failure: "Full.") == .unsaved("Full."))
        // Emptied: nothing it could save.
        #expect(of(dirty: true) == .unsaved(nil))
        #expect(of(waits: true) == .newerCopy)
        #expect(of(dirty: true, waits: true) == .newerCopy)
        // Its own save met a newer copy: clean after, but not what was seen.
        #expect(of(saved: false, kept: true) == .newerCopy)
        for verdict in [WritingStored.unsaved(nil), .unsaved("x"), .newerCopy, .stillSaving] {
            #expect(verdict.refusal(title: "T", doing: "shared") != nil)
        }
        #expect(WritingStored.stored.refusal(title: "T", doing: "shared") == nil)
    }
}
