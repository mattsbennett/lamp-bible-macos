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

    @Test func aWritingGoneKeepsOnlyTypingNothingElseHolds() {
        #expect(WritingGoneResponse.of(deletedHere: true, hasUnsavedEdits: true) == .close)
        #expect(WritingGoneResponse.of(deletedHere: true, hasUnsavedEdits: false) == .close)
        #expect(WritingGoneResponse.of(deletedHere: false, hasUnsavedEdits: true) == .keepEdits)
        #expect(WritingGoneResponse.of(deletedHere: false, hasUnsavedEdits: false) == .close)
    }
}
