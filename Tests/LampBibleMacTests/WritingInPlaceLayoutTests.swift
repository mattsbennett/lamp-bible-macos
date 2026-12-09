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
}
