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

    @Test func theEditorGivesWayRatherThanPushTheWindowPastTheScreen() {
        typealias Room = WritingPaneRoom
        #expect(Room.fitsList(paneWidth: 981, listWidth: 340))
        #expect(!Room.fitsList(paneWidth: 980, listWidth: 340))
        // Room to grow to the screen's edge: the editor keeps its width.
        #expect(Room.editorMinimumWidth(paneWidth: 765, listWidth: 340, windowGrowth: 300) == 640)
        // Less room: as wide as growing to the edge allows.
        #expect(Room.editorMinimumWidth(paneWidth: 765, listWidth: 340, windowGrowth: 100) == 524)
        // None, and a window already past the edge: the pane as it is.
        #expect(Room.editorMinimumWidth(paneWidth: 765, listWidth: 340, windowGrowth: -50) == 424)
        // Never below the narrowest.
        #expect(Room.editorMinimumWidth(paneWidth: 500, listWidth: 340, windowGrowth: 0) == 360)
        // The list folded: the whole pane.
        #expect(Room.editorMinimumWidth(paneWidth: 765, listWidth: 0, windowGrowth: 0) == 640)
    }
}
