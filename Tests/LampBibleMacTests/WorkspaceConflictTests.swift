import Testing
@testable import LampBibleMac

/// A document holding a file's text as a conflict, once its words come to
/// match the file's (`WorkspaceConflictSettling`), and what the editor says
/// about one (`WorkspaceConflictWording`).
struct WorkspaceConflictTests {
    private let disk = "The first paragraph, as the file now holds it."
    private let mine = "The first paragraph, as I was writing it."

    /// Two versions stand: the conflict is kept.
    @Test func aConflictWithTwoVersionsStands() {
        #expect(WorkspaceConflictSettling.of(
            text: mine, externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// The words match, but the page may hold typing it has not reported.
    /// The conflict is what stops a save writing that typing over the file
    /// unasked, so it is not cleared on the words alone.
    @Test func matchingWordsAreNotSettledWhileThePageMayHoldTyping() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: disk, disk: disk, pageMayHoldTyping: true
        ) == .readPageFirst)
    }

    /// Read, the page brought nothing: there is nothing left to choose, and
    /// the conflict goes. Kept, the document is clean, so no save ever
    /// cleared it and the tab stayed marked.
    @Test func matchingWordsSettleOnceThePageIsRead() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .clear)
    }

    /// Read, the page brought typing: two versions again.
    @Test func typingThePageBroughtKeepsTheConflict() {
        #expect(WorkspaceConflictSettling.of(
            text: disk + " A sentence typed just now.", externalText: disk, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// A save found the file changed and held its text as a conflict; the
    /// file then went back to what the document saved. Nothing stands
    /// against the writer's words, which are still unsaved: the conflict
    /// goes, and they save as any edit does. Kept, it could not be answered,
    /// since neither answer acts on a version no longer in the file.
    @Test func aConflictWhoseFileWentBackToTheSavedTextGoes() {
        let saved = "The first paragraph."
        #expect(WorkspaceConflictSettling.of(
            text: mine, externalText: disk, disk: saved, pageMayHoldTyping: true
        ) == .clear)
    }

    /// No conflict, nothing to settle, whatever the words.
    @Test func noConflictIsLeftAlone() {
        #expect(WorkspaceConflictSettling.of(
            text: disk, externalText: nil, disk: disk, pageMayHoldTyping: false
        ) == .keep)
    }

    /// The other version is not always an assistant's, nor made outside
    /// Lamp: a sync pass brings the writer's own edit from another device
    /// the same way. So it is named by where it is.
    @Test func theWordingNamesNeitherAnAssistantNorOutsideLamp() {
        for removed in [false, true] {
            let wording = WorkspaceConflictWording.of(removed: removed)
            for text in [wording.message, wording.status, wording.useFile, wording.keepMine, wording.help] {
                #expect(!text.localizedCaseInsensitiveContains("agent"), "\(text)")
                #expect(!text.localizedCaseInsensitiveContains("assistant"), "\(text)")
                #expect(!text.localizedCaseInsensitiveContains("outside Lamp"), "\(text)")
            }
        }
    }

    /// A removal is answered by closing its tab or writing it back, not by a
    /// "version" there no longer is.
    @Test func aRemovalIsAnsweredByClosingOrKeeping() {
        let removed = WorkspaceConflictWording.of(removed: true)
        #expect(removed.useFile == "Close Tab")
        #expect(removed.keepMine == "Keep It")
        #expect(WorkspaceConflictWording.of(removed: false) != removed)
    }
}
